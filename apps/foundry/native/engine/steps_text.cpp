// Text documents.
//   toc                  makes a table of contents from the headings, or
//                        brings the one there up to date
#include "uno.h"

#include <com/sun/star/text/XDocumentIndex.hpp>
#include <com/sun/star/text/XDocumentIndexesSupplier.hpp>
#include <com/sun/star/text/XParagraphCursor.hpp>
#include <com/sun/star/text/XText.hpp>
#include <com/sun/star/text/XTextViewCursor.hpp>
#include <com/sun/star/text/XTextViewCursorSupplier.hpp>

namespace foundry {
namespace {

Reference<css::text::XTextViewCursor> viewCursor(Call& c) {
  Reference<css::text::XTextViewCursorSupplier> v(c.doc->getCurrentController(), UNO_QUERY_THROW);
  return v->getViewCursor();
}

void toc(Call& c) {
  Reference<css::text::XDocumentIndexesSupplier> supplier(c.doc, UNO_QUERY_THROW);
  Reference<css::container::XIndexAccess> all = supplier->getDocumentIndexes();
  for (sal_Int32 i = 0; i < all->getCount(); ++i) {
    Reference<css::text::XDocumentIndex> index = at<css::text::XDocumentIndex>(all, i);
    if (index.is() && index->getServiceName() == u("com.sun.star.text.ContentIndex")) {
      index->update();
      c.out.push_back("updated");
      return;
    }
  }
  auto index = c.create<css::text::XDocumentIndex>("com.sun.star.text.ContentIndex");
  set(index, "CreateFromOutline", true);
  set(index, "Level", sal_Int16(3));
  set(index, "Title", u("Contents"));
  Reference<css::text::XTextRange> here = viewCursor(c)->getStart();
  here->getText()->insertTextContent(here, Reference<css::text::XTextContent>(index, UNO_QUERY_THROW), false);
  index->update();
  c.out.push_back("made");
}

}  // namespace

bool textStep(const std::string& name, Call& c) {
  if (name == "toc")
    toc(c);
  else
    return false;
  return true;
}

}  // namespace foundry
