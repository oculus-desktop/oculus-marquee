/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Plays one list of videos. There is nothing to click that leads anywhere else: no comments, no recommendations,
 * no links, and playback never goes past the end of the list it was started from.
 *
 * YouTube sends picture and sound apart, so this is its own pipeline rather than playbin: one uridecodebin3 per
 * address, both on the pipeline's clock. */
namespace Marquee {
    /* What the player asks of the rest of the app */
    public interface VideoSource : Object {
        /* The streams of a video that may be played now, no taller than cap; an error says why it may not */
        public abstract async Streams streams (Video video, Cancellable cancellable, int cap) throws Error;
        public abstract async void update_engine (Cancellable cancellable) throws Error;
        public abstract void watched (Video video, uint seconds, string key);
    }

    public class VideoPlayerView : Gtk.Box {
        private const uint HIDE_AFTER = 3;
        private const int64 SKIP = 10 * Gst.SECOND;
        private const uint RECORD_EVERY = 30;

        private VideoSource source;

        private Gtk.Stack stack = new Gtk.Stack ();
        private Gtk.Picture picture = new Gtk.Picture () { hexpand = true, vexpand = true };
        private Gtk.Revealer bottom_bar;
        private Gtk.Button play_button;
        private Gtk.Button back_skip;
        private Gtk.Button forward_skip;
        private Gtk.Scale seek_bar;
        private Gtk.Label position_label;
        private Gtk.Scale volume_bar;
        private Gtk.Button fullscreen_button;
        private Gtk.MenuButton quality_button;
        private Gtk.Box quality_list = new Gtk.Box (VERTICAL, 0);
        private Gtk.Spinner buffering_spinner = new Gtk.Spinner ();
        private Granite.Placeholder error_page;
        private Gtk.Button retry_button;
        private Gtk.Button engine_button;

        private GenericArray<Video> videos = new GenericArray<Video> ();
        private int index = 0;

        private Gst.Pipeline? pipeline = null;
        private Gst.Element? volume = null;
        private Gst.Element[]? silent_chain = null;
        private Cancellable? cancellable = null;
        private bool playing = false;
        private bool wants_playing = true;
        private bool muted = false;
        private uint inhibit_cookie = 0;
        private int64 duration = 0;

        /* The size asked for: 0 is Auto. Auto starts as tall as this computer decodes in hardware and goes one
         * step lower each time playback runs dry; what it learned holds for the rest of the session. */
        private int chosen = 0;
        private uint stalls = 0;
        private uint video_stalls = 0;
        private bool hardware_vp9 = false;
        private int[] offered = {};
        private int shown = 0;
        private int64 resume_at = 0;

        private uint hide_timer = 0;
        private uint tick_timer = 0;
        private uint watched_ticks = 0;
        private string key = "";

        public bool allow_seek {
            set {
                seek_bar.sensitive = value;
                back_skip.sensitive = value;
                forward_skip.sensitive = value;
                seeking_allowed = value;
            }
        }
        private bool seeking_allowed = true;

        public double max_volume {
            set {
                var top = value.clamp (0.0, 1.0);
                volume_bar.adjustment.upper = top;
                if (volume_bar.get_value () > top) {
                    volume_bar.set_value (top);
                }
            }
        }

        public signal void leave ();
        /* What is being played, for the window's header bar */
        public signal void titled (string title);

        public VideoPlayerView (VideoSource source) {
            Object (orientation: Gtk.Orientation.VERTICAL);
            this.source = source;
        }

