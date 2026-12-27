#!/usr/bin/env python3
"""A window with nothing in it, to see ForgeDE's glass alone (tools/shot.sh
--hook). Drag it anywhere to move it.

    glass-client.py [WIDTH HEIGHT]     default 1010 640
"""
import sys

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import Gdk, Gtk  # noqa: E402

width, height = (int(v) for v in sys.argv[1:3]) if len(sys.argv) > 2 else (1010, 640)


def activate(app):
    css = Gtk.CssProvider()
    # The box is one step short of invisible: with nothing at all to draw,
    # GTK attaches no buffer and the window has no size.
    css.load_from_string(
        "window.glass-test { background: transparent; box-shadow: none; }"
        ".glass-test box { background: rgba(0, 0, 0, 0.004); }"
    )
    Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
    window = Gtk.ApplicationWindow(application=app, title="Glass test")
    window.set_decorated(False)
    window.add_css_class("glass-test")
    window.set_default_size(width, height)
    handle = Gtk.WindowHandle()
    handle.set_child(Gtk.Box(hexpand=True, vexpand=True))
    window.set_child(handle)
    window.present()


# Its app id is a Forge one, so hearth-comp rounds it like Forge's own apps.
app = Gtk.Application(application_id="org.forgeos.GlassTest")
app.connect("activate", activate)
app.run([])
