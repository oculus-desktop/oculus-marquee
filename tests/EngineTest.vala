/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* The engine against a release server of our own, with a shell script standing in for yt-dlp */
using Marquee;

/* Records how it was run and answers as yt-dlp would */
private const string ENGINE = """#!/bin/sh
printf '%s\n' "$@" > "$0.args"
for last; do :; done
case "$last" in
    *fail000000*) echo 'ERROR: [youtube] Video unavailable' >&2; exit 1 ;;
    *slow000000*) exec sleep 30 ;;
    *) echo '{"id":"dQw4w9WgXcQ","title":"One","url":"https://v.example/1"}' ;;
esac
""";

private class Releases {
    public Soup.Server server = new Soup.Server ("server-header", "test");
    public string url;
    public string version = "1";
    /* Serve a file that doesn't match its listed checksum */
    public bool tampered = false;
    public uint downloads = 0;
    public uint requests = 0;
    public Bytes zip;

    public Releases (string directory) throws Error {
        var archive = Path.build_filename (directory, "deno.zip");
        var maker = new Subprocess (NONE, "python3", "-c",
                                    "import sys, zipfile; z = zipfile.ZipFile(sys.argv[1], 'w', zipfile.ZIP_DEFLATED); "
                                    + "z.writestr('deno', '#!/bin/sh\\nexit 0\\n')", archive);
        maker.wait_check ();
        uint8[] data;
        FileUtils.get_data (archive, out data);
        zip = new Bytes (data);

        server.listen_local (0, IPV4_ONLY);
        url = "http://127.0.0.1:%d".printf (server.get_uris ().data.get_port ());
        server.add_handler (null, handle);
    }

    private string hash (Bytes bytes) {
        return Checksum.compute_for_bytes (SHA256, bytes);
    }

    private void handle (Soup.Server s, Soup.ServerMessage message, string path,
                         HashTable<string, string>? query) {
        requests++;
        var machine = Posix.utsname ().machine;
        var engine_name = machine == "aarch64" ? "yt-dlp_linux_aarch64" : "yt-dlp_linux";
        var deno_name = "deno-%s-unknown-linux-gnu.zip".printf (machine);
        var engine = new Bytes (ENGINE.data);
        string body;

        if (path.has_suffix ("/releases/latest")) {
            var etag = "\"%s\"".printf (version);
            if (message.get_request_headers ().get_one ("If-None-Match") == etag) {
                message.set_status (304, null);
                return;
            }
            message.get_response_headers ().append ("ETag", etag);
            var ytdlp = path.has_prefix ("/yt-dlp/");
            var asset = ytdlp ? engine_name : deno_name;
            var sums = ytdlp ? "SHA2-256SUMS" : deno_name + ".sha256sum";
            body = ("{\"tag_name\":\"%s\",\"assets\":["
                    + "{\"name\":\"%s\",\"browser_download_url\":\"%s/files/%s\"},"
                    + "{\"name\":\"%s\",\"browser_download_url\":\"%s/files/%s\"}]}")
                   .printf (version, asset, url, asset, sums, url, sums);
        } else if (path == "/files/SHA2-256SUMS") {
            body = "%s  %s\n".printf (hash (engine), engine_name);
        } else if (path == "/files/%s.sha256sum".printf (deno_name)) {
            body = "%s  %s\n".printf (hash (zip), deno_name);
        } else {
            var bytes = path == "/files/" + engine_name ? engine : zip;
            var served = bytes.get_data ();
            if (tampered) {
                served = "something else".data;
            }
            downloads++;
            message.set_response ("application/octet-stream", COPY, served);
            message.set_status (200, null);
            return;
        }
        message.set_response ("text/plain", COPY, body.data);
        message.set_status (200, null);
    }
}