        construct {
            add_css_class ("player");

            back_skip = icon_button ("media-seek-backward-symbolic", _("Back 10 seconds"));
            back_skip.clicked.connect (() => skip (-SKIP));
            play_button = icon_button ("media-playback-pause-symbolic", _("Pause"));
            play_button.add_css_class ("play");
            play_button.clicked.connect (toggle);
            forward_skip = icon_button ("media-seek-forward-symbolic", _("Forward 10 seconds"));
            forward_skip.clicked.connect (() => skip (SKIP));

            seek_bar = new Gtk.Scale.with_range (HORIZONTAL, 0, 1, 0.001) { hexpand = true, draw_value = false };
            seek_bar.update_property (Gtk.AccessibleProperty.LABEL, _("Position"), -1);
            seek_bar.change_value.connect ((scroll, value) => {
                if (seeking_allowed && duration > 0) {
                    seek ((int64) (value.clamp (0, 1) * duration));
                }
                return !seeking_allowed;
            });
            position_label = new Gtk.Label ("0:00");
            position_label.add_css_class ("numeric");

            var speaker = new Gtk.Image.from_icon_name ("audio-volume-high-symbolic");
            volume_bar = new Gtk.Scale.with_range (HORIZONTAL, 0, 1, 0.05) { draw_value = false, width_request = 110 };
            volume_bar.set_value (1.0);
            volume_bar.update_property (Gtk.AccessibleProperty.LABEL, _("Volume"), -1);
            volume_bar.value_changed.connect (apply_volume);

            fullscreen_button = icon_button ("view-fullscreen-symbolic", _("Fullscreen"));
            fullscreen_button.clicked.connect (toggle_fullscreen);

            hardware_vp9 = has_hardware_vp9 ();
            quality_list.add_css_class ("quality-menu");
            quality_list.margin_top = quality_list.margin_bottom = 6;
            quality_list.margin_start = quality_list.margin_end = 6;
            var popover = new Gtk.Popover () { child = quality_list };
            quality_button = new Gtk.MenuButton () { popover = popover, direction = UP, visible = false };
            quality_button.add_css_class ("flat");
            quality_button.tooltip_text = _("Quality");
            quality_button.update_property (Gtk.AccessibleProperty.LABEL, _("Quality"), -1);
            popover.notify["visible"].connect (() => show_hud ());

            var controls = new Gtk.Box (HORIZONTAL, 6);
            controls.add_css_class ("osd");
            controls.add_css_class ("hud");
            controls.append (back_skip);
            controls.append (play_button);
            controls.append (forward_skip);
            controls.append (seek_bar);
            controls.append (position_label);
            controls.append (speaker);
            controls.append (volume_bar);
            controls.append (quality_button);
            controls.append (fullscreen_button);
            bottom_bar = new Gtk.Revealer () { child = controls, valign = END, transition_type = CROSSFADE };

            buffering_spinner.halign = CENTER;
            buffering_spinner.valign = CENTER;
            buffering_spinner.width_request = 48;
            buffering_spinner.height_request = 48;
            buffering_spinner.visible = false;

            var overlay = new Gtk.Overlay () { child = picture, vexpand = true };
            overlay.add_overlay (buffering_spinner);
            overlay.add_overlay (bottom_bar);

            var motion = new Gtk.EventControllerMotion ();
            double last_x = -1, last_y = -1;
            motion.motion.connect ((x, y) => {
                // Layout changes report a motion with no movement
                if (x != last_x || y != last_y) {
                    last_x = x;
                    last_y = y;
                    show_hud ();
                }
            });
            overlay.add_controller (motion);
            var click = new Gtk.GestureClick ();
            click.released.connect ((count, x, y) => {
                var target = overlay.pick (x, y, DEFAULT);
                if (target == picture || target == overlay) {
                    if (count == 2) {
                        toggle_fullscreen ();
                    } else {
                        show_hud ();
                        toggle ();
                    }
                }
            });
            overlay.add_controller (click);

            var waiting = new Gtk.Box (VERTICAL, 12) { halign = CENTER, valign = CENTER };
            waiting.append (new Gtk.Spinner () { spinning = true, width_request = 32, height_request = 32 });
            waiting.append (new Gtk.Label (_("Getting the video…")));
            var waiting_back = new Gtk.Button.with_label (_("Cancel")) { halign = CENTER, margin_top = 12 };
            waiting_back.clicked.connect (() => leave ());
            waiting.append (waiting_back);

            error_page = new Granite.Placeholder (_("This Video Can't Be Played")) {
                icon = new ThemedIcon ("dialog-warning")
            };
            retry_button = error_page.append_button (new ThemedIcon ("view-refresh"), _("Try Again"),
                                                     _("Ask YouTube once more."));
            retry_button.clicked.connect (() => load.begin ());
            engine_button = error_page.append_button (new ThemedIcon ("system-software-update"),
                                                      _("Update Video Engine"),
                                                      _("YouTube changes often; a newer version may work."));
            engine_button.clicked.connect (() => update_engine.begin ());
            var error_back = error_page.append_button (new ThemedIcon ("go-previous"), _("Back"),
                                                       _("Choose something else."));
            error_back.clicked.connect (() => leave ());

            stack.add_named (waiting, "waiting");
            stack.add_named (overlay, "video");
            stack.add_named (new Gtk.ScrolledWindow () { child = error_page, hscrollbar_policy = NEVER }, "error");
            stack.vexpand = true;
            append (stack);

            var keys = new Gtk.EventControllerKey () { propagation_phase = CAPTURE };
            keys.key_pressed.connect (on_key);
            add_controller (keys);
            focusable = true;
        }

