// Text documents, and spelling in all three kinds.
//   toc                    makes a table of contents from the headings, or
//                          brings the one there up to date
//   headings               -> "level<tab>words" for every heading, in order
//   heading.go n           puts the cursor at the nth of them (from 0)
//   caption.add kind words a numbered caption (Figure, Table, Equation) after
//                          the paragraph the cursor is in
//   captions               -> "kind<tab>number<tab>paragraph" for every one
//   crossref n             "Figure 2" at the cursor, pointing at the nth caption
//   equation formula       LibreOffice's formula language: "a^2 + b^2 = c^2"
//   shape kind words       rectangle, ellipse or textbox, at the cursor
//   pagecolour rrggbb      as a number; -1 for none
//   watermark words        across every page; empty takes it away
//   mergefield name        a mail-merge field at the cursor
//   spelling               -> "word<tab>offer…" for every misspelt word once
//   language               -> the document's language, "en<tab>GB"
//   language en GB         sets it for all of the document's words
//   author name            who new comments are by, where LibreOffice asks
//                          its own settings (Calc) rather than the view
//   respell word other     every such whole word; -> how many
#include "uno.h"

#include <com/sun/star/awt/Size.hpp>
#include <com/sun/star/container/XEnumerationAccess.hpp>
#include <com/sun/star/container/XNameAccess.hpp>
#include <com/sun/star/document/XEmbeddedObjectSupplier2.hpp>
#include <com/sun/star/document/XUndoManager.hpp>
#include <com/sun/star/document/XUndoManagerSupplier.hpp>
#include <com/sun/star/container/XNamed.hpp>
#include <com/sun/star/frame/XDispatch.hpp>
#include <com/sun/star/frame/XDispatchProvider.hpp>
#include <com/sun/star/lang/XSingleServiceFactory.hpp>
#include <com/sun/star/script/XInvocation.hpp>
#include <com/sun/star/lang/XComponent.hpp>
#include <com/sun/star/drawing/FillStyle.hpp>
#include <com/sun/star/drawing/XDrawPage.hpp>
#include <com/sun/star/drawing/XDrawPages.hpp>
#include <com/sun/star/drawing/XDrawPagesSupplier.hpp>
#include <com/sun/star/drawing/XShape.hpp>
#include <com/sun/star/lang/XMultiComponentFactory.hpp>
#include <com/sun/star/linguistic2/XLinguServiceManager2.hpp>
#include <com/sun/star/lang/Locale.hpp>
#include <com/sun/star/lang/XMultiServiceFactory.hpp>
#include <com/sun/star/linguistic2/XSpellChecker.hpp>
#include <com/sun/star/linguistic2/XSupportedLocales.hpp>
#include <com/sun/star/beans/PropertyValue.hpp>
#include <com/sun/star/container/XNameReplace.hpp>
#include <com/sun/star/linguistic2/XSpellAlternatives.hpp>
#include <com/sun/star/sheet/XCellRangeAddressable.hpp>
#include <com/sun/star/sheet/XSheetCellCursor.hpp>
#include <com/sun/star/sheet/XSpreadsheet.hpp>
#include <com/sun/star/sheet/XSpreadsheetView.hpp>
#include <com/sun/star/sheet/XUsedAreaCursor.hpp>
#include <com/sun/star/style/NumberingType.hpp>
#include <com/sun/star/style/XStyleFamiliesSupplier.hpp>
#include <com/sun/star/table/XCell.hpp>
#include <com/sun/star/table/XCellRange.hpp>
#include <com/sun/star/text/ControlCharacter.hpp>
#include <com/sun/star/text/ReferenceFieldPart.hpp>
#include <com/sun/star/text/ReferenceFieldSource.hpp>
#include <com/sun/star/text/SetVariableType.hpp>
#include <com/sun/star/text/TextContentAnchorType.hpp>
#include <com/sun/star/text/WrapTextMode.hpp>
#include <com/sun/star/text/XDependentTextField.hpp>
#include <com/sun/star/text/XDocumentIndexesSupplier.hpp>
#include <com/sun/star/text/XParagraphCursor.hpp>
#include <com/sun/star/text/XText.hpp>
#include <com/sun/star/text/XTextDocument.hpp>
#include <com/sun/star/text/XTextFieldsSupplier.hpp>
#include <com/sun/star/text/XTextViewCursor.hpp>
#include <com/sun/star/text/XTextViewCursorSupplier.hpp>
#include <com/sun/star/util/XRefreshable.hpp>
#include <com/sun/star/util/XReplaceDescriptor.hpp>
#include <com/sun/star/util/XReplaceable.hpp>

