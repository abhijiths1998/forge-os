// The small half of Daymark (waiting.cc).
#ifndef DAYMARK_WAITING_H_
#define DAYMARK_WAITING_H_

#include <glib.h>

// Takes the session's Daymark lock. Returns its descriptor, or -1 if another
// process holds it.
int daymark_lock();

// Asks the Daymark that holds the lock to show its window. True once it has.
// If that one ends instead, false with the lock taken in *lock.
bool daymark_show_running(int* lock);

// Runs this program again with `flag` (or none), keeping the lock. Returns only on
// failure.
int daymark_become(int lock, const char* flag);

// Sleeps until Daymark has something to do, then becomes the app.
int daymark_wait(int lock);

#endif  // DAYMARK_WAITING_H_