        private static Gtk.Button icon_button (string icon, string tooltip) {
            var button = new Gtk.Button.from_icon_name (icon) { tooltip_text = tooltip, valign = CENTER };
            button.add_css_class ("flat");
            button.add_css_class ("circular");
            button.update_property (Gtk.AccessibleProperty.LABEL, tooltip, -1);
            return button;
        }

        private bool on_key (uint keyval, uint keycode, Gdk.ModifierType state) {
            if (stack.visible_child_name != "video" || (state & (Gdk.ModifierType.CONTROL_MASK
                                                                | Gdk.ModifierType.ALT_MASK)) != 0) {
                return false;
            }
            switch (keyval) {
                case Gdk.Key.space:
                case Gdk.Key.k:
                    toggle ();
                    break;
                case Gdk.Key.Left:
                    skip (-SKIP);
                    break;
                case Gdk.Key.Right:
                    skip (SKIP);
                    break;
                case Gdk.Key.f:
                    toggle_fullscreen ();
                    break;
                case Gdk.Key.Escape:
                    var window = (Gtk.Window) get_root ();
                    if (!window.fullscreened) {
                        return false;
                    }
                    toggle_fullscreen ();
                    break;
                default:
                    return false;
            }
            show_hud ();
            return true;
        }

        private void toggle_fullscreen () {
            var window = (Gtk.Window) get_root ();
            if (window.fullscreened) {
                window.unfullscreen ();
                fullscreen_button.icon_name = "view-fullscreen-symbolic";
            } else {
                window.fullscreen ();
                fullscreen_button.icon_name = "view-restore-symbolic";
            }
        }

        private void show_hud () {
            bottom_bar.reveal_child = true;
            picture.set_cursor (null);
            if (hide_timer != 0) {
                Source.remove (hide_timer);
            }
            hide_timer = Timeout.add_seconds (HIDE_AFTER, () => {
                hide_timer = 0;
                if (playing && !quality_button.popover.visible) {
                    bottom_bar.reveal_child = false;
                    picture.set_cursor_from_name ("none");
                }
                return GLib.Source.REMOVE;
            });
        }

        /* Plays @list from @start to its end */
        public void play (GenericArray<Video> list, int start) {
            videos = list;
            index = start;
            load.begin ();
        }

        /* Ends playback and forgets the list */
        public void stop () {
            unload ();
            videos = new GenericArray<Video> ();
            var window = get_root () as Gtk.Window;
            if (window != null && window.fullscreened) {
                window.unfullscreen ();
                fullscreen_button.icon_name = "view-fullscreen-symbolic";
            }
        }

        public void mute (bool mute) {
            muted = mute;
            apply_volume ();
        }

        /* While a video plays, watching it is not being idle: no blanking, locking or suspending */
        private void set_playing (bool now) {
            playing = now;
            var app = (Gtk.Application) GLib.Application.get_default ();
            if (playing && inhibit_cookie == 0) {
                inhibit_cookie = app.inhibit (get_root () as Gtk.Window, IDLE, _("Playing a video"));
            } else if (!playing && inhibit_cookie != 0) {
                app.uninhibit (inhibit_cookie);
                inhibit_cookie = 0;
            }
        }

        private void unload () {
            if (cancellable != null) {
                cancellable.cancel ();
                cancellable = null;
            }
            report ();
            if (tick_timer != 0) {
                GLib.Source.remove (tick_timer);
                tick_timer = 0;
            }
            if (hide_timer != 0) {
                GLib.Source.remove (hide_timer);
                hide_timer = 0;
            }
            if (pipeline != null) {
                pipeline.get_bus ().remove_watch ();
                pipeline.set_state (NULL);
                pipeline = null;
            }
            picture.paintable = null;
            volume = null;
            silent_chain = null;
            set_playing (false);
            duration = 0;
            watched_ticks = 0;
            key = "";
            resume_at = 0;
            buffering (false);
        }

