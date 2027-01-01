// Slides.
//   anim.add effect      gives the selected shape an entrance on a click:
//                        "appear" or "fade"
//   anim.clear           takes the slide's entrances away
//   anim.list            -> one line per entrance on the slide, in order
//   theme.colours name c… gives every master slide these twelve colours, and
//                        all that follows a theme colour on its slides with it,
//                        as one entry "name" in Undo's list; -> "1",
//                        or "0" where there was nothing to change
//   theme.masters c… c…  what is drawn on the master slides, from the twelve
//                        colours its theme had to the twelve it has; not
//                        recorded
//   theme.prompts        -> where slides only show prompts, a line each
//   theme.prompts line…  makes those prompts again after a change of theme
//   notes.get slide      -> the speaker's notes of that slide, one answer
//   notes.set slide text writes them, one entry in Undo's list
//   save.begin, save.end   around a save: what it changes is not recorded, so
//                        Undo and Redo are after it what they were before
//   undo.clear           empties Undo's list
//   notes.auto           -> what on the notes pages has no colour of its own
//   slide.names i name … gives those slides new names, one entry in Undo's list
#include "uno.h"

#include <com/sun/star/animations/AnimationFill.hpp>
#include <com/sun/star/animations/Timing.hpp>
#include <com/sun/star/animations/TransitionSubType.hpp>
#include <com/sun/star/animations/TransitionType.hpp>
#include <com/sun/star/animations/XAnimateSet.hpp>
#include <com/sun/star/animations/XAnimationNodeSupplier.hpp>
#include <com/sun/star/animations/XTimeContainer.hpp>
#include <com/sun/star/animations/XTransitionFilter.hpp>
#include <com/sun/star/drawing/XDrawPage.hpp>
#include <com/sun/star/drawing/XDrawPages.hpp>
#include <com/sun/star/drawing/XDrawPagesSupplier.hpp>
#include <com/sun/star/drawing/XDrawView.hpp>
#include <com/sun/star/document/XUndoManager.hpp>
#include <com/sun/star/document/XUndoManagerSupplier.hpp>
#include <com/sun/star/drawing/XShape.hpp>
#include <com/sun/star/drawing/XShapes.hpp>
#include <com/sun/star/lang/XMultiComponentFactory.hpp>
#include <com/sun/star/presentation/EffectNodeType.hpp>
#include <com/sun/star/presentation/EffectPresetClass.hpp>
#include <com/sun/star/lang/XSingleServiceFactory.hpp>
#include <com/sun/star/script/XInvocation.hpp>
#include <com/sun/star/beans/PropertyState.hpp>
#include <com/sun/star/container/XEnumerationAccess.hpp>
#include <com/sun/star/container/XNamed.hpp>
#include <com/sun/star/text/XText.hpp>
#include <com/sun/star/text/XTextContent.hpp>
#include <com/sun/star/text/XTextCursor.hpp>
#include <com/sun/star/text/XTextRange.hpp>
#include <com/sun/star/view/XSelectionSupplier.hpp>

#include <dlfcn.h>

#include <functional>
#include <future>
#include <memory>

namespace model {
class ColorSet;
}

