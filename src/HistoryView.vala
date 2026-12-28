/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* What was watched here, from the desktop's activity log. It is managed in System Settings, not in this app. */
namespace Marquee {
    public class HistoryView : Adw.NavigationPage {
        private ActivityClient activity;
        private Gtk.Stack stack = new Gtk.Stack ();
        private Gtk.ListBox list = new Gtk.ListBox () { selection_mode = NONE, valign = START };
        private Adw.Bin status = new Adw.Bin ();

        public signal void play (Link link, string title);

        public HistoryView (ActivityClient activity) {
            Object (title: _("History"), tag: "history");
            this.activity = activity;
        }

        construct {
            list.row_activated.connect ((row) => {
                var link = Link.parse (row.get_data<string> ("url") ?? "");
                if (link != null) {
                    play (link, row.get_data<string> ("title"));
                }
            });
            // The list is all there is to scroll, so it gets the frame
            var clamp = new Adw.Clamp () {
                child = new Gtk.ScrolledWindow () {
                    child = list, has_frame = true, hscrollbar_policy = NEVER, propagate_natural_height = true,
                    valign = START
                },
                maximum_size = 720, margin_top = 12, margin_bottom = 12, margin_start = 12, margin_end = 12
            };
            stack.add_named (clamp, "list");
            stack.add_named (new Gtk.ScrolledWindow () { child = status, hscrollbar_policy = NEVER }, "status");

            var view = new Adw.ToolbarView () { content = stack };
            view.add_top_bar (ViewHeader.create (_("Videos")));
            child = view;
            Marble.Flat.page (view);

            shown.connect (() => load.begin ());
        }

        private void message (string icon, string title, string description) {
            status.child = new Granite.Placeholder (title) {
                icon = new ThemedIcon (icon), description = Markup.escape_text (description)
            };
            stack.visible_child_name = "status";
        }

        private async void load () {
            try {
                var watched = yield activity.history (200);
                list.remove_all ();
                foreach (unowned var entry in watched.data) {
                    var when = new DateTime.from_unix_local (entry.time);
                    var subtitle = when.format ("%e %B, %H:%M").strip ();
                    if (entry.source != "") {
                        subtitle = "%s · %s".printf (entry.source, subtitle);
                    }
                    var title = entry.title != "" ? entry.title : entry.url;
                    var row = new Gtk.ListBoxRow () {
                        child = new Granite.ListItem () { text = title, description = subtitle }
                    };
                    row.update_property (Gtk.AccessibleProperty.LABEL, title, -1);
                    row.set_data<string> ("title", title);
                    row.set_data<string> ("url", entry.url);
                    list.append (row);
                }
                if (watched.length == 0) {
                    message ("document-open-recent", _("Nothing Watched Yet"),
                             _("Videos you watch show up here. History is managed in System Settings → Security & Privacy."));
                } else {
                    stack.visible_child_name = "list";
                }
            } catch (Error e) {
                debug ("No history: %s", e.message);
                message ("document-open-recent", _("History Isn't Available"),
                         _("This system has no activity history service."));
            }
        }
    }
}
