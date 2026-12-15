/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

namespace Marquee {
    public class MainWindow : Adw.ApplicationWindow, VideoSource {
        private const uint LIST_LENGTH = 60;
        private const uint SEARCH_LENGTH = 30;

        private AllowlistStore store;
        private YtDlpManager engine;
        private ParentalControlService policy;
        private ActivityClient activity;
        private ThumbnailLoader thumbnails = new ThumbnailLoader ();
        private Authorization authorization = new Authorization ();

        private Adw.ToastOverlay toasts = new Adw.ToastOverlay ();
        private Gtk.Stack screens = new Gtk.Stack ();
        private Adw.StatusPage blocked_page = new Adw.StatusPage ();
        private Adw.NavigationView navigation = new Adw.NavigationView ();
        private Adw.NavigationPage player_page;
        private VideoPlayerView player;

        private Gtk.SearchEntry search_entry;
        private Gtk.ScrolledWindow pill_scroller;
        private Gtk.Box pills = new Gtk.Box (HORIZONTAL, 6);
        private Gtk.Stack views = new Gtk.Stack ();
        private Adw.StatusPage message_page = new Adw.StatusPage ();
        private Gtk.Box message_buttons = new Gtk.Box (HORIZONTAL, 12) { halign = CENTER };
        private Gtk.Label heading = new Gtk.Label ("") { xalign = 0, hexpand = true, ellipsize = END };
        private Gtk.Button unfollow_button = new Gtk.Button ();
        private Gtk.FlowBox grid;

        /* What the grid shows: a followed channel, or the results of a search */
        private Channel? current = null;
        private string search_term = "";
        private GenericArray<Video> shown_videos = new GenericArray<Video> ();
        private Cancellable? listing = null;
        private HashTable<string, GenericArray<Video>> listed =
            new HashTable<string, GenericArray<Video>> (str_hash, str_equal);
        /* Videos seen in a playlist, so that an approved playlist vouches for them */
        private HashTable<string, string> playlist_of = new HashTable<string, string> (str_hash, str_equal);
        private Mode last_mode;

        public MainWindow (Adw.Application app, AllowlistStore store, YtDlpManager engine,
                           ParentalControlService policy, ActivityClient activity) {
            Object (application: app, title: _("Marquee"), default_width: 1100, default_height: 740);
            this.store = store;
            this.engine = engine;
            this.policy = policy;
            this.activity = activity;
            width_request = 360;
            height_request = 360;

            build ();
            last_mode = policy.mode;
            policy.changed.connect (on_policy);
            store.changed.connect (on_channels);
            engine.status.connect ((text) => toast (text));
            on_policy ();
            on_channels ();
        }

        private void toast (string text) {
            toasts.add_toast (new Adw.Toast (text) { use_markup = false });
        }

        private static Gtk.Button header_button (string icon, string label) {
            var button = new Gtk.Button.from_icon_name (icon) { tooltip_text = label };
            button.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
            return button;
        }