        /* resume is where to carry on from, when the same video is loaded again at another size */
        private async void load (int64 resume = 0) {
            var kept_key = key;
            var kept_ticks = watched_ticks;
            unload ();
            if (resume == 0) {
                video_stalls = 0;
                quality_button.visible = false;
            }
            if (index < 0 || index >= videos.length) {
                leave ();
                return;
            }
            var video = videos[index];
            var mine = new Cancellable ();
            cancellable = mine;
            titled (video.title);
            stack.visible_child_name = "waiting";

            try {
                var streams = yield source.streams (video, mine, cap ());
                if (mine.is_cancelled ()) {
                    return;
                }
                video = streams.video;
                videos[index] = video;
                titled (video.title);
                build (streams);
                if (resume > 0) {
                    // The same viewing, so the history records it once
                    resume_at = resume;
                    key = kept_key;
                    watched_ticks = kept_ticks;
                } else {
                    key = "%s-%lld".printf (video.id, get_real_time ());
                }
                offer (streams);
                stack.visible_child_name = "video";
                grab_focus ();
                show_hud ();
            } catch (IOError.CANCELLED e) {
                return;
            } catch (Error e) {
                if (!mine.is_cancelled ()) {
                    fail (e.message);
                }
            }
        }

        private async void update_engine () {
            engine_button.sensitive = false;
            retry_button.sensitive = false;
            var mine = new Cancellable ();
            cancellable = mine;
            try {
                yield source.update_engine (mine);
                load.begin ();
            } catch (Error e) {
                if (!mine.is_cancelled ()) {
                    error_page.description = Markup.escape_text (Models.sentence (e.message));
                }
            }
            engine_button.sensitive = true;
            retry_button.sensitive = true;
        }

        private void fail (string reason) {
            unload ();
            error_page.description = Markup.escape_text (Models.sentence (reason));
            stack.visible_child_name = "error";
        }

        private static Gst.Element make (string factory) throws Error {
            var element = Gst.ElementFactory.make (factory, null);
            if (element == null) {
                throw new IOError.NOT_FOUND (_("A part needed for playback is missing: %s"), factory);
            }
            return element;
        }

        private Gst.Element decoder (string uri, HashTable<string, string> headers) throws Error {
            var element = make ("uridecodebin3");
            element.set ("uri", uri, "use-buffering", true);
            // The servers answer for the headers the addresses were asked with
            element.set_data<HashTable<string, string>> ("headers", headers);
            Signal.connect (element, "source-setup", (Callback) on_source_setup, null);
            return element;
        }

        private static void on_source_setup (Gst.Element bin, Gst.Element element) {
            unowned var headers = bin.get_data<HashTable<string, string>> ("headers");
            var klass = (ObjectClass) element.get_type ().class_ref ();
            var agent = headers["User-Agent"];
            if (agent != null && klass.find_property ("user-agent") != null) {
                element.set ("user-agent", agent);
            }
            if (klass.find_property ("extra-headers") != null) {
                var extra = new Gst.Structure.empty ("headers");
                headers.foreach ((name, value) => {
                    if (name != "User-Agent") {
                        var text = Value (typeof (string));
                        text.set_string (value);
                        extra.set_value (name, text);
                    }
                });
                element.set ("extra-headers", extra);
            }
        }

        /* Puts a chain into the pipeline. Only from the main thread: the video sink needs it to change state, so
         * adding one from a streaming thread deadlocks against a state change made here. */
        private static void add_chain (Gst.Pipeline into, Gst.Element[] chain) {
            foreach (unowned var element in chain) {
                into.add (element);
            }
            for (var i = 0; i + 1 < chain.length; i++) {
                chain[i].link (chain[i + 1]);
            }
        }

        /* Links a decoded stream to its chain; called on streaming threads */
        private static void connect_to (Gst.Pad pad, Gst.Element first) {
            var sink = first.get_static_pad ("sink");
            if (!sink.is_linked ()) {
                pad.link (sink);
            }
        }

