// Finding the open document, and handing a step to whoever knows it.
#include "steps.h"

#include "uno.h"

#include <com/sun/star/frame/XDesktop2.hpp>
#include <com/sun/star/lang/XServiceInfo.hpp>
#include <com/sun/star/lang/XMultiComponentFactory.hpp>

#include <dlfcn.h>

using namespace foundry;

namespace {

/// The context LibreOffice itself runs in. comphelper keeps it; its function
/// is looked up in the copy LibreOfficeKit has already loaded.
Reference<css::uno::XComponentContext> processContext(const std::string& programDir) {
  typedef const Reference<css::uno::XComponentContext>& (*Get)();  // by reference in LibreOffice 26.8
  static Get get = nullptr;
  if (!get) {
    void* lib = dlopen((programDir + "/libcomphelper.so").c_str(), RTLD_NOW);
    if (lib) get = reinterpret_cast<Get>(dlsym(lib, "_ZN10comphelper26getProcessComponentContextEv"));
    if (!get) fail("this LibreOffice cannot be reached from inside");
  }
  return get();
}

Reference<css::frame::XModel> openDocument(const Reference<css::uno::XComponentContext>& context) {
  Reference<css::frame::XDesktop2> desktop(
      context->getServiceManager()->createInstanceWithContext(u("com.sun.star.frame.Desktop"), context), UNO_QUERY_THROW);
  Reference<css::container::XEnumeration> all = desktop->getComponents()->createEnumeration();
  while (all->hasMoreElements()) {
    Reference<css::frame::XModel> model(all->nextElement(), UNO_QUERY);
    // Not a chart being edited in place, which is a component too.
    Reference<css::lang::XServiceInfo> info(model, UNO_QUERY);
    if (!info.is()) continue;
    for (const char* kind : {"com.sun.star.text.TextDocument", "com.sun.star.sheet.SpreadsheetDocument",
                             "com.sun.star.presentation.PresentationDocument", "com.sun.star.drawing.DrawingDocument"})
      if (info->supportsService(u(kind))) return model;
  }
  fail("no document is open");
  return {};
}

}  // namespace

std::vector<std::string> runStep(const std::string& programDir, const std::vector<std::string>& a) {
  if (a.empty()) fail("no step was named");
  try {
    Call c;
    c.context = processContext(programDir);
    c.doc = openDocument(c.context);
    c.a.assign(a.begin() + 1, a.end());
    if (textStep(a[0], c) || chartStep(a[0], c) || sheetStep(a[0], c) || slideStep(a[0], c) || apiStep(a[0], c))
      return c.out;
    fail("no such step");
  } catch (const css::uno::Exception& e) {
    throw std::runtime_error("LibreOffice could not do that: " + s(e.Message));
  }
  return {};
}
