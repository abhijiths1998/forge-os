// The few helpers the steps share: strings, properties, the open document.
#pragma once

#include <com/sun/star/beans/NamedValue.hpp>
#include <com/sun/star/beans/PropertyValue.hpp>
#include <com/sun/star/beans/XPropertySet.hpp>
#include <com/sun/star/container/XEnumeration.hpp>
#include <com/sun/star/container/XEnumerationAccess.hpp>
#include <com/sun/star/container/XIndexAccess.hpp>
#include <com/sun/star/container/XNameAccess.hpp>
#include <com/sun/star/frame/XModel.hpp>
#include <com/sun/star/lang/XMultiServiceFactory.hpp>
#include <com/sun/star/lang/XServiceInfo.hpp>
#include <com/sun/star/uno/XComponentContext.hpp>

#include <rtl/ustring.hxx>

#include <functional>
#include <stdexcept>
#include <string>
#include <vector>

namespace foundry {

namespace css = com::sun::star;
using css::uno::Any;
using css::uno::Reference;
using css::uno::Sequence;
using css::uno::UNO_QUERY;
using css::uno::UNO_QUERY_THROW;
using rtl::OUString;

inline OUString u(const std::string& s) { return OUString(s.data(), s.size(), RTL_TEXTENCODING_UTF8); }
inline std::string s(const OUString& v) {
  rtl::OString o = rtl::OUStringToOString(v, RTL_TEXTENCODING_UTF8);
  return std::string(o.getStr(), o.getLength());
}

inline void fail(const char* sentence) { throw std::runtime_error(sentence); }

struct Call;

/// Runs [then] on LibreOffice's own thread, after the step: for what takes
/// LibreOffice's main lock while holding another, and would deadlock from here.
void onLibreOffice(const Reference<css::uno::XComponentContext>& context, std::function<void()> then);

/// Puts on the document's Undo list an edit that LibreOffice does not record
/// itself.
void remember(Call& c, const char* title, std::function<void()> undo, std::function<void()> redo);

/// One step's arguments, and its answer.
struct Call {
  Reference<css::uno::XComponentContext> context;
  Reference<css::frame::XModel> doc;
  std::vector<std::string> a;  // without the step's name
  std::vector<std::string> out;

  const std::string& arg(size_t i) const {
    static const std::string none;
    return i < a.size() ? a[i] : none;
  }
  int num(size_t i) const { return atoi(arg(i).c_str()); }

  bool is(const char* service) const {
    Reference<css::lang::XServiceInfo> info(doc, UNO_QUERY);
    return info.is() && info->supportsService(u(service));
  }
  bool isText() const { return is("com.sun.star.text.TextDocument"); }
  bool isSheet() const { return is("com.sun.star.sheet.SpreadsheetDocument"); }

  template <class T>
  Reference<T> create(const char* service) const {
    Reference<css::lang::XMultiServiceFactory> f(doc, UNO_QUERY_THROW);
    return Reference<T>(f->createInstance(u(service)), UNO_QUERY_THROW);
  }
};

template <class T>
void set(const css::uno::Reference<css::uno::XInterface>& o, const char* name, const T& value) {
  Reference<css::beans::XPropertySet> p(o, UNO_QUERY_THROW);
  p->setPropertyValue(u(name), Any(value));
}

template <class T>
T get(const css::uno::Reference<css::uno::XInterface>& o, const char* name) {
  Reference<css::beans::XPropertySet> p(o, UNO_QUERY_THROW);
  T value{};
  p->getPropertyValue(u(name)) >>= value;
  return value;
}

template <class T>
Reference<T> at(const Reference<css::container::XIndexAccess>& list, sal_Int32 i) {
  return Reference<T>(list->getByIndex(i), UNO_QUERY);
}

/// A theme's colour by its place in a theme (0 dk1, 1 lt1, 2 dk2, 3 lt2,
/// 4…9 the accents), as a shape's ...ComplexColor properties take it.
Any themeColour(int slot);

// Each file of steps answers true for a name it knows.
bool textStep(const std::string& name, Call& c);
bool chartStep(const std::string& name, Call& c);
bool sheetStep(const std::string& name, Call& c);
bool slideStep(const std::string& name, Call& c);
bool apiStep(const std::string& name, Call& c);

}  // namespace foundry