        private void build (Streams streams) throws Error {
            var made = new Gst.Pipeline ("player");

            var video_queue = make ("queue");
            var convert = make ("videoconvert");
            var sink = make ("gtk4paintablesink");
            var audio_queue = make ("queue");
            var audio_convert = make ("audioconvert");
            var resample = make ("audioresample");
            var level = make ("volume");
            var audio_sink = make ("autoaudiosink");

            Gdk.Paintable paintable;
            sink.get ("paintable", out paintable);
            picture.paintable = paintable;

            add_chain (made, { video_queue, convert, sink });
            add_chain (made, { audio_queue, audio_convert, resample, level, audio_sink });
            var separate = streams.audio_uri != "";
            // A single stream may turn out to be silent, and a sink nothing reaches would hold everything up
            silent_chain = null;
            if (!separate) {
                silent_chain = { audio_queue, audio_convert, resample, level, audio_sink };
            }

            var first = decoder (streams.video_uri, streams.video_headers);
            made.add (first);
            first.pad_added.connect ((pad) => {
                if (pad.name.has_prefix ("video")) {
                    connect_to (pad, video_queue);
                } else if (pad.name.has_prefix ("audio") && !separate) {
                    connect_to (pad, audio_queue);
                }
            });
            if (separate) {
                var second = decoder (streams.audio_uri, streams.audio_headers);
                made.add (second);
                second.pad_added.connect ((pad) => {
                    if (pad.name.has_prefix ("audio")) {
                        connect_to (pad, audio_queue);
                    }
                });
            }

            made.get_bus ().add_watch (Priority.DEFAULT, on_message);
            pipeline = made;
            volume = level;
            apply_volume ();
            wants_playing = true;
            set_playing (true);
            play_button.icon_name = "media-playback-pause-symbolic";
            if (made.set_state (PLAYING) == FAILURE) {
                throw new IOError.FAILED (_("Playback could not be started"));
            }
            tick_timer = Timeout.add (500, tick);
        }

        private static bool has_hardware_vp9 () {
            foreach (unowned var name in new string[] {
                "nvvp9dec", "vavp9dec", "vaapivp9dec", "v4l2slvp9dec", "d3d11vp9dec"
            }) {
                if (Gst.ElementFactory.find (name) != null) {
                    return true;
                }
            }
            return false;
        }

        private int cap () {
            return chosen != 0 ? chosen : Quality.auto_cap (hardware_vp9, stalls);
        }

        /* Fills the quality menu with what this video comes in */
        private void offer (Streams streams) {
            offered = streams.heights;
            shown = streams.height;
            quality_button.label = shown > 0 ? Quality.label (shown) : _("Quality");
            quality_button.visible = offered.length > 1;

            for (var child = quality_list.get_first_child (); child != null; child = quality_list.get_first_child ()) {
                quality_list.remove (child);
            }
            var auto = _("Auto");
            if (shown > 0) {
                auto = "%s (%s)".printf (auto, Quality.label (shown));
            }
            var entries = new string[] { auto };
            var heights = new int[] { 0 };
            foreach (var height in offered) {
                entries += Quality.label (height);
                heights += height;
            }
            Gtk.CheckButton? group = null;
            for (var i = 0; i < entries.length; i++) {
                var button = new Gtk.CheckButton.with_label (entries[i]) { active = heights[i] == chosen };
                if (group != null) {
                    button.group = group;
                } else {
                    group = button;
                }
                var height = heights[i];
                button.toggled.connect (() => {
                    if (button.active) {
                        choose (height);
                    }
                });
                quality_list.append (button);
            }
        }

        private void choose (int height) {
            if (height == chosen) {
                return;
            }
            chosen = height;
            quality_button.popover.popdown ();
            reload ();
        }

        /* The same video again at the size now wanted, from where it is */
        private void reload () {
            int64 position = 0;
            if (pipeline == null || !pipeline.query_position (Gst.Format.TIME, out position)) {
                return;
            }
            load.begin (int64.max (position, 1));
        }

        /* Auto: running dry twice in one video means this connection is too slow for this size */
        private void ran_dry () {
            int64 position = 0;
            if (chosen != 0 || pipeline == null || !pipeline.query_position (Gst.Format.TIME, out position)
                    || position < 3 * Gst.SECOND) {
                return;
            }
            video_stalls++;
            if (video_stalls < 2) {
                return;
            }
            video_stalls = 0;
            stalls++;
            if (shown > 0 && Quality.auto_cap (hardware_vp9, stalls) < shown) {
                reload ();
            }
        }

        private void apply_volume () {
            if (volume != null) {
                volume.set ("volume", muted ? 0.0 : volume_bar.get_value ());
            }
        }

