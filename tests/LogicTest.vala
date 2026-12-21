/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

using Marquee;

private void links () {
    var video = Link.parse ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123&t=4");
    assert (video.kind == LinkKind.VIDEO && video.url == "https://www.youtube.com/watch?v=dQw4w9WgXcQ");
    assert (Link.parse ("youtu.be/dQw4w9WgXcQ").url == video.url);
    assert (Link.parse ("  http://m.youtube.com/shorts/dQw4w9WgXcQ ").url == video.url);

    var handle = Link.parse ("https://youtube.com/@NASA/featured");
    assert (handle.kind == LinkKind.CHANNEL && handle.url == "https://www.youtube.com/@NASA/videos");
    var channel = Link.parse ("https://www.youtube.com/channel/UCLA_DiR1FfKNvjuUpBHmylQ");
    assert (channel.id == "UCLA_DiR1FfKNvjuUpBHmylQ");
    var playlist = Link.parse ("https://www.youtube.com/playlist?list=PL2aBZuCeDwlQ");
    assert (playlist.kind == LinkKind.PLAYLIST && playlist.id == "PL2aBZuCeDwlQ");

    string[] refused = {
        "", "cats", "https://example.com/watch?v=dQw4w9WgXcQ", "https://youtube.com.example.com/@a",
        "https://www.youtube.com@evil.example/watch?v=dQw4w9WgXcQ", "https://user@www.youtube.com/@a",
        "ftp://www.youtube.com/@a", "https://www.youtube.com:8080/@a", "https://www.youtube.com/watch?v=short",
        "https://www.youtube.com/redirect?q=https://example.com", "file:///etc/passwd", "--exec=rm",
        "https://www.youtube.com/watch?v=dQw4w9WgXcQ --exec"
    };
    foreach (unowned var address in refused) {
        assert (Link.parse (address) == null);
    }
}

private void rules () {
    assert (Policy.from_rating ("violence-cartoon", Policy.MILD) == Mode.APPROVED);
    assert (Policy.from_rating ("language-profanity", Policy.NONE) == Mode.APPROVED);
    assert (Policy.from_rating ("sex-themes", Policy.MODERATE) == Mode.RESTRICTED);
    assert (Policy.from_rating ("money-gambling", Policy.NONE) == Mode.RESTRICTED);
    assert (Policy.from_rating ("violence-realistic", Policy.INTENSE) == Mode.OPEN);
    assert (Policy.from_rating ("violence-realistic", Policy.UNKNOWN) == Mode.OPEN);
    assert (Policy.from_web_filter (false, false, false) == Mode.OPEN);
    assert (Policy.from_web_filter (false, false, true) == Mode.RESTRICTED);
    assert (Policy.from_web_filter (true, true, false) == Mode.APPROVED);
    assert (Mode.RESTRICTED.strictest (Mode.OPEN) == Mode.RESTRICTED);

    uint until;
    assert (!Policy.in_window (100, 200, 50, out until) && until == 50);
    assert (Policy.in_window (100, 200, 150, out until) && until == 50);
    assert (!Policy.in_window (100, 200, 200, out until) && until == 86400 - 100);

    var video = new Video () { id = "dQw4w9WgXcQ" };
    assert (Policy.video_allowed (Mode.RESTRICTED, video, false));
    assert (!Policy.video_allowed (Mode.APPROVED, video, false));
    assert (Policy.video_allowed (Mode.APPROVED, video, true));
    video.age_limit = 18;
    assert (Policy.video_allowed (Mode.OPEN, video, false));
    assert (!Policy.video_allowed (Mode.RESTRICTED, video, true));
    video.age_limit = 0;
    video.is_live = true;
    assert (!Policy.video_allowed (Mode.APPROVED, video, true));
    video.is_live = false;
    video.is_short = true;
    assert (!Policy.video_allowed (Mode.RESTRICTED, video, true));
}

