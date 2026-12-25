#!/usr/bin/env python3
"""A GTK 3 app that writes the colours its theme gives it, whenever they change."""
import sys

import gi

gi.require_version("Gtk", "3.0")
from gi.repository import GLib, Gtk  # noqa: E402

out = sys.argv[1]
GLib.set_prgname("forge-gtk3-probe")
window = Gtk.Window(title="GTK3 probe")
window.add(Gtk.Label(label="GTK 3"))
window.connect("destroy", Gtk.main_quit)


def report(*_):
    context = window.get_style_context()

    def colour(name):
        found, c = context.lookup_color(name)
        return "#{:02X}{:02X}{:02X}".format(round(c.red * 255), round(c.green * 255), round(c.blue * 255)) if found else "?"

    with open(out, "w") as f:
        f.write(f"{colour('accent_bg_color')} {colour('theme_bg_color')}\n")


window.connect("style-updated", report)
window.show_all()
report()
Gtk.main()
