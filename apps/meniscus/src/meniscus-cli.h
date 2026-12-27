/* The meniscus commands that need no window: theme, fetch, chart, calc. */
#pragma once

#include <glib.h>

/* Whether the first argument is one of them. */
gboolean meniscus_cli_knows(const char *word);
int meniscus_cli_main(int argc, char **argv);
