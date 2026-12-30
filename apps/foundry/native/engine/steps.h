// Foundry's own steps inside the engine, for what LibreOfficeKit has no
// command for: the document is reached through LibreOffice's UNO API, in the
// engine's own process. No script and no macro is involved, and documents'
// macros stay as forbidden as before.
#pragma once

#include <string>
#include <vector>

/// Runs the step named a[0] with the arguments after it, on the open document,
/// and returns its answer, a line each. Throws std::runtime_error with a
/// sentence for the user.
std::vector<std::string> runStep(const std::string& programDir, const std::vector<std::string>& a);
