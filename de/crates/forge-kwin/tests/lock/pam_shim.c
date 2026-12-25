/* Test only (LD_PRELOAD): PAM reads its services from $FORGE_TEST_PAM_DIR, so
 * the real greeter and worker check a test password and never a real one. */
#define _GNU_SOURCE
#include <security/pam_appl.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int pam_start(const char *service, const char *user, const struct pam_conv *conv, pam_handle_t **pamh)
{
    const char *dir = getenv("FORGE_TEST_PAM_DIR");
    if (!dir) {
        return PAM_ABORT;
    }
    return pam_start_confdir(service, user, conv, dir, pamh);
}

/* Says which processes really have this: the tests type a password only once
 * the worker that will check it is named here (its /proc files are hidden). */
__attribute__((constructor)) static void loaded(void)
{
    const char *dir = getenv("FORGE_TEST_PAM_DIR");
    char path[4096];
    if (!dir || snprintf(path, sizeof path, "%s/loaded.%d", dir, (int)getpid()) >= (int)sizeof path) {
        return;
    }
    FILE *f = fopen(path, "w");
    if (f) {
        fclose(f);
    }
}
