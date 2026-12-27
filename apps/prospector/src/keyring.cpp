#include "keyring.h"

#include <libsecret/secret.h>
#include <sodium.h>

namespace {

const SecretSchema* schema() {
  static const SecretSchema s = {
      "org.forgeos.prospector.CookieKey",
      SECRET_SCHEMA_NONE,
      {{"application", SECRET_SCHEMA_ATTRIBUTE_STRING},
       {nullptr, SECRET_SCHEMA_ATTRIBUTE_STRING}},
      0, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr};
  return &s;
}

// Since before 2.0, when this was Forge Browser: the key is found by it, and
// a new value would sign everyone out. Never change it.
constexpr const char* kApplication = "forge-browser";
constexpr const char* kLabel = "Prospector cookie key";

std::string take(GError*& error, const char* fallback) {
  std::string out = error ? error->message : fallback;
  g_clear_error(&error);
  return out;
}

// Every key stored for us. `present`: items exist, whether or not they could
// be opened.
bool search(SecretService* service, GCancellable* cancel, Keyring::Result& out,
            bool& present) {
  GError* error = nullptr;
  GHashTable* attributes = secret_attributes_build(schema(), "application", kApplication, nullptr);
  GList* items = secret_service_search_sync(
      service, schema(), attributes,
      static_cast<SecretSearchFlags>(SECRET_SEARCH_ALL | SECRET_SEARCH_UNLOCK |
                                     SECRET_SEARCH_LOAD_SECRETS),
      cancel, &error);
  g_hash_table_unref(attributes);
  if (error) {
    out.error = take(error, "search failed");
    return false;
  }
  present = items != nullptr;
  for (GList* l = items; l; l = l->next) {
    SecretValue* value = secret_item_get_secret(SECRET_ITEM(l->data));
    if (!value) continue;  // locked
    const char* hex = secret_value_get_text(value);
    Keyring::Key key;
    size_t size = 0;
    if (hex && sodium_hex2bin(key.data(), key.size(), hex, strlen(hex), nullptr, &size,
                              nullptr) == 0 &&
        size == key.size()) {
      out.keys.push_back(key);
    }
    secret_value_unref(value);
  }
  g_list_free_full(items, g_object_unref);
  return true;
}

// Before writing a new key: a locked collection might hide the old one, and
// storing would then replace it.
bool unlockDefault(SecretService* service, GCancellable* cancel, std::string& why) {
  GError* error = nullptr;
  SecretCollection* collection = secret_collection_for_alias_sync(
      service, SECRET_COLLECTION_DEFAULT, SECRET_COLLECTION_NONE, cancel, &error);
  if (error) {
    why = take(error, "no collection");
    return false;
  }
  if (!collection) return true;  // storing asks to create one
  bool open = !secret_collection_get_locked(collection);
  if (!open) {
    GList* objects = g_list_append(nullptr, collection);
    GList* unlocked = nullptr;
    secret_service_unlock_sync(service, objects, cancel, &unlocked, &error);
    open = unlocked != nullptr;
    if (!open) why = take(error, "the keyring is locked");
    g_clear_error(&error);
    g_list_free(objects);
    g_list_free_full(unlocked, g_object_unref);
  }
  g_object_unref(collection);
  return open;
}

}  // namespace

Keyring::Keyring() : cancellable_(g_cancellable_new()) {}

Keyring::~Keyring() { g_object_unref(cancellable_); }

void Keyring::cancel() { g_cancellable_cancel(G_CANCELLABLE(cancellable_)); }

Keyring::Result Keyring::fetchOrCreate() {
  Result out;
  if (sodium_init() < 0) {
    out.error = "libsodium did not start";
    return out;
  }
  GCancellable* cancel = G_CANCELLABLE(cancellable_);
  GError* error = nullptr;
  SecretService* service =
      secret_service_get_sync(SECRET_SERVICE_OPEN_SESSION, cancel, &error);
  if (!service) {
    out.error = take(error, "no Secret Service");
    return out;
  }
  bool present = false;
  if (search(service, cancel, out, present) && out.keys.empty()) {
    if (present) {
      out.error = "the keyring is locked";
    } else if (unlockDefault(service, cancel, out.error) &&
               search(service, cancel, out, present) && out.keys.empty()) {
      if (present) {
        out.error = "the keyring is locked";
      } else {
        Key key;
        randombytes_buf(key.data(), key.size());
        char hex[2 * kKeySize + 1];
        sodium_bin2hex(hex, sizeof hex, key.data(), key.size());
        if (!secret_password_store_sync(schema(), SECRET_COLLECTION_DEFAULT, kLabel, hex,
                                        cancel, &error, "application", kApplication,
                                        nullptr)) {
          out.error = take(error, "the keyring would not store the key");
        } else if (search(service, cancel, out, present) && out.keys.empty()) {
          out.error = "the stored key can't be read back";
        }
        sodium_memzero(hex, sizeof hex);
        sodium_memzero(key.data(), key.size());
      }
    }
  }
  g_clear_error(&error);
  g_object_unref(service);
  return out;
}
