/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

using Marquee;

private void links () {
    var video = Link.parse ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123&t=4");
    assert_true (video.kind == LinkKind.VIDEO);
    assert_cmpstr (video.url, CompareOperator.EQ, "https://www.youtube.com/watch?v=dQw4w9WgXcQ");
    assert_true (Link.parse ("youtu.be/dQw4w9WgXcQ").url == video.url);
    assert_true (Link.parse ("  http://m.youtube.com/shorts/dQw4w9WgXcQ ").url == video.url);

    var handle = Link.parse ("https://youtube.com/@NASA/featured");
    assert_true (handle.kind == LinkKind.CHANNEL);
    assert_cmpstr (handle.url, CompareOperator.EQ, "https://www.youtube.com/@NASA/videos");
    var channel = Link.parse ("https://www.youtube.com/channel/UCLA_DiR1FfKNvjuUpBHmylQ");
    assert_cmpstr (channel.id, CompareOperator.EQ, "UCLA_DiR1FfKNvjuUpBHmylQ");
    var playlist = Link.parse ("https://www.youtube.com/playlist?list=PL2aBZuCeDwlQ");
    assert_true (playlist.kind == LinkKind.PLAYLIST);
    assert_cmpstr (playlist.id, CompareOperator.EQ, "PL2aBZuCeDwlQ");

    string[] refused = {
        "", "cats", "https://example.com/watch?v=dQw4w9WgXcQ", "https://youtube.com.example.com/@a",
        "https://www.youtube.com@evil.example/watch?v=dQw4w9WgXcQ", "https://user@www.youtube.com/@a",
        "ftp://www.youtube.com/@a", "https://www.youtube.com:8080/@a", "https://www.youtube.com/watch?v=short",
        "https://www.youtube.com/redirect?q=https://example.com", "file:///etc/passwd", "--exec=rm",
        "https://www.youtube.com/watch?v=dQw4w9WgXcQ --exec"
    };
    foreach (unowned var address in refused) {
        assert_null (Link.parse (address));
    }
}

private void rules () {
    assert_true (Policy.from_rating ("violence-cartoon", Policy.MILD) == Mode.APPROVED);
    assert_true (Policy.from_rating ("language-profanity", Policy.NONE) == Mode.APPROVED);
    assert_true (Policy.from_rating ("sex-themes", Policy.MODERATE) == Mode.RESTRICTED);
    assert_true (Policy.from_rating ("money-gambling", Policy.NONE) == Mode.RESTRICTED);
    assert_true (Policy.from_rating ("violence-realistic", Policy.INTENSE) == Mode.OPEN);
    assert_true (Policy.from_rating ("violence-realistic", Policy.UNKNOWN) == Mode.OPEN);
    assert_true (Policy.from_web_filter (false, false, false) == Mode.OPEN);
    assert_true (Policy.from_web_filter (false, false, true) == Mode.RESTRICTED);
    assert_true (Policy.from_web_filter (true, true, false) == Mode.APPROVED);
    assert_true (Mode.RESTRICTED.strictest (Mode.OPEN) == Mode.RESTRICTED);

    uint until;
    assert_false (Policy.in_window (100, 200, 50, out until));
    assert_cmpuint (until, CompareOperator.EQ, 50);
    assert_true (Policy.in_window (100, 200, 150, out until));
    assert_cmpuint (until, CompareOperator.EQ, 50);
    assert_false (Policy.in_window (100, 200, 200, out until));
    assert_true (until == 86400 - 100);

    var video = new Video () { id = "dQw4w9WgXcQ" };
    assert_true (Policy.video_allowed (Mode.RESTRICTED, video, false));
    assert_false (Policy.video_allowed (Mode.APPROVED, video, false));
    assert_true (Policy.video_allowed (Mode.APPROVED, video, true));
    video.age_limit = 18;
    assert_true (Policy.video_allowed (Mode.OPEN, video, false));
    assert_false (Policy.video_allowed (Mode.RESTRICTED, video, true));
    video.age_limit = 0;
    video.is_live = true;
    assert_false (Policy.video_allowed (Mode.APPROVED, video, true));
    video.is_live = false;
    video.is_short = true;
    assert_false (Policy.video_allowed (Mode.RESTRICTED, video, true));
}

