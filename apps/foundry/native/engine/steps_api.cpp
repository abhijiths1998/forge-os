// One general step, so that a feature can be written in Dart without new C++:
//   api <request>    -> the request's "out" values, each as JSON
//
// The request is {"undo": "name", "do": [op, …]}; with "undo" the whole of it
// is one step of Undo, and is taken back if it fails half way. An op is one of
//   {"call": [target, method, argument…], "let": name}
//   {"get": [target, property], "let": name}
//   {"set": [target, property, value]}
//   {"new": service, "let": name}         made by the document itself (the
//                                         graphic export filter by the office)
//   {"out": value}
// A target is "doc", "controller" or a name from an earlier "let" (a leading
// "$" there is allowed and means the same). A value
// is JSON (true, 3, 2.5, "text", [..]); a string is always text, whatever it
// starts with. {"$ref": "name"} is something kept;
// {"$struct": "com.sun.star.table.CellRangeAddress", "Sheet": 0, …};
// {"$props": {"Operator": 1, …}} for a list of PropertyValue; {"$any":
// "com.sun.star.…", "of": [..]} for a list of that type; {"$short": 3} where a
// short is wanted inside a list; {"$theme": 4} for a theme's colour (steps.h).
// Numbers go to whatever number or enum the
// method takes.
//
// Only Foundry's own Dart writes requests. Nothing from a document may ever
// name a method, service or URL here; as a second guard, what saves, loads,
// dispatches or runs scripts is refused.
#include "uno.h"

#include <com/sun/star/beans/PropertyValue.hpp>
#include <com/sun/star/document/XUndoManager.hpp>
#include <com/sun/star/document/XUndoManagerSupplier.hpp>
#include <com/sun/star/lang/XMultiComponentFactory.hpp>
#include <com/sun/star/lang/XSingleServiceFactory.hpp>
#include <com/sun/star/reflection/XIdlClass.hpp>
#include <com/sun/star/reflection/XIdlField2.hpp>
#include <com/sun/star/reflection/XIdlReflection.hpp>
#include <com/sun/star/reflection/theCoreReflection.hpp>
#include <com/sun/star/script/XInvocation.hpp>
#include <com/sun/star/script/XTypeConverter.hpp>

#include <cmath>
#include <cstring>
#include <map>

namespace foundry {
namespace {

// ---------------------------------------------------------------- JSON in

struct Json {
  enum Kind { null, boolean, number, text, list, object } kind = null;
  bool b = false, whole = false;
  double n = 0;
  std::string s;
  std::vector<Json> items;
  std::vector<std::pair<std::string, Json>> fields;

  const Json* field(const char* name) const {
    for (const auto& f : fields)
      if (f.first == name) return &f.second;
    return nullptr;
  }
};

struct Parser {
  const char* p;

  void space() {
    while (*p == ' ' || *p == '\n' || *p == '\t' || *p == '\r') ++p;
  }
  bool eat(char c) {
    space();
    if (*p != c) return false;
    ++p;
    return true;
  }
  void expect(char c) {
    if (!eat(c)) fail("a request that could not be read");
  }

  void utf8(std::string& out, unsigned c) {
    if (c < 0x80) {
      out += char(c);
    } else if (c < 0x800) {
      out += char(0xC0 | c >> 6);
      out += char(0x80 | (c & 63));
    } else if (c < 0x10000) {
      out += char(0xE0 | c >> 12);
      out += char(0x80 | (c >> 6 & 63));
      out += char(0x80 | (c & 63));
    } else {
      out += char(0xF0 | c >> 18);
      out += char(0x80 | (c >> 12 & 63));
      out += char(0x80 | (c >> 6 & 63));
      out += char(0x80 | (c & 63));
    }
  }
  unsigned hex4() {
    unsigned v = 0;
    for (int i = 0; i < 4; ++i, ++p) {
      char c = *p;
      int d = c >= '0' && c <= '9' ? c - '0' : (c | 32) >= 'a' && (c | 32) <= 'f' ? (c | 32) - 'a' + 10 : -1;
      if (d < 0) fail("a request that could not be read");
      v = v * 16 + d;
    }
    return v;
  }
  std::string string() {
    expect('"');
    std::string out;
    while (*p && *p != '"') {
      if (*p != '\\') {
        out += *p++;
        continue;
      }
      char c = *++p;
      ++p;
      if (c == 'n') out += '\n';
      else if (c == 't') out += '\t';
      else if (c == 'r') out += '\r';
      else if (c == 'b') out += '\b';
      else if (c == 'f') out += '\f';
      else if (c == 'u') {
        unsigned v = hex4();
        if (v >= 0xD800 && v < 0xDC00 && p[0] == '\\' && p[1] == 'u') {
          p += 2;
          v = 0x10000 + ((v - 0xD800) << 10) + (hex4() - 0xDC00);
        }
        utf8(out, v);
      } else out += c;
    }
    expect('"');
    return out;
  }

