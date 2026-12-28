/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Family Settings, shown only after an administrator's password. Nothing here can loosen what the account's age
 * rating and web filter ask for. */
namespace Marquee {
    public class FamilyView : Adw.NavigationPage {
        private AllowlistStore store;
        private ParentalControlService policy;

        private Gtk.ListBox channels = new Gtk.ListBox () { selection_mode = NONE };

        public signal void add_link ();
        public signal void failed (string message);
        public signal void removed (Channel channel);

        public FamilyView (AllowlistStore store, ParentalControlService policy) {
            Object (title: _("Family Settings"), tag: "family");
            this.store = store;
            this.policy = policy;
            build ();
            var handler = store.changed.connect (fill_channels);
            hidden.connect (() => store.disconnect (handler));
        }

        private static string mode_label (Mode mode) {
            switch (mode) {
                case APPROVED: return _("Approved channels only");
                case RESTRICTED: return _("Restricted");
                default: return _("Everything");
            }
        }

        private void save (Mode mode, bool seek, double volume) {
            try {
                store.set_family (mode, seek, volume);
            } catch (Error e) {
                failed (e.message);
            }
        }

        /* A setting's name with its control at the end of the line */
        private static Gtk.Box setting (string name, Gtk.Widget control) {
            var label = new Gtk.Label (name) { xalign = 0, hexpand = true, mnemonic_widget = control };
            var box = new Gtk.Box (HORIZONTAL, 12);
            control.valign = CENTER;
            box.append (label);
            box.append (control);
            return box;
        }

        private void build () {
            var lowest = policy.required_mode;
            string[] labels = {};
            for (var mode = (int) lowest; mode <= Mode.APPROVED; mode++) {
                labels += mode_label ((Mode) mode);
            }
            var watch = new Gtk.DropDown.from_strings (labels) {
                selected = (uint) (store.parent_mode.strictest (lowest) - lowest), halign = START
            };
            watch.notify["selected"].connect (() => {
                var chosen = (Mode) (lowest + (int) watch.selected);
                save (chosen == lowest ? Mode.OPEN : chosen, store.allow_seek, store.max_volume);
            });
            var explanation = _("Restricted searches strictly and leaves out live streams, Shorts and age-restricted videos. Changing the channel list then needs an administrator's password.");
            if (lowest != OPEN) {
                explanation = "%s %s".printf (
                    _("This account's settings ask for “%s” or stricter.").printf (mode_label (lowest)), explanation
                );
            }

            var page = new Gtk.Box (VERTICAL, 12);
            page.append (new Granite.HeaderLabel (_("What Can Be Watched")) {
                secondary_text = explanation, mnemonic_widget = watch
            });
            page.append (watch);

            var seek = new Gtk.Switch () { active = store.allow_seek };
            seek.notify["active"].connect (() => save (store.parent_mode, seek.active, store.max_volume));
            var volume = new Gtk.Scale.with_range (HORIZONTAL, 0.1, 1.0, 0.05) {
                width_request = 180, draw_value = false
            };
            volume.set_value (store.max_volume);
            volume.value_changed.connect (() => save (store.parent_mode, store.allow_seek, volume.get_value ()));
            page.append (new Granite.HeaderLabel (_("Playback")) { margin_top = 12 });
            page.append (setting (_("Allow skipping forward and back"), seek));
            page.append (setting (_("Loudest volume"), volume));

            channels.add_css_class (Granite.CssClass.CARD);
            channels.set_placeholder (new Gtk.Label (_("None yet. Add one with the address of its page.")) {
                wrap = true, margin_top = 12, margin_bottom = 12
            });
            var add = new Gtk.Button.with_label (_("Add a Channel or Playlist…")) { halign = START };
            add.clicked.connect (() => add_link ());
            page.append (new Granite.HeaderLabel (_("Channels and Playlists")) { margin_top = 12 });
            page.append (channels);
            page.append (add);
            fill_channels ();

            var clamp = new Adw.Clamp () {
                child = page, maximum_size = 600,
                margin_top = 24, margin_bottom = 24, margin_start = 12, margin_end = 12
            };
            var view = new Adw.ToolbarView () {
                content = new Gtk.ScrolledWindow () { child = clamp, hscrollbar_policy = NEVER }
            };
            view.add_top_bar (ViewHeader.create (_("Videos")));
            child = view;
            Marble.Flat.page (view);
        }

        private void fill_channels () {
            channels.remove_all ();
            for (var i = 0; i < store.length; i++) {
                unowned var channel = store.get_channel (i);
                var name = new Gtk.Label (channel.title) { xalign = 0, ellipsize = END };
                var type = new Gtk.Label (channel.kind == PLAYLIST ? _("Playlist") : _("Channel")) { xalign = 0 };
                type.add_css_class (Granite.CssClass.DIM);
                var names = new Gtk.Box (VERTICAL, 3) { hexpand = true };
                names.append (name);
                names.append (type);
                var remove = new Gtk.Button.from_icon_name ("edit-delete-symbolic") {
                    tooltip_text = _("Remove"), valign = CENTER
                };
                remove.add_css_class ("flat");
                var gone = store.get_channel (i);
                remove.clicked.connect (() => {
                    try {
                        store.remove (gone.kind, gone.id);
                        removed (gone);
                    } catch (Error e) {
                        failed (e.message);
                    }
                });
                var row = new Gtk.Box (HORIZONTAL, 12);
                row.append (names);
                row.append (remove);
                channels.append (new Gtk.ListBoxRow () {
                    child = new Granite.ListItem () { child = row }, activatable = false
                });
            }
        }
    }
}