        private void buffering (bool waiting) {
            buffering_spinner.visible = waiting;
            buffering_spinner.spinning = waiting;
        }

        private bool on_message (Gst.Bus bus, Gst.Message message) {
            switch (message.type) {
                case Gst.MessageType.ERROR:
                    Error error;
                    string details;
                    message.parse_error (out error, out details);
                    warning ("Playback: %s (%s)", error.message, details);
                    var reason = error.message;
                    // Removing the watch from inside it
                    Idle.add (() => {
                        if (pipeline != null) {
                            fail (reason);
                        }
                        return GLib.Source.REMOVE;
                    });
                    break;
                case Gst.MessageType.BUFFERING:
                    int percent;
                    message.parse_buffering (out percent);
                    buffering (percent < 100);
                    if (percent < 100) {
                        ran_dry ();
                    }
                    if (wants_playing) {
                        pipeline.set_state (percent < 100 ? Gst.State.PAUSED : Gst.State.PLAYING);
                    }
                    break;
                case Gst.MessageType.ASYNC_DONE:
                    if (resume_at > 0) {
                        var position = resume_at;
                        resume_at = 0;
                        seek (position);
                    }
                    break;
                case Gst.MessageType.STREAM_COLLECTION:
                    Gst.StreamCollection collection;
                    message.parse_stream_collection (out collection);
                    drop_silent_chain (collection);
                    break;
                case Gst.MessageType.EOS:
                    Idle.add (() => {
                        if (pipeline != null) {
                            next ();
                        }
                        return GLib.Source.REMOVE;
                    });
                    break;
                default:
                    break;
            }
            return true;
        }

        private void drop_silent_chain (Gst.StreamCollection collection) {
            if (silent_chain == null) {
                return;
            }
            for (uint i = 0; i < collection.get_size (); i++) {
                if (Gst.StreamType.AUDIO in collection.get_stream (i).get_stream_type ()) {
                    silent_chain = null;
                    return;
                }
            }
            foreach (unowned var element in silent_chain) {
                element.set_state (NULL);
                pipeline.remove (element);
            }
            silent_chain = null;
        }

        private void next () {
            if (index + 1 < videos.length) {
                index++;
                load.begin ();
            } else {
                stop ();
                leave ();
            }
        }

        private static string clock (int64 time) {
            var seconds = time / Gst.SECOND;
            return seconds >= 3600
                ? "%lld:%02lld:%02lld".printf (seconds / 3600, seconds / 60 % 60, seconds % 60)
                : "%lld:%02lld".printf (seconds / 60, seconds % 60);
        }

        private bool tick () {
            int64 position = 0;
            int64 length = 0;
            if (pipeline.query_duration (Gst.Format.TIME, out length) && length > 0) {
                duration = length;
            }
            if (pipeline.query_position (Gst.Format.TIME, out position)) {
                if (duration > 0) {
                    seek_bar.set_value ((double) position / duration);
                    position_label.label = "%s / %s".printf (clock (position), clock (duration));
                } else {
                    position_label.label = clock (position);
                }
            }
            if (playing) {
                if (watched_ticks % (RECORD_EVERY * 2) == 0) {
                    report ();
                }
                watched_ticks++;
            }
            return GLib.Source.CONTINUE;
        }

        private void report () {
            if (key != "" && index < videos.length) {
                source.watched (videos[index], watched_ticks / 2, key);
            }
        }

        public void toggle () {
            if (pipeline == null) {
                return;
            }
            wants_playing = !wants_playing;
            set_playing (wants_playing);
            pipeline.set_state (wants_playing ? Gst.State.PLAYING : Gst.State.PAUSED);
            play_button.icon_name = wants_playing ? "media-playback-pause-symbolic" : "media-playback-start-symbolic";
            play_button.tooltip_text = wants_playing ? _("Pause") : _("Play");
            show_hud ();
        }

        private void seek (int64 position) {
            if (pipeline != null) {
                pipeline.seek_simple (Gst.Format.TIME, Gst.SeekFlags.FLUSH | Gst.SeekFlags.KEY_UNIT, position);
            }
        }

        private void skip (int64 by) {
            int64 position = 0;
            if (seeking_allowed && pipeline != null && pipeline.query_position (Gst.Format.TIME, out position)) {
                var target = int64.max (0, position + by);
                seek (duration > 0 ? int64.min (target, duration) : target);
            }
        }
    }
}
