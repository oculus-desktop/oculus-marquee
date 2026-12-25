/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* The window and its pages, worked through their widgets. test-ui.py supplies the system's services; here are the
 * web servers, the video engine (a shell script), the dictation server and the sound devices. Nothing reaches the
 * network or a real microphone or speaker. */
using Marquee;

private Gtk.Application app;
private string root;
private Web web;

/* Waiting */

private delegate bool Condition ();

private void until (Condition condition, string what, uint seconds = 60) {
    var deadline = get_monotonic_time () + seconds * TimeSpan.SECOND;
    var context = MainContext.default ();
    while (!condition ()) {
        if (get_monotonic_time () > deadline) {
            // What was on screen, to tell why
            var windows = Gtk.Window.get_toplevels ();
            for (uint i = 0; i < windows.get_n_items (); i++) {
                var labels = all ((Gtk.Widget) windows.get_item (i));
                foreach (unowned var label in labels.data) {
                    if (label is Gtk.Label) {
                        printerr ("on screen%s: %s\n", label.get_mapped () ? "" : " (hidden)",
                                  ((Gtk.Label) label).get_text ());
                    }
                }
            }
            error ("Timed out waiting for %s", what);
        }
        if (!context.iteration (false)) {
            Thread.usleep (5000);
        }
    }
}

private void settle (uint milliseconds = 200) {
    var end = get_monotonic_time () + milliseconds * 1000;
    until (() => get_monotonic_time () >= end, "time to pass");
}

/* The fakes of test-ui.py */

