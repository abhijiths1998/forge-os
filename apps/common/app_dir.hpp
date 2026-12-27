// Where an app renamed in Forge OS 2.0 keeps something (docs/RENAME-MAP.md):
// under the new name if it is there, else under the old one in place, else
// under the new one (not created here). Nothing is moved. A link counts as
// there even when its target is away, so it is never hidden by a new folder.
#pragma once

#include <filesystem>
#include <string>

namespace forge {

inline bool present(const std::filesystem::path& path) {
  std::error_code ec;
  return std::filesystem::exists(std::filesystem::symlink_status(path, ec));
}

inline std::filesystem::path appPath(const std::filesystem::path& base, const std::string& name,
                                     const std::string& oldName) {
  return !present(base / name) && present(base / oldName) ? base / oldName : base / name;
}

}  // namespace forge
