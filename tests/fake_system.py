#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Oculus Desktop Project
"""AccountsService with malcontent's interfaces, and polkit, as far as Marquee uses them.

Run on a private bus that the program under test takes for the system bus. Never on the real one."""

import os
import sys

from gi.repository import Gio, GLib

UID = os.getuid()
USER_PATH = f"/org/freedesktop/Accounts/User{UID}"
APP_FILTER = "com.endlessm.ParentalControls.AppFilter"
LIMITS = "com.endlessm.ParentalControls.SessionLimits"
WEB_FILTER = "org.freedesktop.Malcontent.WebFilter"

XML = """
<node>
  <interface name="org.freedesktop.Accounts">
    <method name="FindUserById"><arg type="x" direction="in"/><arg type="o" direction="out"/></method>
  </interface>
  <interface name="com.endlessm.ParentalControls.AppFilter">
    <property name="AppFilter" type="(bas)" access="read"/>
    <property name="OarsFilter" type="(sa{ss})" access="read"/>
    <property name="AllowUserInstallation" type="b" access="read"/>
    <property name="AllowSystemInstallation" type="b" access="read"/>
  </interface>
  <interface name="com.endlessm.ParentalControls.SessionLimits">
    <property name="LimitType" type="u" access="read"/>
    <property name="DailySchedule" type="(uu)" access="read"/>
    <property name="DailyLimit" type="u" access="read"/>
    <property name="ActiveExtension" type="(tu)" access="read"/>
  </interface>
  <interface name="org.freedesktop.Malcontent.WebFilter">
    <property name="FilterType" type="u" access="read"/>
    <property name="BlockLists" type="a{ss}" access="read"/>
    <property name="AllowLists" type="a{ss}" access="read"/>
    <property name="CustomBlockList" type="as" access="read"/>
    <property name="CustomAllowList" type="as" access="read"/>
    <property name="ForceSafeSearch" type="b" access="read"/>
  </interface>
  <interface name="org.freedesktop.PolicyKit1.Authority">
    <method name="CheckAuthorization">
      <arg type="(sa{sv})" direction="in"/><arg type="s" direction="in"/><arg type="a{ss}" direction="in"/>
      <arg type="u" direction="in"/><arg type="s" direction="in"/><arg type="(bba{ss})" direction="out"/>
    </method>
    <method name="RevokeTemporaryAuthorizationById"><arg type="s" direction="in"/></method>
  </interface>
</node>
"""


class System:
    def __init__(self, address):
        self.blocked = []
        self.ratings = {}
        self.force_safe_search = False
        self.filter_type = 0
        self.schedule = None
        self.readable = True
        self.password_given = True
        self.authorizations = []
        self.revoked = []

        self.bus = Gio.DBusConnection.new_for_address_sync(
            address,
            Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
            None, None)
        node = Gio.DBusNodeInfo.new_for_xml(XML)
        interfaces = {i.name: i for i in node.interfaces}
        self.bus.register_object("/org/freedesktop/Accounts", interfaces["org.freedesktop.Accounts"],
                                 self.call, None, None)
        for name in (APP_FILTER, LIMITS, WEB_FILTER):
            self.bus.register_object(USER_PATH, interfaces[name], None, self.get, None)
        self.bus.register_object("/org/freedesktop/PolicyKit1/Authority",
                                 interfaces["org.freedesktop.PolicyKit1.Authority"], self.call, None, None)
        for name in ("org.freedesktop.Accounts", "org.freedesktop.PolicyKit1"):
            self.bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                               "RequestName", GLib.Variant("(su)", (name, 4)), None, 0, -1, None)

    def call(self, bus, sender, path, interface, method, parameters, invocation):
        if method == "FindUserById":
            invocation.return_value(GLib.Variant("(o)", (USER_PATH,)))
        elif method == "CheckAuthorization":
            subject, action = parameters[0], parameters[1]
            self.authorizations.append((subject[0], action))
            details = {"polkit.temporary_authorization_id": "tmp1"} if self.password_given else {}
            invocation.return_value(GLib.Variant("((bba{ss}))", ((self.password_given, False, details),)))
        else:
            self.revoked.append(parameters[0])
            invocation.return_value(None)

    def get(self, bus, sender, path, interface, name):
        if not self.readable:
            return None
        values = {
            "AppFilter": GLib.Variant("(bas)", (False, self.blocked)),
            "OarsFilter": GLib.Variant("(sa{ss})", ("oars-1.1", self.ratings)),
            "AllowUserInstallation": GLib.Variant("b", True),
            "AllowSystemInstallation": GLib.Variant("b", False),
            "LimitType": GLib.Variant("u", 1 if self.schedule else 0),
            "DailySchedule": GLib.Variant("(uu)", self.schedule or (0, 86400)),
            "DailyLimit": GLib.Variant("u", 86400),
            "ActiveExtension": GLib.Variant("(tu)", (0, 0)),
            "FilterType": GLib.Variant("u", self.filter_type),
            "BlockLists": GLib.Variant("a{ss}", {}),
            "AllowLists": GLib.Variant("a{ss}", {}),
            "CustomBlockList": GLib.Variant("as", []),
            "CustomAllowList": GLib.Variant("as", []),
            "ForceSafeSearch": GLib.Variant("b", self.force_safe_search),
        }
        return values[name]

    def changed(self, interface):
        self.bus.emit_signal(None, USER_PATH, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                             GLib.Variant("(sa{sv}as)", (interface, {}, [])))


def private_bus():
    """Start this script again inside a bus of its own, so nothing reaches the live session or system."""
    if os.environ.get("MARQUEE_PRIVATE_BUS") != "1":
        import tempfile
        root = tempfile.mkdtemp(prefix="marquee-test-")
        environment = dict(os.environ, MARQUEE_PRIVATE_BUS="1", XDG_RUNTIME_DIR=root, HOME=root,
                           XDG_CONFIG_HOME=root + "/config", XDG_DATA_HOME=root + "/data",
                           XDG_CACHE_HOME=root + "/cache", GSETTINGS_BACKEND="memory", GIO_USE_VFS="local")
        for name in ("DISPLAY", "WAYLAND_DISPLAY", "DBUS_SESSION_BUS_ADDRESS"):
            environment.pop(name, None)
        os.execvpe("dbus-run-session", ["dbus-run-session", "--", sys.executable] + sys.argv, environment)
    os.environ["DBUS_SYSTEM_BUS_ADDRESS"] = os.environ["DBUS_SESSION_BUS_ADDRESS"]
    return os.environ["DBUS_SESSION_BUS_ADDRESS"]
