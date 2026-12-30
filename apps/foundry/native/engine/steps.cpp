// Finding the open document, and handing a step to whoever knows it.
#include "steps.h"

#include <chrono>
#include <condition_variable>
#include <memory>
#include <mutex>

#include "uno.h"

#include <com/sun/star/frame/XModel.hpp>
#include <com/sun/star/view/XSelectionSupplier.hpp>
#include <com/sun/star/frame/XDesktop2.hpp>
#include <com/sun/star/lang/XServiceInfo.hpp>
#include <com/sun/star/awt/XCallback.hpp>
#include <com/sun/star/awt/XRequestCallback.hpp>
#include <com/sun/star/document/XUndoAction.hpp>
#include <com/sun/star/document/XUndoManager.hpp>
#include <com/sun/star/document/XUndoManagerSupplier.hpp>

#include <cppuhelper/implbase1.hxx>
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

namespace {

class Edit : public cppu::WeakImplHelper1<css::document::XUndoAction> {
 public:
  Edit(const char* title, std::function<void()> undo, std::function<void()> redo)
      : title_(title), undo_(std::move(undo)), redo_(std::move(redo)) {}
  OUString SAL_CALL getTitle() override { return u(title_); }
  void SAL_CALL undo() override { undo_(); }
  void SAL_CALL redo() override { redo_(); }

 private:
  const char* title_;
  std::function<void()> undo_, redo_;
};

/// A VclPtr as LibreOffice returns one: an object with a destructor, so it
/// comes back through memory. The reference it holds is kept, which keeps the
/// closed box in memory and nothing worse.
struct Held {
  void* window = nullptr;
  ~Held() {}
};

class Later : public cppu::WeakImplHelper1<css::awt::XCallback> {
 public:
  explicit Later(std::function<void()> then) : then_(std::move(then)) {}
  void SAL_CALL notify(const Any&) override { then_(); }

 private:
  std::function<void()> then_;
};

}  // namespace

namespace {

Reference<css::document::XUndoManager> undoList(const std::string& programDir) {
  Reference<css::document::XUndoManagerSupplier> supplier(openDocument(processContext(programDir)), UNO_QUERY_THROW);
  return supplier->getUndoManager();
}

int g_unlocked = 0;

}  // namespace

void markUndo(const std::string& programDir, const std::string& title) {
  try {
    Reference<css::document::XUndoManager> list = undoList(programDir);
    // Laying a workbook out for paper locks the list: not for this.
    for (g_unlocked = 0; list->isLocked() && g_unlocked < 8; ++g_unlocked) list->unlock();
    list->enterUndoContext(u(title));
  } catch (const css::uno::Exception&) {
  }
}

void takeBack(const std::string& programDir, const std::string& title) {
  try {
    Reference<css::document::XUndoManager> list = undoList(programDir);
    list->leaveUndoContext();
    // A context that changed nothing leaves no step.
    if (list->isUndoPossible() && list->getCurrentUndoActionTitle() == u(title)) {
      list->undo();
      list->clearRedo();
    }
    for (; g_unlocked > 0; --g_unlocked) list->lock();
  } catch (const css::uno::Exception&) {
  }
}

bool endBox(const std::string& programDir, unsigned window, long response, std::function<void()> then) {
  auto find = reinterpret_cast<Held (*)(unsigned)>(dlsym(RTLD_DEFAULT, "_ZN3vcl6Window13FindLOKWindowEj"));
  auto end = reinterpret_cast<void (*)(void*, long)>(dlsym(RTLD_DEFAULT, "_ZN6Dialog9EndDialogEl"));
  if (!find || !end) return false;
  try {
    Reference<css::uno::XComponentContext> context = processContext(programDir);
    Reference<css::awt::XRequestCallback> queue(
        context->getServiceManager()->createInstanceWithContext(u("com.sun.star.awt.AsyncCallback"), context),
        UNO_QUERY_THROW);
    queue->addCallback(new Later([find, end, window, response, then] {
                         Held box = find(window);
                         if (box.window) end(box.window, response);
                         if (then) then();
                       }),
                       Any());
  } catch (const css::uno::Exception&) {
    return false;
  }
  return true;
}

void caughtUp(const std::string& programDir) {
  struct Seen {
    std::mutex m;
    std::condition_variable c;
    bool done = false;
  };
  auto seen = std::make_shared<Seen>();
  try {
    // Its queue is one line: ours is reached when all before it have been.
    foundry::onLibreOffice(processContext(programDir), [seen] {
      std::lock_guard<std::mutex> hold(seen->m);
      seen->done = true;
      seen->c.notify_one();
    });
  } catch (const css::uno::Exception&) {
    return;
  }
  std::unique_lock<std::mutex> hold(seen->m);
  seen->c.wait_for(hold, std::chrono::seconds(10), [&seen] { return seen->done; });
}

void foundry::onLibreOffice(const Reference<css::uno::XComponentContext>& context, std::function<void()> then) {
  Reference<css::awt::XRequestCallback> queue(
      context->getServiceManager()->createInstanceWithContext(u("com.sun.star.awt.AsyncCallback"), context), UNO_QUERY_THROW);
  queue->addCallback(new Later(std::move(then)), Any());
}

void foundry::remember(Call& c, const char* title, std::function<void()> undo, std::function<void()> redo) {
  Reference<css::document::XUndoManagerSupplier> supplier(c.doc, UNO_QUERY);
  if (!supplier.is()) return;
  supplier->getUndoManager()->addUndoAction(new Edit(title, std::move(undo), std::move(redo)));
}

std::vector<std::string> runStep(const std::string& programDir, const std::vector<std::string>& a) {
  if (a.empty()) fail("no step was named");
  try {
    Call c;
    c.context = processContext(programDir);
    c.doc = openDocument(c.context);
    c.a.assign(a.begin() + 1, a.end());
    // Whatever a step changes is one entry in Undo's list. One that changes
    // nothing leaves none: an empty context is dropped. The api step has its
    // own, and those that only read must not touch the list at all.
    Reference<css::document::XUndoManager> list;
    for (const char* name : {"toc", "caption.add", "crossref", "equation", "shape", "pagecolour", "mergefield", "respell",
                             "pivot.make", "chart.set", "anim.add", "anim.clear", "language"})
      if (a[0] == name && (a[0] != "language" || a.size() > 1)) {
        Reference<css::document::XUndoManagerSupplier> supplier(c.doc, UNO_QUERY);
        if (supplier.is()) list = supplier->getUndoManager();
      }
    if (list.is()) list->enterUndoContext(u(a[0]));
    struct Leave {
      Reference<css::document::XUndoManager> list;
      ~Leave() {
        try {
          if (list.is()) list->leaveUndoContext();
        } catch (const css::uno::Exception&) {
        }
      }
    } leave{list};
    if (textStep(a[0], c) || chartStep(a[0], c) || sheetStep(a[0], c) || slideStep(a[0], c) || apiStep(a[0], c))
      return c.out;
    fail("no such step");
  } catch (const css::uno::Exception& e) {
    throw std::runtime_error("LibreOffice could not do that: " + s(e.Message));
  }
  return {};
}
