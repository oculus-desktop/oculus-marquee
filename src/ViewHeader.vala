/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* The header bar of a page further in: elementary's back button names where it leads */
namespace Marquee.ViewHeader {
    public Adw.HeaderBar create (string previous) {
        var header = new Adw.HeaderBar () { show_back_button = false };
        var back = new Granite.BackButton (previous);
        back.clicked.connect (() => back.activate_action ("navigation.pop", null));
        header.pack_start (back);
        return header;
    }
}