  Json value(int depth = 0) {
    if (depth > 40) fail("a request that could not be read");
    Json v;
    space();
    if (*p == '"') {
      v.kind = Json::text;
      v.s = string();
    } else if (eat('[')) {
      v.kind = Json::list;
      if (!eat(']')) {
        do v.items.push_back(value(depth + 1));
        while (eat(','));
        expect(']');
      }
    } else if (eat('{')) {
      v.kind = Json::object;
      if (!eat('}')) {
        do {
          std::string name = string();
          expect(':');
          v.fields.emplace_back(name, value(depth + 1));
        } while (eat(','));
        expect('}');
      }
    } else if (!strncmp(p, "true", 4) || !strncmp(p, "false", 5)) {
      v.kind = Json::boolean;
      v.b = *p == 't';
      p += v.b ? 4 : 5;
    } else if (!strncmp(p, "null", 4)) {
      p += 4;
    } else {
      char* end = nullptr;
      v.kind = Json::number;
      v.n = strtod(p, &end);
      if (end == p) fail("a request that could not be read");
      v.whole = std::string(p, end - p).find_first_of(".eE") == std::string::npos;
      p = end;
    }
    return v;
  }
};

// ---------------------------------------------------------------- running

struct Api {
  Call& c;
  std::map<std::string, Any> kept;
  Reference<css::lang::XSingleServiceFactory> invocation;
  Reference<css::reflection::XIdlReflection> reflection;
  Reference<css::script::XTypeConverter> converter;

  explicit Api(Call& call) : c(call) {
    auto sm = c.context->getServiceManager();
    invocation.set(sm->createInstanceWithContext(u("com.sun.star.script.Invocation"), c.context), UNO_QUERY_THROW);
    converter.set(sm->createInstanceWithContext(u("com.sun.star.script.Converter"), c.context), UNO_QUERY_THROW);
    reflection = css::reflection::theCoreReflection::get(c.context);
    kept["doc"] <<= c.doc;
    kept["controller"] <<= c.doc->getCurrentController();
  }

  Reference<css::script::XInvocation> wrap(const std::string& target) {
    auto it = kept.find(!target.empty() && target[0] == '$' ? target.substr(1) : target);
    Reference<css::uno::XInterface> object;
    bool structure = it != kept.end() && it->second.getValueTypeClass() == css::uno::TypeClass_STRUCT;
    if (it == kept.end() || (!structure && (!(it->second >>= object) || !object.is()))) fail("there is nothing there to work on");
    return Reference<css::script::XInvocation>(invocation->createInstanceWithArguments(Sequence<Any>(&it->second, 1)), UNO_QUERY_THROW);
  }

