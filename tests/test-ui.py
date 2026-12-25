#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Oculus Desktop Project
"""Runs the widget tests on a private bus, with fake parental controls, polkit and activity log.

The test program changes and reads what these fakes hold through com.oculusdesktop.MarqueeTest."""

import json
import os
import subprocess
import sys
import tempfile

if not (os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY")):
    print("No display", flush=True)
    sys.exit(77)

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fake_system import APP_FILTER, LIMITS, WEB_FILTER, System  # noqa: E402

# Private folders, before GLib looks for them
home = tempfile.TemporaryDirectory(prefix="marquee-home-", ignore_cleanup_errors=True)
os.environ.update(HOME=home.name, XDG_RUNTIME_DIR=home.name, XDG_CONFIG_HOME=home.name + "/config",
                  XDG_DATA_HOME=home.name + "/data", XDG_CACHE_HOME=home.name + "/cache",
                  GSETTINGS_BACKEND="memory", GIO_USE_VFS="local")

from gi.repository import Gio, GLib  # noqa: E402

XML = """
<node>
  <interface name="com.oculusdesktop.MarqueeTest">
    <method name="Set"><arg type="s" direction="in"/><arg type="s" direction="in"/></method>
    <method name="Get"><arg type="s" direction="in"/><arg type="s" direction="out"/></method>
  </interface>
  <interface name="com.oculusdesktop.Activity1">
    <method name="Record"><arg type="a{sv}" direction="in"/></method>
    <method name="GetMine"><arg type="x" direction="in"/><arg type="u" direction="in"/>
      <arg type="aa{sv}" direction="out"/></method>
  </interface>
</node>
"""

# A bus of its own (GTestDBus), so nothing reaches the live session or system
test_bus = Gio.TestDBus.new(Gio.TestDBusFlags.NONE)
test_bus.up()
address = test_bus.get_bus_address()
os.environ["DBUS_SYSTEM_BUS_ADDRESS"] = os.environ["DBUS_SESSION_BUS_ADDRESS"] = address
system = System(address)
# What the activity log holds, what was recorded, and whether it answers at all
system.history = []
system.recorded = []
system.activity_works = True


def call(bus, sender, path, interface, method, parameters, invocation):
    if method == "Set":
        name, value = parameters.unpack()
        setattr(system, name, json.loads(value))
        for changed in (APP_FILTER, LIMITS, WEB_FILTER):
            system.changed(changed)
        invocation.return_value(None)
    elif method == "Get":
        invocation.return_value(GLib.Variant("(s)", (json.dumps(getattr(system, parameters.unpack()[0])),)))
    elif not system.activity_works:
        invocation.return_dbus_error("org.freedesktop.DBus.Error.Failed", "No history")
    elif method == "Record":
        system.recorded.append(parameters.unpack()[0])
        invocation.return_value(None)
    else:
        events = []
        for event in system.history:
            events.append({name: GLib.Variant("x" if name == "time" else "s", value)
                           for name, value in event.items()})
        invocation.return_value(GLib.Variant("(aa{sv})", (events,)))


node = Gio.DBusNodeInfo.new_for_xml(XML)
system.bus.register_object("/test", node.interfaces[0], call, None, None)
system.bus.register_object("/com/oculusdesktop/Activity1", node.interfaces[1], call, None, None)
for name in ("com.oculusdesktop.MarqueeTest", "com.oculusdesktop.Activity1"):
    system.bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                         GLib.Variant("(su)", (name, 4)), None, 0, -1, None)

environment = dict(os.environ, GSETTINGS_BACKEND="memory", GTK_A11Y="none", NO_AT_BRIDGE="1",
                   GSK_RENDERER="cairo", GIO_USE_VFS="local", WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS="1",
                   # Nothing may reach the real sound server, whatever element asks
                   PULSE_SERVER="/nonexistent", PIPEWIRE_REMOTE="nonexistent",
                   # and no portals are started for a test
                   ADW_DISABLE_PORTAL="1", GDK_DEBUG="no-portals")
loop = GLib.MainLoop()
child = subprocess.Popen(sys.argv[1:], env=environment)
status = []


def poll():
    if child.poll() is None:
        return True
    status.append(child.returncode)
    loop.quit()
    return False


GLib.timeout_add(100, poll)
loop.run()
# Not down(): that insists every connection is gone, and this one is still the fakes'
test_bus.stop()
if status[0] < 0:
    print("The tests were ended by signal", -status[0], flush=True)
sys.exit(status[0] if status[0] >= 0 else 1)
