# Photographs the locked screen: the bridge rightly refuses to, so the test
# asks KWin itself (it runs with KWin's permission checks off).
import os
import sys
import threading

from gi.repository import Gio, GLib
from PIL import Image

read, write = os.pipe()
data = bytearray()
reader = threading.Thread(target=lambda: data.extend(os.fdopen(read, "rb").read()))
reader.start()
fds = Gio.UnixFDList.new()
index = fds.append(write)
os.close(write)
reply, _ = Gio.bus_get_sync(Gio.BusType.SESSION).call_with_unix_fd_list_sync(
    "org.kde.KWin", "/org/kde/KWin/ScreenShot2", "org.kde.KWin.ScreenShot2", "CaptureScreen",
    GLib.Variant("(sa{sv}h)", ("Virtual-0", {}, index)), None, Gio.DBusCallFlags.NONE, 5000, fds)
del fds
reader.join(5)
info = reply.unpack()[0]
# QImage formats: 4-6 are BGRA in memory, 16-18 RGBA.
order = "BGRA" if info["format"] in (4, 5, 6) else "RGBA"
image = Image.frombytes("RGBA", (info["width"], info["height"]), bytes(data), "raw", order, info["stride"])
image.convert("RGB").save(sys.argv[1])