private void channel_list () {
    try {
        var directory = scratch;
        var path = Path.build_filename (directory, "approved_channels.json");
        var store = new AllowlistStore (directory);
        assert_cmpuint (store.length, CompareOperator.EQ, 0);
        assert_true (store.allow_seek);
        assert_true (store.parent_mode == Mode.OPEN);
        assert_true (store.add (new Channel () { id = "UCLA_DiR1FfKNvjuUpBHmylQ", title = "NASA \"TV\"" }));
        assert_false (store.add (new Channel () { id = "UCLA_DiR1FfKNvjuUpBHmylQ", title = "again" }));
        store.add (new Channel () { kind = ChannelKind.PLAYLIST, id = "PL2aBZuCeDwlQ", title = "Planets" });
        store.set_family (Mode.APPROVED, false, 0.5);
        store.remember_rating (Mode.RESTRICTED);

        var again = new AllowlistStore (directory);
        assert_cmpuint (again.length, CompareOperator.EQ, 2);
        assert_cmpstr (again.get_channel (0).title, CompareOperator.EQ, "NASA \"TV\"");
        assert_true (again.contains (ChannelKind.PLAYLIST, "PL2aBZuCeDwlQ"));
        assert_false (again.contains (ChannelKind.CHANNEL, "PL2aBZuCeDwlQ"));
        assert_true (again.parent_mode == Mode.APPROVED);
        assert_false (again.allow_seek);
        assert_cmpfloat (again.max_volume, CompareOperator.EQ, 0.5);
        assert_true (again.rating_mode == Mode.RESTRICTED);
        again.remove (ChannelKind.PLAYLIST, "PL2aBZuCeDwlQ");
        assert_cmpuint (new AllowlistStore (directory).length, CompareOperator.EQ, 1);

        // A file from a newer release is read but not overwritten
        var newer = "{\"version\": 9, \"channels\": [{\"kind\": \"channel\", \"id\": \"UCabc\", \"title\": \"x\"}]}";
        FileUtils.set_contents (path, newer);
        var read_only = new AllowlistStore (directory);
        assert_cmpuint (read_only.length, CompareOperator.EQ, 1);
        try {
            read_only.add (new Channel () { id = "UCdef", title = "y" });
            assert_not_reached ();
        } catch (Error e) {
        }
        string kept;
        FileUtils.get_contents (path, out kept);
        assert_true (kept == newer);

        // A broken file is set aside
        FileUtils.set_contents (path, "{ nonsense");
        Test.expect_message ("marquee", LogLevelFlags.LEVEL_WARNING, "*set aside*");
        assert_cmpuint (new AllowlistStore (directory).length, CompareOperator.EQ, 0);
        Test.assert_expected_messages ();
        assert_true (FileUtils.test (path + ".bad", FileTest.EXISTS));
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private void answers () {
    try {
        var hash = string.nfill (64, 'a');
        var other = string.nfill (64, 'b');
        var list = "%s  yt-dlp\n%s  yt-dlp_linux\n".printf (other, hash);
        assert_true (YtDlpManager.checksum_for (list, "yt-dlp_linux") == hash);
        assert_cmpstr (YtDlpManager.checksum_for (list, "missing"), CompareOperator.EQ, "");
        assert_true (YtDlpManager.checksum_for (hash.up () + "  target/release/deno.zip\n", "deno.zip") == hash);

        var entries = YtDlpManager.parse_entries (
            "{\"id\":\"dQw4w9WgXcQ\",\"title\":\"One\",\"duration\":61.0,\"channel_id\":\"UCabc\",\"channel\":\"C\"}\n"
            + "{\"id\":\"aaaaaaaaaaa\",\"title\":\"Short\",\"url\":\"https://www.youtube.com/shorts/aaaaaaaaaaa\"}\n"
            + "{\"id\":\"bbbbbbbbbbb\",\"title\":\"Now\",\"live_status\":\"is_live\",\"duration\":null}\n"
            + "{\"id\":\"UCabcdefghijklmnopqrstuv\",\"title\":\"A channel\"}\n"
            + "{\"id\":\"ccccccccccc\",\"title\":\"[Private video]\"}\n"
        );
        assert_cmpint (entries.length, CompareOperator.EQ, 3);
        assert_cmpuint (entries[0].duration, CompareOperator.EQ, 61);
        assert_cmpstr (entries[0].channel, CompareOperator.EQ, "C");
        assert_false (entries[0].is_short);
        assert_true (entries[1].is_short);
        assert_true (entries[2].is_live);

        var split = YtDlpManager.parse_streams (
            "{\"id\":\"dQw4w9WgXcQ\",\"title\":\"One\",\"width\":1920,\"height\":1080,\"age_limit\":0,"
            + "\"requested_formats\":["
            + "{\"url\":\"https://v.example/1\",\"vcodec\":\"avc1\",\"http_headers\":{\"User-Agent\":\"a\"}},"
            + "{\"url\":\"https://a.example/2\",\"vcodec\":\"none\",\"http_headers\":{\"Accept\":\"*/*\"}}]}"
        );
        assert_cmpstr (split.video_uri, CompareOperator.EQ, "https://v.example/1");
        assert_cmpstr (split.audio_uri, CompareOperator.EQ, "https://a.example/2");
        assert_cmpstr (split.video_headers["User-Agent"], CompareOperator.EQ, "a");
        assert_cmpstr (split.audio_headers["Accept"], CompareOperator.EQ, "*/*");
        assert_false (split.video.is_short);

        var single = YtDlpManager.parse_streams (
            "{\"id\":\"dQw4w9WgXcQ\",\"title\":\"One\",\"url\":\"https://v.example/3\",\"width\":608,"
            + "\"height\":1080,\"duration\":30}"
        );
        assert_cmpstr (single.video_uri, CompareOperator.EQ, "https://v.example/3");
        assert_cmpstr (single.audio_uri, CompareOperator.EQ, "");
        assert_true (single.video.is_short);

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
        assert_cmpint (sized.height, CompareOperator.EQ, 720);
        assert_cmpint (sized.heights.length, CompareOperator.EQ, 3);
        assert_cmpint (sized.heights[0], CompareOperator.EQ, 1440);
        assert_cmpint (sized.heights[1], CompareOperator.EQ, 720);
        assert_cmpint (sized.heights[2], CompareOperator.EQ, 360);

        try {
            YtDlpManager.parse_streams ("{\"id\":\"dQw4w9WgXcQ\",\"url\":\"file:///etc/passwd\"}");
            assert_not_reached ();
        } catch (EngineError e) {
        }

        var playlist = YtDlpManager.parse_channel ("{\"title\":\"Planets\"}",
                                                   Link.parse ("youtube.com/playlist?list=PL2aBZuCeDwlQ"));
        assert_true (playlist.kind == ChannelKind.PLAYLIST);
        assert_cmpstr (playlist.title, CompareOperator.EQ, "Planets");
        var channel = YtDlpManager.parse_channel (
            "{\"title\":\"NASA - Videos\",\"channel\":\"NASA\",\"channel_id\":\"UCLA_DiR1FfKNvjuUpBHmylQ\"}",
            Link.parse ("youtube.com/@NASA")
        );
        assert_cmpstr (channel.title, CompareOperator.EQ, "NASA");
        assert_cmpstr (channel.id, CompareOperator.EQ, "UCLA_DiR1FfKNvjuUpBHmylQ");
    } catch (Error e) {
        error ("%s", e.message);
    }
}

void quality () {
    // Auto: all the way up where VP9 is decoded in hardware, 1080p where it is not, a step down per stall
    assert_cmpint (Quality.auto_cap (true, 0), CompareOperator.EQ, 1440);
    assert_cmpint (Quality.auto_cap (false, 0), CompareOperator.EQ, 1080);
    assert_cmpint (Quality.auto_cap (true, 1), CompareOperator.EQ, 1080);
    assert_cmpint (Quality.auto_cap (true, 2), CompareOperator.EQ, 720);
    assert_cmpint (Quality.auto_cap (false, 2), CompareOperator.EQ, 480);
    assert_cmpint (Quality.auto_cap (true, 99), CompareOperator.EQ, 360);
    // The format is the tallest picture up to the size; the plain streams never go past 1080p
    assert_true (Quality.format (1440).has_prefix ("bv*[height<=1440][protocol^=m3u8]"));
    assert_true (Quality.format (1440).contains ("/bv*[height<=1080][ext=mp4]"));
    assert_true (Quality.format (720).contains ("/bv*[height<=720][ext=mp4]"));
    assert_cmpstr (Quality.order (720), CompareOperator.EQ, "res:720,vcodec:h264,acodec:m4a");
    assert_cmpstr (Quality.order (99999), CompareOperator.EQ, "res:1440,vcodec:h264,acodec:m4a");
    int[] none = {};
    var list = Quality.with_height (Quality.with_height (Quality.with_height (none, 720), 1440), 360);
    assert_cmpint (list.length, CompareOperator.EQ, 3);
    assert_cmpint (list[0], CompareOperator.EQ, 1440);
    assert_cmpint (list[2], CompareOperator.EQ, 360);
    assert_cmpint (Quality.with_height (list, 720).length, CompareOperator.EQ, 3);
}

private Watched seen (string id, string title, string source, int64 time) {
    return new Watched () { url = "https://www.youtube.com/watch?v=" + id, title = title, source = source, time = time };
}

private Video clip (string id) {
    return new Video () { id = id, title = id };
}

private void suggestions () {
    // A title becomes a few words to search for
    assert_cmpstr (Recommender.search_term ("Earth, Wind & Fire - Let's Groove (Official HD Video) [4K]"), CompareOperator.EQ, "Earth Wind Fire Let's Groove");
    assert_cmpstr (Recommender.search_term ("a b c d e f g h"), CompareOperator.EQ, "a b c d e f g");
    assert_cmpstr (Recommender.search_term ("(only brackets)"), CompareOperator.EQ, "");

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
    assert_cmpint (recent.length, CompareOperator.EQ, 3);
    assert_cmpstr (recent[0], CompareOperator.EQ, "aaaaaaaaaaa");
    assert_cmpstr (recent[1], CompareOperator.EQ, "bbbbbbbbbbb");
    assert_cmpstr (recent[2], CompareOperator.EQ, "ccccccccccc");
    assert_cmpint (Recommender.recent_videos (history, 1).length, CompareOperator.EQ, 1);

    // Two views today outweigh five a month ago, and a week halves a view
    var top = Recommender.top_channels (history, now, 3);
    assert_cmpint (top.length, CompareOperator.EQ, 3);
    assert_cmpstr (top[0], CompareOperator.EQ, "A");
    assert_cmpstr (top[1], CompareOperator.EQ, "B");
    assert_cmpstr (top[2], CompareOperator.EQ, "C");
    assert_cmpint (Recommender.top_channels (history, now, 1).length, CompareOperator.EQ, 1);
    assert_cmpint (Recommender.top_channels (new GenericArray<Watched> (), now, 3).length, CompareOperator.EQ, 0);

    // Terms skip the addresses that stood in for titles
    var terms = Recommender.recent_terms (history, 5);
    assert_cmpint (terms.length, CompareOperator.EQ, 4);
    assert_cmpstr (terms[0], CompareOperator.EQ, "First");
    assert_true (!("https example com page" in terms));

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
    assert_cmpint (merged.length, CompareOperator.EQ, 4);
    assert_cmpstr (merged[0].id, CompareOperator.EQ, "ddddddddddd");
    assert_cmpstr (merged[1].id, CompareOperator.EQ, "fffffffffff");
    assert_cmpstr (merged[2].id, CompareOperator.EQ, "eeeeeeeeeee");
    assert_cmpstr (merged[3].id, CompareOperator.EQ, "ggggggggggg");
    assert_cmpint (Recommender.merge (lists, history, 2).length, CompareOperator.EQ, 2);
}

private void up_next () throws Error {
    var path = Path.build_filename (Environment.get_variable ("MARQUEE_FIXTURES") ?? "fixtures", "next.json");
    string text;
    FileUtils.get_contents (path, out text);
    var videos = Related.parse (text);
    // Three videos; the marker for more is not one
    assert_cmpint (videos.length, CompareOperator.EQ, 3);
    assert_cmpstr (videos[0].id, CompareOperator.EQ, "XcKCFH5MF5c");
    assert_true (videos[0].title.has_prefix ("Cozy Christmas"));
    assert_true (videos[0].duration == 3 * 3600 + 6 * 60 + 50);
    assert_false (videos[0].is_live);
    assert_cmpstr (videos[1].id, CompareOperator.EQ, "Lrle0x_DHBM");
    assert_cmpstr (videos[1].channel, CompareOperator.EQ, "Earth Wind & Fire");
    assert_cmpstr (videos[1].channel_id, CompareOperator.EQ, "UCztiH7D-fHwsMyUF8r15vsQ");
    assert_cmpuint (videos[1].duration, CompareOperator.EQ, 236);

    var live = """{"contents":{"twoColumnWatchNextResults":{"secondaryResults":{"secondaryResults":{"results":["""
               + """{"lockupViewModel":{"contentType":"LOCKUP_CONTENT_TYPE_VIDEO","contentId":"aaaaaaaaaaa","""
               + """"contentImage":{"thumbnailViewModel":{"overlays":[{"thumbnailBottomOverlayViewModel":{"badges":["""
               + """{"thumbnailBadgeViewModel":{"text":"LIVE","badgeStyle":"THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE"}}]}}]}},"""
               + """"metadata":{"lockupMetadataViewModel":{"title":{"content":"Live thing"}}}}},"""
               + """{"lockupViewModel":{"contentType":"LOCKUP_CONTENT_TYPE_PLAYLIST","contentId":"PLxxxxxxxxxx"}},"""
               + """{"lockupViewModel":{"contentType":"LOCKUP_CONTENT_TYPE_VIDEO","contentId":"short","""
               + """"metadata":{"lockupMetadataViewModel":{"title":{"content":"Not an ID"}}}}}]}}}}}""";
    var found = Related.parse (live);
    assert_cmpint (found.length, CompareOperator.EQ, 1);
    assert_true (found[0].is_live);
    assert_cmpstr (found[0].title, CompareOperator.EQ, "Live thing");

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
    assert_cmpuint (Related.seconds_of ("1:03:03"), CompareOperator.EQ, 3783);
    assert_cmpuint (Related.seconds_of ("LIVE"), CompareOperator.EQ, 0);
    assert_cmpuint (Related.seconds_of (""), CompareOperator.EQ, 0);
}

private void account () throws Error {
    assert_true (Account.trusted_host ("accounts.google.com"));
    assert_true (Account.trusted_host ("www.youtube.com"));
    assert_true (Account.trusted_host ("accounts.google.co.uk"));
    assert_true (Account.trusted_host ("lh3.googleusercontent.com"));
    assert_false (Account.trusted_host ("evil.example"));
    assert_false (Account.trusted_host ("notgoogle.com"));
    assert_false (Account.trusted_host ("google.com.evil.example"));
    assert_false (Account.trusted_host ("youtube.com.evil.org"));
    assert_true (Account.wanted_domain (".youtube.com"));
    assert_true (Account.wanted_domain (".google.com"));
    assert_false (Account.wanted_domain (".example.com"));
    assert_true (Account.has_login ({ "NID", "SAPISID" }));
    assert_false (Account.has_login ({ "NID", "CONSENT" }));

    assert_cmpstr (Account.cookie_line (".youtube.com", "/", true, true, 1893456000, "SID", "abc"), CompareOperator.EQ, "#HttpOnly_.youtube.com\tTRUE\t/\tTRUE\t1893456000\tSID\tabc\n");
    assert_cmpstr (Account.cookie_line ("www.youtube.com", "/", false, false, 0, "A", "b"), CompareOperator.EQ, "www.youtube.com\tFALSE\t/\tFALSE\t0\tA\tb\n");
    // A value that would start another line is refused
    assert_cmpstr (Account.cookie_line (".youtube.com", "/", true, false, 0, "A", "b\n.evil.example\tTRUE"), CompareOperator.EQ, "");

    var directory = Path.build_filename (scratch, "account");
    var account = new Account (directory);
    var changes = 0;
    account.changed.connect (() => changes++);
    assert_false (account.signed_in);
    account.store ("x\n");
    assert_true (account.signed_in);
    assert_cmpint (changes, CompareOperator.EQ, 1);
    Posix.Stat info;
    Posix.stat (account.cookie_file, out info);
    assert_cmpuint ((uint) (info.st_mode & 0777), CompareOperator.EQ, 0600);
    string kept;
    FileUtils.get_contents (account.cookie_file, out kept);
    assert_cmpstr (kept, CompareOperator.EQ, "# Netscape HTTP Cookie File\nx\n");
    account.sign_out ();
    assert_false (account.signed_in);
    assert_cmpint (changes, CompareOperator.EQ, 2);
    account.sign_out ();
    assert_cmpint (changes, CompareOperator.EQ, 2);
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
    assert_true (endpoint.feed (sound (0.001, 4900)) == LISTENING);
    assert_true (endpoint.feed (sound (0.001, 200)) == NOTHING);

    // Speech is over after a pause, not during a short one
    endpoint = new Speech.Endpoint ();
    assert_true (endpoint.feed (sound (0.001, 500)) == LISTENING);
    assert_true (endpoint.feed (sound (0.1, 800)) == LISTENING);
    assert_true (endpoint.feed (sound (0.001, 600)) == LISTENING);
    assert_true (endpoint.feed (sound (0.1, 800)) == LISTENING);
    assert_true (endpoint.feed (sound (0.001, 1100)) == LISTENING);
    assert_true (endpoint.feed (sound (0.001, 200)) == FINISHED);

    // A click is not speech
    endpoint = new Speech.Endpoint ();
    endpoint.feed (sound (0.001, 500));
    endpoint.feed (sound (0.5, 30));
    assert_true (endpoint.feed (sound (0.001, 5000)) == NOTHING);

    // A steady noise is the room, not speech
    endpoint = new Speech.Endpoint ();
    assert_true (endpoint.feed (sound (0.015, 5100)) == NOTHING);

    // Someone already talking when it starts, and someone who never stops
    endpoint = new Speech.Endpoint ();
    assert_true (endpoint.feed (sound (0.2, 14900)) == LISTENING);
    assert_true (endpoint.feed (sound (0.2, 200)) == FINISHED);
}

private void transcripts () {
    assert_cmpstr (Speech.clean (" Minecraft building tips."), CompareOperator.EQ, "Minecraft building tips");
    assert_cmpstr (Speech.clean (" [BLANK_AUDIO]"), CompareOperator.EQ, "");
    assert_cmpstr (Speech.clean (" (upbeat music) volcanoes *cough*\n for  kids! ♪"), CompareOperator.EQ, "volcanoes for kids");
    assert_cmpstr (Speech.clean (" \"Why is the sky blue?\""), CompareOperator.EQ, "Why is the sky blue?");
    assert_cmpstr (Speech.clean (" ..."), CompareOperator.EQ, "");
    assert_cmpstr (Speech.language ("de_DE.UTF-8"), CompareOperator.EQ, "de");
    assert_cmpstr (Speech.language ("en_US"), CompareOperator.EQ, "en");
    assert_cmpstr (Speech.language ("C"), CompareOperator.EQ, "auto");
    assert_cmpstr (Speech.language ("POSIX"), CompareOperator.EQ, "auto");
}

private void test_account () {
    try {
        account ();
    } catch (Error e) {
        error ("%s", e.message);
    }
}

public static int main (string[] args) {
    Test.init (ref args);
    var folders = new TestSuite ("files");
    Test.add_func ("/links", links);
    Test.add_func ("/rules", rules);
    folders.add (new TestCase ("channel-list", scratch_up, channel_list, scratch_down));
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
    folders.add (new TestCase ("account", scratch_up, test_account, scratch_down));
    TestSuite.get_root ().add_suite ((owned) folders);
    return Test.run ();
}
