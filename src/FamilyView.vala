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

        private Adw.PreferencesPage page = new Adw.PreferencesPage ();
        private Adw.PreferencesGroup? channels = null;

        public signal void add_link ();
        public signal void failed (string message);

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

        private void build () {
            var lowest = policy.required_mode;
            string[] labels = {};
            for (var mode = (int) lowest; mode <= Mode.APPROVED; mode++) {
                labels += mode_label ((Mode) mode);
            }
            var watch = new Adw.ComboRow () {
                title = _("What can be watched"),
                model = new Gtk.StringList (labels),
                selected = (uint) (store.parent_mode.strictest (lowest) - lowest)
            };
            watch.notify["selected"].connect (() => {
                var chosen = (Mode) (lowest + (int) watch.selected);
                save (chosen == lowest ? Mode.OPEN : chosen, store.allow_seek, store.max_volume);
            });
            var rules = new Adw.PreferencesGroup () {
                description = _("Restricted searches strictly and leaves out live streams, Shorts and age-restricted videos. Changing the channel list then needs an administrator's password.")
            };
            if (lowest != OPEN) {
                rules.title = _("This account's settings ask for “%s” or stricter").printf (mode_label (lowest));
            }
            rules.add (watch);
            page.add (rules);

            var seek = new Adw.SwitchRow () { title = _("Allow skipping forward and back"), active = store.allow_seek };
            seek.notify["active"].connect (() => save (store.parent_mode, seek.active, store.max_volume));
            var volume = new Gtk.Scale.with_range (HORIZONTAL, 0.1, 1.0, 0.05) {
                width_request = 180, valign = CENTER, draw_value = false
            };
            volume.set_value (store.max_volume);
            volume.update_property (Gtk.AccessibleProperty.LABEL, _("Loudest volume"), -1);
            volume.value_changed.connect (() => save (store.parent_mode, store.allow_seek, volume.get_value ()));
            var loudest = new Adw.ActionRow () { title = _("Loudest volume") };
            loudest.add_suffix (volume);
            var playback = new Adw.PreferencesGroup () { title = _("Playback") };
            playback.add (seek);
            playback.add (loudest);
            page.add (playback);

            fill_channels ();

            var view = new Adw.ToolbarView () { content = page };
            view.add_top_bar (new Adw.HeaderBar ());
            child = view;
        }

        private void fill_channels () {
            if (channels != null) {
                page.remove (channels);
            }
            var add = new Gtk.Button.from_icon_name ("list-add-symbolic") {
                tooltip_text = _("Add a channel or playlist"), valign = CENTER
            };
            add.add_css_class ("flat");
            add.clicked.connect (() => add_link ());
            channels = new Adw.PreferencesGroup () {
                title = _("Channels and Playlists"), header_suffix = add
            };
            if (store.length == 0) {
                channels.description = _("None yet. Add one with the address of its page.");
            }
            for (var i = 0; i < store.length; i++) {
                unowned var channel = store.get_channel (i);
                var row = new Adw.ActionRow () {
                    title = channel.title,
                    subtitle = channel.kind == PLAYLIST ? _("Playlist") : _("Channel"),
                    use_markup = false
                };
                var remove = new Gtk.Button.from_icon_name ("edit-delete-symbolic") {
                    tooltip_text = _("Remove"), valign = CENTER
                };
                remove.add_css_class ("flat");
                var kind = channel.kind;
                var id = channel.id;
                remove.clicked.connect (() => {
                    try {
                        store.remove (kind, id);
                    } catch (Error e) {
                        failed (e.message);
                    }
                });
                row.add_suffix (remove);
                channels.add (row);
            }
            page.add (channels);
        }
    }
}
