# A window that asks for no idling, as a video player or game does
# (--plain: just a window).
import sys

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import GLib, Gtk  # noqa: E402


def activate(app):
    window = Gtk.ApplicationWindow(application=app, title="Inhibit probe")
    window.set_default_size(300, 200)
    window.present()

    def inhibit():
        app.inhibit(window, Gtk.ApplicationInhibitFlags.IDLE, "playing")
        return False

    if "--plain" not in sys.argv:
        GLib.timeout_add(300, inhibit)


app = Gtk.Application(application_id="org.forgeos.InhibitProbe")
app.connect("activate", activate)
app.run([])
