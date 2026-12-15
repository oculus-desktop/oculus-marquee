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
        private Adw.StatusPage status = new Adw.StatusPage ();

        public signal void play (Link link, string title);

        public HistoryView (ActivityClient activity) {
            Object (title: _("History"), tag: "history");
            this.activity = activity;
        }

        construct {
            list.add_css_class ("boxed-list");
            list.row_activated.connect ((row) => {
                var link = Link.parse (row.get_data<string> ("url") ?? "");
                if (link != null) {
                    play (link, ((Adw.ActionRow) row).title);
                }
            });
            var clamp = new Adw.Clamp () {
                child = list, maximum_size = 720,
                margin_top = 24, margin_bottom = 24, margin_start = 12, margin_end = 12
            };
            stack.add_named (new Gtk.ScrolledWindow () { child = clamp, hscrollbar_policy = NEVER }, "list");
            stack.add_named (status, "status");

            var view = new Adw.ToolbarView () { content = stack };
            view.add_top_bar (new Adw.HeaderBar ());
            child = view;

            shown.connect (() => load.begin ());
        }

        private void message (string icon, string title, string description) {
            status.icon_name = icon;
            status.title = title;
            status.description = description;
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
                    var row = new Adw.ActionRow () {
                        title = entry.title != "" ? entry.title : entry.url,
                        subtitle = subtitle,
                        activatable = true,
                        use_markup = false
                    };
                    row.add_suffix (new Gtk.Image.from_icon_name ("media-playback-start-symbolic"));
                    row.set_data<string> ("url", entry.url);
                    list.append (row);
                }
                if (watched.length == 0) {
                    message ("document-open-recent-symbolic", _("Nothing Watched Yet"),
                             _("Videos you watch show up here. History is managed in System Settings → Security & Privacy."));
                } else {
                    stack.visible_child_name = "list";
                }
            } catch (Error e) {
                debug ("No history: %s", e.message);
                message ("document-open-recent-symbolic", _("History Isn't Available"),
                         _("This system has no activity history service."));
            }
        }
    }
}
