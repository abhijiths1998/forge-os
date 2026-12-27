// The cookie vault's key in the Secret Service (GNOME Keyring, KWallet),
// through libsecret. No Qt here: GLib's headers and Qt's keywords clash.
#pragma once

#include <array>
#include <string>
#include <vector>

class Keyring {
 public:
  static constexpr int kKeySize = 32;
  using Key = std::array<unsigned char, kKeySize>;

  struct Result {
    std::vector<Key> keys;  // empty: no key, see `error`
    std::string error;
  };

  Keyring();
  ~Keyring();
  Keyring(const Keyring&) = delete;
  Keyring& operator=(const Keyring&) = delete;

  // The stored key, or a new one if there is none. Blocks, for as long as an
  // unlock prompt is open: call it off the UI thread.
  Result fetchOrCreate();
  // From any thread: makes fetchOrCreate return.
  void cancel();

 private:
  void* cancellable_;
};
