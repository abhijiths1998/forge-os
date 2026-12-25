# Just enough of logind, on a private "system" bus, for KWin's screen locker:
# one session, whose Lock and Unlock signals are what `loginctl lock-session`
# and `unlock-session` send. org.forgeos.Test.Emit("Unlock") sends one.
import os

from gi.repository import Gio, GLib

SESSION = "/org/freedesktop/login1/session/_1"
XML = """
<node>
 <interface name="org.freedesktop.login1.Manager">
  <method name="GetSession"><arg type="s" direction="in"/><arg type="o" direction="out"/></method>
  <method name="GetSessionByPID"><arg type="u" direction="in"/><arg type="o" direction="out"/></method>
  <method name="Inhibit">
   <arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/>
   <arg type="h" direction="out"/>
  </method>
  <signal name="PrepareForSleep"><arg type="b"/></signal>
 </interface>
 <interface name="org.freedesktop.login1.Session">
  <signal name="Lock"/><signal name="Unlock"/>
  <method name="SetLockedHint"><arg type="b" direction="in"/></method>
  <property name="Id" type="s" access="read"/>
  <property name="Active" type="b" access="read"/>
 </interface>
 <interface name="org.forgeos.Test">
  <method name="Emit"><arg type="s" direction="in"/></method>
 </interface>
</node>
"""


def call(bus, _sender, path, _interface, method, params, invocation):
    if method in ("GetSession", "GetSessionByPID"):
        invocation.return_value(GLib.Variant("(o)", (SESSION,)))
    elif method == "Inhibit":
        fds = Gio.UnixFDList()
        index = fds.append(os.open("/dev/null", os.O_RDONLY))
        invocation.return_value_with_unix_fd_list(GLib.Variant("(h)", (index,)), fds)
    elif method == "Emit":
        bus.emit_signal(None, SESSION, "org.freedesktop.login1.Session", params[0], None)
        invocation.return_value(None)
    else:
        invocation.return_value(None)


def get(_bus, _sender, _path, _interface, name):
    return GLib.Variant("s", "1") if name == "Id" else GLib.Variant("b", True)


bus = Gio.DBusConnection.new_for_address_sync(
    os.environ["DBUS_SYSTEM_BUS_ADDRESS"],
    Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
    None,
    None,
)
node = Gio.DBusNodeInfo.new_for_xml(XML)
manager, session, test = node.interfaces
bus.register_object("/org/freedesktop/login1", manager, call, None, None)
bus.register_object(SESSION, session, call, get, None)
bus.register_object(SESSION, test, call, None, None)
Gio.bus_own_name_on_connection(bus, "org.freedesktop.login1", Gio.BusNameOwnerFlags.NONE, lambda *_: print("ready", flush=True), None)
GLib.MainLoop().run()