  Any make(const Json& j) {
    switch (j.kind) {
      case Json::null: return Any();
      case Json::boolean: return Any(j.b);
      case Json::number:
        if (j.whole && std::fabs(j.n) < 2147483647.0) return Any(static_cast<sal_Int32>(j.n));
        return Any(j.n);
      // Text is only ever text, whatever it starts with.
      case Json::text: return Any(u(j.s));
      case Json::list: {
        Sequence<Any> all(j.items.size());
        for (size_t i = 0; i < j.items.size(); ++i) all.getArray()[i] = make(j.items[i]);
        return Any(all);
      }
      case Json::object: break;
    }
    if (const Json* name = j.field("$ref")) {
      auto it = kept.find(name->s);
      if (it == kept.end()) fail("there is nothing there to work on");
      return it->second;
    }
    if (const Json* v = j.field("$short")) return Any(static_cast<sal_Int16>(v->n));
    if (const Json* v = j.field("$theme")) return themeColour(int(v->n));
    if (const Json* v = j.field("$props")) {
      Sequence<css::beans::PropertyValue> all(v->fields.size());
      for (size_t i = 0; i < v->fields.size(); ++i) {
        all.getArray()[i].Name = u(v->fields[i].first);
        all.getArray()[i].Value = make(v->fields[i].second);
      }
      return Any(all);
    }
    if (const Json* type = j.field("$struct")) {
      Reference<css::reflection::XIdlClass> cls = reflection->forName(u(type->s));
      if (!cls.is() || cls->getTypeClass() != css::uno::TypeClass_STRUCT) fail("an unknown kind of value");
      Any out;
      cls->createObject(out);
      for (const auto& f : j.fields) {
        if (f.first == "$struct") continue;
        Reference<css::reflection::XIdlField2> field(cls->getField(u(f.first)), UNO_QUERY_THROW);
        Any value = make(f.second);
        css::uno::Type wanted(field->getType()->getTypeClass(), field->getType()->getName());
        if (wanted.getTypeClass() != css::uno::TypeClass_ANY) value = converter->convertTo(value, wanted);
        field->set(out, value);
      }
      return out;
    }
    if (const Json* type = j.field("$any")) {
      const Json* of = j.field("of");
      if (!of) fail("a request that could not be read");
      css::uno::Type wanted(css::uno::TypeClass_SEQUENCE, u("[]" + type->s));
      return converter->convertTo(make(*of), wanted);
    }
    fail("a request that could not be read");
    return Any();
  }

  static void quote(std::string& o, const std::string& v) {
    o += '"';
    for (unsigned char ch : v) {
      if (ch == '"' || ch == '\\') {
        o += '\\';
        o += char(ch);
      } else if (ch < 0x20) {
        char b[8];
        snprintf(b, sizeof b, "\\u%04x", ch);
        o += b;
      } else {
        o += char(ch);
      }
    }
    o += '"';
  }

  /// An answer's value as JSON; an object that can only be kept reads as true.
  void write(std::string& o, const Any& v, int depth = 0) {
    using css::uno::TypeClass;
    TypeClass kind = v.getValueTypeClass();
    if (depth > 8) {
      o += "null";
      return;
    }
    switch (kind) {
      case css::uno::TypeClass_VOID: o += "null"; return;
      case css::uno::TypeClass_BOOLEAN: o += *o3tl<sal_Bool>(v) ? "true" : "false"; return;
      case css::uno::TypeClass_STRING: {
        OUString t;
        v >>= t;
        quote(o, s(t));
        return;
      }
      case css::uno::TypeClass_ENUM: o += std::to_string(*static_cast<const sal_Int32*>(v.getValue())); return;
      case css::uno::TypeClass_BYTE:
      case css::uno::TypeClass_SHORT:
      case css::uno::TypeClass_UNSIGNED_SHORT:
      case css::uno::TypeClass_LONG:
      case css::uno::TypeClass_UNSIGNED_LONG:
      case css::uno::TypeClass_HYPER: {
        sal_Int64 n = 0;
        v >>= n;
        o += std::to_string(n);
        return;
      }
      case css::uno::TypeClass_FLOAT:
      case css::uno::TypeClass_DOUBLE: {
        double n = 0;
        v >>= n;
        if (!std::isfinite(n) || std::fabs(n) > 1e300) {
          o += "null";
          return;
        }
        char b[32];
        snprintf(b, sizeof b, "%.15g", n);
        o += b;
        return;
      }
      case css::uno::TypeClass_SEQUENCE: {
        Sequence<Any> all;
        converter->convertTo(v, cppu::UnoType<Sequence<Any>>::get()) >>= all;
        o += '[';
        for (sal_Int32 i = 0; i < all.getLength(); ++i) {
          if (i) o += ',';
          write(o, all[i], depth + 1);
        }
        o += ']';
        return;
      }
      case css::uno::TypeClass_STRUCT: {
        Reference<css::reflection::XIdlClass> cls = reflection->forName(v.getValueTypeName());
        o += '{';
        bool first = true;
        if (cls.is())
          for (const auto& field : cls->getFields()) {
            Reference<css::reflection::XIdlField2> f(field, UNO_QUERY_THROW);
            if (!first) o += ',';
            first = false;
            quote(o, s(field->getName()));
            o += ':';
            write(o, f->get(v), depth + 1);
          }
        o += '}';
        return;
      }
      default: o += "true"; return;
    }
  }