#include <cstring>
#include <set>

namespace foundry {
namespace {

namespace text = css::text;

Reference<text::XTextViewCursor> viewCursor(Call& c) {
  Reference<text::XTextViewCursorSupplier> v(c.doc->getCurrentController(), UNO_QUERY);
  if (!v.is()) fail("this works in a text document");
  return v->getViewCursor();
}

/// Puts [thing] where the cursor is.
void insert(Call& c, const Reference<css::uno::XInterface>& thing) {
  Reference<text::XTextRange> here = viewCursor(c)->getEnd();
  here->getText()->insertTextContent(here, Reference<text::XTextContent>(thing, UNO_QUERY_THROW), false);
}

void toc(Call& c) {
  Reference<text::XDocumentIndexesSupplier> supplier(c.doc, UNO_QUERY_THROW);
  Reference<css::container::XIndexAccess> all = supplier->getDocumentIndexes();
  for (sal_Int32 i = 0; i < all->getCount(); ++i) {
    Reference<css::lang::XServiceInfo> info = at<css::lang::XServiceInfo>(all, i);
    if (info.is() && info->supportsService(u("com.sun.star.text.ContentIndex"))) {
      Reference<css::util::XRefreshable>(info, UNO_QUERY_THROW)->refresh();
      c.out.push_back("updated");
      return;
    }
  }
  auto index = c.create<css::util::XRefreshable>("com.sun.star.text.ContentIndex");
  set(index, "CreateFromOutline", true);
  set(index, "Level", sal_Int16(3));
  set(index, "Title", u("Contents"));
  Reference<text::XTextRange> here = viewCursor(c)->getStart();
  here->getText()->insertTextContent(here, Reference<text::XTextContent>(index, UNO_QUERY_THROW), false);
  index->refresh();
  c.out.push_back("made");
}

/// The text's paragraphs and tables, in order.
std::vector<Reference<css::uno::XInterface>> blocks(Call& c) {
  Reference<text::XTextDocument> doc(c.doc, UNO_QUERY_THROW);
  Reference<css::container::XEnumerationAccess> body(doc->getText(), UNO_QUERY_THROW);
  Reference<css::container::XEnumeration> e = body->createEnumeration();
  std::vector<Reference<css::uno::XInterface>> out;
  while (e->hasMoreElements()) out.emplace_back(e->nextElement(), UNO_QUERY);
  return out;
}

bool isParagraph(const Reference<css::uno::XInterface>& b) {
  Reference<css::lang::XServiceInfo> info(b, UNO_QUERY);
  return info.is() && info->supportsService(u("com.sun.star.text.Paragraph"));
}

std::vector<std::pair<int, Reference<text::XTextRange>>> headings(Call& c) {
  std::vector<std::pair<int, Reference<text::XTextRange>>> out;
  for (const auto& b : blocks(c)) {
    if (!isParagraph(b)) continue;
    int level = get<sal_Int16>(b, "OutlineLevel");
    Reference<text::XTextRange> range(b, UNO_QUERY_THROW);
    if (level > 0 && !range->getString().isEmpty()) out.emplace_back(level, range);
  }
  return out;
}

struct Caption {
  Reference<text::XDependentTextField> field;
  std::string kind;
  sal_Int16 number;
};

std::vector<Caption> captions(Call& c) {
  Reference<text::XTextFieldsSupplier> supplier(c.doc, UNO_QUERY_THROW);
  Reference<css::container::XEnumeration> e = supplier->getTextFields()->createEnumeration();
  std::vector<Caption> out;
  while (e->hasMoreElements()) {
    Reference<css::lang::XServiceInfo> info(e->nextElement(), UNO_QUERY);
    if (!info.is() || !info->supportsService(u("com.sun.star.text.textfield.SetExpression"))) continue;
    Reference<text::XDependentTextField> field(info, UNO_QUERY_THROW);
    Reference<css::beans::XPropertySet> master = field->getTextFieldMaster();
    if (get<sal_Int16>(master, "SubType") != text::SetVariableType::SEQUENCE) continue;
    out.push_back({field, s(get<OUString>(master, "Name")), get<sal_Int16>(field, "SequenceValue")});
  }
  return out;
}

/// The words of the whole paragraph [range] is in.
std::string paragraphOf(const Reference<text::XTextRange>& range) {
  Reference<text::XParagraphCursor> p(range->getText()->createTextCursorByRange(range), UNO_QUERY_THROW);
  p->gotoStartOfParagraph(false);
  p->gotoEndOfParagraph(true);
  return s(p->getString());
}

/// Keeps LibreOffice from recording while it lasts. Setting a page style
/// otherwise empties the whole Undo list.
struct Unrecorded {
  Reference<css::document::XUndoManager> list;
  explicit Unrecorded(const Reference<css::frame::XModel>& doc) {
    list = Reference<css::document::XUndoManagerSupplier>(doc, UNO_QUERY_THROW)->getUndoManager();
    list->lock();
  }
  ~Unrecorded() {
    try {
      list->unlock();
    } catch (const css::uno::Exception&) {
    }
  }
};

void addCaption(Call& c) {
  const std::string kind = c.arg(0), words = c.arg(1);
  if (kind != "Figure" && kind != "Table" && kind != "Equation") fail("a caption is for a figure, a table or an equation");
  Reference<text::XTextRange> here = viewCursor(c)->getStart();
  Reference<text::XText> body = here->getText();
  Reference<text::XParagraphCursor> p(body->createTextCursorByRange(here), UNO_QUERY_THROW);
  p->gotoEndOfParagraph(false);
  Reference<text::XTextRange> at(p, UNO_QUERY_THROW);
  body->insertControlCharacter(at, text::ControlCharacter::PARAGRAPH_BREAK, false);
  set(p, "ParaStyleName", u("Caption"));
  // Enter at the end of a caption goes back to body text, as in Word. Setting
  // a style from here would empty the undo list, hence unrecorded.
  {
    Unrecorded quiet(c.doc);
    Reference<css::style::XStyleFamiliesSupplier> styles(c.doc, UNO_QUERY_THROW);
    Reference<css::container::XNameAccess> all(styles->getStyleFamilies()->getByName(u("ParagraphStyles")), UNO_QUERY_THROW);
    Reference<css::beans::XPropertySet> caption(all->getByName(u("Caption")), UNO_QUERY_THROW);
    set(caption, "FollowStyle", u("Text body"));
  }
  body->insertString(at, u(kind + " "), false);

  Reference<text::XTextFieldsSupplier> supplier(c.doc, UNO_QUERY_THROW);
  Reference<css::container::XNameAccess> masters = supplier->getTextFieldMasters();
  OUString name = u("com.sun.star.text.fieldmaster.SetExpression." + kind);
  Reference<css::beans::XPropertySet> master;
  if (masters->hasByName(name)) {
    master.set(masters->getByName(name), UNO_QUERY_THROW);
  } else {
    master = c.create<css::beans::XPropertySet>("com.sun.star.text.fieldmaster.SetExpression");
    set(master, "Name", u(kind));
    set(master, "SubType", text::SetVariableType::SEQUENCE);
  }
  auto field = c.create<text::XDependentTextField>("com.sun.star.text.textfield.SetExpression");
  set(field, "SubType", text::SetVariableType::SEQUENCE);
  set(field, "NumberingType", css::style::NumberingType::ARABIC);
  set(field, "Content", u(kind + "+1"));
  field->attachTextFieldMaster(master);
  body->insertTextContent(at, Reference<text::XTextContent>(field, UNO_QUERY_THROW), false);
  if (!words.empty()) body->insertString(at, u(": " + words), false);
  Reference<css::util::XRefreshable>(supplier->getTextFields(), UNO_QUERY_THROW)->refresh();
  viewCursor(c)->gotoRange(p->getEnd(), false);
}

void crossref(Call& c) {
  std::vector<Caption> all = captions(c);
  int n = c.num(0);
  if (n < 0 || n >= static_cast<int>(all.size())) fail("there is no such caption");
  auto ref = c.create<css::beans::XPropertySet>("com.sun.star.text.textfield.GetReference");
  set(ref, "ReferenceFieldSource", text::ReferenceFieldSource::SEQUENCE_FIELD);
  set(ref, "SourceName", u(all[n].kind));
  set(ref, "SequenceNumber", all[n].number);
  set(ref, "ReferenceFieldPart", text::ReferenceFieldPart::CATEGORY_AND_NUMBER);
  insert(c, ref);
  Reference<text::XTextFieldsSupplier> supplier(c.doc, UNO_QUERY_THROW);
  Reference<css::util::XRefreshable>(supplier->getTextFields(), UNO_QUERY_THROW)->refresh();
}

void equation(Call& c) {
  if (c.arg(0).empty()) fail("there is no formula");
  auto object = c.create<css::beans::XPropertySet>("com.sun.star.text.TextEmbeddedObject");
  set(object, "CLSID", u("078B7ABA-54FC-457F-8551-6147e776a997"));
  set(object, "AnchorType", text::TextContentAnchorType_AS_CHARACTER);
  insert(c, object);
  Reference<css::document::XEmbeddedObjectSupplier2> holder(object, UNO_QUERY_THROW);
  Reference<css::beans::XPropertySet> model(holder->getEmbeddedObject(), UNO_QUERY);
  if (!model.is()) fail("this LibreOffice has no formula editor");
  set(model, "Formula", u(c.arg(0)));
}

void shape(Call& c) {
  const std::string kind = c.arg(0);
  const char* service = kind == "ellipse"   ? "com.sun.star.drawing.EllipseShape"
                        : kind == "textbox" ? "com.sun.star.drawing.TextShape"
                                            : "com.sun.star.drawing.RectangleShape";
  auto box = c.create<css::drawing::XShape>(service);
  box->setSize(css::awt::Size(6000, 2500));
  set(box, "AnchorType", text::TextContentAnchorType_AT_PARAGRAPH);
  insert(c, box);
  if (kind == "textbox") {
    set(box, "FillStyle", css::drawing::FillStyle_NONE);
    set(box, "TextAutoGrowHeight", true);
  }
  set(box, "Surround", text::WrapTextMode_NONE);
  if (!c.arg(1).empty()) Reference<text::XTextRange>(box, UNO_QUERY_THROW)->setString(u(c.arg(1)));
}

/// What a page style paints behind its text.
struct Paint {
  Reference<css::beans::XPropertySet> style;
  Any fill, colour, transparent;
};

std::vector<Paint> paints(const std::vector<Reference<css::beans::XPropertySet>>& styles) {
  std::vector<Paint> out;
  for (const auto& style : styles)
    out.push_back({style, style->getPropertyValue(u("FillStyle")), style->getPropertyValue(u("BackColor")),
                   style->getPropertyValue(u("BackTransparent"))});
  return out;
}

void repaint(const Reference<css::frame::XModel>& doc, const std::vector<Paint>& all) {
  Unrecorded quiet(doc);
  for (const Paint& p : all) {
    p.style->setPropertyValue(u("BackColor"), p.colour);
    p.style->setPropertyValue(u("BackTransparent"), p.transparent);
    p.style->setPropertyValue(u("FillStyle"), p.fill);
  }
}

void pageColour(Call& c) {
  sal_Int32 colour = c.num(0);
  Reference<css::style::XStyleFamiliesSupplier> supplier(c.doc, UNO_QUERY_THROW);
  Reference<css::container::XIndexAccess> pages(supplier->getStyleFamilies()->getByName(u("PageStyles")), UNO_QUERY_THROW);
  std::vector<Reference<css::beans::XPropertySet>> used;
  for (sal_Int32 i = 0; i < pages->getCount(); ++i) {
    Reference<css::beans::XPropertySet> style = at<css::beans::XPropertySet>(pages, i);
    if (get<bool>(style, "IsPhysical")) used.push_back(style);
  }
  const std::vector<Paint> before = paints(used);
  {
    Unrecorded quiet(c.doc);
    for (const auto& style : used) {
      if (colour < 0) {
        set(style, "FillStyle", css::drawing::FillStyle_NONE);
        set(style, "BackTransparent", true);
      } else {
        set(style, "BackColor", colour);
      }
    }
  }
  const std::vector<Paint> after = paints(used);
  // So it records itself.
  auto doc = c.doc;
  remember(
      c, "Page colour", [doc, before] { repaint(doc, before); }, [doc, after] { repaint(doc, after); });
}

/// A field Word knows as MERGEFIELD, showing «name» until the merge.
void mergeField(Call& c) {
  const std::string name = c.arg(0);
  if (name.empty()) fail("there is no field name");
  auto master = c.create<css::beans::XPropertySet>("com.sun.star.text.fieldmaster.Database");
  set(master, "DataBaseName", u("Recipients"));
  set(master, "DataTableName", u("Sheet1"));
  set(master, "DataColumnName", u(name));
  auto field = c.create<text::XDependentTextField>("com.sun.star.text.textfield.Database");
  field->attachTextFieldMaster(master);
  insert(c, field);
  set(field, "Content", u("\xC2\xAB" + name + "\xC2\xBB"));
}

// ---------------------------------------------------------------- spelling

/// Every run of words the document holds: a paragraph, a cell, a box.
std::vector<OUString> prose(Call& c) {
  std::vector<OUString> out;
  auto add = [&out](const Reference<css::uno::XInterface>& o) {
    Reference<text::XTextRange> r(o, UNO_QUERY);
    if (r.is()) out.push_back(r->getString());
  };
  if (c.isText()) {
    for (const auto& b : blocks(c)) {
      if (isParagraph(b)) {
        add(b);
        continue;
      }
      Reference<css::table::XCellRange> table(b, UNO_QUERY);
      if (!table.is()) continue;
      for (int row = 0; row < 500; ++row) {
        int column = 0;
        try {
          for (; column < 64; ++column) add(table->getCellByPosition(column, row));
        } catch (const css::uno::Exception&) {
        }
        if (column == 0) break;
      }
    }
  } else if (c.isSheet()) {
    Reference<css::sheet::XSpreadsheetView> view(c.doc->getCurrentController(), UNO_QUERY_THROW);
    Reference<css::sheet::XSpreadsheet> sheet = view->getActiveSheet();
    Reference<css::sheet::XSheetCellCursor> used = sheet->createCursor();
    Reference<css::sheet::XUsedAreaCursor>(used, UNO_QUERY_THROW)->gotoEndOfUsedArea(false);
    css::table::CellRangeAddress end =
        Reference<css::sheet::XCellRangeAddressable>(used, UNO_QUERY_THROW)->getRangeAddress();
    Reference<css::table::XCellRange> cells(sheet, UNO_QUERY_THROW);
    for (sal_Int32 row = 0; row <= end.EndRow && row < 20000; ++row)
      for (sal_Int32 column = 0; column <= end.EndColumn && column < 100; ++column) {
        Reference<css::table::XCell> cell = cells->getCellByPosition(column, row);
        if (!cell->getFormula().startsWith("=")) add(cell);
      }
  } else {
    Reference<css::drawing::XDrawPagesSupplier> supplier(c.doc, UNO_QUERY_THROW);
    Reference<css::container::XIndexAccess> pages(supplier->getDrawPages(), UNO_QUERY_THROW);
    for (sal_Int32 i = 0; i < pages->getCount(); ++i) {
      Reference<css::container::XIndexAccess> page = at<css::container::XIndexAccess>(pages, i);
      for (sal_Int32 j = 0; j < page->getCount(); ++j) add(at<css::uno::XInterface>(page, j));
    }
  }
  return out;
}

/// Letters, as far as the languages with a Latin, Greek or Cyrillic script go.
bool isLetter(sal_Unicode ch) {
  return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= 0xC0 && ch < 0x2000 && ch != 0xD7 && ch != 0xF7);
}

/// What holds a document's words, each with a CharLocale of its own.
std::vector<Reference<css::beans::XPropertySet>> worded(Call& c) {
  std::vector<Reference<css::beans::XPropertySet>> out;
  auto whole = [&out](const Reference<css::uno::XInterface>& o) {
    Reference<text::XText> t(o, UNO_QUERY);
    if (!t.is() || t->getString().isEmpty()) return;
    Reference<text::XTextCursor> all = t->createTextCursor();
    all->gotoStart(false);
    all->gotoEnd(true);
    out.emplace_back(all, UNO_QUERY);
  };
  if (c.isText()) {
    for (const auto& b : blocks(c)) {
      if (isParagraph(b)) {
        out.emplace_back(b, UNO_QUERY);
        continue;
      }
      Reference<css::table::XCellRange> table(b, UNO_QUERY);
      if (!table.is()) continue;
      for (int row = 0; row < 500; ++row) {
        int column = 0;
        try {
          for (; column < 64; ++column) whole(table->getCellByPosition(column, row));
        } catch (const css::uno::Exception&) {
        }
        if (column == 0) break;
      }
    }
  } else if (c.isSheet()) {
    Reference<css::sheet::XSpreadsheetView> view(c.doc->getCurrentController(), UNO_QUERY_THROW);
    Reference<css::sheet::XSpreadsheet> sheet = view->getActiveSheet();
    Reference<css::sheet::XSheetCellCursor> used = sheet->createCursor();
    Reference<css::sheet::XUsedAreaCursor>(used, UNO_QUERY_THROW)->gotoEndOfUsedArea(false);
    css::table::CellRangeAddress end = Reference<css::sheet::XCellRangeAddressable>(used, UNO_QUERY_THROW)->getRangeAddress();
    Reference<css::table::XCellRange> cells(sheet, UNO_QUERY_THROW);
    out.emplace_back(cells->getCellRangeByPosition(0, 0, end.EndColumn, end.EndRow), UNO_QUERY);
  } else {
    Reference<css::drawing::XDrawPagesSupplier> supplier(c.doc, UNO_QUERY_THROW);
    Reference<css::container::XIndexAccess> pages(supplier->getDrawPages(), UNO_QUERY_THROW);
    for (sal_Int32 i = 0; i < pages->getCount(); ++i) {
      Reference<css::container::XIndexAccess> page = at<css::container::XIndexAccess>(pages, i);
      for (sal_Int32 j = 0; j < page->getCount(); ++j) whole(at<css::uno::XInterface>(page, j));
    }
  }
  return out;
}

/// What new words are written in.
Reference<css::beans::XPropertySet> defaults(Call& c) {
  return c.create<css::beans::XPropertySet>(c.isText()    ? "com.sun.star.text.Defaults"
                                            : c.isSheet() ? "com.sun.star.sheet.Defaults"
                                                          : "com.sun.star.drawing.Defaults");
}

/// The language of the document's first words, or what new ones would have.
css::lang::Locale language(Call& c) {
  auto all = worded(c);
  if (!c.isSheet())
    for (const auto& w : all) {
      css::lang::Locale l;
      if (w.is() && (w->getPropertyValue(u("CharLocale")) >>= l) && !l.Language.isEmpty()) return l;
    }
  css::lang::Locale l;
  defaults(c)->getPropertyValue(u("CharLocale")) >>= l;
  return l;
}

void languageStep(Call& c) {
  if (c.arg(0).empty()) {
    css::lang::Locale l = language(c);
    c.out.push_back(s(l.Language) + "\t" + s(l.Country));
    return;
  }
  css::uno::Any value;
  value <<= css::lang::Locale(u(c.arg(0)), u(c.arg(1)), OUString());
  defaults(c)->setPropertyValue(u("CharLocale"), value);
  for (const auto& w : worded(c))
    if (w.is()) w->setPropertyValue(u("CharLocale"), value);
}

void author(Call& c) {
  auto sm = c.context->getServiceManager();
  Reference<css::lang::XMultiServiceFactory> provider(
      sm->createInstanceWithContext(u("com.sun.star.configuration.ConfigurationProvider"), c.context), UNO_QUERY_THROW);
  css::beans::PropertyValue path;
  path.Name = u("nodepath");
  path.Value <<= u("/org.openoffice.UserProfile/Data");
  css::uno::Any arg;
  arg <<= path;
  Reference<css::uno::XInterface> data = provider->createInstanceWithArguments(
      u("com.sun.star.configuration.ConfigurationUpdateAccess"), Sequence<css::uno::Any>(&arg, 1));
  Reference<css::container::XNameReplace> fields(data, UNO_QUERY_THROW);
  // The whole name as one: LibreOffice joins the two with a space.
  fields->replaceByName(u("givenname"), css::uno::Any(u(c.arg(0))));
  fields->replaceByName(u("sn"), css::uno::Any(OUString()));
  Reference<css::lang::XSingleServiceFactory> invocation(
      sm->createInstanceWithContext(u("com.sun.star.script.Invocation"), c.context), UNO_QUERY_THROW);
  css::uno::Any batch;
  batch <<= data;
  Reference<css::script::XInvocation> commit(invocation->createInstanceWithArguments(Sequence<css::uno::Any>(&batch, 1)), UNO_QUERY_THROW);
  Sequence<sal_Int16> index;
  Sequence<css::uno::Any> outs;
  commit->invoke(u("commitChanges"), Sequence<css::uno::Any>(), index, outs);
}

void spelling(Call& c) {
  Reference<css::linguistic2::XLinguServiceManager2> manager(
      c.context->getServiceManager()->createInstanceWithContext(u("com.sun.star.linguistic2.LinguServiceManager"), c.context),
      UNO_QUERY_THROW);
  Reference<css::linguistic2::XSpellChecker> speller(manager->getSpellChecker(), UNO_QUERY_THROW);
  const css::lang::Locale in = language(c);
  if (!Reference<css::linguistic2::XSupportedLocales>(speller, UNO_QUERY_THROW)->hasLocale(in))
    throw std::runtime_error("no dictionary is installed for this document's language (" + s(in.Language) + "-" + s(in.Country) + ")");
  std::set<OUString> seen;
  for (const OUString& line : prose(c)) {
    sal_Int32 start = -1;
    for (sal_Int32 i = 0; i <= line.getLength(); ++i) {
      sal_Unicode ch = i < line.getLength() ? line[i] : ' ';
      if (isLetter(ch) || (start >= 0 && (ch == '\'' || ch == 0x2019))) {
        if (start < 0) start = i;
        continue;
      }
      if (start < 0) continue;
      sal_Int32 end = i;
      while (end > start && (line[end - 1] == '\'' || line[end - 1] == 0x2019)) --end;
      OUString word = line.copy(start, end - start);
      start = -1;
      if (word.getLength() < 2 || !seen.insert(word).second) continue;
      if (speller->isValid(word, in, {})) continue;
      std::string out = s(word);
      auto offers = speller->spell(word, in, {});
      if (offers.is()) {
        int n = 0;
        for (const OUString& o : offers->getAlternatives())
          if (n++ < 6) out += "\t" + s(o);
      }
      c.out.push_back(out);
      if (c.out.size() >= 200) return;
    }
  }
}

void respell(Call& c) {
  if (c.arg(0).empty() || c.arg(0).find_first_of("\\^$.|?*+()[]{}") != std::string::npos) fail("that is not a word");
  auto replace = [&c](const Reference<css::uno::XInterface>& in) -> sal_Int32 {
    Reference<css::util::XReplaceable> r(in, UNO_QUERY);
    if (!r.is()) return 0;
    Reference<css::util::XReplaceDescriptor> d = r->createReplaceDescriptor();
    set(d, "SearchRegularExpression", true);
    set(d, "SearchCaseSensitive", true);
    d->setSearchString(u("\\b" + c.arg(0) + "\\b"));
    std::string with;
    for (char ch : c.arg(1)) {
      if (ch == '\\' || ch == '$' || ch == '&') with += '\\';
      with += ch;
    }
    d->setReplaceString(u(with));
    return r->replaceAll(Reference<css::util::XSearchDescriptor>(d, UNO_QUERY_THROW));
  };
  sal_Int32 n = 0;
  if (c.isText()) {
    n = replace(c.doc);
  } else if (c.isSheet()) {
    Reference<css::sheet::XSpreadsheetView> view(c.doc->getCurrentController(), UNO_QUERY_THROW);
    n = replace(view->getActiveSheet());
  } else {
    Reference<css::drawing::XDrawPagesSupplier> supplier(c.doc, UNO_QUERY_THROW);
    Reference<css::container::XIndexAccess> pages(supplier->getDrawPages(), UNO_QUERY_THROW);
    for (sal_Int32 i = 0; i < pages->getCount(); ++i) n += replace(at<css::uno::XInterface>(pages, i));
  }
  c.out.push_back(std::to_string(n));
}

/// LibreOffice's own command, run now.
void command(const Reference<css::frame::XModel>& doc, const char* name, std::vector<std::pair<const char*, Any>> args) {
  Reference<css::frame::XDispatchProvider> frame(doc->getCurrentController()->getFrame(), UNO_QUERY_THROW);
  css::util::URL url;
  url.Complete = u(std::string(".uno:") + name);
  url.Protocol = u(".uno:");
  url.Path = u(name);
  auto to = frame->queryDispatch(url, u("_self"), 0);
  if (!to.is()) fail("LibreOffice could not do that here");
  args.push_back({"SynchronMode", Any(true)});
  css::uno::Sequence<css::beans::PropertyValue> all(args.size());
  for (size_t i = 0; i < args.size(); ++i) {
    all.getArray()[i].Name = u(args[i].first);
    all.getArray()[i].Value = args[i].second;
  }
  to->dispatch(url, all);
}

/// The words of the watermark there is, or none. Word's and LibreOffice's are
/// both a shape of this name in a header.
std::string watermarkWords(Call& c) {
  Reference<css::lang::XSingleServiceFactory> maker(
      c.context->getServiceManager()->createInstanceWithContext(u("com.sun.star.script.Invocation"), c.context), UNO_QUERY_THROW);
  css::uno::Sequence<Any> of(1);
  of.getArray()[0] <<= c.doc;
  Reference<css::script::XInvocation> doc(maker->createInstanceWithArguments(of), UNO_QUERY_THROW);
  css::uno::Sequence<sal_Int16> at;
  css::uno::Sequence<Any> back;
  Reference<css::container::XIndexAccess> shapes(doc->invoke(u("getDrawPage"), {}, at, back), UNO_QUERY_THROW);
  for (sal_Int32 i = 0; i < shapes->getCount(); ++i) {
    Reference<css::container::XNamed> shape(shapes->getByIndex(i), UNO_QUERY);
    if (!shape.is() || !shape->getName().startsWith("PowerPlusWaterMarkObject")) continue;
    Reference<text::XTextRange> words(shape, UNO_QUERY);
    if (words.is()) return s(words->getString());
  }
  return "";
}

void mark(const Reference<css::frame::XModel>& doc, const std::string& words) {
  command(doc, "Watermark", {{"Text", Any(u(words))}, {"Font", Any(u("Liberation Sans"))}, {"Angle", Any(sal_Int16(45))},
                             {"Transparency", Any(sal_Int16(50))}, {"Color", Any(sal_Int32(0xC0C0C0))}});
}

/// LibreOffice empties the Undo list for a watermark. That is left to happen:
/// keeping the list (locked) leaves older steps pointing at the wrong places
/// once a header is involved, and undoing them crashes. The watermark itself is
/// put on the emptied list, and the dialog says so beforehand.
void watermark(Call& c) {
  const std::string words = c.arg(0), before = watermarkWords(c);
  if (words == before) return;
  mark(c.doc, words);
  auto doc = c.doc;
  auto again = [doc](const std::string& to) {
    Unrecorded quiet(doc);
    mark(doc, to);
  };
  remember(
      c, "Watermark", [again, before] { again(before); }, [again, words] { again(words); });
}

}  // namespace

