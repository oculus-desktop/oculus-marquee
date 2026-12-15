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

public static int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/links", links);
    Test.add_func ("/rules", rules);
    Test.add_func ("/channel-list", channel_list);
    Test.add_func ("/engine-answers", answers);
    Test.add_func ("/quality", quality);
    return Test.run ();
}