        private void build () {
            var add = header_button ("list-add-symbolic", _("Open a YouTube Link"));
            add.clicked.connect (ask_link);
            var history = header_button ("document-open-recent-symbolic", _("History"));
            history.clicked.connect (show_history);
            var family = header_button ("changes-prevent-symbolic", _("Family Settings"));
            family.clicked.connect (() => open_family.begin ());

            search_entry = new Gtk.SearchEntry () {
                placeholder_text = _("Search YouTube or paste a link"), hexpand = true
            };
            search_entry.activate.connect (on_search);
            var header = new Adw.HeaderBar () {
                title_widget = new Adw.Clamp () { child = search_entry, maximum_size = 460, hexpand = true }
            };
            header.pack_start (add);
            header.pack_end (family);
            header.pack_end (history);

            pill_scroller = new Gtk.ScrolledWindow () {
                child = pills, vscrollbar_policy = NEVER, hscrollbar_policy = EXTERNAL
            };
            pills.margin_start = 12;
            pills.margin_end = 12;
            pills.margin_bottom = 6;

            grid = new Gtk.FlowBox () {
                selection_mode = NONE, homogeneous = true, column_spacing = 12, row_spacing = 18,
                max_children_per_line = 6, valign = START, activate_on_single_click = true
            };
            grid.child_activated.connect ((child) => play_list (child.get_index ()));

            heading.add_css_class ("title-2");
            unfollow_button.add_css_class ("pill");
            unfollow_button.clicked.connect (() => unfollow.begin ());
            var heading_row = new Gtk.Box (HORIZONTAL, 12);
            heading_row.append (heading);
            heading_row.append (unfollow_button);

            var page = new Gtk.Box (VERTICAL, 18) {
                margin_top = 12, margin_bottom = 24, margin_start = 18, margin_end = 18
            };
            page.append (heading_row);
            page.append (grid);

            var spinner = new Adw.StatusPage () {
                paintable = new Adw.SpinnerPaintable (null), title = _("Loading…")
            };
            ((Adw.SpinnerPaintable) spinner.paintable).widget = spinner;
            message_page.child = message_buttons;
            views.add_named (new Gtk.ScrolledWindow () { child = page, hscrollbar_policy = NEVER }, "grid");
            views.add_named (spinner, "loading");
            views.add_named (message_page, "message");

            var browse = new Adw.ToolbarView () { content = views };
            browse.add_top_bar (header);
            browse.add_top_bar (pill_scroller);
            navigation.add (new Adw.NavigationPage.with_tag (browse, _("Marquee"), "browse"));

            player = new VideoPlayerView (this);
            player.leave.connect (() => navigation.pop ());
            var player_view = new Adw.ToolbarView () { content = player };
            var player_header = new Adw.HeaderBar () { show_back_button = false };
            player_view.add_top_bar (player_header);
            player_page = new Adw.NavigationPage.with_tag (player_view, _("Marquee"), "player");
            notify["fullscreened"].connect (() => player_view.reveal_top_bars = !fullscreened);
            navigation.popped.connect ((page) => {
                if (page == player_page) {
                    player.stop ();
                } else if (page.tag == "family") {
                    authorization.drop.begin ();
                }
            });

            var blocked = new Adw.ToolbarView () { content = blocked_page };
            blocked.add_top_bar (new Adw.HeaderBar ());

            screens.add_named (navigation, "app");
            screens.add_named (blocked, "blocked");
            toasts.child = screens;
            content = toasts;
        }

        /* Parental controls */

        private void on_policy () {
            var mode = policy.mode;
            if (mode != last_mode) {
                last_mode = mode;
                // What was fetched or is playing was chosen under other rules
                listed.remove_all ();
                if (navigation.visible_page == player_page) {
                    navigation.pop ();
                }
                if (mode == APPROVED && search_term != "") {
                    search_term = "";
                    current = null;
                }
                on_channels ();
            }
            search_entry.visible = mode != APPROVED;
            player.allow_seek = store.allow_seek;
            player.max_volume = store.max_volume;

            var block = policy.block;
            player.mute (block != NONE);
            if (block == NONE) {
                screens.visible_child_name = "app";
                return;
            }
            player.stop ();
            navigation.pop_to_tag ("browse");
            if (visible_dialog != null) {
                visible_dialog.force_close ();
            }
            switch (block) {
                case APP:
                    blocked_page.icon_name = "changes-prevent-symbolic";
                    blocked_page.title = _("Marquee Is Turned Off");
                    blocked_page.description = _("A parent has not allowed this app for your account.");
                    break;
                case TIME:
                    blocked_page.icon_name = "alarm-symbolic";
                    blocked_page.title = _("Screen Time Is Over");
                    blocked_page.description = _("You can watch again during your screen time hours.");
                    break;
                default:
                    blocked_page.icon_name = "system-lock-screen-symbolic";
                    blocked_page.title = _("Screen Locked");
                    blocked_page.description = _("Unlock the screen to carry on.");
                    break;
            }
            screens.visible_child_name = "blocked";
        }

        /* Changes to the list outside Open mode need a parent */
        private async bool permitted () {
            if (policy.mode == OPEN || (navigation.visible_page != null && navigation.visible_page.tag == "family")) {
                return true;
            }
            try {
                return yield authorization.obtain ();
            } catch (Error e) {
                toast (_("The password prompt could not be shown: %s").printf (e.message));
                return false;
            }
        }

        private async void open_family () {
            if (navigation.visible_page != null && navigation.visible_page.tag == "family") {
                return;
            }
            try {
                if (!yield authorization.obtain ()) {
                    return;
                }
            } catch (Error e) {
                toast (_("The password prompt could not be shown: %s").printf (e.message));
                return;
            }
            var view = new FamilyView (store, policy);
            view.add_link.connect (ask_link);
            view.failed.connect ((text) => toast (text));
            navigation.push (view);
        }

