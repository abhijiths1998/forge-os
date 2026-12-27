#include "theme.h"

#include <json-glib/json-glib.h>
#include <string.h>

char *forge_config_path(const char *name)
{
    return g_build_filename(g_get_user_config_dir(), "forge", name, NULL);
}

static gboolean parse_hex(const char *s, GdkRGBA *out)
{
    /* Only "#rrggbb": gdk_rgba_parse would also take names and rgb(). */
    if (!s || s[0] != '#' || strlen(s) != 7)
        return FALSE;
    return gdk_rgba_parse(out, s);
}

static JsonObject *parse_object(const char *json, GError **error)
{
    g_autoptr(JsonParser) parser = json_parser_new();
    if (!json_parser_load_from_data(parser, json, -1, error))
        return NULL;
    JsonNode *root = json_parser_get_root(parser);
    if (!root || !JSON_NODE_HOLDS_OBJECT(root)) {
        g_set_error_literal(error, JSON_PARSER_ERROR, JSON_PARSER_ERROR_INVALID_DATA,
                            "expected a JSON object");
        return NULL;
    }
    return json_object_ref(json_node_get_object(root));
}

static gboolean get_number(JsonObject *o, const char *key, double *out)
{
    JsonNode *n = json_object_get_member(o, key);
    if (!n || !JSON_NODE_HOLDS_VALUE(n))
        return FALSE;
    GType t = json_node_get_value_type(n);
    if (t != G_TYPE_INT64 && t != G_TYPE_DOUBLE)
        return FALSE;
    *out = json_node_get_double(n);
    return TRUE;
}

void forge_theme_defaults(ForgeTheme *theme)
{
    theme->dark = TRUE;
    gdk_rgba_parse(&theme->accent, FORGE_DEFAULT_ACCENT);
}

gboolean forge_theme_parse(const char *json, ForgeTheme *theme, GError **error)
{
    forge_theme_defaults(theme);
    g_autoptr(JsonObject) o = parse_object(json, error);
    if (!o)
        return FALSE;

    JsonNode *dark = json_object_get_member(o, "dark");
    if (dark && JSON_NODE_HOLDS_VALUE(dark) && json_node_get_value_type(dark) == G_TYPE_BOOLEAN)
        theme->dark = json_node_get_boolean(dark);

    JsonNode *accent = json_object_get_member(o, "accent");
    if (accent && JSON_NODE_HOLDS_VALUE(accent) && json_node_get_value_type(accent) == G_TYPE_STRING) {
        GdkRGBA c;
        if (parse_hex(json_node_get_string(accent), &c))
            theme->accent = c;
    }

    return TRUE;
}

gboolean forge_theme_load(const char *path, ForgeTheme *theme)
{
    g_autofree char *data = NULL;
    if (!g_file_get_contents(path, &data, NULL, NULL) || !forge_theme_parse(data, theme, NULL)) {
        forge_theme_defaults(theme);
        return FALSE;
    }
    return TRUE;
}

void forge_settings_defaults(ForgeSettings *s)
{
    s->scrollback = FORGE_DEFAULT_SCROLLBACK;
    s->fetch_on_start = TRUE;
}

gboolean forge_settings_parse(const char *json, ForgeSettings *s, GError **error)
{
    forge_settings_defaults(s);
    g_autoptr(JsonObject) o = parse_object(json, error);
    if (!o)
        return FALSE;

    double v;
    if (get_number(o, "scrollback", &v))
        s->scrollback = (int)CLAMP(v, 0, 1000000);
    JsonNode *fetch = json_object_get_member(o, "fetchOnStart");
    if (fetch && JSON_NODE_HOLDS_VALUE(fetch) && json_node_get_value_type(fetch) == G_TYPE_BOOLEAN)
        s->fetch_on_start = json_node_get_boolean(fetch);
    return TRUE;
}

gboolean forge_settings_load(const char *path, ForgeSettings *s)
{
    g_autofree char *data = NULL;
    if (!g_file_get_contents(path, &data, NULL, NULL) || !forge_settings_parse(data, s, NULL)) {
        forge_settings_defaults(s);
        return FALSE;
    }
    return TRUE;
}