private void channel_list () {
    try {
        var directory = DirUtils.make_tmp ("marquee-XXXXXX");
        var path = Path.build_filename (directory, "approved_channels.json");
        var store = new AllowlistStore (directory);
        assert (store.length == 0 && store.allow_seek && store.parent_mode == Mode.OPEN);
        assert (store.add (new Channel () { id = "UCLA_DiR1FfKNvjuUpBHmylQ", title = "NASA \"TV\"" }));
        assert (!store.add (new Channel () { id = "UCLA_DiR1FfKNvjuUpBHmylQ", title = "again" }));
        store.add (new Channel () { kind = ChannelKind.PLAYLIST, id = "PL2aBZuCeDwlQ", title = "Planets" });
        store.set_family (Mode.APPROVED, false, 0.5);
        store.remember_rating (Mode.RESTRICTED);

        var again = new AllowlistStore (directory);
        assert (again.length == 2 && again.get_channel (0).title == "NASA \"TV\"");
        assert (again.contains (ChannelKind.PLAYLIST, "PL2aBZuCeDwlQ"));
        assert (!again.contains (ChannelKind.CHANNEL, "PL2aBZuCeDwlQ"));
        assert (again.parent_mode == Mode.APPROVED && !again.allow_seek && again.max_volume == 0.5);
        assert (again.rating_mode == Mode.RESTRICTED);
        again.remove (ChannelKind.PLAYLIST, "PL2aBZuCeDwlQ");
        assert (new AllowlistStore (directory).length == 1);

        // A file from a newer release is read but not overwritten
        var newer = "{\"version\": 9, \"channels\": [{\"kind\": \"channel\", \"id\": \"UCabc\", \"title\": \"x\"}]}";
        FileUtils.set_contents (path, newer);
        var read_only = new AllowlistStore (directory);
        assert (read_only.length == 1);
        try {
            read_only.add (new Channel () { id = "UCdef", title = "y" });
            assert_not_reached ();
        } catch (Error e) {
        }
        string kept;
        FileUtils.get_contents (path, out kept);
        assert (kept == newer);

        // A broken file is set aside
        FileUtils.set_contents (path, "{ nonsense");
        Test.expect_message ("marquee", LogLevelFlags.LEVEL_WARNING, "*set aside*");
        assert (new AllowlistStore (directory).length == 0);
        Test.assert_expected_messages ();
        assert (FileUtils.test (path + ".bad", FileTest.EXISTS));
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private void answers () {
    try {
        var hash = string.nfill (64, 'a');
        var other = string.nfill (64, 'b');
        var list = "%s  yt-dlp\n%s  yt-dlp_linux\n".printf (other, hash);
        assert (YtDlpManager.checksum_for (list, "yt-dlp_linux") == hash);
        assert (YtDlpManager.checksum_for (list, "missing") == "");
        assert (YtDlpManager.checksum_for (hash.up () + "  target/release/deno.zip\n", "deno.zip") == hash);

        var entries = YtDlpManager.parse_entries (
            "{\"id\":\"dQw4w9WgXcQ\",\"title\":\"One\",\"duration\":61.0,\"channel_id\":\"UCabc\",\"channel\":\"C\"}\n"
            + "{\"id\":\"aaaaaaaaaaa\",\"title\":\"Short\",\"url\":\"https://www.youtube.com/shorts/aaaaaaaaaaa\"}\n"
            + "{\"id\":\"bbbbbbbbbbb\",\"title\":\"Now\",\"live_status\":\"is_live\",\"duration\":null}\n"
            + "{\"id\":\"UCabcdefghijklmnopqrstuv\",\"title\":\"A channel\"}\n"
            + "{\"id\":\"ccccccccccc\",\"title\":\"[Private video]\"}\n"
        );
        assert (entries.length == 3);
        assert (entries[0].duration == 61 && entries[0].channel == "C" && !entries[0].is_short);
        assert (entries[1].is_short && entries[2].is_live);

        var split = YtDlpManager.parse_streams (
            "{\"id\":\"dQw4w9WgXcQ\",\"title\":\"One\",\"width\":1920,\"height\":1080,\"age_limit\":0,"
            + "\"requested_formats\":["
            + "{\"url\":\"https://v.example/1\",\"vcodec\":\"avc1\",\"http_headers\":{\"User-Agent\":\"a\"}},"
            + "{\"url\":\"https://a.example/2\",\"vcodec\":\"none\",\"http_headers\":{\"Accept\":\"*/*\"}}]}"
        );
        assert (split.video_uri == "https://v.example/1" && split.audio_uri == "https://a.example/2");
        assert (split.video_headers["User-Agent"] == "a" && split.audio_headers["Accept"] == "*/*");
        assert (!split.video.is_short);

        var single = YtDlpManager.parse_streams (
            "{\"id\":\"dQw4w9WgXcQ\",\"title\":\"One\",\"url\":\"https://v.example/3\",\"width\":608,"
            + "\"height\":1080,\"duration\":30}"
        );
        assert (single.video_uri == "https://v.example/3" && single.audio_uri == "" && single.video.is_short);

        // The sizes a video comes in are the segmented ones, tallest first; the picture's own height is kept
        var sized = YtDlpManager.parse_streams (
            "{\"id\":\"dQw4w9WgXcQ\",\"title\":\"One\",\"formats\":["
            + "{\"vcodec\":\"avc1\",\"protocol\":\"m3u8_native\",\"height\":720},"
            + "{\"vcodec\":\"vp09\",\"protocol\":\"m3u8_native\",\"height\":1440},"
            + "{\"vcodec\":\"avc1\",\"protocol\":\"m3u8_native\",\"height\":720},"
            + "{\"vcodec\":\"vp09\",\"protocol\":\"m3u8_native\",\"height\":2160},"
            + "{\"vcodec\":\"avc1\",\"protocol\":\"https\",\"height\":1080},"
            + "{\"vcodec\":\"none\",\"protocol\":\"m3u8_native\"},"
            + "{\"vcodec\":\"avc1\",\"protocol\":\"m3u8_native\",\"height\":360}],"
            + "\"requested_formats\":[{\"url\":\"https://v.example/1\",\"vcodec\":\"avc1\",\"height\":720},"
            + "{\"url\":\"https://a.example/2\",\"vcodec\":\"none\"}]}"
        );
        assert (sized.height == 720 && sized.heights.length == 3);
        assert (sized.heights[0] == 1440 && sized.heights[1] == 720 && sized.heights[2] == 360);

        try {
            YtDlpManager.parse_streams ("{\"id\":\"dQw4w9WgXcQ\",\"url\":\"file:///etc/passwd\"}");
            assert_not_reached ();
        } catch (EngineError e) {
        }

        var playlist = YtDlpManager.parse_channel ("{\"title\":\"Planets\"}",
                                                   Link.parse ("youtube.com/playlist?list=PL2aBZuCeDwlQ"));
        assert (playlist.kind == ChannelKind.PLAYLIST && playlist.title == "Planets");
        var channel = YtDlpManager.parse_channel (
            "{\"title\":\"NASA - Videos\",\"channel\":\"NASA\",\"channel_id\":\"UCLA_DiR1FfKNvjuUpBHmylQ\"}",
            Link.parse ("youtube.com/@NASA")
        );
        assert (channel.title == "NASA" && channel.id == "UCLA_DiR1FfKNvjuUpBHmylQ");
    } catch (Error e) {
        error ("%s", e.message);
    }
}

void quality () {
    // Auto: all the way up where VP9 is decoded in hardware, 1080p where it is not, a step down per stall
    assert (Quality.auto_cap (true, 0) == 1440 && Quality.auto_cap (false, 0) == 1080);
    assert (Quality.auto_cap (true, 1) == 1080 && Quality.auto_cap (true, 2) == 720);
    assert (Quality.auto_cap (false, 2) == 480 && Quality.auto_cap (true, 99) == 360);
    // The format is the tallest picture up to the size; the plain streams never go past 1080p
    assert (Quality.format (1440).has_prefix ("bv*[height<=1440][protocol^=m3u8]"));
    assert (Quality.format (1440).contains ("/bv*[height<=1080][ext=mp4]"));
    assert (Quality.format (720).contains ("/bv*[height<=720][ext=mp4]"));
    assert (Quality.order (720) == "res:720,vcodec:h264,acodec:m4a");
    assert (Quality.order (99999) == "res:1440,vcodec:h264,acodec:m4a");
    int[] none = {};
    var list = Quality.with_height (Quality.with_height (Quality.with_height (none, 720), 1440), 360);
    assert (list.length == 3 && list[0] == 1440 && list[2] == 360);
    assert (Quality.with_height (list, 720).length == 3);
}

private Watched seen (string id, string title, string source, int64 time) {
    return new Watched () { url = "https://www.youtube.com/watch?v=" + id, title = title, source = source, time = time };
}

private Video clip (string id) {
    return new Video () { id = id, title = id };
}

private void suggestions () {
    // A title becomes a few words to search for
    assert (Recommender.search_term ("Earth, Wind & Fire - Let's Groove (Official HD Video) [4K]")
            == "Earth Wind Fire Let's Groove");
    assert (Recommender.search_term ("a b c d e f g h") == "a b c d e f g");
    assert (Recommender.search_term ("(only brackets)") == "");

    var now = 100 * 24 * 60 * 60;
    var day = 24 * 60 * 60;
    var history = new GenericArray<Watched> ();
    history.add (seen ("aaaaaaaaaaa", "First", "A", now));
    history.add (seen ("bbbbbbbbbbb", "Second", "B", now - 1));
    history.add (seen ("aaaaaaaaaaa", "First again", "A", now - 2));
    history.add (new Watched () { url = "https://example.com/page", title = "https://example.com/page", source = "", time = now });
    for (var i = 0; i < 5; i++) {
        history.add (seen ("ccccccccccc", "Old one", "C", now - 30 * day));
    }

    // Recent first, each once, and only videos
    var recent = Recommender.recent_videos (history, 5);
    assert (recent.length == 3 && recent[0] == "aaaaaaaaaaa" && recent[1] == "bbbbbbbbbbb" && recent[2] == "ccccccccccc");
    assert (Recommender.recent_videos (history, 1).length == 1);

    // Two views today outweigh five a month ago, and a week halves a view
    var top = Recommender.top_channels (history, now, 3);
    assert (top.length == 3 && top[0] == "A" && top[1] == "B" && top[2] == "C");
    assert (Recommender.top_channels (history, now, 1).length == 1);
    assert (Recommender.top_channels (new GenericArray<Watched> (), now, 3).length == 0);

    // Terms skip the addresses that stood in for titles
    var terms = Recommender.recent_terms (history, 5);
    assert (terms.length == 4 && terms[0] == "First" && !("https example com page" in terms));

    // Lists in turn, no repeats, nothing already watched, no more than asked
    var one = new GenericArray<Video> ();
    one.add (clip ("aaaaaaaaaaa"));
    one.add (clip ("ddddddddddd"));
    one.add (clip ("eeeeeeeeeee"));
    var two = new GenericArray<Video> ();
    two.add (clip ("ddddddddddd"));
    two.add (clip ("fffffffffff"));
    two.add (clip ("ggggggggggg"));
    var lists = new GenericArray<GenericArray<Video>> ();
    lists.add (one);
    lists.add (two);
    var merged = Recommender.merge (lists, history);
    // aaaaaaaaaaa was watched
    assert (merged.length == 4);
    assert (merged[0].id == "ddddddddddd" && merged[1].id == "fffffffffff" && merged[2].id == "eeeeeeeeeee"
            && merged[3].id == "ggggggggggg");
    assert (Recommender.merge (lists, history, 2).length == 2);
}

private void up_next () throws Error {
    var path = Path.build_filename (Environment.get_variable ("MARQUEE_FIXTURES") ?? "fixtures", "next.json");
    string text;
    FileUtils.get_contents (path, out text);
    var videos = Related.parse (text);
    // Three videos; the marker for more is not one
    assert (videos.length == 3);
    assert (videos[0].id == "XcKCFH5MF5c" && videos[0].title.has_prefix ("Cozy Christmas"));
    assert (videos[0].duration == 3 * 3600 + 6 * 60 + 50 && !videos[0].is_live);
    assert (videos[1].id == "Lrle0x_DHBM" && videos[1].channel == "Earth Wind & Fire");
    assert (videos[1].channel_id == "UCztiH7D-fHwsMyUF8r15vsQ" && videos[1].duration == 236);

    var live = """{"contents":{"twoColumnWatchNextResults":{"secondaryResults":{"secondaryResults":{"results":["""
               + """{"lockupViewModel":{"contentType":"LOCKUP_CONTENT_TYPE_VIDEO","contentId":"aaaaaaaaaaa","""
               + """"contentImage":{"thumbnailViewModel":{"overlays":[{"thumbnailBottomOverlayViewModel":{"badges":["""
               + """{"thumbnailBadgeViewModel":{"text":"LIVE","badgeStyle":"THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE"}}]}}]}},"""
               + """"metadata":{"lockupMetadataViewModel":{"title":{"content":"Live thing"}}}}},"""
               + """{"lockupViewModel":{"contentType":"LOCKUP_CONTENT_TYPE_PLAYLIST","contentId":"PLxxxxxxxxxx"}},"""
               + """{"lockupViewModel":{"contentType":"LOCKUP_CONTENT_TYPE_VIDEO","contentId":"short","""
               + """"metadata":{"lockupMetadataViewModel":{"title":{"content":"Not an ID"}}}}}]}}}}}""";
    var found = Related.parse (live);
    assert (found.length == 1 && found[0].is_live && found[0].title == "Live thing");

    // Answers that aren't what was expected are errors, not empty lists
    try {
        Related.parse ("{}");
        assert_not_reached ();
    } catch (IOError e) {
    }
    try {
        Related.parse ("not json");
        assert_not_reached ();
    } catch (Error e) {
    }
    assert (Related.seconds_of ("1:03:03") == 3783 && Related.seconds_of ("LIVE") == 0 && Related.seconds_of ("") == 0);
}

private void account () throws Error {
    assert (Account.trusted_host ("accounts.google.com") && Account.trusted_host ("www.youtube.com"));
    assert (Account.trusted_host ("accounts.google.co.uk") && Account.trusted_host ("lh3.googleusercontent.com"));
    assert (!Account.trusted_host ("evil.example") && !Account.trusted_host ("notgoogle.com"));
    assert (!Account.trusted_host ("google.com.evil.example") && !Account.trusted_host ("youtube.com.evil.org"));
    assert (Account.wanted_domain (".youtube.com") && Account.wanted_domain (".google.com"));
    assert (!Account.wanted_domain (".example.com"));
    assert (Account.has_login ({ "NID", "SAPISID" }) && !Account.has_login ({ "NID", "CONSENT" }));

    assert (Account.cookie_line (".youtube.com", "/", true, true, 1893456000, "SID", "abc")
            == "#HttpOnly_.youtube.com\tTRUE\t/\tTRUE\t1893456000\tSID\tabc\n");
    assert (Account.cookie_line ("www.youtube.com", "/", false, false, 0, "A", "b")
            == "www.youtube.com\tFALSE\t/\tFALSE\t0\tA\tb\n");
    // A value that would start another line is refused
    assert (Account.cookie_line (".youtube.com", "/", true, false, 0, "A", "b\n.evil.example\tTRUE") == "");

    var directory = Path.build_filename (DirUtils.make_tmp ("marquee-XXXXXX"), "account");
    var account = new Account (directory);
    var changes = 0;
    account.changed.connect (() => changes++);
    assert (!account.signed_in);
    account.store ("x\n");
    assert (account.signed_in && changes == 1);
    Posix.Stat info;
    Posix.stat (account.cookie_file, out info);
    assert ((info.st_mode & 0777) == 0600);
    string kept;
    FileUtils.get_contents (account.cookie_file, out kept);
    assert (kept == "# Netscape HTTP Cookie File\nx\n");
    account.sign_out ();
    assert (!account.signed_in && changes == 2);
    account.sign_out ();
    assert (changes == 2);
}

/* Samples of a steady level: a square wave is as loud as its amplitude */
private float[] sound (double level, int milliseconds) {
    var samples = new float[Speech.RATE * milliseconds / 1000];
    for (var i = 0; i < samples.length; i++) {
        samples[i] = (float) (i % 2 == 0 ? level : -level);
    }
    return samples;
}

private void end_of_speech () {
    // Silence only is given up on after five seconds
    var endpoint = new Speech.Endpoint ();
    assert (endpoint.feed (sound (0.001, 4900)) == LISTENING);
    assert (endpoint.feed (sound (0.001, 200)) == NOTHING);

    // Speech is over after a pause, not during a short one
    endpoint = new Speech.Endpoint ();
    assert (endpoint.feed (sound (0.001, 500)) == LISTENING);
    assert (endpoint.feed (sound (0.1, 800)) == LISTENING);
    assert (endpoint.feed (sound (0.001, 600)) == LISTENING);
    assert (endpoint.feed (sound (0.1, 800)) == LISTENING);
    assert (endpoint.feed (sound (0.001, 1100)) == LISTENING);
    assert (endpoint.feed (sound (0.001, 200)) == FINISHED);

    // A click is not speech
    endpoint = new Speech.Endpoint ();
    endpoint.feed (sound (0.001, 500));
    endpoint.feed (sound (0.5, 30));
    assert (endpoint.feed (sound (0.001, 5000)) == NOTHING);

    // A steady noise is the room, not speech
    endpoint = new Speech.Endpoint ();
    assert (endpoint.feed (sound (0.015, 5100)) == NOTHING);

    // Someone already talking when it starts, and someone who never stops
    endpoint = new Speech.Endpoint ();
    assert (endpoint.feed (sound (0.2, 14900)) == LISTENING);
    assert (endpoint.feed (sound (0.2, 200)) == FINISHED);
}

private void transcripts () {
    assert (Speech.clean (" Minecraft building tips.") == "Minecraft building tips");
    assert (Speech.clean (" [BLANK_AUDIO]") == "");
    assert (Speech.clean (" (upbeat music) volcanoes *cough*\n for  kids! ♪") == "volcanoes for kids");
    assert (Speech.clean (" \"Why is the sky blue?\"") == "Why is the sky blue?");
    assert (Speech.clean (" ...") == "");
    assert (Speech.language ("de_DE.UTF-8") == "de");
    assert (Speech.language ("en_US") == "en");
    assert (Speech.language ("C") == "auto");
    assert (Speech.language ("POSIX") == "auto");
}

public static int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/links", links);
    Test.add_func ("/rules", rules);
    Test.add_func ("/channel-list", channel_list);
    Test.add_func ("/engine-answers", answers);
    Test.add_func ("/quality", quality);
    Test.add_func ("/end-of-speech", end_of_speech);
    Test.add_func ("/transcripts", transcripts);
    Test.add_func ("/suggestions", suggestions);
    Test.add_func ("/up-next", () => {
        try {
            up_next ();
        } catch (Error e) {
            error ("%s", e.message);
        }
    });
    Test.add_func ("/account", () => {
        try {
            account ();
        } catch (Error e) {
            error ("%s", e.message);
        }
    });
    return Test.run ();
}
