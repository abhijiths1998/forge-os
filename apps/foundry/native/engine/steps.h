// Foundry's own steps inside the engine, for what LibreOfficeKit has no
// command for: the document is reached through LibreOffice's UNO API, in the
// engine's own process. No script and no macro is involved, and documents'
// macros stay as forbidden as before.
#pragma once

#include <functional>
#include <string>
#include <vector>

/// Runs the step named a[0] with the arguments after it, on the open document,
/// and returns its answer, a line each. Throws std::runtime_error with a
/// sentence for the user.
std::vector<std::string> runStep(const std::string& programDir, const std::vector<std::string>& a);

/// Opens one step of Undo called [title]; [takeBack] undoes and forgets it,
/// if anything went into it. For what is changed only to be saved.
void markUndo(const std::string& programDir, const std::string& title);
void takeBack(const std::string& programDir, const std::string& title);

/// Waits until LibreOffice's own thread has done everything queued for it
/// before this call: keys, clicks and commands sent off to be run.
void caughtUp(const std::string& programDir);

/// Ends LibreOffice's open box [window] with [response] (0 Cancel, 1 OK), as
/// pressing that button would, whatever has the focus; [then] runs after. It
/// all happens a moment later, on LibreOffice's own thread. False if this
/// LibreOffice cannot be told so, and then nothing is done.
bool endBox(const std::string& programDir, unsigned window, long response, std::function<void()> then);