        /* The channel list */

        private void on_channels () {
            Gtk.Widget? child;
            while ((child = pills.get_first_child ()) != null) {
                pills.remove (child);
            }

            // Keep the selection if the channel is still there
            var selected = current != null && store.contains (current.kind, current.id);
            if (!selected) {
                current = null;
            }
            if (current == null && search_term == "" && store.length > 0) {
                current = store.get_channel (0);
            }

            Gtk.ToggleButton? group = null;
            for (var i = 0; i < store.length; i++) {
                var channel = store.get_channel (i);
                var pill = new Gtk.ToggleButton () {
                    child = new Gtk.Label (channel.title) { ellipsize = END, max_width_chars = 24 },
                    group = group,
                    active = search_term == "" && current != null && current.id == channel.id
                             && current.kind == channel.kind
                };
                pill.add_css_class ("pill");
                pill.clicked.connect (() => {
                    search_term = "";
                    search_entry.text = "";
                    current = channel;
                    pill.active = true;
                    show_current.begin ();
                });
                if (group == null) {
                    group = pill;
                }
                pills.append (pill);
            }
            pill_scroller.visible = store.length > 0;
            show_current.begin ();
        }

        private void message (string icon, string title, string description) {
            Gtk.Widget? child;
            while ((child = message_buttons.get_first_child ()) != null) {
                message_buttons.remove (child);
            }
            message_page.icon_name = icon;
            message_page.title = title;
            message_page.description = Markup.escape_text (description);
            views.visible_child_name = "message";
        }

        private void message_button (string label, owned Callback action, bool suggested = false) {
            var button = new Gtk.Button.with_label (label);
            button.add_css_class ("pill");
            if (suggested) {
                button.add_css_class ("suggested-action");
            }
            button.clicked.connect (() => action ());
            message_buttons.append (button);
        }

        private delegate void Callback ();

        private void onboarding () {
            if (policy.mode == APPROVED) {
                message (Config.APP_ID, _("Nothing to Watch Yet"),
                         _("Ask a parent to add channels and playlists for you."));
                message_button (_("Add a Channel…"), ask_link, true);
            } else {
                message (Config.APP_ID, _("Follow Your First Channel"),
                         _("Search for something you like, or paste the address of a channel or playlist."));
                message_button (_("Search"), () => search_entry.grab_focus ());
                message_button (_("Paste a Link…"), ask_link, true);
            }
        }

        private async void show_current () {
            if (listing != null) {
                listing.cancel ();
                listing = null;
            }
            if (search_term == "" && current == null) {
                onboarding ();
                return;
            }

            var mode = policy.mode;
            var searching = search_term != "";
            var channel = current;
            var cache_key = searching ? "search:" + search_term : channel.kind.to_name () + ":" + channel.id;
            var videos = listed[cache_key];
            if (videos == null) {
                var mine = new Cancellable ();
                listing = mine;
                views.visible_child_name = "loading";
                try {
                    var strict = mode != OPEN;
                    videos = searching
                        ? yield engine.search (search_term, SEARCH_LENGTH, strict, mine)
                        : yield engine.list (channel, LIST_LENGTH, strict, mine);
                } catch (Error e) {
                    if (!mine.is_cancelled ()) {
                        message ("dialog-warning-symbolic", _("Couldn't Load Videos"), e.message);
                        message_button (_("Try Again"), () => show_current.begin (), true);
                        message_button (_("Update Video Engine"), () => update_and_reload.begin ());
                    }
                    return;
                }
                if (mine.is_cancelled () || mode != policy.mode) {
                    return;
                }
                listed[cache_key] = videos;
            }

            shown_videos = new GenericArray<Video> ();
            for (var i = 0; i < videos.length; i++) {
                if (Policy.video_allowed (mode, videos[i], true)) {
                    shown_videos.add (videos[i]);
                }
                if (!searching && channel.kind == PLAYLIST) {
                    playlist_of[videos[i].id] = channel.id;
                }
            }
            if (shown_videos.length == 0) {
                message ("system-search-symbolic", _("No Videos"),
                         searching ? _("Nothing was found that can be watched here.")
                                   : _("There is nothing here that can be watched."));
                if (!searching) {
                    message_button (policy.mode == OPEN ? _("Unfollow") : _("Remove"), () => unfollow.begin ());
                }
                return;
            }

            heading.label = searching ? _("Results for “%s”").printf (search_term) : channel.title;
            unfollow_button.visible = !searching;
            unfollow_button.label = mode == OPEN ? _("Unfollow") : _("Remove");
            grid.remove_all ();
            for (var i = 0; i < shown_videos.length; i++) {
                grid.append (card (shown_videos[i], mine_or_new (), searching));
            }
            views.visible_child_name = "grid";
        }

