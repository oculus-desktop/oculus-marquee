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
        private Account account;
        private Suggestions suggestions;
        /* The suggestions page is showing, rather than a channel or a search */
        private bool for_you = false;
        /* What was last suggested, until something makes it stale */
        private GenericArray<Video>? feed_cache = null;
        private string? marked = null;
        private Gtk.MenuButton account_button;
        private Gtk.Button refresh_button = new Gtk.Button.with_label (_("Refresh"));

        private Gtk.Overlay toasts = new Gtk.Overlay ();
        private Granite.Toast notice = new Granite.Toast ("");
        private Gtk.Window? dialog = null;
        /* The channel last taken off the list, while it can still be put back */
        private Channel? removed = null;
        private SimpleAction undo_action = new SimpleAction ("undo", null);
        private Granite.BackButton player_back = new Granite.BackButton ("");
        private Gtk.Stack screens = new Gtk.Stack ();
        private Granite.Placeholder blocked_page = new Granite.Placeholder ("");
        private Adw.NavigationView navigation = new Adw.NavigationView ();
        private Adw.NavigationPage player_page;
        private VideoPlayerView player;

        private Gtk.SearchEntry search_entry;
        private Gtk.Button voice_button;
        private VoiceSearch voice;
        private Gtk.ProgressBar voice_progress = new Gtk.ProgressBar () {
            show_text = true, text = _("Downloading voice search (190 MB)"), visible = false,
            margin_start = 12, margin_end = 12, margin_bottom = 6
        };
        private Gtk.ScrolledWindow pill_scroller;
        private Gtk.Box pills = new Gtk.Box (HORIZONTAL, 6);
        private Gtk.Stack views = new Gtk.Stack ();
        private Adw.Bin message_bin = new Adw.Bin ();
        private Granite.Placeholder message_page;
        private Granite.HeaderLabel heading = new Granite.HeaderLabel ("") {
            hexpand = true, ellipsize = END, size = H2
        };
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

        public MainWindow (Gtk.Application app, AllowlistStore store, YtDlpManager engine,
                           ParentalControlService policy, ActivityClient activity, Account account,
                           Suggestions suggestions, VoiceSearch voice) {
            Object (application: app, title: _("Marquee"), default_width: 1100, default_height: 740);
            this.store = store;
            this.engine = engine;
            this.policy = policy;
            this.activity = activity;
            this.account = account;
            this.suggestions = suggestions;
            this.voice = voice;
            width_request = 360;
            height_request = 360;

            build ();
            add_shortcuts (app);
            last_mode = policy.mode;
            policy.changed.connect (on_policy);
            store.changed.connect (on_channels);
            account.changed.connect (on_account);
            engine.status.connect ((text) => toast (text));
            update_account ();
            voice.notify["state"].connect (on_voice_state);
            voice.notify["downloaded"].connect (() => voice_progress.fraction = voice.downloaded);
            voice.message.connect ((text) => toast (text));
            voice.heard.connect (on_heard);
            on_voice_state ();
            on_policy ();
            on_channels ();
        }

        private void toast (string text) {
            forget_removed ();
            notice.title = text;
            notice.send_notification ();
        }

        /* Removing is done at once and can be taken back, rather than asked about first */
        private void offer_undo (Channel channel) {
            removed = channel;
            undo_action.set_enabled (true);
            notice.title = _("“%s” was removed").printf (channel.title);
            notice.set_default_action (_("Undo"));
            notice.send_notification ();
        }

        private void forget_removed () {
            removed = null;
            undo_action.set_enabled (false);
            notice.set_default_action (null);
        }

        private void undo () {
            var channel = removed;
            if (channel != null) {
                forget_removed ();
                notice.withdraw ();
                follow.begin (channel, true);
            }
        }

        private bool browsing () {
            return screens.visible_child_name == "app" && navigation.visible_page != null
                   && navigation.visible_page.tag == "browse";
        }

        private void add_shortcuts (Gtk.Application app) {
            var open = new SimpleAction ("open-link", null);
            open.activate.connect (() => {
                if (browsing ()) {
                    ask_link ();
                }
            });
            var history = new SimpleAction ("history", null);
            history.activate.connect (() => {
                if (browsing ()) {
                    show_history ();
                }
            });
            var search = new SimpleAction ("search", null);
            search.activate.connect (() => {
                if (browsing () && search_entry.visible) {
                    search_entry.grab_focus ();
                }
            });
            // Disabled unless there is something to put back, so that entries keep their own undo
            undo_action.set_enabled (false);
            undo_action.activate.connect (undo);
            var sign_in = new SimpleAction ("sign-in", null);
            sign_in.activate.connect (() => {
                if (browsing () && policy.mode != APPROVED && !account.signed_in) {
                    var view = new SignInView (account);
                    view.done.connect (() => {
                        navigation.pop ();
                        toast (_("Signed in to YouTube"));
                    });
                    navigation.push (view);
                }
            });
            var sign_out = new SimpleAction ("sign-out", null);
            sign_out.activate.connect (() => {
                account.sign_out ();
                toast (_("Signed out of YouTube"));
            });
            add_action (sign_in);
            add_action (sign_out);
            add_action (open);
            add_action (history);
            add_action (search);
            add_action (undo_action);
            app.set_accels_for_action ("win.open-link", { "<Control>o" });
            app.set_accels_for_action ("win.history", { "<Control>h" });
            app.set_accels_for_action ("win.search", { "<Control>f" });

            var speak = new SimpleAction ("voice-search", null);
            speak.activate.connect (() => {
                if (browsing () && voice_button.visible) {
                    voice.toggle ();
                }
            });
            add_action (speak);
            app.set_accels_for_action ("win.voice-search", { "<Control><Shift>f" });

            // Before the search box, which would otherwise take it
            var keys = new Gtk.EventControllerKey () { propagation_phase = CAPTURE };
            keys.key_pressed.connect ((keyval) => {
                if (keyval == Gdk.Key.Escape && voice.state != IDLE) {
                    voice.cancel ();
                    return true;
                }
                return false;
            });
            ((Gtk.Widget) this).add_controller (keys);
            app.set_accels_for_action ("win.undo", { "<Control>z" });
        }

        /* A toolbar button, in the system's large action icons */
        private static Gtk.Button header_button (string icon, string label, string? accel) {
            var button = new Gtk.Button.from_icon_name (icon) {
                tooltip_markup = accel == null ? Markup.escape_text (label)
                                               : Granite.markup_accel_tooltip ({ accel }, label)
            };
            button.add_css_class (Granite.STYLE_CLASS_LARGE_ICONS);
            button.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
            return button;
        }

        /* The window is named for what it shows, which is also what the window switcher lists */
        private void retitle () {
            var page = navigation.visible_page;
            string? name = null;
            if (page == player_page || (page != null && page.tag != "browse")) {
                name = page.title;
            } else if (search_term != "") {
                name = search_term;
            } else if (for_you) {
                name = _("Suggested for You");
            } else if (current != null) {
                name = current.title;
            }
            title = name ?? _("Marquee");
        }

        private void build () {
            var add = header_button ("list-add", _("Open a YouTube link"), "<Control>o");
            add.clicked.connect (ask_link);
            var history = header_button ("document-open-recent", _("History"), "<Control>h");
            history.clicked.connect (show_history);
            var family = header_button ("changes-prevent", _("Family Settings"), null);
            family.clicked.connect (() => open_family.begin ());

            account_button = new Gtk.MenuButton () { icon_name = "avatar-default" };
            account_button.add_css_class (Granite.STYLE_CLASS_LARGE_ICONS);

            search_entry = new Gtk.SearchEntry () {
                placeholder_text = _("Search Videos or Paste a Link"), width_chars = 28, valign = CENTER
            };
            search_entry.activate.connect (on_search);
            search_entry.set_key_capture_widget (views);
            voice_button = header_button ("audio-input-microphone", _("Search by voice"), "<Control><Shift>f");
            voice_button.clicked.connect (() => voice.toggle ());
            var header = new Adw.HeaderBar () { show_title = false };
            header.pack_start (add);
            // Settings last, at the very end
            header.pack_end (family);
            header.pack_end (account_button);
            header.pack_end (history);
            // Packed from the end, so this sits just after the search box
            header.pack_end (voice_button);
            header.pack_end (search_entry);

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

            unfollow_button.valign = CENTER;
            unfollow_button.clicked.connect (() => unfollow.begin ());
            var heading_row = new Gtk.Box (HORIZONTAL, 12);
            refresh_button.valign = CENTER;
            refresh_button.visible = false;
            refresh_button.clicked.connect (() => {
                feed_cache = null;
                show_current.begin ();
            });
            heading_row.append (heading);
            heading_row.append (refresh_button);
            heading_row.append (unfollow_button);

            var page = new Gtk.Box (VERTICAL, 18) {
                margin_top = 12, margin_bottom = 24, margin_start = 18, margin_end = 18
            };
            page.append (heading_row);
            page.append (grid);

            var loading = new Gtk.Box (VERTICAL, 12) { halign = CENTER, valign = CENTER };
            loading.append (new Gtk.Spinner () { spinning = true, width_request = 32, height_request = 32 });
            loading.append (new Gtk.Label (_("Loading…")));
            views.add_named (new Gtk.ScrolledWindow () { child = page, hscrollbar_policy = NEVER }, "grid");
            views.add_named (loading, "loading");
            views.add_named (new Gtk.ScrolledWindow () { child = message_bin, hscrollbar_policy = NEVER }, "message");

            var browse = new Adw.ToolbarView () { content = views };
            browse.add_top_bar (header);
            browse.add_top_bar (voice_progress);
            browse.add_top_bar (pill_scroller);
            // The page's title is what back buttons leading here say
            navigation.add (new Adw.NavigationPage.with_tag (browse, _("Videos"), "browse"));

            player = new VideoPlayerView (this);
            player.leave.connect (() => navigation.pop ());
            var player_view = new Adw.ToolbarView () { content = player };
            var player_header = new Adw.HeaderBar () { show_back_button = false };
            player_back.clicked.connect (() => navigation.pop ());
            player_header.pack_start (player_back);
            player_view.add_top_bar (player_header);
            player_page = new Adw.NavigationPage.with_tag (player_view, _("Videos"), "player");
            player.titled.connect ((name) => {
                player_page.title = name;
                retitle ();
            });
            notify["fullscreened"].connect (() => player_view.reveal_top_bars = !fullscreened);
            navigation.popped.connect ((page) => {
                if (page == player_page) {
                    player.stop ();
                } else if (page.tag == "family") {
                    authorization.drop.begin ();
                }
            });
            navigation.notify["visible-page"].connect (retitle);
            // Nothing keeps listening once the page that asked is gone
            navigation.notify["visible-page"].connect (() => {
                if (!browsing ()) {
                    voice.cancel ();
                }
            });
            unmap.connect (() => voice.cancel ());

            var blocked = new Adw.ToolbarView () {
                content = new Gtk.ScrolledWindow () { child = blocked_page, hscrollbar_policy = NEVER }
            };
            blocked.add_top_bar (new Adw.HeaderBar ());

            screens.add_named (navigation, "app");
            screens.add_named (blocked, "blocked");
            toasts.child = screens;
            // Below the header bar, not over its search and buttons
            notice.margin_top = 42;
            toasts.add_overlay (notice);
            content = toasts;

            notice.default_action.connect (undo);
            notice.dismissed.connect ((reason) => forget_removed ());
        }

        /* The account */

        private void update_account () {
            var menu = new Menu ();
            var label = account.signed_in ? _("Signed in to YouTube") : _("Sign in to YouTube");
            if (account.signed_in) {
                menu.append (_("Sign Out of YouTube"), "win.sign-out");
            } else {
                menu.append (_("Sign In to YouTube…"), "win.sign-in");
            }
            account_button.menu_model = menu;
            account_button.tooltip_text = label;
            account_button.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
        }

        private void on_account () {
            update_account ();
            feed_cache = null;
            marked = null;
            if (for_you && browsing ()) {
                show_current.begin ();
            }
        }

        /* Parental controls */

        private void on_policy () {
            var mode = policy.mode;
            if (mode != last_mode) {
                last_mode = mode;
                // What was fetched or is playing was chosen under other rules
                listed.remove_all ();
                feed_cache = null;
                if (mode == APPROVED && navigation.visible_page != null && navigation.visible_page.tag == "signin") {
                    navigation.pop ();
                }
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
            account_button.visible = mode != APPROVED;
            voice_button.visible = mode != APPROVED;
            if (mode == APPROVED || policy.block != NONE) {
                voice.cancel ();
            }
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
            if (dialog != null) {
                dialog.destroy ();
            }
            switch (block) {
                case APP:
                    blocked_page.icon = new ThemedIcon ("changes-prevent");
                    blocked_page.title = _("Marquee Is Turned Off");
                    blocked_page.description = _("A parent has not allowed this app for your account.");
                    break;
                case TIME:
                    blocked_page.icon = new ThemedIcon ("appointment-soon");
                    blocked_page.title = _("Screen Time Is Over");
                    blocked_page.description = _("You can watch again during your screen time hours.");
                    break;
                default:
                    blocked_page.icon = new ThemedIcon ("system-lock-screen");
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
            view.removed.connect (offer_undo);
            navigation.push (view);
        }

        /* The channel list */

        private void on_channels () {
            Gtk.Widget? child;
            while ((child = pills.get_first_child ()) != null) {
                pills.remove (child);
            }

            // Keep the selection if the channel is still there
            var suggesting = policy.mode != APPROVED;
            var selected = current != null && store.contains (current.kind, current.id);
            if (!selected) {
                current = null;
            }
            if (!suggesting || current != null || search_term != "") {
                for_you = false;
            }
            if (!for_you && current == null && search_term == "" && store.length > 0) {
                current = store.get_channel (0);
            }
            // With nothing followed, suggestions are what there is to show
            if (current == null && search_term == "" && suggesting) {
                for_you = true;
            }

            Gtk.ToggleButton? group = null;
            if (suggesting) {
                var pill = new Gtk.ToggleButton () {
                    child = new Gtk.Label (_("For You")), group = group, active = for_you
                };
                pill.clicked.connect (() => {
                    search_term = "";
                    search_entry.text = "";
                    current = null;
                    for_you = true;
                    pill.active = true;
                    show_current.begin ();
                    retitle ();
                });
                group = pill;
                pills.append (pill);
            }
            for (var i = 0; i < store.length; i++) {
                var channel = store.get_channel (i);
                var pill = new Gtk.ToggleButton () {
                    child = new Gtk.Label (channel.title) { ellipsize = END, max_width_chars = 24 },
                    group = group,
                    active = !for_you && search_term == "" && current != null && current.id == channel.id
                             && current.kind == channel.kind
                };
                pill.clicked.connect (() => {
                    search_term = "";
                    search_entry.text = "";
                    for_you = false;
                    current = channel;
                    pill.active = true;
                    show_current.begin ();
                    retitle ();
                });
                if (group == null) {
                    group = pill;
                }
                pills.append (pill);
            }
            pill_scroller.visible = store.length > 0 || suggesting;
            show_current.begin ();
            retitle ();
        }

        private void message (string icon, string title, string description) {
            message_page = new Granite.Placeholder (title) {
                // Read as markup, so what a server said has to be escaped
                icon = new ThemedIcon (icon), description = Markup.escape_text (Models.sentence (description))
            };
            message_bin.child = message_page;
            views.visible_child_name = "message";
        }

        private void message_button (string icon, string label, string description, owned Callback action) {
            var button = message_page.append_button (new ThemedIcon (icon), label, description);
            button.clicked.connect (() => action ());
        }

        private delegate void Callback ();

        private void onboarding () {
            if (policy.mode == APPROVED) {
                message (Config.APP_ID, _("Nothing to Watch Yet"),
                         _("Ask a parent to add channels and playlists for you."));
                message_button ("list-add", _("Add a Channel"), _("A parent's password is needed."), ask_link);
            } else {
                message (Config.APP_ID, _("Follow Your First Channel"),
                         _("Search for something you like, or paste the address of a channel or playlist."));
                message_button ("edit-find", _("Search"), _("Look for videos and the channels that make them."),
                                () => search_entry.grab_focus ());
                message_button ("edit-paste", _("Paste a Link"), _("Follow a channel or playlist by its address."),
                                ask_link);
            }
        }

        private async void show_current () {
            if (listing != null) {
                listing.cancel ();
                listing = null;
            }
            refresh_button.visible = false;
            if (for_you) {
                yield show_feed ();
                return;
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
                        message ("dialog-warning", _("Couldn't Load Videos"), e.message);
                        message_button ("view-refresh", _("Try Again"), _("Ask YouTube once more."),
                                        () => show_current.begin ());
                        message_button ("system-software-update", _("Update Video Engine"),
                                        _("YouTube changes often; a newer version may work."),
                                        () => update_and_reload.begin ());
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
                message ("edit-find", _("No Videos"),
                         searching ? _("Nothing was found that can be watched here.")
                                   : _("There is nothing here that can be watched."));
                if (!searching) {
                    message_button ("edit-delete", policy.mode == OPEN ? _("Unfollow") : _("Remove"),
                                    _("Take it off your list."), () => unfollow.begin ());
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

        /* What YouTube suggests, or failing that what searching for the watched videos finds */
        private async void show_feed () {
            var mode = policy.mode;
            var videos = feed_cache;
            if (videos == null) {
                var mine = new Cancellable ();
                listing = mine;
                views.visible_child_name = "loading";
                videos = yield suggestions.load (account.signed_in, mode != OPEN, mine);
                if (mine.is_cancelled () || mode != policy.mode || !for_you) {
                    return;
                }
                feed_cache = videos;
            }

            shown_videos = new GenericArray<Video> ();
            for (var i = 0; i < videos.length; i++) {
                if (Policy.video_allowed (mode, videos[i], true)) {
                    shown_videos.add (videos[i]);
                }
            }
            if (shown_videos.length == 0) {
                if (store.length == 0) {
                    onboarding ();
                } else {
                    message ("edit-find", _("No Suggestions Yet"),
                             _("Watch something and Marquee will have ideas for what to watch next."));
                    message_button ("view-refresh", _("Try Again"), _("Ask YouTube once more."), () => {
                        feed_cache = null;
                        show_current.begin ();
                    });
                }
                return;
            }

            heading.label = _("Suggested for You");
            unfollow_button.visible = false;
            refresh_button.visible = true;
            grid.remove_all ();
            for (var i = 0; i < shown_videos.length; i++) {
                grid.append (card (shown_videos[i], mine_or_new (), true));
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
            title.add_css_class ("video-title");

            // Kept to its own height, so that every thumbnail in a row has the same shape
            var box = new Gtk.Box (VERTICAL, 6) { valign = START };
            box.append (overlay);
            box.append (title);
            if (video.channel != "") {
                var channel = new Gtk.Label (video.channel) { xalign = 0, ellipsize = END, max_width_chars = 28 };
                channel.add_css_class (Granite.CssClass.DIM);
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
                    for_you = false;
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
            var channel = current;
            try {
                store.remove (channel.kind, channel.id);
                offer_undo (channel);
            } catch (Error e) {
                toast (e.message);
            }
            yield release ();
        }

        /* Searching and links */

        private void on_voice_state () {
            if (voice.state == LISTENING) {
                search_entry.text = "";
            }
            switch (voice.state) {
                case LISTENING:
                    search_entry.placeholder_text = _("Speak Now");
                    break;
                case WORKING:
                    search_entry.placeholder_text = _("Recognizing Speech");
                    break;
                default:
                    search_entry.placeholder_text = _("Search Videos or Paste a Link");
                    break;
            }
            voice_progress.visible = voice.state == PREPARING;
            // While it is busy the button gives it up, and looks it
            var idle = voice.state == IDLE;
            voice_button.icon_name = idle ? "audio-input-microphone" : "process-stop";
            var label = idle ? _("Search by voice") : _("Cancel voice search");
            voice_button.tooltip_markup = Granite.markup_accel_tooltip ({ "<Control><Shift>f" }, label);
            voice_button.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
        }

        private void on_heard (string text) {
            if (!browsing () || policy.mode == APPROVED) {
                return;
            }
            search_entry.text = text;
            on_search ();
        }

        private void on_search () {
            voice.cancel ();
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
            for_you = false;
            var button = pills.get_first_child () as Gtk.ToggleButton;
            while (button != null) {
                button.active = false;
                button = button.get_next_sibling () as Gtk.ToggleButton;
            }
            show_current.begin ();
            retitle ();
        }

        /* A question the system's way, one at a time */
        private Granite.MessageDialog question (string title, string description, string accept) {
            voice.cancel ();
            var box = new Granite.MessageDialog.with_image_from_icon_name (title, description, Config.APP_ID, CANCEL) {
                transient_for = this, modal = true
            };
            var button = box.add_button (accept, Gtk.ResponseType.ACCEPT);
            button.add_css_class (Granite.CssClass.SUGGESTED);
            box.default_widget = button;
            if (dialog != null) {
                dialog.destroy ();
            }
            dialog = box;
            ((Gtk.Widget) box).destroy.connect (() => dialog = null);
            return box;
        }

        private void ask_link () {
            var entry = new Gtk.Entry () {
                placeholder_text = "https://www.youtube.com/@channel", activates_default = true, input_purpose = URL,
                width_chars = 36
            };
            var box = question (_("Open a YouTube link"), _("Paste the address of a channel, playlist or video."),
                                _("Open"));
            box.custom_bin.append (entry);
            box.set_response_sensitive (Gtk.ResponseType.ACCEPT, false);
            entry.changed.connect (() => box.set_response_sensitive (Gtk.ResponseType.ACCEPT,
                                                                     Link.parse (entry.text) != null));
            box.response.connect ((response) => {
                var link = response == Gtk.ResponseType.ACCEPT ? Link.parse (entry.text) : null;
                box.destroy ();
                if (link != null) {
                    open_link.begin (link);
                }
            });
            box.present ();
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
            var box = question (
                (adding ? _("Approve “%s”?") : _("Follow “%s”?")).printf (channel.title),
                channel.kind == PLAYLIST ? _("This playlist will be added to your list.")
                                         : _("This channel will be added to your list."),
                adding ? _("Approve") : _("Follow")
            );
            box.response.connect ((response) => {
                box.destroy ();
                if (response == Gtk.ResponseType.ACCEPT) {
                    follow.begin (channel, true);
                }
            });
            box.present ();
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
                player_back.label = navigation.visible_page.title;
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

        public async Streams streams (Video video, Cancellable cancellable, int cap) throws Error {
            var link = Link.parse (video.url);
            if (policy.block != NONE || link == null) {
                throw new IOError.PERMISSION_DENIED (_("This video can't be watched now"));
            }
            var result = yield engine.resolve (link, policy.mode != OPEN, cancellable, cap);
            // The rules as they are now, about what YouTube says this video is
            if (policy.block != NONE || !Policy.video_allowed (policy.mode, result.video, approves (result.video))) {
                throw new IOError.PERMISSION_DENIED (_("This video isn't allowed on this account"));
            }
            // Open and restricted accounts only: what YouTube suggests next learns from what was watched here
            if (account.signed_in && policy.mode != APPROVED && marked != video.id) {
                marked = video.id;
                engine.mark_watched.begin (link, policy.mode != OPEN);
            }
            return result;
        }

        public async void update_engine (Cancellable cancellable) throws Error {
            yield engine.ensure (true, cancellable);
        }

        public void watched (Video video, uint seconds, string key) {
            // What is suggested was chosen before this
            feed_cache = null;
            activity.record.begin (video, seconds, key);
        }
    }
}