private async void scenario () throws Error {
    var directory = DirUtils.make_tmp ("marquee-XXXXXX");
    var releases = new Releases (directory);
    var install = Path.build_filename (directory, "engine");
    var engine = new YtDlpManager (install, Path.build_filename (directory, "cache"), releases.url);

    assert (!engine.ready);
    yield engine.ensure ();
    assert (engine.ready && releases.downloads == 2);
    assert (!FileUtils.test (engine.engine_path + ".download", FileTest.EXISTS));

    // Fresh: nothing is asked. Forced and unchanged: asked, not downloaded.
    var asked = releases.requests;
    yield engine.ensure ();
    assert (releases.requests == asked);
    yield engine.ensure (true);
    assert (releases.requests == asked + 2);

    // Giving up on a request is not a failed update
    var given_up = new Cancellable ();
    given_up.cancel ();
    try {
        yield engine.ensure (false, given_up);
        assert_not_reached ();
    } catch (IOError.CANCELLED e) {
    }
    assert (releases.downloads == 2);

    // A tampered update is refused and the working copy stays
    releases.version = "2";
    releases.tampered = true;
    Test.expect_message ("marquee", LogLevelFlags.LEVEL_WARNING, "*checksum*");
    Test.expect_message ("marquee", LogLevelFlags.LEVEL_WARNING, "*checksum*");
    yield engine.ensure (true);
    Test.assert_expected_messages ();
    string script;
    FileUtils.get_contents (engine.engine_path, out script);
    assert (script == ENGINE && engine.ready);

    releases.tampered = false;
    var before = releases.downloads;
    yield engine.ensure (true);
    assert (releases.downloads == before + 2);

    // How yt-dlp is run
    var link = Link.parse ("youtu.be/dQw4w9WgXcQ");
    var streams = yield engine.resolve (link, true);
    assert (streams.video_uri == "https://v.example/1");
    string arguments;
    FileUtils.get_contents (engine.engine_path + ".args", out arguments);
    assert (arguments.has_prefix ("--ignore-config\n"));
    // Segmented streams first, asked for as the player whose addresses download
    assert (arguments.contains ("\nbv*[height<=1440][protocol^=m3u8]+ba[protocol^=m3u8]/bv*[height<=1080][ext=mp4]+ba[ext=m4a]/b[ext=mp4]/best\n"));
    assert (arguments.contains ("\n--extractor-args\nyoutube:player_client=visionos,default\n"));
    assert (arguments.contains ("\ndeno:" + engine.runtime_path + "\n"));
    assert (arguments.contains ("\nYouTube-Restrict:Strict\n"));
    assert (arguments.has_suffix ("\n--\n" + link.url + "\n"));
    yield engine.resolve (link, false);
    FileUtils.get_contents (engine.engine_path + ".args", out arguments);
    assert (!arguments.contains ("YouTube-Restrict"));

    // A search term that looks like an option stays a search term
    yield engine.search ("--exec rm", 5, false);
    FileUtils.get_contents (engine.engine_path + ".args", out arguments);
    assert (arguments.has_suffix ("\n--\nytsearch5:--exec rm\n"));

    // Nothing carries an account's cookies unless it asks to, and nothing asks while signed out
    yield engine.resolve (link, false);
    FileUtils.get_contents (engine.engine_path + ".args", out arguments);
    assert (arguments.contains ("\n--no-cookies\n") && !arguments.contains ("--cookies"));
    var login = new Account (Path.build_filename (directory, "account"));
    engine.account = login;
    try {
        yield engine.feed (10, false);
        assert_not_reached ();
    } catch (EngineError.UNAVAILABLE e) {
    }
    login.store (".youtube.com\tTRUE\t/\tTRUE\t0\tSAPISID\tx\n");
    var feed = yield engine.feed (10, true);
    assert (feed.length == 1 && feed[0].id == "dQw4w9WgXcQ");
    FileUtils.get_contents (engine.engine_path + ".args", out arguments);
    assert (arguments.contains ("\n--cookies\n" + login.cookie_file + "\n") && !arguments.contains ("--no-cookies\n"));
    assert (arguments.contains ("\n--playlist-end\n10\n") && arguments.has_suffix ("\n--\n:ytrec\n"));
    assert (arguments.contains ("\nYouTube-Restrict:Strict\n"));
    // Searching and playing go on without them even when signed in
    yield engine.resolve (link, false);
    FileUtils.get_contents (engine.engine_path + ".args", out arguments);
    assert (arguments.contains ("\n--no-cookies\n") && !arguments.contains ("--cookies"));
    // Telling YouTube about a watched video: nothing is downloaded
    yield engine.mark_watched (link, false);
    FileUtils.get_contents (engine.engine_path + ".args", out arguments);
    assert (arguments.contains ("\n--simulate\n--mark-watched\n"));
    assert (arguments.contains ("\n--cookies\n") && arguments.has_suffix ("\n--\n" + link.url + "\n"));
    // Signed out again: not even run
    login.sign_out ();
    FileUtils.unlink (engine.engine_path + ".args");
    yield engine.mark_watched (link, false);
    assert (!FileUtils.test (engine.engine_path + ".args", EXISTS));
    engine.account = null;

    try {
        yield engine.resolve (Link.parse ("youtu.be/fail0000000"), false);
        assert_not_reached ();
    } catch (EngineError e) {
        assert (e.message.contains ("Video unavailable"));
    }

    var cancellable = new Cancellable ();
    Timeout.add (200, () => {
        cancellable.cancel ();
        return Source.REMOVE;
    });
    var began = get_monotonic_time ();
    try {
        yield engine.resolve (Link.parse ("youtu.be/slow0000000"), false, cancellable);
        assert_not_reached ();
    } catch (IOError.CANCELLED e) {
    }
    assert (get_monotonic_time () - began < 10 * TimeSpan.SECOND);

    // Nothing to be had and nothing installed
    var missing = new YtDlpManager (Path.build_filename (directory, "other"), directory, releases.url);
    releases.tampered = true;
    Test.expect_message ("marquee", LogLevelFlags.LEVEL_WARNING, "*checksum*");
    Test.expect_message ("marquee", LogLevelFlags.LEVEL_WARNING, "*checksum*");
    try {
        yield missing.ensure ();
        assert_not_reached ();
    } catch (EngineError.UNAVAILABLE e) {
    }
    Test.assert_expected_messages ();
    assert (!missing.ready);
}