  template <class T>
  static const T* o3tl(const Any& v) {
    return static_cast<const T*>(v.getValue());
  }

  static bool refused(const std::string& name) {
    for (const char* no : {"store", "loadComponent", "dispatch", "ScriptProvider", "Script", "URL", "Url", "executeMacro"})
      if (name.find(no) != std::string::npos) return true;
    return false;
  }

  void op(const Json& j) {
    const Json* let = j.field("let");
    Any result;
    if (const Json* call = j.field("call")) {
      if (call->items.size() < 2 || refused(call->items[1].s)) fail("that is not allowed");
      auto object = wrap(call->items[0].s);
      Sequence<Any> args(call->items.size() - 2);
      for (size_t i = 2; i < call->items.size(); ++i) args.getArray()[i - 2] = make(call->items[i]);
      Sequence<sal_Int16> at;
      Sequence<Any> back;
      result = object->invoke(u(call->items[1].s), args, at, back);
    } else if (const Json* get = j.field("get")) {
      if (get->items.size() != 2) fail("a request that could not be read");
      result = wrap(get->items[0].s)->getValue(u(get->items[1].s));
    } else if (const Json* put = j.field("set")) {
      if (put->items.size() != 3 || refused(put->items[1].s)) fail("that is not allowed");
      const std::string target = put->items[0].s;
      auto object = wrap(target);
      object->setValue(u(put->items[1].s), make(put->items[2]));
    } else if (const Json* service = j.field("new")) {
      const std::string& name = service->s;
      if (name.rfind("com.sun.star.", 0) != 0 || refused(name)) fail("that is not allowed");
      if (name == "com.sun.star.drawing.GraphicExportFilter") {
        // The office's own, not a document's: draws a slide as a show does.
        result <<= c.context->getServiceManager()->createInstanceWithContext(u(name), c.context);
      } else {
        Reference<css::lang::XMultiServiceFactory> f(c.doc, UNO_QUERY_THROW);
        result <<= f->createInstance(u(name));
      }
    } else if (const Json* out = j.field("out")) {
      std::string o;
      write(o, make(*out));
      c.out.push_back(o);
      return;
    } else {
      fail("a request that could not be read");
    }
    if (let) kept[let->s] = result;
  }
};

void run(Call& c) {
  Parser parser{c.arg(0).c_str()};
  Json request = parser.value();
  const Json* ops = request.field("do");
  if (!ops) fail("a request that could not be read");
  Api api(c);
  Reference<css::document::XUndoManager> undo;
  std::string title;
  if (const Json* name = request.field("undo")) {
    Reference<css::document::XUndoManagerSupplier> supplier(c.doc, UNO_QUERY);
    if (supplier.is()) undo = supplier->getUndoManager();
    // A title no other step has, to know afterwards whether ours is there: a
    // context that changed nothing leaves no step, and undoing then would take
    // back the person's own last edit. So would a locked manager, which takes
    // no context at all.
    static unsigned long serial = 0;
    title = name->s + " (" + std::to_string(++serial) + ")";
    if (undo.is()) undo->enterUndoContext(u(title));
  }
  try {
    for (const Json& j : ops->items) api.op(j);
  } catch (...) {
    if (undo.is()) {
      try {
        undo->leaveUndoContext();
        if (undo->isUndoPossible() && undo->getCurrentUndoActionTitle() == u(title)) {
          undo->undo();
          undo->clearRedo();  // half a change is not to be had back
        }
      } catch (const css::uno::Exception&) {
      }
    }
    throw;
  }
  if (undo.is()) undo->leaveUndoContext();
}

}  // namespace

bool apiStep(const std::string& name, Call& c) {
  if (name != "api") return false;
  run(c);
  return true;
}

}  // namespace foundry