bool textStep(const std::string& name, Call& c) {
  if (name == "toc")
    toc(c);
  else if (name == "headings") {
    for (const auto& h : headings(c)) c.out.push_back(std::to_string(h.first) + "\t" + s(h.second->getString()));
  } else if (name == "heading.go") {
    auto all = headings(c);
    int n = c.num(0);
    if (n >= 0 && n < static_cast<int>(all.size())) viewCursor(c)->gotoRange(all[n].second->getStart(), false);
  } else if (name == "caption.add")
    addCaption(c);
  else if (name == "captions") {
    for (const Caption& k : captions(c))
      c.out.push_back(k.kind + "\t" + std::to_string(k.number) + "\t" + paragraphOf(k.field->getAnchor()));
  } else if (name == "crossref")
    crossref(c);
  else if (name == "equation")
    equation(c);
  else if (name == "shape")
    shape(c);
  else if (name == "watermark")
    watermark(c);
  else if (name == "pagecolour")
    pageColour(c);
  else if (name == "mergefield")
    mergeField(c);
  else if (name == "spelling")
    spelling(c);
  else if (name == "respell")
    respell(c);
  else if (name == "language")
    languageStep(c);
  else if (name == "author")
    author(c);
  else
    return false;
  return true;
}

}  // namespace foundry
