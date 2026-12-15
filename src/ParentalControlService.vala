/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Follows the account's parental controls (libmalcontent) and says what the app may do now */
namespace Marquee {
    public class ParentalControlService : Object {
        /* MCT_MANAGER_ERROR_DISABLED. The generated binding spells the error domain's constants wrongly. */
        private const int MANAGER_DISABLED = 3;

        private AllowlistStore store;
        private uint32 uid;
        private Mct.Manager? manager = null;
        /* The app as the desktop knows it: a Flatpak ID, or nothing outside a sandbox */
        private string flatpak_id;
        private AppInfo? app_info;

        private Mode rating = Mode.OPEN;
        private Mode web = Mode.OPEN;
        private bool app_allowed = true;
        private bool screen_locked = false;
        private bool has_window = false;
        private uint window_start = 0;
        private uint window_end = 0;
        private int64 extension_end = 0;
        private uint timer = 0;
        private uint generation = 0;

        public Mode mode { get; private set; default = Mode.APPROVED; }
        /* What the system's settings ask for, which Family Settings can only tighten */
        public Mode required_mode { get; private set; default = Mode.APPROVED; }
        public Block block { get; private set; default = Block.NONE; }

        public signal void changed ();

        public ParentalControlService (AllowlistStore store, uint32 uid, string flatpak_id = "",
                                       AppInfo? app_info = null) {
            this.store = store;
            this.uid = uid;
            this.flatpak_id = flatpak_id;
            this.app_info = app_info;
            store.changed.connect (update);
        }

        /* Reads the settings, and from then on follows them */
        public async void start () {
            try {
                var bus = yield Bus.get (BusType.SYSTEM);
                manager = new Mct.Manager (bus);
                manager.app_filter_changed.connect (on_changed);
                manager.web_filter_changed.connect (on_changed);
                manager.session_limits_changed.connect (on_changed);
            } catch (Error e) {
                warning ("No system bus: %s", e.message);
            }
            yield load ();
        }

        private void on_changed (uint64 user) {
            if (user == uid) {
                load.begin ();
            }
        }

        public void set_screen_locked (bool locked) {
            screen_locked = locked;
            update ();
        }

        private async void load () {
            var mine = ++generation;
            var new_rating = Mode.OPEN;
            var new_web = Mode.OPEN;
            var allowed = true;
            var limited = false;
            uint start = 0, end = 0;
            int64 extension = 0;
            var readable = false;

            try {
                if (manager == null) {
                    throw new IOError.NOT_CONNECTED ("No system bus");
                }
                var filter = yield manager.get_app_filter_async (uid, NONE, null);
                foreach (unowned var section in filter.get_oars_sections ()) {
                    new_rating = new_rating.strictest (
                        Policy.from_rating (section, (int) filter.get_oars_value (section))
                    );
                }
                if (flatpak_id != "") {
                    allowed = filter.is_flatpak_app_allowed (flatpak_id);
                } else if (app_info != null) {
                    allowed = filter.is_appinfo_allowed (app_info);
                }
                readable = true;
            } catch (Error e) {
                // Parental controls switched off altogether means there is nothing to follow
                if (e.domain == Mct.ManagerError.quark () && e.code == MANAGER_DISABLED) {
                    readable = true;
                } else {
                    warning ("Could not read the app filter: %s", e.message);
                }
            }

            if (manager != null) {
                // Older systems have no web filter or time limits to read
                try {
                    var filter = yield manager.get_web_filter_async (uid, NONE, null);
                    new_web = Policy.from_web_filter (filter.is_enabled (),
                                                      filter.get_filter_type () == ALLOWLIST,
                                                      filter.get_force_safe_search ());
                } catch (Error e) {
                    debug ("No web filter: %s", e.message);
                }
                try {
                    var limits = yield manager.get_session_limits_async (uid, NONE, null);
                    limited = limits.get_daily_schedule (out start, out end);
                    uint64 since;
                    uint length;
                    if (limits.get_active_extension (new DateTime.now_local (), out since, out length)) {
                        extension = (int64) since + length;
                    }
                } catch (Error e) {
                    debug ("No time limits: %s", e.message);
                }
            }

            if (mine != generation) {
                return;
            }
            if (readable) {
                rating = new_rating;
                store.remember_rating (rating);
            } else {
                // Somebody who was restricted stays so, as strictly as it gets, until the settings can be read
                rating = store.rating_mode != Mode.OPEN ? Mode.APPROVED : Mode.OPEN;
            }
            web = new_web;
            app_allowed = allowed;
            has_window = limited;
            window_start = start;
            window_end = end;
            extension_end = extension;
            update ();
        }

        /* Works out where things stand, and when to look again */
        private void update () {
            if (timer != 0) {
                Source.remove (timer);
                timer = 0;
            }

            var new_required = rating.strictest (web);
            var new_mode = new_required.strictest (store.parent_mode);
            var new_block = Block.NONE;

            var time_ok = true;
            if (has_window) {
                var now = new DateTime.now_local ();
                var seconds = (uint) (now.get_hour () * 3600 + now.get_minute () * 60 + now.get_second ());
                uint until_change;
                time_ok = Policy.in_window (window_start, window_end, seconds, out until_change);
                var left = extension_end - now.to_unix ();
                if (left > 0) {
                    time_ok = true;
                    until_change = (uint) left;
                }
                timer = Timeout.add_seconds (uint.max (until_change, 1), () => {
                    timer = 0;
                    update ();
                    return Source.REMOVE;
                });
            }

            if (!app_allowed) {
                new_block = Block.APP;
            } else if (!time_ok) {
                new_block = Block.TIME;
            } else if (screen_locked) {
                new_block = Block.LOCKED;
            }

            required_mode = new_required;
            mode = new_mode;
            block = new_block;
            changed ();
        }
    }
}