namespace foundry {
namespace {

namespace anim = css::animations;

template <class T>
Reference<T> node(Call& c, const char* service) {
  return Reference<T>(c.context->getServiceManager()->createInstanceWithContext(u(service), c.context), UNO_QUERY_THROW);
}

Sequence<css::beans::NamedValue> data(sal_Int16 nodeType, const char* preset) {
  std::vector<css::beans::NamedValue> v{{u("node-type"), Any(nodeType)}};
  if (preset) {
    v.push_back({u("preset-class"), Any(css::presentation::EffectPresetClass::ENTRANCE)});
    v.push_back({u("preset-id"), Any(u(preset))});
  }
  return Sequence<css::beans::NamedValue>(v.data(), v.size());
}

Any dataOf(const Reference<anim::XAnimationNode>& n, const char* name) {
  for (const css::beans::NamedValue& v : n->getUserData())
    if (v.Name == u(name)) return v.Value;
  return {};
}

std::vector<Reference<anim::XAnimationNode>> children(const Reference<anim::XAnimationNode>& n) {
  std::vector<Reference<anim::XAnimationNode>> out;
  Reference<css::container::XEnumerationAccess> list(n, UNO_QUERY);
  if (!list.is()) return out;
  Reference<css::container::XEnumeration> e = list->createEnumeration();
  while (e->hasMoreElements()) out.emplace_back(e->nextElement(), UNO_QUERY);
  return out;
}

Reference<anim::XAnimationNode> currentRoot(Call& c) {
  Reference<css::drawing::XDrawView> view(c.doc->getCurrentController(), UNO_QUERY_THROW);
  Reference<anim::XAnimationNodeSupplier> page(view->getCurrentPage(), UNO_QUERY_THROW);
  return page->getAnimationNode();
}

Reference<anim::XAnimationNode> mainSequence(const Reference<anim::XAnimationNode>& root) {
  for (const auto& n : children(root)) {
    sal_Int16 type = 0;
    if ((dataOf(n, "node-type") >>= type) && type == css::presentation::EffectNodeType::MAIN_SEQUENCE) return n;
  }
  return {};
}

/// Puts [child] into [parent] or takes it out, as far as it is not already so.
void attach(const Reference<anim::XAnimationNode>& parent, const Reference<anim::XAnimationNode>& child, bool in) {
  bool there = false;
  for (const auto& n : children(parent)) there |= n == child;
  Reference<anim::XTimeContainer> list(parent, UNO_QUERY_THROW);
  if (in && !there) list->appendChild(child);
  if (!in && there) list->removeChild(child);
}

void add(Call& c) {
  const bool fade = c.arg(0) == "fade";
  Reference<css::view::XSelectionSupplier> sel(c.doc->getCurrentController(), UNO_QUERY_THROW);
  Reference<css::container::XIndexAccess> picked(sel->getSelection(), UNO_QUERY);
  if (!picked.is() || picked->getCount() < 1) fail("click a shape or a box first");
  Reference<css::drawing::XShape> shape = at<css::drawing::XShape>(picked, 0);
  Reference<anim::XAnimationNode> root = currentRoot(c);
  Reference<anim::XAnimationNode> seq = mainSequence(root);
  if (!seq.is()) {
    seq = node<anim::XAnimationNode>(c, "com.sun.star.animations.SequenceTimeContainer");
    seq->setUserData(data(css::presentation::EffectNodeType::MAIN_SEQUENCE, nullptr));
    Reference<anim::XTimeContainer>(root, UNO_QUERY_THROW)->appendChild(seq);
  }
  auto par = [&c] { return node<anim::XAnimationNode>(c, "com.sun.star.animations.ParallelTimeContainer"); };
  auto append = [](const Reference<anim::XAnimationNode>& to, const Reference<css::uno::XInterface>& child) {
    Reference<anim::XTimeContainer>(to, UNO_QUERY_THROW)->appendChild(Reference<anim::XAnimationNode>(child, UNO_QUERY_THROW));
  };
  Reference<anim::XAnimationNode> click = par(), group = par(), effect = par();
  click->setBegin(Any(anim::Timing_INDEFINITE));
  append(seq, click);
  group->setBegin(Any(0.0));
  append(click, group);
  effect->setBegin(Any(0.0));
  effect->setFill(anim::AnimationFill::HOLD);
  effect->setUserData(data(css::presentation::EffectNodeType::ON_CLICK, fade ? "ooo-entrance-fade-in" : "ooo-entrance-appear"));
  append(group, effect);
  auto show = node<anim::XAnimateSet>(c, "com.sun.star.animations.AnimateSet");
  show->setTarget(Any(shape));
  show->setAttributeName(u("Visibility"));
  show->setTo(Any(true));
  show->setBegin(Any(0.0));
  show->setDuration(Any(0.001));
  show->setFill(anim::AnimationFill::HOLD);
  append(effect, show);
  if (fade) {
    auto filter = node<anim::XTransitionFilter>(c, "com.sun.star.animations.TransitionFilter");
    filter->setTarget(Any(shape));
    filter->setDuration(Any(0.5));
    filter->setTransition(anim::TransitionType::FADE);
    filter->setSubtype(anim::TransitionSubType::CROSSFADE);
    filter->setMode(true);
    append(effect, filter);
  }
  remember(
      c, "Animation", [seq, click] { attach(seq, click, false); }, [seq, click] { attach(seq, click, true); });
}

void clear(Call& c) {
  Reference<anim::XAnimationNode> root = currentRoot(c);
  Reference<anim::XAnimationNode> seq = mainSequence(root);
  if (!seq.is()) return;
  attach(root, seq, false);
  remember(c, "Remove animations", [root, seq] { attach(root, seq, true); }, [root, seq] { attach(root, seq, false); });
}

void list(Call& c) {
  Reference<anim::XAnimationNode> seq = mainSequence(currentRoot(c));
  if (!seq.is()) return;
  for (const auto& click : children(seq))
    for (const auto& group : children(click))
      for (const auto& effect : children(group)) {
        OUString preset;
        dataOf(effect, "preset-id") >>= preset;
        c.out.push_back(s(preset));
      }
}

/// Calls [method], with no arguments, of an object whose interface no header
/// of ours has.
Any invoke(Call& c, Any on, const char* method, const Sequence<Any>& args = {}) {
  Reference<css::lang::XSingleServiceFactory> wrap(
      c.context->getServiceManager()->createInstanceWithContext(u("com.sun.star.script.Invocation"), c.context), UNO_QUERY_THROW);
  Reference<css::script::XInvocation> call(wrap->createInstanceWithArguments(Sequence<Any>(&on, 1)), UNO_QUERY_THROW);
  Sequence<sal_Int16> at;
  Sequence<Any> back;
  return call->invoke(u(method), args, at, back);
}

/// The box that holds a slide's notes, on its notes page. That page is asked
/// for by name, as no header of ours has its interface.
Reference<css::drawing::XShape> notesBox(Call& c, sal_Int32 slide) {
  Reference<css::drawing::XDrawPagesSupplier> doc(c.doc, UNO_QUERY_THROW);
  Any page = doc->getDrawPages()->getByIndex(slide);
  Reference<css::container::XIndexAccess> shapes(invoke(c, page, "getNotesPage"), UNO_QUERY_THROW);
  for (sal_Int32 i = 0; i < shapes->getCount(); ++i) {
    Reference<css::drawing::XShape> shape(shapes->getByIndex(i), UNO_QUERY);
    if (shape.is() && shape->getShapeType() == u("com.sun.star.presentation.NotesShape")) return shape;
  }
  fail("this slide has no place for notes");
}

/// Writes [text] into [box]; an empty one that only shows its prompt stops
/// being empty first, or what is written is not saved.
void write(const Reference<css::drawing::XShape>& box, const OUString& text) {
  Reference<css::beans::XPropertySet> props(box, UNO_QUERY_THROW);
  props->setPropertyValue(u("IsEmptyPresentationObject"), Any(false));
  Reference<css::text::XTextRange>(box, UNO_QUERY_THROW)->setString(text);
}

std::string notesOf(const Reference<css::drawing::XShape>& box) {
  bool empty = false;
  Reference<css::beans::XPropertySet>(box, UNO_QUERY_THROW)->getPropertyValue(u("IsEmptyPresentationObject")) >>= empty;
  return empty ? std::string() : s(Reference<css::text::XTextRange>(box, UNO_QUERY_THROW)->getString());
}

void notesGet(Call& c) { c.out.push_back(notesOf(notesBox(c, std::stoi(c.arg(0))))); }

/// What a person can give words of their own, kept so that taking back a
/// change puts them as they were.
const char* const kLooks[] = {"CharWeight",    "CharPosture",   "CharUnderline",  "CharStrikeout",
                              "CharColor",     "CharHeight",    "CharFontName",   "CharEscapement",
                              "CharEscapementHeight", "CharShadowed"};

/// One step of a text cursor: a UTF-16 unit, a paragraph's end, or a whole
/// field, with its looks. An empty Any is a look not of its own.
struct Unit {
  OUString text;
  Any field;
  std::vector<Any> looks;
};

std::vector<Unit> units(Call& c, const Reference<css::drawing::XShape>& box) {
  std::vector<Unit> out;
  Reference<css::container::XEnumerationAccess> text(box, UNO_QUERY_THROW);
  Reference<css::container::XEnumeration> paragraphs = text->createEnumeration();
  for (bool first = true; paragraphs->hasMoreElements(); first = false) {
    Reference<css::container::XEnumerationAccess> runs(paragraphs->nextElement(), UNO_QUERY_THROW);
    if (!first) out.push_back({u("\n"), {}, {}});
    Reference<css::container::XEnumeration> portions = runs->createEnumeration();
    while (portions->hasMoreElements()) {
      Reference<css::text::XTextRange> portion(portions->nextElement(), UNO_QUERY_THROW);
      Reference<css::beans::XPropertySet> props(portion, UNO_QUERY_THROW);
      std::vector<Any> looks;
      for (const char* name : kLooks) {
        // Asked through Invocation, as no header of ours has XPropertyState.
        css::beans::PropertyState state = css::beans::PropertyState_DEFAULT_VALUE;
        const Any asked(u(name));
        invoke(c, Any(portion), "getPropertyState", Sequence<Any>(&asked, 1)) >>= state;
        looks.push_back(state == css::beans::PropertyState_DIRECT_VALUE ? props->getPropertyValue(u(name)) : Any());
      }
      OUString type;
      props->getPropertyValue(u("TextPortionType")) >>= type;
      const OUString words = portion->getString();
      if (type == u("TextField"))
        out.push_back({words, props->getPropertyValue(u("TextField")), looks});
      else
        for (sal_Int32 i = 0; i < words.getLength(); ++i) out.push_back({words.copy(i, 1), {}, looks});
    }
  }
  return out;
}

/// A cursor over [count] units of [box] from [at].
Reference<css::text::XTextCursor> over(const Reference<css::drawing::XShape>& box, sal_Int32 at, sal_Int32 count) {
  Reference<css::text::XText> text(box, UNO_QUERY_THROW);
  Reference<css::text::XTextCursor> cursor = text->createTextCursor();
  cursor->gotoStart(false);
  auto go = [&](sal_Int32 n, bool select) {
    for (; n > 0; n -= 30000) cursor->goRight(sal_Int16(std::min<sal_Int32>(n, 30000)), select);
  };
  go(at, false);
  go(count, true);
  return cursor;
}

/// [count] units from [at] become [words], which take the looks of where they
/// go; what is around them stays as it is.
void replace(const Reference<css::drawing::XShape>& box, sal_Int32 at, sal_Int32 count, const OUString& words) {
  Reference<css::text::XText> text(box, UNO_QUERY_THROW);
  text->insertString(Reference<css::text::XTextRange>(over(box, at, count), UNO_QUERY_THROW), words, true);
}

/// [count] units from [at] become [were] again, fields and looks and all.
void putBack(Call& c, const Reference<css::drawing::XShape>& box, sal_Int32 at, sal_Int32 count, const std::vector<Unit>& were) {
  Reference<css::text::XText> text(box, UNO_QUERY_THROW);
  OUString words;
  // A field stands in as one character until it is put in its place.
  for (const Unit& unit : were) words += unit.field.hasValue() ? u("x") : unit.text;
  replace(box, at, count, words);
  for (size_t i = 0; i < were.size(); ++i) {
    if (were[i].looks.empty()) continue;  // a paragraph's end
    Reference<css::text::XTextCursor> one = over(box, at + sal_Int32(i), 1);
    if (were[i].field.hasValue())
      text->insertTextContent(Reference<css::text::XTextRange>(one, UNO_QUERY_THROW),
                              Reference<css::text::XTextContent>(were[i].field, UNO_QUERY_THROW), true);
    one = over(box, at + sal_Int32(i), 1);
    Reference<css::beans::XPropertySet> props(one, UNO_QUERY_THROW);
    for (size_t k = 0; k < were[i].looks.size(); ++k) {
      if (were[i].looks[k].hasValue())
        props->setPropertyValue(u(kLooks[k]), were[i].looks[k]);
      else
        {
        const Any look(u(kLooks[k]));
        invoke(c, Any(one), "setPropertyToDefault", Sequence<Any>(&look, 1));
      }
    }
  }
}

void notesSet(Call& c) {
  Reference<css::drawing::XShape> box = notesBox(c, std::stoi(c.arg(0)));
  const OUString was = u(notesOf(box)), now = u(c.arg(1));
  if (was == now) return;
  // The box itself is held, so it goes with its slide wherever that moves.
  if (was.isEmpty()) {
    write(box, now);
    remember(c, "Edit notes", [box, was] { write(box, was); }, [box, now] { write(box, now); });
    return;
  }
  // Only what differs: the words around it keep their looks.
  const std::vector<Unit> old = units(c, box);
  const sal_Int32 n = sal_Int32(old.size());
  sal_Int32 head = 0, tail = 0, from = 0, to = now.getLength();
  while (head < n && now.match(old[head].text, from)) from += old[head++].text.getLength();
  if (head > 0 && from > 0 && (now[from - 1] & 0xFC00) == 0xD800) from -= old[--head].text.getLength();
  while (tail < n - head) {
    const OUString& last = old[n - 1 - tail].text;
    if (to - last.getLength() < from || !now.match(last, to - last.getLength())) break;
    to -= last.getLength();
    ++tail;
  }
  if (tail > 0 && to < now.getLength() && (now[to] & 0xFC00) == 0xDC00) to += old[n - tail--].text.getLength();
  const std::vector<Unit> gone(old.begin() + head, old.end() - tail);
  const OUString came = now.copy(from, to - from);
  const sal_Int32 count = n - head - tail;
  replace(box, head, count, came);
  remember(
      c, "Edit notes", [context = c.context, doc = c.doc, box, head, gone, came] {
        Call then{context, doc, {}, {}};
        putBack(then, box, head, came.getLength(), gone);
      },
      [box, head, count, came] { replace(box, head, count, came); });
}

/// All the slides of one change at once: asked one by one, with the view taken
/// to each, a long presentation took seconds.
void slideNames(Call& c) {
  Reference<css::drawing::XDrawPagesSupplier> doc(c.doc, UNO_QUERY_THROW);
  Reference<css::container::XIndexAccess> pages(doc->getDrawPages(), UNO_QUERY_THROW);
  struct Renamed {
    Reference<css::container::XNamed> page;
    OUString was, now;
  };
  std::vector<Renamed> all;
  for (size_t i = 0; i + 1 < c.a.size(); i += 2) {
    const int at = atoi(c.a[i].c_str());
    if (at < 0 || at >= pages->getCount()) continue;
    Reference<css::container::XNamed> page(pages->getByIndex(at), UNO_QUERY_THROW);
    all.push_back({page, page->getName(), u(c.a[i + 1])});
  }
  if (all.empty()) return;
  // Renaming moves LibreOffice's view to the first slide: it is put back.
  auto rename = [doc = c.doc, all](bool back) {
    Reference<css::drawing::XDrawView> view(doc->getCurrentController(), UNO_QUERY_THROW);
    Reference<css::drawing::XDrawPage> seen = view->getCurrentPage();
    for (const Renamed& r : all) r.page->setName(back ? r.was : r.now);
    view->setCurrentPage(seen);
  };
  rename(false);
  remember(c, "Transition", [rename] { rename(true); }, [rename] { rename(false); });
}

/// Whether [of] is in LibreOffice's automatic colour: none of its own.
bool automatic(const Reference<css::uno::XInterface>& of) {
  Reference<css::beans::XPropertySet> props(of, UNO_QUERY);
  sal_Int32 colour = 0;
  return props.is() && (props->getPropertyValue(u("CharColor")) >>= colour) && colour == -1;
}

/// For each paragraph on the notes pages and the notes master, four answers:
/// the slide ("m" for the master), its words, for each UTF-16 unit of them 1
/// where it has no colour of its own, and the same for its end.
void notesAuto(Call& c) {
  auto read = [&](const std::string& page, const Any& of) {
    Reference<css::container::XIndexAccess> shapes(invoke(c, of, "getNotesPage"), UNO_QUERY_THROW);
    for (sal_Int32 i = 0; i < shapes->getCount(); ++i) {
      Reference<css::container::XEnumerationAccess> text(shapes->getByIndex(i), UNO_QUERY);
      if (!text.is()) continue;
      Reference<css::container::XEnumeration> paragraphs = text->createEnumeration();
      while (paragraphs->hasMoreElements()) {
        Reference<css::text::XTextRange> paragraph(paragraphs->nextElement(), UNO_QUERY);
        Reference<css::container::XEnumerationAccess> runs(paragraph, UNO_QUERY);
        if (!paragraph.is() || !runs.is()) continue;
        std::string mask;
        Reference<css::container::XEnumeration> portions = runs->createEnumeration();
        while (portions->hasMoreElements()) {
          Reference<css::text::XTextRange> portion(portions->nextElement(), UNO_QUERY);
          if (portion.is()) mask.append(portion->getString().getLength(), automatic(portion) ? '1' : '0');
        }
        c.out.push_back(page);
        c.out.push_back(s(paragraph->getString()));
        c.out.push_back(mask);
        c.out.push_back(automatic(paragraph) ? "1" : "0");
      }
    }
  };
  Reference<css::drawing::XDrawPagesSupplier> doc(c.doc, UNO_QUERY_THROW);
  Reference<css::container::XIndexAccess> pages(doc->getDrawPages(), UNO_QUERY_THROW);
  for (sal_Int32 p = 0; p < pages->getCount(); ++p) read(std::to_string(p), pages->getByIndex(p));
  Reference<css::container::XIndexAccess> masters(invoke(c, Any(c.doc), "getMasterPages"), UNO_QUERY_THROW);
  for (sal_Int32 i = 0; i < masters->getCount(); ++i) read("m", masters->getByIndex(i));
}

/// A function of the LibreOffice already loaded, by its C++ name.
template <class F>
F found(const char* name) {
  void* f = dlsym(RTLD_DEFAULT, name);
  if (!f) fail("this LibreOffice cannot change a theme's colours");
  return reinterpret_cast<F>(f);
}

/// The places on slides and notes pages that have no words of their own, as
/// "slide side shape prompt"; side 1 is the notes page, prompt 1 one that shows
/// its prompt ("Click to add Title") and 0 one that is just empty, as a file
/// read again leaves them. Given such lines, makes them so again: painting a
/// slide anew writes the prompt into both as words, shown and saved.
void prompts(Call& c) {
  Reference<css::drawing::XDrawPagesSupplier> doc(c.doc, UNO_QUERY_THROW);
  Reference<css::container::XIndexAccess> pages(doc->getDrawPages(), UNO_QUERY_THROW);
  const OUString name = u("IsEmptyPresentationObject");
  auto side = [&](sal_Int32 p, int notes) {
    Any page = pages->getByIndex(p);
    return Reference<css::container::XIndexAccess>(notes ? invoke(c, page, "getNotesPage") : page, UNO_QUERY_THROW);
  };
  for (const std::string& line : c.a) {
    int p, notes, i, prompt;
    if (sscanf(line.c_str(), "%d %d %d %d", &p, &notes, &i, &prompt) != 4 || p >= pages->getCount()) continue;
    Reference<css::container::XIndexAccess> shapes = side(p, notes);
    if (i >= shapes->getCount()) continue;
    Reference<css::beans::XPropertySet> shape = at<css::beans::XPropertySet>(shapes, i);
    Reference<css::text::XTextRange> words(shape, UNO_QUERY);
    if (!prompt) {
      if (words.is() && !words->getString().isEmpty()) words->setString(u(""));
      continue;
    }
    bool empty = false;
    if ((shape->getPropertyValue(name) >>= empty) && empty) continue;
    // With words first: LibreOffice makes the prompt from the text object the
    // shape has, and crashes where Undo has left it none.
    if (words.is()) words->setString(u(" "));
    shape->setPropertyValue(name, Any(true));
  }
  if (!c.a.empty()) return;
  for (sal_Int32 p = 0; p < pages->getCount(); ++p)
    for (int notes = 0; notes < 2; ++notes) {
      Reference<css::container::XIndexAccess> shapes = side(p, notes);
      for (sal_Int32 i = 0; i < shapes->getCount(); ++i) {
        Reference<css::beans::XPropertySet> shape = at<css::beans::XPropertySet>(shapes, i);
        bool empty = false;
        if (!shape.is()) continue;
        if (shape->getPropertySetInfo()->hasPropertyByName(name)) shape->getPropertyValue(name) >>= empty;
        Reference<css::text::XTextRange> words(shape, UNO_QUERY);
        if (empty || (words.is() && words->getString().isEmpty()))
          c.out.push_back(std::to_string(p) + " " + std::to_string(notes) + " " + std::to_string(i) + " " + std::to_string(int(empty)));
      }
    }
}

/// Runs [work] on LibreOffice's own thread and waits for it. What is called
/// there past UNO takes no lock of its own: from this thread it would change a
/// slide while LibreOffice paints it, and LibreOffice then crashes.
void onItsThread(Call& c, const std::function<void()>& work) {
  auto done = std::make_shared<std::promise<void>>();
  std::future<void> ended = done->get_future();
  onLibreOffice(c.context, [done, work] {
    try {
      work();
      done->set_value();
    } catch (...) {
      done->set_exception(std::current_exception());
    }
  });
  ended.get();
}

/// A theme's colours are not to be had through UNO. This is what LibreOffice's
/// own theme picker does: each master slide's theme gets the colours, and every
/// style, shape, table and text on it and its slides that names a theme colour
/// is painted anew. The arguments are the twelve colours in the file's order:
/// dk1 lt1 dk2 lt2 accent1…6 hlink folHlink.
void themeColours(Call& c) {
  if (c.a.size() != 13) fail("a theme needs twelve colours");
  auto make = found<void (*)(void*, const OUString&)>("_ZN5model8ColorSetC1ERKN3rtl8OUStringE");
  auto add = found<void (*)(void*, int, sal_uInt32)>("_ZN5model8ColorSet3addENS_14ThemeColorTypeE5Color");
  auto page = found<void* (*)(const Reference<css::drawing::XDrawPage>&)>(
      "_Z23GetSdrPageFromXDrawPageRKN3com3sun4star3uno9ReferenceINS1_7drawing9XDrawPageEEE");
  auto shellOf = found<void* (*)(const Reference<css::uno::XInterface>&)>(
      "_ZN14SfxObjectShell21GetShellFromComponentERKN3com3sun4star3uno9ReferenceINS3_10XInterfaceEEE");
  auto begin = found<void (*)(void*, void*, void*)>("_ZN2sd17ThemeColorChangerC1EP7SdrPagePNS_12DrawDocShellE");
  auto apply = found<void (*)(void*, const std::shared_ptr<model::ColorSet>&)>(
      "_ZN2sd17ThemeColorChanger5applyERKSt10shared_ptrIN5model8ColorSetEE");
  auto finish = found<void (*)(void*)>("_ZN2sd17ThemeColorChangerD1Ev");
  // More room than either has members; the theme keeps the colour set, and the
  // name inside it, for as long as the document.
  std::shared_ptr<void> held(::operator new(256), [](void* p) { ::operator delete(p); });
  make(held.get(), u("Foundry"));
  for (int i = 0; i < 12; ++i) add(held.get(), i, sal_uInt32(strtoul(c.a[i + 1].c_str(), nullptr, 16)));
  const std::shared_ptr<model::ColorSet> colours(held, static_cast<model::ColorSet*>(held.get()));
  bool made = false;
  onItsThread(c, [&] {
    void* shell = shellOf(c.doc);
    if (!shell) fail("this presentation's colours cannot be changed");
    Reference<css::container::XIndexAccess> masters(invoke(c, Any(c.doc), "getMasterPages"), UNO_QUERY_THROW);
    // All of it one entry in Undo's list under a name of its own, which
    // LibreOffice then takes back as exactly as it made it. (Not to be had by
    // locking the list: the change then crashes LibreOffice later.)
    Reference<css::document::XUndoManagerSupplier> supplier(c.doc, UNO_QUERY_THROW);
    Reference<css::document::XUndoManager> undo = supplier->getUndoManager();
    undo->enterUndoContext(u(c.arg(0)));
    struct Leave {
      Reference<css::document::XUndoManager> undo;
      ~Leave() {
        try {
          if (undo.is()) undo->leaveUndoContext();
        } catch (const css::uno::Exception&) {
        }
      }
    } leave{undo};
    for (sal_Int32 i = 0; i < masters->getCount(); ++i) {
      void* master = page(at<css::drawing::XDrawPage>(masters, i));
      if (!master) continue;
      alignas(16) unsigned char changer[256] = {};
      begin(changer, master, shell);
      apply(changer, colours);
      finish(changer);
    }
    undo->leaveUndoContext();
    leave.undo.clear();
    // A change that changed nothing leaves no entry.
    made = undo->isUndoPossible() && undo->getCurrentUndoActionTitle() == u(c.arg(0));
  });
  c.out.push_back(made ? "1" : "0");
}

/// The colours of [of] that name one of the theme's and show it as it [was], as
/// it is [now]. Only the colour is set: naming it anew, or asking LibreOffice
/// what the name stands for, gives the colour of LibreOffice's own theme.
void repaint(Call& c, const Any& of, const std::vector<sal_Int32>& was, const std::vector<sal_Int32>& now,
             std::initializer_list<const char*> names) {
  Reference<css::beans::XPropertySet> set(of, UNO_QUERY);
  if (!set.is()) return;
  for (const char* name : names) {
    const OUString colour = u(name), complex = u((std::string(name).substr(0, 4) + "ComplexColor").c_str());
    Reference<css::beans::XPropertySetInfo> info = set->getPropertySetInfo();
    if (!info->hasPropertyByName(complex) || !info->hasPropertyByName(colour)) continue;
    const Any named = set->getPropertyValue(complex);
    Reference<css::uno::XInterface> there;
    if (!(named >>= there) || !there.is()) continue;
    sal_Int32 slot = -1, shown = 0;
    invoke(c, named, "getThemeColorType") >>= slot;
    if (slot < 0 || slot >= sal_Int32(was.size()) || !(set->getPropertyValue(colour) >>= shown)) continue;
    if (shown == was[slot]) set->setPropertyValue(colour, Any(now[slot]));
  }
}

/// LibreOffice's change of theme paints the slides of a master, and not what
/// is drawn on the master: a template's large shapes kept their old colours
/// until the file was opened again.
void masterShapes(Call& c) {
  if (c.a.size() != 24) fail("the colours before and now are needed, twelve each");
  std::vector<sal_Int32> was, now;
  for (int i = 0; i < 24; ++i) (i < 12 ? was : now).push_back(sal_Int32(strtoul(c.a[i].c_str(), nullptr, 16)));
  Reference<css::container::XIndexAccess> masters(invoke(c, Any(c.doc), "getMasterPages"), UNO_QUERY_THROW);
  std::function<void(const Any&)> paint = [&](const Any& shape) {
    Reference<css::container::XIndexAccess> group(shape, UNO_QUERY);
    if (group.is()) {
      for (sal_Int32 i = 0; i < group->getCount(); ++i) paint(group->getByIndex(i));
      return;
    }
    repaint(c, shape, was, now, {"FillColor", "LineColor"});
    Reference<css::container::XEnumerationAccess> text(shape, UNO_QUERY);
    if (!text.is()) return;
    for (auto lines = text->createEnumeration(); lines->hasMoreElements();) {
      Reference<css::container::XEnumerationAccess> line(lines->nextElement(), UNO_QUERY);
      if (!line.is()) continue;
      for (auto runs = line->createEnumeration(); runs->hasMoreElements();) repaint(c, runs->nextElement(), was, now, {"CharColor"});
    }
  };
  for (sal_Int32 i = 0; i < masters->getCount(); ++i) paint(masters->getByIndex(i));
}

Reference<css::document::XUndoManager> undoList(Call& c) {
  Reference<css::document::XUndoManagerSupplier> supplier(c.doc, UNO_QUERY_THROW);
  return supplier->getUndoManager();
}

// Writing a .pptx, LibreOffice adds pages of its own for layouts no slide uses
// and takes them away again. Recorded, the taking away empties Redo and lands
// in Undo's list, where undoing it brings them back as blank slides. UNO's own
// lock on that list does not reach a presentation's recording, so it is turned
// off where it is made: in the drawing model, which is had from any shape.
void record(Call& c, bool on) {
  auto of = found<void* (*)(const Reference<css::uno::XInterface>&)>(
      "_ZN9SdrObject22getSdrObjectFromXShapeERKN3com3sun4star3uno9ReferenceINS3_10XInterfaceEEE");
  auto modelOf = found<void* (*)(const void*)>("_ZNK9SdrObject24getSdrModelFromSdrObjectEv");
  auto enable = found<void (*)(void*, bool)>("_ZN8SdrModel10EnableUndoEb");
  onItsThread(c, [&] {
    for (const char* kind : {"getMasterPages", "getDrawPages"}) {
      Reference<css::container::XIndexAccess> pages(invoke(c, Any(c.doc), kind), UNO_QUERY_THROW);
      for (sal_Int32 p = 0; p < pages->getCount(); ++p) {
        Reference<css::container::XIndexAccess> shapes(pages->getByIndex(p), UNO_QUERY_THROW);
        if (shapes->getCount() == 0) continue;
        void* object = of(Reference<css::uno::XInterface>(shapes->getByIndex(0), UNO_QUERY_THROW));
        if (!object) continue;
        enable(modelOf(object), on);
        return;
      }
    }
    fail("no shape to reach the drawing model by");
  });
}

/// After a save. If recording could not be turned off for it, the list is
/// emptied instead: no Undo is better than one that brings blank slides.
void recordAgain(Call& c) {
  try {
    record(c, true);
  } catch (...) {
    undoList(c)->clear();
    throw;
  }
}

}  // namespace

Any themeColour(int slot) {
  auto setSlot = found<void (*)(void*, int)>("_ZN5model12ComplexColor13setThemeColorENS_14ThemeColorTypeE");
  auto make = found<Reference<css::uno::XInterface> (*)(const void*)>("_ZN5model5color19createXComplexColorERKNS_12ComplexColorE");
  if (slot < 0 || slot > 9) fail("a theme has no such colour");
  // model::ComplexColor, which has no header of ours: all zeros is one with
  // no colour and no changes to it, and there is room to spare.
  alignas(16) unsigned char colour[256] = {};
  setSlot(colour, slot);
  Reference<css::uno::XInterface> made = make(colour);
  return made->queryInterface(css::uno::Type(css::uno::TypeClass_INTERFACE, u("com.sun.star.util.XComplexColor")));
}

bool slideStep(const std::string& name, Call& c) {
  if (name == "anim.add")
    add(c);
  else if (name == "anim.clear")
    clear(c);
  else if (name == "anim.list")
    list(c);
  else if (name == "notes.get")
    notesGet(c);
  else if (name == "notes.set")
    notesSet(c);
  else if (name == "save.begin")
    record(c, false);
  else if (name == "save.end")
    recordAgain(c);
  else if (name == "undo.clear")
    undoList(c)->clear();
  else if (name == "slide.names")
    slideNames(c);
  else if (name == "notes.auto")
    notesAuto(c);
  else if (name == "theme.prompts")
    prompts(c);
  else if (name == "theme.colours")
    themeColours(c);
  else if (name == "theme.masters")
    masterShapes(c);
  else
    return false;
  return true;
}

}  // namespace foundry