private Variant bus_call (string method, Variant parameters) {
    try {
        var bus = Bus.get_sync (BusType.SESSION);
        return bus.call_sync ("com.oculusdesktop.MarqueeTest", "/test", "com.oculusdesktop.MarqueeTest", method,
                              parameters, null, NONE, 5000);
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private void fake (string name, string json) {
    bus_call ("Set", new Variant ("(ss)", name, json));
}

private string faked (string name) {
    string value;
    bus_call ("Get", new Variant ("(s)", name)).get ("(s)", out value);
    return value;
}

private void reset_system () {
    fake ("ratings", "{}");
    fake ("blocked", "[]");
    fake ("readable", "true");
    fake ("password_given", "true");
    fake ("authorizations", "[]");
    fake ("revoked", "[]");
    fake ("history", "[]");
    fake ("recorded", "[]");
    fake ("activity_works", "true");
}

/* Widgets */

private void collect (Gtk.Widget widget, GenericArray<Gtk.Widget> into) {
    into.add (widget);
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        collect (child, into);
    }
}

private GenericArray<Gtk.Widget> all (Gtk.Widget widget) {
    var found = new GenericArray<Gtk.Widget> ();
    collect (widget, found);
    return found;
}

/* Every one of a type that is on screen, so far as its own and its parents' visibility goes */
private GenericArray<Gtk.Widget> shown (Gtk.Widget under, Type type) {
    var found = new GenericArray<Gtk.Widget> ();
    var widgets = all (under);
    foreach (unowned var widget in widgets.data) {
        if (widget.get_type ().is_a (type) && widget.get_mapped ()) {
            found.add (widget);
        }
    }
    return found;
}

private T first<T> (Gtk.Widget under) {
    var widgets = all (under);
    foreach (unowned var widget in widgets.data) {
        if (widget.get_type ().is_a (typeof (T))) {
            return (T) widget;
        }
    }
    error ("No %s", typeof (T).name ());
}

private bool says (Gtk.Widget under, string text) {
    var widgets = shown (under, typeof (Gtk.Label));
    foreach (unowned var widget in widgets.data) {
        if (((Gtk.Label) widget).get_text ().contains (text)) {
            return true;
        }
    }
    return false;
}

/* The button that reads, or is named, @text */
private Gtk.Button? find_button (Gtk.Widget under, string text) {
    var widgets = shown (under, typeof (Gtk.Button));
    foreach (unowned var widget in widgets.data) {
        var button = (Gtk.Button) widget;
        if (button.label == text || (button.tooltip_text ?? "").has_prefix (text)) {
            return button;
        }
        var insides = all (button);
        foreach (unowned var inside in insides.data) {
            var label = inside as Gtk.Label;
            if (label != null && label.label == text) {
                return button;
            }
        }
    }
    return null;
}

private void press (Gtk.Widget under, string text) {
    Gtk.Button? button = null;
    until (() => (button = find_button (under, text)) != null, "button " + text);
    button.clicked ();
}

private Gtk.Button? first_named (Gtk.Widget under, string icon) {
    var widgets = all (under);
    foreach (unowned var widget in widgets.data) {
        var button = widget as Gtk.Button;
        if (button != null && button.icon_name == icon) {
            return button;
        }
    }
    return null;
}

/* Presses a key the way the widget's own key controller would see it */
private bool key (Gtk.Widget widget, uint keyval, Gdk.ModifierType state = 0) {
    var controllers = widget.observe_controllers ();
    for (uint i = 0; i < controllers.get_n_items (); i++) {
        var controller = controllers.get_item (i) as Gtk.EventControllerKey;
        if (controller != null && controller.propagation_phase == CAPTURE) {
            bool handled = false;
            Signal.emit_by_name (controller, "key-pressed", keyval, 0, state, out handled);
            if (handled) {
                return true;
            }
        }
    }
    return false;
}

/* The web: thumbnails, suggestions, media and the engine's releases */

private class Web {
    public Soup.Server server = new Soup.Server ("server-header", "test");
    public string url;
    public string next = "";
    public uint thumbnails = 0;
    public string agent = "";
    public string custom = "";

    public Web () throws Error {
        server.listen_local (0, IPV4_ONLY);
        url = "http://127.0.0.1:%d".printf (server.get_uris ().data.get_port ());
        var pixel = new uint8[] { 255, 0, 0, 255 };
        var picture = new Gdk.MemoryTexture (1, 1, R8G8B8A8, new Bytes (pixel), 4).save_to_png_bytes ();
        server.add_handler (null, (server, message, path, query) => {
            if (path.has_prefix ("/vi/")) {
                thumbnails++;
                message.set_response ("image/png", COPY, picture.get_data ());
            } else if (path == "/next" && next != "") {
                message.set_response ("application/json", COPY, next.data);
            } else if (path.has_prefix ("/media/")) {
                agent = message.get_request_headers ().get_one ("User-Agent") ?? "";
                custom = message.get_request_headers ().get_one ("X-Marquee") ?? custom;
                uint8[] data;
                try {
                    FileUtils.get_data (Path.build_filename (root, path.substring ("/media/".length)), out data);
                } catch (FileError e) {
                    message.set_status (404, null);
                    return;
                }
                message.set_response ("video/x-matroska", COPY, data);
            } else {
                message.set_status (404, null);
                return;
            }
            message.set_status (200, null);
        });
    }
}

/* Sound devices: the names the program asks for make these instead of the real ones */

public enum Microphone {
    SPEECH,
    QUIET,
    DEAD,
    BROKEN,
    MISSING
}

private static Microphone microphone = Microphone.SPEECH;

public class FakeMicrophone : Gst.Bin {
    construct {
        try {
            Gst.Element source;
            if (microphone == MISSING) {
                source = Gst.parse_bin_from_description ("filesrc location=/nonexistent/microphone", true);
            } else if (microphone == BROKEN) {
                source = Gst.parse_bin_from_description ("audiotestsrc is-live=true ! identity error-after=3", true);
            } else {
                var feed = (Gst.App.Src) Gst.ElementFactory.make ("appsrc", null);
                feed.caps = Gst.Caps.from_string ("audio/x-raw,format=F32LE,layout=interleaved,channels=1,rate=16000");
                feed.format = TIME;
                if (microphone != DEAD) {
                    // Half a second of the room, a second of speaking, then the room again
                    var samples = new float[microphone == SPEECH ? 16000 * 4 : 16000 * 6];
                    for (var i = 8000; microphone == SPEECH && i < 24000; i++) {
                        samples[i] = (i % 40 < 20) ? 0.3f : -0.3f;
                    }
                    unowned uint8[] bytes = (uint8[]) samples;
                    bytes.length = samples.length * (int) sizeof (float);
                    feed.push_buffer (new Gst.Buffer.wrapped (bytes.copy ()));
                }
                source = feed;
            }
            add (source);
            add_pad (new Gst.GhostPad ("src", source.get_static_pad ("src")));
        } catch (Error e) {
            error ("%s", e.message);
        }
    }

    static construct {
        set_static_metadata ("Fake microphone", "Source/Audio", "test", "test");
        add_pad_template (new Gst.PadTemplate ("src", SRC, ALWAYS, new Gst.Caps.any ()));
    }
}

/* The loudest sample the speaker was given since it was last cleared */
private static int loudest = 0;
private static int heard_buffers = 0;

public class FakeSpeaker : Gst.Bin {
    construct {
        var convert = Gst.ElementFactory.make ("audioconvert", null);
        var filter = Gst.ElementFactory.make ("capsfilter", null);
        filter.set ("caps", Gst.Caps.from_string ("audio/x-raw,format=S16LE"));
        var sink = Gst.ElementFactory.make ("fakesink", null);
        sink.set ("sync", true, "signal-handoffs", true);
        Signal.connect (sink, "handoff", (Callback) on_handoff, null);
        add_many (convert, filter, sink);
        convert.link_many (filter, sink);
        add_pad (new Gst.GhostPad ("sink", convert.get_static_pad ("sink")));
    }

    private static void on_handoff (Gst.Element sink, Gst.Buffer buffer, Gst.Pad pad) {
        Gst.MapInfo map;
        if (buffer.map (out map, READ)) {
            for (var i = 0; i + 1 < map.size; i += 2) {
                var value = ((int16) (map.data[i] | (map.data[i + 1] << 8))).abs ();
                AtomicInt.set (ref loudest, int.max (AtomicInt.get (ref loudest), value));
            }
            AtomicInt.inc (ref heard_buffers);
            buffer.unmap (map);
        }
    }

    static construct {
        set_static_metadata ("Fake speaker", "Sink/Audio", "test", "test");
        add_pad_template (new Gst.PadTemplate ("sink", SINK, ALWAYS, new Gst.Caps.any ()));
    }
}

/* The level of what reaches the speaker from now on */
private int level (string when) {
    var after = AtomicInt.get (ref heard_buffers) + 5;
    until (() => AtomicInt.get (ref heard_buffers) >= after, "sound " + when);
    AtomicInt.set (ref loudest, 0);
    after = AtomicInt.get (ref heard_buffers) + 5;
    until (() => AtomicInt.get (ref heard_buffers) >= after, "sound " + when);
    return AtomicInt.get (ref loudest);
}

private void make_media (string name, string description) {
    try {
        var pipeline = (Gst.Pipeline) Gst.parse_launch (
            description + " ! filesink location=" + Path.build_filename (root, name));
        pipeline.set_state (PLAYING);
        var message = pipeline.get_bus ().timed_pop_filtered (30 * Gst.SECOND, EOS | ERROR);
        assert_nonnull (message);
        assert_true (message.type == Gst.MessageType.EOS);
        pipeline.set_state (NULL);
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private const string PICTURE = "videotestsrc num-buffers=%d ! video/x-raw,format=I420,width=64,height=48,framerate=10/1";
private const string SOUND = "audiotestsrc num-buffers=%d samplesperbuffer=4800 ! audio/x-raw,rate=48000,channels=1";

private void make_all_media () {
    // Both in one file, a minute (so that a slow computer does not reach its end) and 1 second
    make_media ("long.mkv", "matroskamux name=m streamable=false " + PICTURE.printf (600) + " ! queue ! m. "
                + SOUND.printf (600) + " ! queue ! m. m.");
    make_media ("short.mkv", "matroskamux name=m " + PICTURE.printf (10) + " ! queue ! m. "
                + SOUND.printf (10) + " ! queue ! m. m.");
    make_media ("silent.mkv", PICTURE.printf (10) + " ! matroskamux");
    make_media ("sound.wav", SOUND.printf (600) + " ! wavenc");
}

/* The video engine: answers from files beside itself */

private const string ENGINE = """#!/bin/sh
dir=$(dirname "$0")
printf '%s\n' "$*" >> "$dir/log"
for last; do :; done
if [ -f "$dir/fail" ]; then echo 'ERROR: the engine is out of date' >&2; exit 1; fi
case "$last" in
    ytsearch*) cat "$dir/search" ;;
    :ytrec) cat "$dir/feed" ;;
    *watch?v=*) cat "$dir/video" ;;
    *) case "$*" in *' -J '*) cat "$dir/lookup" ;; *) cat "$dir/list" ;; esac ;;
esac
""";

private const string CHANNEL_ID = "UCLA_DiR1FfKNvjuUpBHmylQ";

private string entry (string id, string title, string extra = "") {
    return "{\"id\":\"%s\",\"title\":\"%s\",\"duration\":3725,\"channel\":\"NASA\",\"channel_id\":\"%s\"%s}\n"
        .printf (id, title, CHANNEL_ID, extra);
}

private string answer (string id, string title, string media, int age = 0) {
    return ("{\"id\":\"%s\",\"title\":\"%s\",\"channel\":\"NASA\",\"channel_id\":\"%s\",\"age_limit\":%d,"
            + "\"url\":\"%s/media/%s\",\"height\":720,"
            + "\"http_headers\":{\"User-Agent\":\"marquee-test\",\"X-Marquee\":\"yes\"}}")
        .printf (id, title, CHANNEL_ID, age, web.url, media);
}

/* One window with everything behind it */

private class World {
    public string directory;
    public AllowlistStore store;
    public YtDlpManager engine;
    public Account account;
    public ParentalControlService policy;
    public VoiceSearch voice;
    public MainWindow window;
    public string myna_socket;

    public World (bool with_myna = false) {
        try {
            directory = DirUtils.mkdtemp (Path.build_filename (scratch, "world-XXXXXX"));
            var tools = Path.build_filename (directory, "engine");
            DirUtils.create_with_parents (tools, 0700);
            foreach (unowned var name in new string[] { "yt-dlp", "deno" }) {
                var path = Path.build_filename (tools, name);
                FileUtils.set_contents (path, ENGINE);
                FileUtils.chmod (path, 0755);
                FileUtils.set_contents (path + ".json", "{\"version\":\"1\",\"checked\":%lld}"
                                        .printf (new DateTime.now_utc ().to_unix ()));
            }
            set_answer ("search", entry ("searchaaaaa", "Found one") + entry ("searchbbbbb", "Found two"));
            set_answer ("list", entry ("listaaaaaaa", "Listed one") + entry ("listbbbbbbb", "Listed two"));
            set_answer ("feed", entry ("feedaaaaaaa", "Fed one"));
            set_answer ("lookup", "{\"channel\":\"NASA\",\"channel_id\":\"%s\",\"title\":\"NASA\"}".printf (CHANNEL_ID));
            set_answer ("video", answer ("listaaaaaaa", "Listed one", "long.mkv"));
        } catch (Error e) {
            error ("%s", e.message);
        }
    }

    public void set_answer (string name, string text) {
        try {
            FileUtils.set_contents (Path.build_filename (directory, "engine", name), text);
        } catch (Error e) {
            error ("%s", e.message);
        }
    }

    public string log () {
        string text = "";
        try {
            FileUtils.get_contents (Path.build_filename (directory, "engine", "log"), out text);
        } catch (Error e) {
        }
        return text;
    }

    public void open () {
        store = new AllowlistStore (Path.build_filename (directory, "config"));
        engine = new YtDlpManager (Path.build_filename (directory, "engine"), Path.build_filename (directory, "cache"),
                                   "http://127.0.0.1:1");
        account = new Account (Path.build_filename (directory, "account"));
        engine.account = account;
        policy = new ParentalControlService (store, (uint32) Posix.getuid (), "com.oculusdesktop.Marquee");
        var loaded = false;
        policy.changed.connect (() => loaded = true);
        policy.start.begin ();
        until (() => loaded, "the parental controls");
        var activity = new ActivityClient ();
        myna_socket = Path.build_filename (directory, "myna.sock");
        voice = new VoiceSearch (new Myna (myna_socket));
        window = new MainWindow (app, store, engine, policy, activity, account,
                                 new Suggestions (engine, new Related (web.url + "/next"), activity), voice,
                                 new ThumbnailLoader (web.url + "/"));
        window.present ();
        settle ();
    }

    public void follow_nasa () {
        try {
            store = new AllowlistStore (Path.build_filename (directory, "config"));
            store.add (new Channel () { id = CHANNEL_ID, title = "NASA" });
        } catch (Error e) {
            error ("%s", e.message);
        }
    }

    public void wait_for (string text) {
        until (() => says (window, text), "“%s”".printf (text));
    }

    public Gtk.SearchEntry search_entry () {
        return first<Gtk.SearchEntry> (window);
    }

    public void search (string term) {
        search_entry ().text = term;
        search_entry ().activate ();
    }

    public void action (string name) {
        ((ActionGroup) window).activate_action (name, null);
    }

    public Adw.NavigationPage page () {
        return first<Adw.NavigationView> (window).visible_page;
    }

    public Gtk.FlowBox grid () {
        return first<Gtk.FlowBox> (window);
    }

    public void click_card (int index) {
        until (() => grid ().get_mapped () && grid ().get_child_at_index (index) != null, "a card");
        grid ().child_activated (grid ().get_child_at_index (index));
    }

    public void close () {
        voice.cancel ();
        if (page () != null && page ().tag != "browse") {
            first<Adw.NavigationView> (window).pop_to_tag ("browse");
        }
        settle (100);
        window.destroy ();
        settle (100);
    }
}

/* The question on screen */
private Granite.MessageDialog? find_dialog () {
    var windows = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < windows.get_n_items (); i++) {
        var dialog = windows.get_item (i) as Granite.MessageDialog;
        if (dialog != null && dialog.get_mapped ()) {
            return dialog;
        }
    }
    return null;
}

private Granite.MessageDialog dialog () {
    until (() => find_dialog () != null, "a dialog");
    return find_dialog ();
}

private void paste (string address) {
    var box = dialog ();
    var entry = first<Gtk.Entry> (box);
    var accept = box.get_widget_for_response (Gtk.ResponseType.ACCEPT);
    entry.text = "nonsense";
    assert_false (accept.sensitive);
    entry.text = address;
    assert_true (accept.sensitive);
    box.response (Gtk.ResponseType.ACCEPT);
}

/* Tests */

private void follow_and_unfollow () {
    reset_system ();
    var world = new World ();
    web.next = "";
    world.open ();
    // Nothing followed and nothing watched
    world.wait_for ("Follow Your First Channel");
    press (world.window, "Paste a Link");
    assert_true (dialog ().get_mapped ());
    dialog ().response (Gtk.ResponseType.CANCEL);
    until (() => find_dialog () == null, "the dialog to go");
    assert_cmpuint (world.store.length, CompareOperator.EQ, 0);

    world.action ("open-link");
    paste ("youtube.com/@NASA");
    until (() => find_dialog () != null && find_button (find_dialog (), "Follow") != null, "the confirmation");
    dialog ().response (Gtk.ResponseType.ACCEPT);
    until (() => world.store.length == 1, "the channel");
    assert_true (world.store.get_channel (0).id == CHANNEL_ID);
    world.wait_for ("Listed two");
    assert_cmpstr (world.window.title, CompareOperator.EQ, "NASA");
    assert_true (says (world.window, "1:02:05"));
    var picture = first<Gtk.Picture> (world.grid ());
    until (() => picture.paintable != null, "a thumbnail");
    assert_cmpuint (web.thumbnails, CompareOperator.GT, 0);

    // Following it again only says so
    world.action ("open-link");
    paste ("youtube.com/@NASA");
    until (() => find_dialog () != null && find_button (find_dialog (), "Follow") != null, "the confirmation");
    dialog ().response (Gtk.ResponseType.ACCEPT);
    world.wait_for ("already on the list");
    assert_cmpuint (world.store.length, CompareOperator.EQ, 1);

    press (world.window, "Unfollow");
    until (() => world.store.length == 0, "the channel to go");
    world.wait_for ("was removed");
    world.action ("undo");
    until (() => world.store.length == 1, "the channel back");
    world.wait_for ("Listed one");

    // A playlist, by its address
    world.set_answer ("lookup", "{\"title\":\"Planets\"}");
    world.action ("open-link");
    paste ("youtube.com/playlist?list=PL2aBZuCeDwlQ");
    until (() => find_dialog () != null && find_button (find_dialog (), "Follow") != null, "the confirmation");
    dialog ().response (Gtk.ResponseType.ACCEPT);
    until (() => world.store.length == 2, "the playlist");
    assert_true (world.store.get_channel (1).kind == ChannelKind.PLAYLIST);
    until (() => world.window.title == "Planets", "its title");

    // Its pills choose what the grid shows
    press (world.window, "NASA");
    until (() => world.window.title == "NASA", "the channel again");
    press (world.window, "Planets");
    until (() => world.window.title == "Planets", "the playlist again");

    // An address with nothing behind it
    world.set_answer ("lookup", "{}");
    world.action ("open-link");
    paste ("youtube.com/@nothing");
    world.wait_for ("No channel or playlist was found");
    assert_cmpuint (world.store.length, CompareOperator.EQ, 2);
    world.close ();
}

private void search_and_errors () {
    reset_system ();
    var world = new World ();
    web.next = "";
    world.follow_nasa ();
    world.set_answer ("fail", "");
    world.open ();
    world.wait_for ("Couldn’t Load Videos".replace ("’", "'"));
    assert_true (says (world.window, "the engine is out of date."));
    FileUtils.unlink (Path.build_filename (world.directory, "engine", "fail"));
    press (world.window, "Try Again");
    world.wait_for ("Listed one");

    world.search ("rockets");
    world.wait_for ("Results for “rockets”");
    assert_true (says (world.window, "Found two"));
    assert_cmpstr (world.window.title, CompareOperator.EQ, "rockets");
    assert_true (world.log ().contains ("ytsearch30:rockets"));
    // Already followed, so nothing to follow
    assert_null (find_button (world.window, "Follow Channel"));

    world.set_answer ("search", "");
    world.search ("nothing at all");
    world.wait_for ("Nothing was found that can be watched here.");

    world.set_answer ("search", "{\"id\":\"otheraaaaaa\",\"title\":\"Elsewhere\",\"channel\":\"ESA\","
                      + "\"channel_id\":\"UCabcdefghijklmnopqrstuv\"}\n");
    world.search ("esa");
    world.wait_for ("Elsewhere");
    press (world.window, "Follow Channel");
    until (() => world.store.length == 2, "the channel followed from a card");
    assert_cmpstr (world.store.get_channel (1).title, CompareOperator.EQ, "ESA");
    until (() => find_button (world.window, "Follow Channel") == null, "the button to go");

    // Updating the engine fails without a release server, says so, and asks YouTube again
    world.set_answer ("fail", "");
    world.search ("broken");
    world.wait_for ("Couldn't Load Videos");
    FileUtils.unlink (Path.build_filename (world.directory, "engine", "fail"));
    Test.expect_message ("marquee", LogLevelFlags.LEVEL_WARNING, "*Could not update*");
    Test.expect_message ("marquee", LogLevelFlags.LEVEL_WARNING, "*Could not update*");
    press (world.window, "Update Video Engine");
    world.wait_for ("Elsewhere");
    Test.assert_expected_messages ();

    // An empty channel offers to be removed
    world.set_answer ("list", "");
    var empty = new World ();
    empty.follow_nasa ();
    empty.set_answer ("list", "");
    empty.open ();
    empty.wait_for ("There is nothing here that can be watched.");
    press (empty.window, "Unfollow");
    until (() => empty.store.length == 0, "the channel to go");
    empty.close ();
    world.close ();
}

private void suggestions () {
    reset_system ();
    var world = new World ();
    web.next = "";
    try {
        world.account = new Account (Path.build_filename (world.directory, "account"));
        world.account.store (".youtube.com\tTRUE\t/\tTRUE\t0\tSAPISID\tx\n");
    } catch (Error e) {
        error ("%s", e.message);
    }
    world.open ();
    world.wait_for ("Fed one");
    assert_cmpstr (world.window.title, CompareOperator.EQ, "Suggested for You");
    assert_true (world.log ().contains (":ytrec"));

    world.set_answer ("feed", entry ("feedbbbbbbb", "Fed two"));
    press (world.window, "Refresh");
    world.wait_for ("Fed two");

    // Signed out, what was watched decides: up next, then searches
    string next;
    try {
        FileUtils.get_contents (Path.build_filename (Environment.get_variable ("MARQUEE_FIXTURES"), "next.json"),
                                out next);
    } catch (Error e) {
        error ("%s", e.message);
    }
    web.next = next;
    fake ("history", "[{\"url\":\"https://www.youtube.com/watch?v=watched0001\",\"title\":\"Saturn rings\","
          + "\"source\":\"NASA\",\"time\":1000}]");
    world.set_answer ("search", entry ("searchaaaaa", "Found one"));
    world.action ("sign-out");
    assert_false (world.account.signed_in);
    world.wait_for ("Found one");
    assert_true (world.log ().contains ("ytsearch10:NASA"));
    assert_true (world.log ().contains ("ytsearch10:Saturn rings"));
    // YouTube's "up next" for it comes in turn with the searches
    assert_true (says (world.window, "Let's Groove"));

    // Nothing to suggest, with something followed
    web.next = "";
    fake ("history", "[]");
    try {
        world.store.add (new Channel () { id = CHANNEL_ID, title = "NASA" });
    } catch (Error e) {
        error ("%s", e.message);
    }
    press (world.window, "For You");
    world.wait_for ("Found one");
    press (world.window, "Refresh");
    world.wait_for ("No Suggestions Yet");
    fake ("history", "[{\"url\":\"https://www.youtube.com/watch?v=watched0001\",\"title\":\"Saturn rings\","
          + "\"source\":\"NASA\",\"time\":1000}]");
    press (world.window, "Try Again");
    world.wait_for ("Found one");

    // Signing in is offered, and Google's page is what would open
    SignInView.start = "about:blank";
    world.action ("sign-in");
    until (() => world.page ().tag == "signin", "the sign-in page");
    assert_cmpstr (world.window.title, CompareOperator.EQ, "Sign In to YouTube");
    world.close ();
}

private void family_and_approval () {
    reset_system ();
    var world = new World ();
    web.next = "";
    world.follow_nasa ();
    world.open ();
    world.wait_for ("Listed one");

    fake ("password_given", "false");
    press (world.window, "Family Settings");
    settle (300);
    assert_cmpstr (world.page ().tag, CompareOperator.EQ, "browse");
    fake ("password_given", "true");
    press (world.window, "Family Settings");
    until (() => world.page ().tag == "family", "Family Settings");
    var family = world.page ();
    settle ();

    var watch = first<Gtk.DropDown> (family);
    watch.selected = 2;
    assert_true (world.store.parent_mode == Mode.APPROVED);
    until (() => world.policy.mode == Mode.APPROVED, "approved mode");
    var seek = first<Gtk.Switch> (family);
    seek.active = false;
    assert_false (world.store.allow_seek);
    var volume = first<Gtk.Scale> (family);
    volume.set_value (0.5);
    assert_cmpfloat (Math.fabs (world.store.max_volume - 0.5), CompareOperator.LT, 0.001);

    press (family, "Add a Channel or Playlist…");
    world.set_answer ("lookup", "{\"title\":\"Planets\"}");
    paste ("youtube.com/playlist?list=PL2aBZuCeDwlQ");
    until (() => find_dialog () != null && find_button (find_dialog (), "Approve") != null, "the confirmation");
    dialog ().response (Gtk.ResponseType.ACCEPT);
    until (() => world.store.length == 2, "the playlist approved");
    until (() => says (family, "Planets"), "its row");

    press (family, "Remove");
    until (() => world.store.length == 1, "a channel removed");
    until (() => says (world.window, "was removed"), "the offer to undo");
    world.action ("undo");
    until (() => world.store.length == 2, "the channel back");

    // Leaving gives the password back
    assert_cmpstr (faked ("revoked"), CompareOperator.EQ, "[]");
    first<Adw.NavigationView> (world.window).pop ();
    until (() => faked ("revoked").contains ("tmp1"), "the authorization to be dropped");

    // Approved mode hides searching, and a change needs a password each time
    assert_false (world.search_entry ().visible);
    assert_null (find_button (world.window, "For You"));
    fake ("revoked", "[]");
    fake ("password_given", "false");
    press (world.window, "Remove");
    settle (400);
    assert_cmpuint (world.store.length, CompareOperator.EQ, 2);
    fake ("password_given", "true");
    press (world.window, "Remove");
    until (() => world.store.length == 1, "the removal");
    until (() => faked ("revoked").contains ("tmp1"), "the authorization to be dropped");
    press (world.window, "Remove");
    until (() => world.store.length == 0, "the last removal");
    world.wait_for ("Nothing to Watch Yet");
    press (world.window, "Add a Channel");
    assert_true (dialog ().get_mapped ());

    // Blocking closes the question and covers the window
    fake ("blocked", "[\"app/com.oculusdesktop.Marquee/x86_64/stable\"]");
    world.wait_for ("Marquee Is Turned Off");
    assert_null (find_dialog ());
    fake ("blocked", "[]");
    world.wait_for ("Nothing to Watch Yet");
    world.policy.set_screen_locked (true);
    world.wait_for ("Screen Locked");
    world.policy.set_screen_locked (false);
    world.wait_for ("Nothing to Watch Yet");
    var now = new DateTime.now_local ();
    var passed = now.get_hour () > 1 ? "[0, 1]" : "[86398, 86399]";
    fake ("schedule", passed);
    world.wait_for ("Screen Time Is Over");
    fake ("schedule", "null");
    world.wait_for ("Nothing to Watch Yet");
    world.close ();
}

private void rules_apply_to_videos () {
    reset_system ();
    fake ("ratings", "{\"violence-realistic\":\"moderate\"}");
    var world = new World ();
    web.next = "";
    world.follow_nasa ();
    world.set_answer ("list", entry ("listaaaaaaa", "Listed one")
                      + entry ("liveaaaaaaa", "Broadcasting", ",\"live_status\":\"is_live\""));
    world.set_answer ("video", answer ("listaaaaaaa", "Listed one", "long.mkv", 18));
    world.open ();
    world.wait_for ("Listed one");
    assert_false (says (world.window, "Broadcasting"));
    assert_true (world.log ().contains ("YouTube-Restrict:Strict"));

    // What YouTube says about the video is checked before it plays
    world.click_card (0);
    world.wait_for ("This video isn't allowed on this account.");
    assert_cmpstr (world.page ().tag, CompareOperator.EQ, "player");

    // A change of rules ends what was playing
    fake ("ratings", "{}");
    until (() => world.page ().tag == "browse", "the player to close");
    world.close ();
}

private void watching () {
    reset_system ();
    var world = new World ();
    web.next = "";
    world.follow_nasa ();
    try {
        new Account (Path.build_filename (world.directory, "account"))
            .store (".youtube.com\tTRUE\t/\tTRUE\t0\tSAPISID\tx\n");
    } catch (Error e) {
        error ("%s", e.message);
    }
    world.open ();
    press (world.window, "NASA");
    world.wait_for ("Listed one");
    web.agent = "";
    web.custom = "";
    world.click_card (0);
    until (() => find_button (world.window, "Pause") != null, "playback");
    assert_cmpstr (world.window.title, CompareOperator.EQ, "Listed one");
    // The media is asked for with the headers its address came with
    until (() => web.agent != "", "a request for the media");
    assert_cmpstr (web.agent, CompareOperator.EQ, "marquee-test");
    assert_cmpstr (web.custom, CompareOperator.EQ, "yes");
    until (() => world.log ().contains ("--mark-watched"), "YouTube to be told");
    until (() => faked ("recorded").contains ("\"verb\": \"watched\""), "the history");
    assert_true (faked ("recorded").contains ("listaaaaaaa"));
    first<Adw.NavigationView> (world.window).pop ();
    until (() => world.page ().tag == "browse", "the list again");

    // A link to a video, typed into the search box
    world.search ("https://youtu.be/listaaaaaaa");
    until (() => world.page ().tag == "player" && find_button (world.window, "Pause") != null, "playback");
    assert_cmpstr (world.search_entry ().text, CompareOperator.EQ, "");
    world.policy.set_screen_locked (true);
    world.wait_for ("Screen Locked");
    assert_cmpstr (world.page ().tag, CompareOperator.EQ, "browse");
    world.policy.set_screen_locked (false);
    world.close ();
}

private void history_page () {
    reset_system ();
    var world = new World ();
    web.next = "";
    world.follow_nasa ();
    world.open ();
    world.action ("history");
    until (() => world.page ().tag == "history", "History");
    world.wait_for ("Nothing Watched Yet");
    first<Adw.NavigationView> (world.window).pop ();
    settle (800);

    fake ("history", "[{\"url\":\"https://www.youtube.com/watch?v=listaaaaaaa\",\"title\":\"Seen before\","
          + "\"source\":\"NASA\",\"time\":1700000000},"
          + "{\"url\":\"https://example.com/\",\"title\":\"\",\"source\":\"\",\"time\":1700000000}]");
    press (world.window, "History");
    world.wait_for ("Seen before");
    assert_true (says (world.window, "NASA · "));
    assert_true (says (world.window, "https://example.com/"));
    var list = first<Gtk.ListBox> (world.page ());
    // An address that is not YouTube's plays nothing
    list.row_activated (list.get_row_at_index (1));
    assert_cmpstr (world.page ().tag, CompareOperator.EQ, "history");
    list.row_activated (list.get_row_at_index (0));
    until (() => world.page ().tag == "player", "the player");
    until (() => find_button (world.window, "Pause") != null, "playback");
    first<Adw.NavigationView> (world.window).pop_to_tag ("browse");
    settle (800);

    fake ("activity_works", "false");
    world.action ("history");
    until (() => world.page ().tag == "history", "History");
    world.wait_for ("History Isn't Available");
    world.close ();
}

/* The dictation server: answers a finished recording with @reply */
private Soup.Server dictation (string path, string reply) {
    var server = new Soup.Server ("server-header", "test");
    server.add_websocket_handler ("/", null, null, (server, message, at, connection) => {
        connection.ref ();
        connection.send_text ("{\"type\": \"session.created\"}");
        connection.message.connect ((type, data) => {
            if (type == Soup.WebsocketDataType.TEXT && ((string) data.get_data ()).contains ("session.finish")) {
                connection.send_text (reply);
            }
        });
    });
    try {
        server.listen (new UnixSocketAddress (path), 0);
    } catch (Error e) {
        error ("%s", e.message);
    }
    return server;
}

private void voice_search () {
    reset_system ();
    var world = new World ();
    web.next = "";
    world.follow_nasa ();
    world.open ();
    world.wait_for ("Listed one");

    // Dictation is off
    press (world.window, "Search by voice");
    world.wait_for ("Turn on dictation");

    var server = dictation (world.myna_socket,
                            "{\"event\":\"transcription.done\",\"data\":{\"text\":\" [noise] Red planets. \"}}");
    microphone = SPEECH;
    world.action ("voice-search");
    assert_true (world.voice.state == VoiceSearch.State.LISTENING);
    assert_cmpstr (world.search_entry ().placeholder_text, CompareOperator.EQ, "Speak Now");
    world.wait_for ("Results for “Red planets”");
    assert_cmpstr (world.search_entry ().text, CompareOperator.EQ, "Red planets");
    assert_cmpstr (world.search_entry ().placeholder_text, CompareOperator.EQ, "Search Videos or Paste a Link");

    // Escape gives up
    microphone = DEAD;
    world.action ("voice-search");
    assert_true (world.voice.state == VoiceSearch.State.LISTENING);
    assert_true (key (world.window, Gdk.Key.Escape));
    assert_true (world.voice.state == VoiceSearch.State.IDLE);
    assert_false (key (world.window, Gdk.Key.Escape));

    // Nobody speaks, no sound comes, the device fails in the middle, and there is no device
    var said = "";
    world.voice.message.connect ((text) => said = text);
    microphone = QUIET;
    world.voice.toggle ();
    until (() => said == "Nothing was heard", "silence to be noticed");
    said = "";
    microphone = DEAD;
    world.voice.toggle ();
    until (() => said == "No sound is coming from the microphone", "a dead microphone to be noticed");
    said = "";
    microphone = BROKEN;
    Test.expect_message ("marquee", LogLevelFlags.LEVEL_WARNING, "*Could not record*");
    world.voice.toggle ();
    until (() => said == "The microphone could not be used", "the failure");
    Test.assert_expected_messages ();
    said = "";
    microphone = MISSING;
    world.voice.toggle ();
    until (() => said == "The microphone could not be used", "the missing device");
    assert_true (world.voice.state == VoiceSearch.State.IDLE);
    server.disconnect ();
    FileUtils.unlink (world.myna_socket);

    // The recogniser fails, then hears only noise
    microphone = SPEECH;
    server = dictation (world.myna_socket, "{\"event\":\"transcription.error\",\"data\":{\"code\":\"busy\"}}");
    said = "";
    Test.expect_message ("marquee", LogLevelFlags.LEVEL_WARNING, "*busy*");
    world.voice.toggle ();
    until (() => said == "What you said could not be recognised", "the recogniser's failure");
    Test.assert_expected_messages ();
    server.disconnect ();
    FileUtils.unlink (world.myna_socket);
    server = dictation (world.myna_socket, "{\"event\":\"transcription.done\",\"data\":{\"text\":\"(cough)\"}}");
    said = "";
    world.voice.toggle ();
    until (() => said == "Nothing was heard", "noise to be dropped");
    server.disconnect ();
    world.close ();
}

/* A source for the player on its own */
private class FakeSource : Object, VideoSource {
    public string uri = "";
    public string audio = "";
    public int[] heights = {};
    public Error? refuse = null;
    public Error? no_update = null;
    public bool hang = false;
    public int[] caps = {};
    public uint updates = 0;
    public string[] records = {};

    public async Streams streams (Video video, Cancellable cancellable, int cap) throws Error {
        caps += cap;
        Idle.add (streams.callback);
        yield;
        while (hang && !cancellable.is_cancelled ()) {
            Timeout.add (20, streams.callback);
            yield;
        }
        cancellable.set_error_if_cancelled ();
        if (refuse != null) {
            throw refuse.copy ();
        }
        var result = new Streams () { video = video, video_uri = uri, audio_uri = audio, height = 720 };
        result.heights = heights;
        return result;
    }

    public async void update_engine (Cancellable cancellable) throws Error {
        updates++;
        Idle.add (update_engine.callback);
        yield;
        if (no_update != null) {
            throw no_update.copy ();
        }
        refuse = null;
    }

    public void watched (Video video, uint seconds, string key) {
        records += "%s %u %s".printf (video.id, seconds, key);
    }
}

private string clock_shown (Gtk.Widget player) {
    var widgets = shown (player, typeof (Gtk.Label));
    foreach (unowned var widget in widgets.data) {
        if (widget.has_css_class ("numeric")) {
            return ((Gtk.Label) widget).label;
        }
    }
    return "";
}

/* The seconds the player says it is at */
private int position (Gtk.Widget player) {
    var parts = clock_shown (player).split (" ")[0].split (":");
    return parts.length == 2 ? int.parse (parts[0]) * 60 + int.parse (parts[1]) : 0;
}

private GenericArray<Video> videos (string[] titles) {
    var list = new GenericArray<Video> ();
    foreach (unowned var title in titles) {
        list.add (new Video () { id = title, title = title });
    }
    return list;
}

private void player () {
    var source = new FakeSource ();
    source.uri = File.new_for_path (Path.build_filename (root, "long.mkv")).get_uri ();
    var view = new VideoPlayerView (source);
    var window = new Gtk.Window () { child = view, default_width = 900, default_height = 500, application = app };
    window.present ();
    var left = 0;
    view.leave.connect (() => left++);
    var title = "";
    view.titled.connect ((text) => title = text);

    view.play (videos ({ "first", "second" }), 0);
    until (() => clock_shown (view).has_suffix ("/ 1:00"), "playback with its length");
    assert_cmpstr (title, CompareOperator.EQ, "first");
    assert_cmpint (level ("at first"), CompareOperator.GT, 1000);

    // Muting and the loudest volume allowed
    view.mute (true);
    assert_cmpint (level ("muted"), CompareOperator.EQ, 0);
    view.mute (false);
    var loud = level ("unmuted");
    view.max_volume = 0.25;
    var quieter = level ("turned down");
    assert_cmpint (quieter, CompareOperator.GT, 0);
    assert_true (quieter < loud / 2);

    // Keys: pause, skip, play
    assert_true (key (view, Gdk.Key.space));
    until (() => find_button (view, "Play") != null, "the Play button");
    assert_false (key (view, Gdk.Key.space, Gdk.ModifierType.CONTROL_MASK));
    assert_false (key (view, Gdk.Key.z));
    var paused_at = position (view);
    assert_true (key (view, Gdk.Key.Right));
    until (() => position (view) >= paused_at + 8, "the skip forward");
    assert_true (key (view, Gdk.Key.Left));
    until (() => position (view) <= paused_at + 2, "the skip back");

    // With skipping not allowed, nothing moves
    view.allow_seek = false;
    assert_false (find_button (view, "Forward 10 seconds").sensitive);
    var before = clock_shown (view);
    key (view, Gdk.Key.Right);
    settle (900);
    assert_true (clock_shown (view) == before);
    view.allow_seek = true;
    Gtk.Scale? seek = null;
    var widgets = shown (view, typeof (Gtk.Scale));
    foreach (unowned var widget in widgets.data) {
        if (widget.hexpand) {
            seek = (Gtk.Scale) widget;
        }
    }
    var handled = false;
    Signal.emit_by_name (seek, "change-value", Gtk.ScrollType.JUMP, 0.8, out handled);
    until (() => clock_shown (view).has_prefix ("0:4"), "the seek");
    assert_true (key (view, Gdk.Key.k));
    until (() => find_button (view, "Pause") != null, "the Pause button");

    // Asking for fullscreen. There is no window manager to grant it here, so Escape has nothing to leave.
    assert_false (key (view, Gdk.Key.Escape));
    assert_nonnull (find_button (view, "Fullscreen"));
    assert_null (first_named (view, "view-restore-symbolic"));
    assert_true (key (view, Gdk.Key.f));
    assert_nonnull (first_named (view, "view-restore-symbolic"));

    // Stopping records what was watched and leaves fullscreen
    view.stop ();
    assert_cmpint (source.records.length, CompareOperator.GT, 0);
    assert_true (source.records[source.records.length - 1].has_prefix ("first "));
    assert_true (!key (view, Gdk.Key.space) || find_button (view, "Play") == null);

    // The list is played to its end, and no further
    source.uri = File.new_for_path (Path.build_filename (root, "short.mkv")).get_uri ();
    source.records = {};
    left = 0;
    view.play (videos ({ "first", "second" }), 0);
    until (() => left == 1, "the end of the list");
    assert_cmpstr (title, CompareOperator.EQ, "second");
    assert_true (source.records[0].has_prefix ("first "));
    assert_true (source.records[source.records.length - 1].has_prefix ("second "));

    // Picture and sound apart, and a video without sound
    source.audio = File.new_for_path (Path.build_filename (root, "sound.wav")).get_uri ();
    source.uri = File.new_for_path (Path.build_filename (root, "silent.mkv")).get_uri ();
    view.max_volume = 1.0;
    view.play (videos ({ "apart" }), 0);
    until (() => clock_shown (view).contains ("/"), "playback");
    assert_cmpint (level ("apart"), CompareOperator.GT, 0);
    view.stop ();
    source.audio = "";
    left = 0;
    view.play (videos ({ "silent" }), 0);
    until (() => left == 1, "a silent video to finish");

    // Another size: the same video again, as the same viewing
    source.uri = File.new_for_path (Path.build_filename (root, "long.mkv")).get_uri ();
    source.heights = { 1080, 720, 360 };
    source.records = {};
    source.caps = {};
    view.play (videos ({ "sized" }), 0);
    until (() => clock_shown (view).has_suffix ("/ 1:00"), "playback");
    var menu = first<Gtk.MenuButton> (view);
    assert_true (menu.visible);
    assert_cmpstr (menu.label, CompareOperator.EQ, "720p");
    menu.popover.popup ();
    settle ();
    Gtk.CheckButton? choice = null;
    var entries = all (menu.popover);
    foreach (unowned var widget in entries.data) {
        var button = widget as Gtk.CheckButton;
        if (button != null && button.label == "360p") {
            choice = button;
        }
    }
    choice.active = true;
    until (() => source.caps.length == 2, "the video to be asked for again");
    assert_cmpint (source.caps[1], CompareOperator.EQ, 360);
    until (() => find_button (view, "Pause") != null, "playback");
    settle (700);
    view.stop ();
    var key_of = source.records[0].split (" ")[2];
    assert_true (source.records[source.records.length - 1].has_suffix (key_of));

    // A refusal says why; updating the engine, then trying again
    source.refuse = new IOError.FAILED ("Not today");
    view.play (videos ({ "refused" }), 0);
    until (() => says (view, "Not today."), "the refusal");
    source.no_update = new IOError.FAILED ("No newer engine");
    press (view, "Update Video Engine");
    until (() => says (view, "No newer engine."), "the failed update");
    source.no_update = null;
    press (view, "Update Video Engine");
    until (() => clock_shown (view).contains ("/"), "playback after the update");
    assert_cmpuint (source.updates, CompareOperator.EQ, 2);
    view.stop ();

    // A stream that cannot be read
    source.uri = web.url + "/media/missing.mkv";
    Test.expect_message ("marquee", LogLevelFlags.LEVEL_WARNING, "*Playback:*");
    view.play (videos ({ "missing" }), 0);
    until (() => says (view, "This Video Can't Be Played"), "the error");
    Test.assert_expected_messages ();
    left = 0;
    press (view, "Back");
    assert_cmpint (left, CompareOperator.EQ, 1);
    source.uri = File.new_for_path (Path.build_filename (root, "long.mkv")).get_uri ();
    press (view, "Try Again");
    until (() => clock_shown (view).contains ("/"), "playback on trying again");
    view.stop ();

    // Cancelling while waiting, and a list with nothing at that place
    source.hang = true;
    view.play (videos ({ "slow" }), 0);
    until (() => says (view, "Getting the video…"), "the wait");
    left = 0;
    press (view, "Cancel");
    assert_cmpint (left, CompareOperator.EQ, 1);
    view.stop ();
    source.hang = false;
    view.play (videos ({}), 0);
    assert_cmpint (left, CompareOperator.EQ, 2);
    window.destroy ();
}

private void sign_in () {
    try {
        var account = new Account (Path.build_filename (scratch, "account"));
        SignInView.start = "about:blank";
        var view = new SignInView (account);
        var window = new Gtk.Window () { child = new Adw.NavigationView (), application = app };
        ((Adw.NavigationView) window.child).push (view);
        window.present ();
        var done = 0;
        view.done.connect (() => done++);
        var page = first<WebKit.WebView> (view);
        var jar = page.network_session.get_cookie_manager ();
        var added = 0;
        foreach (unowned var spec in new string[] { "SID .youtube.com", "SAPISID .google.com",
                                                    "other .example.com" }) {
            var parts = spec.split (" ");
            var cookie = new Soup.Cookie (parts[0], "secret", parts[1], "/", -1);
            cookie.set_secure (true);
            jar.add_cookie.begin (cookie, null, (obj, res) => added++);
        }
        until (() => added == 3, "the cookies");

        // A page elsewhere is not shown, so signing in is not mistaken
        page.load_html ("<p>elsewhere</p>", "https://example.com/");
        settle (1000);
        assert_cmpint (done, CompareOperator.EQ, 0);
        assert_false (account.signed_in);

        // Back on YouTube: the cookies of YouTube and Google are kept, and no others
        page.load_html ("<p>signed in</p>", "https://www.youtube.com/");
        until (() => done == 1, "the sign-in to be kept", 30);
        string kept;
        FileUtils.get_contents (account.cookie_file, out kept);
        assert_true (kept.contains ("SAPISID\tsecret"));
        assert_true (kept.contains (".youtube.com"));
        assert_false (kept.contains ("example"));
        window.destroy ();
    } catch (Error e) {
        error ("%s", e.message);
    }
}

public static int main (string[] args) {
    Intl.setlocale (LocaleCategory.ALL, "C.UTF-8");
    Test.init (ref args);
    Gst.init (ref args);
    if (!Gtk.init_check ()) {
        return 77;
    }
    foreach (unowned var name in new string[] { "gtk4paintablesink", "uridecodebin3", "matroskamux", "wavenc" }) {
        if (Gst.ElementFactory.find (name) == null) {
            error ("GStreamer's %s is needed: see .github/test-deps.txt", name);
        }
    }
    // Libraries warn about what a virtual display lacks; the program's own warnings are expected one by one
    Log.set_always_fatal (LogLevelFlags.LEVEL_CRITICAL);
    Gst.Element.register (null, "autoaudiosrc", Gst.Rank.PRIMARY, typeof (FakeMicrophone));
    Gst.Element.register (null, "autoaudiosink", Gst.Rank.PRIMARY, typeof (FakeSpeaker));
    Granite.init ();
    app = new Gtk.Application ("com.oculusdesktop.MarqueeUiTest", ApplicationFlags.NON_UNIQUE);
    try {
        app.register ();
        root = DirUtils.make_tmp ("marquee-media-XXXXXX");
        web = new Web ();
    } catch (Error e) {
        error ("%s", e.message);
    }
    make_all_media ();

    var folders = new TestSuite ("ui");
    folders.add (new TestCase ("player", scratch_up, player, scratch_down));
    folders.add (new TestCase ("window-follow", scratch_up, follow_and_unfollow, scratch_down));
    folders.add (new TestCase ("window-search", scratch_up, search_and_errors, scratch_down));
    folders.add (new TestCase ("window-suggestions", scratch_up, suggestions, scratch_down));
    folders.add (new TestCase ("window-family", scratch_up, family_and_approval, scratch_down));
    folders.add (new TestCase ("window-rules", scratch_up, rules_apply_to_videos, scratch_down));
    folders.add (new TestCase ("window-watching", scratch_up, watching, scratch_down));
    folders.add (new TestCase ("window-history", scratch_up, history_page, scratch_down));
    folders.add (new TestCase ("window-voice", scratch_up, voice_search, scratch_down));
    folders.add (new TestCase ("sign-in", scratch_up, sign_in, scratch_down));
    TestSuite.get_root ().add_suite ((owned) folders);
    var result = Test.run ();
    remove_tree (root);
    return result;
}
