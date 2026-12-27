/* The git branch of a folder, read from .git/HEAD. The folder is untrusted
 * (anyone's unpacked archive): nothing is run, only small regular files are
 * read, and a FIFO or device never blocks. */
#define _GNU_SOURCE /* readlink, O_NOFOLLOW under -std=c11 */
#include "meniscus.h"

#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define GIT_READ_MAX 4096

/* The start of a regular file, NUL terminated; NULL for anything else. */
static char *read_small(const char *path, int flags)
{
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC | flags);
    if (fd < 0)
        return NULL;
    struct stat st;
    char *buf = NULL;
    if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode)) {
        buf = g_malloc(GIT_READ_MAX + 1);
        ssize_t n = read(fd, buf, GIT_READ_MAX);
        if (n < 0)
            g_clear_pointer(&buf, g_free);
        else
            buf[n] = '\0';
    }
    close(fd);
    return buf;
}

/* Names can't carry control or direction-changing characters to the screen. */
static char *printable(const char *s)
{
    g_autofree char *valid = g_utf8_make_valid(s, -1);
    GString *out = g_string_new(NULL);
    for (const char *p = valid; *p; p = g_utf8_next_char(p)) {
        gunichar c = g_utf8_get_char(p);
        if (g_unichar_iscntrl(c) || g_unichar_type(c) == G_UNICODE_FORMAT
            || g_unichar_type(c) == G_UNICODE_LINE_SEPARATOR
            || g_unichar_type(c) == G_UNICODE_PARAGRAPH_SEPARATOR)
            c = 0xfffd;
        g_string_append_unichar(out, c);
    }
    return g_string_free(out, FALSE);
}

static char *parse_head(const char *head)
{
    g_autofree char *line = g_strndup(head, strcspn(head, "\r\n"));
    if (g_str_has_prefix(line, "ref: ")) {
        const char *ref = line + 5;
        if (g_str_has_prefix(ref, "refs/heads/"))
            ref += strlen("refs/heads/");
        else if (g_str_has_prefix(ref, "refs/"))
            ref += strlen("refs/");
        return *ref ? printable(ref) : NULL;
    }
    size_t n = strlen(line);
    if (n != 40 && n != 64)
        return NULL;
    for (size_t i = 0; i < n; i++)
        if (!g_ascii_isxdigit(line[i]))
            return NULL;
    return g_strndup(line, 7);
}

/* level/.git: the folder itself, or where a worktree's or submodule's file
 * points. NULL when there is none here. */
static char *git_dir(const char *level, gboolean *found)
{
    g_autofree char *dot = g_build_filename(level, ".git", NULL);
    struct stat st;
    if (stat(dot, &st) != 0)
        return NULL;
    *found = TRUE;
    if (S_ISDIR(st.st_mode))
        return g_steal_pointer(&dot);
    if (!S_ISREG(st.st_mode))
        return NULL;
    g_autofree char *text = read_small(dot, 0);
    if (!text || !g_str_has_prefix(text, "gitdir: "))
        return NULL;
    g_autofree char *to = g_strndup(text + 8, strcspn(text + 8, "\r\n"));
    if (!*to)
        return NULL;
    return g_path_is_absolute(to) ? g_steal_pointer(&to) : g_build_filename(level, to, NULL);
}

char *meniscus_git_branch(const char *folder, char **head_path)
{
    if (head_path)
        *head_path = NULL;
    if (!folder || !g_path_is_absolute(folder))
        return NULL;
    g_autofree char *level = g_strdup(folder);
    for (;;) {
        gboolean found = FALSE;
        g_autofree char *dir = git_dir(level, &found);
        if (found) {
            if (!dir)
                return NULL;
            g_autofree char *head = g_build_filename(dir, "HEAD", NULL);
            if (head_path)
                *head_path = g_strdup(head);
            /* Old repositories have HEAD as a link to the branch. */
            char link[GIT_READ_MAX];
            ssize_t n = readlink(head, link, sizeof link - 1);
            if (n > 0) {
                link[n] = '\0';
                g_autofree char *ref = g_strconcat("ref: ", link, NULL);
                return g_str_has_prefix(link, "refs/") ? parse_head(ref) : NULL;
            }
            g_autofree char *text = read_small(head, O_NOFOLLOW);
            return text ? parse_head(text) : NULL;
        }
        g_autofree char *up = g_path_get_dirname(level);
        if (!strcmp(up, level))
            return NULL;
        g_free(level);
        level = g_steal_pointer(&up);
    }
}