        /* One cancellable for everything the current grid loads */
        private Cancellable mine_or_new () {
            if (listing == null) {
                listing = new Cancellable ();
            }
            return listing;
        }

        private static string clock (uint seconds) {
            return seconds >= 3600
                ? "%u:%02u:%02u".printf (seconds / 3600, seconds / 60 % 60, seconds % 60)
                : "%u:%02u".printf (seconds / 60, seconds % 60);
        }

        private Gtk.FlowBoxChild card (Video video, Cancellable cancellable, bool offer_follow) {
            var picture = new Gtk.Picture () {
                content_fit = COVER, can_shrink = true, width_request = 220, height_request = 124
            };
            picture.add_css_class ("thumbnail");
            load_thumbnail.begin (picture, video.thumbnail, cancellable);
            var overlay = new Gtk.Overlay () { child = picture, overflow = HIDDEN };
            overlay.add_css_class ("frame");
            if (video.duration > 0) {
                var duration = new Gtk.Label (clock (video.duration)) { halign = END, valign = END };
                duration.add_css_class ("duration");
                overlay.add_overlay (duration);
            }

            var title = new Gtk.Label (video.title) {
                xalign = 0, wrap = true, wrap_mode = WORD_CHAR, lines = 2, ellipsize = END, max_width_chars = 28
            };
            title.add_css_class ("heading");

            // Kept to its own height, so that every thumbnail in a row has the same shape
            var box = new Gtk.Box (VERTICAL, 6) { valign = START };
            box.append (overlay);
            box.append (title);
            if (video.channel != "") {
                var channel = new Gtk.Label (video.channel) { xalign = 0, ellipsize = END, max_width_chars = 28 };
                channel.add_css_class ("dim-label");
                box.append (channel);
            }
            if (offer_follow && video.channel_id != "" && !store.contains (CHANNEL, video.channel_id)) {
                var follow_button = new Gtk.Button.with_label (_("Follow Channel")) { halign = START };
                follow_button.add_css_class ("flat");
                follow_button.clicked.connect (() => {
                    var channel = new Channel () { id = video.channel_id, title = video.channel };
                    follow.begin (channel, false, (obj, res) => {
                        if (follow.end (res)) {
                            follow_button.visible = false;
                        }
                    });
                });
                box.append (follow_button);
            }
            var child = new Gtk.FlowBoxChild () { child = box };
            child.update_property (Gtk.AccessibleProperty.LABEL, video.title, -1);
            return child;
        }

        private async void load_thumbnail (Gtk.Picture picture, string url, Cancellable cancellable) {
            try {
                picture.paintable = yield thumbnails.load (url, cancellable);
            } catch (Error e) {
                debug ("Thumbnail: %s", e.message);
            }
        }

        private async void update_and_reload () {
            views.visible_child_name = "loading";
            try {
                yield engine.ensure (true);
            } catch (Error e) {
                toast (e.message);
            }
            show_current.begin ();
        }

        /* Follows or approves a channel; @show also selects it */
        private async bool follow (Channel channel, bool show) {
            if (!yield permitted ()) {
                return false;
            }
            var added = false;
            try {
                if (show) {
                    search_term = "";
                    search_entry.text = "";
                    current = channel;
                }
                added = store.add (channel);
                toast (added ? _("Added “%s”").printf (channel.title)
                             : _("“%s” is already on the list").printf (channel.title));
                if (show && !added) {
                    on_channels ();
                }
            } catch (Error e) {
                toast (e.message);
            }
            yield release ();
            return added;
        }

        /* Family Settings keeps the password until it is closed; a single change does not */
        private async void release () {
            if (navigation.visible_page == null || navigation.visible_page.tag != "family") {
                yield authorization.drop ();
            }
        }

        private async void unfollow () {
            if (current == null || !yield permitted ()) {
                return;
            }
            try {
                store.remove (current.kind, current.id);
            } catch (Error e) {
                toast (e.message);
            }
            yield release ();
        }

        /* Searching and links */

