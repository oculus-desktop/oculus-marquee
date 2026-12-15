/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Prints what the parental control service decides, for test-parental.py, which plays the system's services.
 * "auth" on standard input asks for the password as Family Settings does; "drop" gives it back. */
using Marquee;

private async void commands (Authorization authorization) {
    var input = new DataInputStream (new UnixInputStream (0, false));
    try {
        string? line;
        while ((line = yield input.read_line_async ()) != null) {
            if (line == "auth") {
                var allowed = yield authorization.obtain ();
                print ("auth %s\n", allowed.to_string ());
            } else if (line == "drop") {
                yield authorization.drop ();
                print ("dropped\n");
            }
        }
    } catch (Error e) {
        printerr ("%s\n", e.message);
    }
}

public static int main (string[] args) {
    var store = new AllowlistStore (args[1]);
    var policy = new ParentalControlService (store, (uint32) Posix.getuid (), "com.oculusdesktop.Marquee");
    policy.changed.connect (() => {
        print ("%s %s %s\n", policy.mode.to_name (), policy.required_mode.to_name (),
               policy.block.to_string ().replace ("MARQUEE_BLOCK_", "").down ());
        stdout.flush ();
    });
    policy.start.begin ();
    commands.begin (new Authorization ());
    new MainLoop ().run ();
    return 0;
}
