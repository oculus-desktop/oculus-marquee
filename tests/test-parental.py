#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Oculus Desktop Project
"""The parental control service against fake system services: what it decides, and that it follows changes."""

import json
import os
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fake_system import APP_FILTER, LIMITS, WEB_FILTER, System, private_bus  # noqa: E402

from gi.repository import GLib  # noqa: E402

PROBE = sys.argv[1]
test_bus, address = private_bus()
system = System(address)
context = GLib.MainContext.default()


class Probe:
    def __init__(self, directory):
        self.process = subprocess.Popen([PROBE, directory], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        text=True)
        os.set_blocking(self.process.stdout.fileno(), False)
        self.buffer = ""
        self.last = ""

    def read(self, seconds, done):
        """Serve the fake services until done() holds"""
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            context.iteration(False)
            try:
                chunk = os.read(self.process.stdout.fileno(), 4096).decode()
                self.buffer += chunk
            except BlockingIOError:
                time.sleep(0.01)
            while "\n" in self.buffer:
                line, self.buffer = self.buffer.split("\n", 1)
                self.last = line
                if done(line):
                    return
        raise AssertionError(f"timed out; last line was {self.last!r}")

    def expect(self, line):
        self.read(10, lambda found: found == line)

    def send(self, line):
        self.process.stdin.write(line + "\n")
        self.process.stdin.flush()

    def close(self):
        self.process.kill()
        self.process.wait()


def check(name):
    print("ok", name, flush=True)


with tempfile.TemporaryDirectory() as directory:
    probe = Probe(directory)
    probe.expect("open open none")
    check("no rating, no restriction")

    system.ratings = {"violence-realistic": "moderate"}
    system.changed(APP_FILTER)
    probe.expect("restricted restricted none")
    system.ratings = {"violence-realistic": "moderate", "language-profanity": "mild"}
    system.changed(APP_FILTER)
    probe.expect("approved approved none")
    check("the age rating decides, and changes are followed")

    system.ratings = {}
    system.force_safe_search = True
    system.changed(APP_FILTER)
    system.changed(WEB_FILTER)
    probe.expect("restricted restricted none")
    system.force_safe_search = False
    system.changed(WEB_FILTER)
    probe.expect("open open none")
    check("safe search restricts")

    system.blocked = ["app/com.oculusdesktop.Marquee/x86_64/stable"]
    system.changed(APP_FILTER)
    probe.expect("open open app")
    system.blocked = []
    system.changed(APP_FILTER)
    probe.expect("open open none")
    check("a blocked app")

    now = time.localtime()
    seconds = now.tm_hour * 3600 + now.tm_min * 60 + now.tm_sec
    system.schedule = (0, seconds + 3) if seconds < 86390 else (0, 86400)
    system.changed(LIMITS)
    probe.expect("open open none")
    probe.expect("open open time")
    check("the hours end by themselves")
    system.schedule = None
    system.changed(LIMITS)
    probe.expect("open open none")

    probe.send("auth")
    probe.expect("auth true")
    assert system.authorizations == [("system-bus-name", "com.endlessm.ParentalControls.AppFilter.ChangeOwn")]
    probe.send("drop")
    probe.expect("dropped")
    assert system.revoked == ["tmp1"]
    system.password_given = False
    probe.send("auth")
    probe.expect("auth false")
    check("the administrator password is asked for and given back")

    system.ratings = {"violence-realistic": "moderate"}
    system.changed(APP_FILTER)
    probe.expect("restricted restricted none")
    probe.close()

    # Unreadable settings: an account that was restricted stays so, as strictly as it gets
    system.readable = False
    probe = Probe(directory)
    probe.expect("approved approved none")
    probe.close()
    check("unreadable settings keep a restricted account restricted")

with tempfile.TemporaryDirectory() as directory:
    probe = Probe(directory)
    probe.expect("open open none")
    probe.close()
    check("unreadable settings leave an unrestricted account open")

    system.readable = True
    with open(os.path.join(directory, "approved_channels.json"), "w") as file:
        json.dump({"version": 1, "parent_mode": "approved", "channels": []}, file)
    system.ratings = {}
    probe = Probe(directory)
    probe.expect("approved open none")
    probe.close()
    check("Family Settings tightens")

# Not down(): that insists every connection is gone, and this one is still the fakes'
test_bus.stop()