        private void on_search () {
            var text = search_entry.text.strip ();
            if (text == "" || policy.mode == APPROVED) {
                return;
            }
            var link = Link.parse (text);
            if (link != null) {
                search_entry.text = "";
                open_link.begin (link);
                return;
            }
            search_term = text;
            var button = pills.get_first_child () as Gtk.ToggleButton;
            while (button != null) {
                button.active = false;
                button = button.get_next_sibling () as Gtk.ToggleButton;
            }
            show_current.begin ();
        }

        private void ask_link () {
            var entry = new Gtk.Entry () {
                placeholder_text = "https://www.youtube.com/@…", activates_default = true, input_purpose = URL
            };
            var dialog = new Adw.AlertDialog (
                _("Open a YouTube Link"), _("Paste the address of a channel, playlist or video.")
            ) { extra_child = entry };
            dialog.add_response ("cancel", _("Cancel"));
            dialog.add_response ("open", _("Open"));
            dialog.default_response = "open";
            dialog.set_response_appearance ("open", SUGGESTED);
            dialog.set_response_enabled ("open", false);
            entry.changed.connect (() => dialog.set_response_enabled ("open", Link.parse (entry.text) != null));
            dialog.response.connect ((response) => {
                var link = response == "open" ? Link.parse (entry.text) : null;
                if (link != null) {
                    open_link.begin (link);
                }
            });
            dialog.present (this);
        }

        private async void open_link (Link link) {
            if (link.kind == VIDEO) {
                var video = new Video () { id = link.id, title = link.url };
                var list = new GenericArray<Video> ();
                list.add (video);
                watch (list, 0);
                return;
            }
            toast (_("Looking up the address…"));
            Channel channel;
            try {
                channel = yield engine.lookup (link, policy.mode != OPEN);
            } catch (Error e) {
                toast (e.message);
                return;
            }
            var adding = policy.mode == APPROVED;
            var dialog = new Adw.AlertDialog (
                (adding ? _("Approve “%s”?") : _("Follow “%s”?")).printf (channel.title),
                channel.kind == PLAYLIST ? _("This playlist will be added to your list.")
                                         : _("This channel will be added to your list.")
            );
            dialog.add_response ("cancel", _("Cancel"));
            dialog.add_response ("add", adding ? _("Approve") : _("Follow"));
            dialog.set_response_appearance ("add", SUGGESTED);
            dialog.default_response = "add";
            dialog.response.connect ((response) => {
                if (response == "add") {
                    follow.begin (channel, true);
                }
            });
            dialog.present (this);
        }

        /* Playing */

        private void play_list (int index) {
            if (index >= 0 && index < shown_videos.length) {
                var list = new GenericArray<Video> ();
                for (var i = 0; i < shown_videos.length; i++) {
                    list.add (shown_videos[i]);
                }
                watch (list, index);
            }
        }

        private void watch (GenericArray<Video> list, int index) {
            if (policy.block != NONE) {
                return;
            }
            if (navigation.visible_page != player_page) {
                navigation.push (player_page);
            }
            player.allow_seek = store.allow_seek;
            player.max_volume = store.max_volume;
            player.play (list, index);
        }

        private void show_history () {
            var view = new HistoryView (activity);
            view.play.connect ((link, title) => {
                if (link.kind != VIDEO) {
                    return;
                }
                var list = new GenericArray<Video> ();
                list.add (new Video () { id = link.id, title = title });
                watch (list, 0);
            });
            navigation.push (view);
        }

        private bool approves (Video video) {
            var playlist = playlist_of[video.id];
            return store.contains (CHANNEL, video.channel_id)
                   || (playlist != null && store.contains (PLAYLIST, playlist));
        }

        public async Streams streams (Video video, Cancellable cancellable) throws Error {
            var link = Link.parse (video.url);
            if (policy.block != NONE || link == null) {
                throw new IOError.PERMISSION_DENIED (_("This video can't be watched now"));
            }
            var result = yield engine.resolve (link, policy.mode != OPEN, cancellable);
            // The rules as they are now, about what YouTube says this video is
            if (policy.block != NONE || !Policy.video_allowed (policy.mode, result.video, approves (result.video))) {
                throw new IOError.PERMISSION_DENIED (_("This video isn't allowed on this account"));
            }
            return result;
        }

        public async void update_engine (Cancellable cancellable) throws Error {
            yield engine.ensure (true, cancellable);
        }

        public void watched (Video video, uint seconds, string key) {
            activity.record.begin (video, seconds, key);
        }
    }
}