private async void speech_model () throws Error {
    var directory = DirUtils.make_tmp ("marquee-XXXXXX");
    var releases = new Releases (directory);
    var into = Path.build_filename (directory, "speech");

    // The server answers any other address with its zip
    var right = Checksum.compute_for_bytes (SHA256, releases.zip);
    var wrong = new SpeechModel (into, releases.url, Checksum.compute_for_string (SHA256, "something else"));
    try {
        yield wrong.fetch ();
        assert_not_reached ();
    } catch (EngineError.VERIFY e) {
        assert (!wrong.ready);
    }
    assert (Dir.open (into).read_name () == null);

    var model = new SpeechModel (into, releases.url, right);
    yield model.fetch ();
    assert (model.ready);
    var downloads = releases.downloads;
    yield model.fetch ();
    assert (releases.downloads == downloads);
}

public static int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/engine", () => {
        var loop = new MainLoop ();
        scenario.begin ((obj, res) => {
            try {
                scenario.end (res);
            } catch (Error e) {
                error ("%s", e.message);
            }
            loop.quit ();
        });
        loop.run ();
    });
    Test.add_func ("/speech-model", () => {
        var loop = new MainLoop ();
        speech_model.begin ((obj, res) => {
            try {
                speech_model.end (res);
            } catch (Error e) {
                error ("%s", e.message);
            }
            loop.quit ();
        });
        loop.run ();
    });
    return Test.run ();
}
