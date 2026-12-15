/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* The video engine: yt-dlp, and the Deno JavaScript runtime it needs for YouTube. Both live in the app's data
 * directory, where they are kept current from their GitHub releases, and every download is checked against the
 * release's checksums before it replaces the copy in use. */
namespace Marquee {
    public errordomain EngineError {
        /* There is no working copy and one could not be fetched */
        UNAVAILABLE,
        /* A download did not match its checksum */
        VERIFY,
        /* yt-dlp could not do what was asked */
        EXTRACT
    }

    public class YtDlpManager : Object {
        private const int64 CHECK_EVERY = 24 * 60 * 60;
        private const int64 LARGEST_DOWNLOAD = 250 * 1024 * 1024;
        private const uint RUN_SECONDS = 90;
        /* Which of YouTube's players to ask as. "visionos" offers segmented streams that do download, children's
         * videos included; yt-dlp's own choice stays behind it for videos that one is not given. */
        private const string CLIENTS = "youtube:player_client=visionos,default";

        private class Tool {
            public string name;
            public string repository;
            /* The file in the release, and the file listing its checksum */
            public string asset;
            public string sums;
            public bool zipped;
        }

        private string directory;
        private string cache;
        private string releases;
        private Soup.Session session;
        private bool updating = false;
        private Error? update_error = null;
        private signal void update_done ();
        /* yt-dlp rewrites the cookie file as it goes, so only one run at a time may hold it */
        private bool cookies_busy = false;
        private signal void cookies_free ();

        /* The signed-in account, for the few things that need one. Everything else runs without it. */
        public Account? account = null;

        /* What is being fetched, while a tool is missing */
        public signal void status (string message);

        public string engine_path {
            owned get { return Path.build_filename (directory, "yt-dlp"); }
        }

        public string runtime_path {
            owned get { return Path.build_filename (directory, "deno"); }
        }

        public bool ready {
            get {
                return FileUtils.test (engine_path, IS_EXECUTABLE) && FileUtils.test (runtime_path, IS_EXECUTABLE);
            }
        }

        public YtDlpManager (string directory, string cache, string releases = "https://api.github.com/repos") {
            this.directory = directory;
            this.cache = cache;
            this.releases = releases;
            session = new Soup.Session () { user_agent = "Marquee", timeout = 60 };
        }

        private static Tool[] tools () {
            var machine = Posix.utsname ().machine;
            var arm = machine == "aarch64";
            var deno = "deno-%s-unknown-linux-gnu.zip".printf (arm ? "aarch64" : "x86_64");
            return {
                new_tool ("yt-dlp", "yt-dlp/yt-dlp", arm ? "yt-dlp_linux_aarch64" : "yt-dlp_linux", "SHA2-256SUMS",
                          false),
                new_tool ("deno", "denoland/deno", deno, deno + ".sha256sum", true)
            };
        }

        private static Tool new_tool (string name, string repository, string asset, string sums, bool zipped) {
            var tool = new Tool ();
            tool.name = name;
            tool.repository = repository;
            tool.asset = asset;
            tool.sums = sums;
            tool.zipped = zipped;
            return tool;
        }

        /* Fetches what is missing and, once a day or when @force, looks for newer releases. A failed update leaves
         * the working copy in place; only having no copy is an error. */
        public async void ensure (bool force = false, Cancellable? cancellable = null) throws Error {
            while (updating) {
                ulong id = update_done.connect (() => ensure.callback ());
                yield;
                disconnect (id);
                // Whoever was updating may only have given up; then it is this caller's turn
                if (ready) {
                    return;
                }
                if (update_error != null) {
                    throw update_error.copy ();
                }
            }
            updating = true;
            update_error = null;
            DirUtils.create_with_parents (directory, 0700);
            Error? given_up = null;
            foreach (unowned var tool in tools ()) {
                try {
                    yield update (tool, force, cancellable);
                } catch (IOError.CANCELLED e) {
                    given_up = e;
                    break;
                } catch (Error e) {
                    warning ("Could not update %s: %s", tool.name, e.message);
                    update_error = e;
                }
            }
            updating = false;
            // After this one returns, so that those waiting run from the main loop
            Idle.add (() => {
                update_done ();
                return Source.REMOVE;
            });
            if (given_up != null) {
                throw given_up;
            }
            if (!ready) {
                var reason = update_error != null ? update_error.message : "";
                throw new EngineError.UNAVAILABLE (_("The video engine could not be downloaded. %s"), reason);
            }
        }

        private static string meta_text (Json.Object? meta, string name) {
            return meta != null ? meta.get_string_member_with_default (name, "") : "";
        }

        private Json.Object? read_meta (string path) {
            var parser = new Json.Parser ();
            try {
                parser.load_from_file (path);
                unowned var root = parser.get_root ();
                if (root != null && root.get_node_type () == OBJECT) {
                    return root.dup_object ();
                }
            } catch (Error e) {
                debug ("No record of %s: %s", path, e.message);
            }
            return null;
        }

        private void write_meta (string path, string version, string etag) throws Error {
            var builder = new Json.Builder ();
            builder.begin_object ();
            builder.set_member_name ("version").add_string_value (version);
            builder.set_member_name ("etag").add_string_value (etag);
            builder.set_member_name ("checked").add_int_value (new DateTime.now_utc ().to_unix ());
            builder.end_object ();
            var generator = new Json.Generator () { root = builder.get_root () };
            FileUtils.set_contents (path, generator.to_data (null));
        }

        private async void update (Tool tool, bool force, Cancellable? cancellable) throws Error {
            var target = Path.build_filename (directory, tool.name);
            var meta_path = target + ".json";
            var installed = FileUtils.test (target, IS_EXECUTABLE);
            var meta = installed ? read_meta (meta_path) : null;
            var now = new DateTime.now_utc ().to_unix ();
            var checked = meta != null ? meta.get_int_member_with_default ("checked", 0) : 0;
            if (!force && meta != null && now - checked < CHECK_EVERY && checked <= now) {
                return;
            }
            if (!installed) {
                status (_("Downloading the video engine (%s)…").printf (tool.name));
            }

            var message = new Soup.Message ("GET", "%s/%s/releases/latest".printf (releases, tool.repository));
            message.request_headers.append ("Accept", "application/vnd.github+json");
            var etag = meta_text (meta, "etag");
            if (etag != "") {
                message.request_headers.append ("If-None-Match", etag);
            }
            var body = yield session.send_and_read_async (message, Priority.DEFAULT, cancellable);
            if (message.status_code == 304) {
                write_meta (meta_path, meta_text (meta, "version"), etag);
                return;
            }
            if (message.status_code != 200) {
                throw new EngineError.UNAVAILABLE ("%s: HTTP %u".printf (tool.repository, message.status_code));
            }
            etag = message.response_headers.get_one ("ETag") ?? "";

            var parser = new Json.Parser ();
            parser.load_from_data ((string) body.get_data (), (ssize_t) body.get_size ());
            unowned var release = parser.get_root ().get_object ();
            var version = release.get_string_member_with_default ("tag_name", "");
            if (installed && version != "" && version == meta_text (meta, "version")) {
                write_meta (meta_path, version, etag);
                return;
            }

            string asset = "", sums = "";
            var assets = release.get_array_member ("assets");
            for (uint i = 0; i < assets.get_length (); i++) {
                unowned var entry = assets.get_object_element (i);
                var name = entry.get_string_member_with_default ("name", "");
                if (name == tool.asset) {
                    asset = entry.get_string_member_with_default ("browser_download_url", "");
                } else if (name == tool.sums) {
                    sums = entry.get_string_member_with_default ("browser_download_url", "");
                }
            }
            if (asset == "" || sums == "") {
                throw new EngineError.UNAVAILABLE ("%s %s has no %s".printf (tool.repository, version, tool.asset));
            }

            var listed = yield session.send_and_read_async (download_message (sums), Priority.DEFAULT, cancellable);
            var expected = checksum_for (bytes_text (listed), tool.asset);
            if (expected == "") {
                throw new EngineError.VERIFY ("No checksum is listed for %s".printf (tool.asset));
            }

            var partial = target + ".download";
            var unpacked = target + ".new";
            try {
                var actual = yield download (asset, partial, cancellable);
                if (actual != expected) {
                    throw new EngineError.VERIFY ("The checksum of %s does not match".printf (tool.asset));
                }
                if (tool.zipped) {
                    yield unzip (partial, tool.name, unpacked, cancellable);
                } else if (FileUtils.rename (partial, unpacked) != 0) {
                    throw new IOError.FAILED (strerror (errno));
                }
                FileUtils.chmod (unpacked, 0755);
                if (FileUtils.rename (unpacked, target) != 0) {
                    throw new IOError.FAILED (strerror (errno));
                }
                write_meta (meta_path, version, etag);
            } finally {
                FileUtils.unlink (partial);
                FileUtils.unlink (unpacked);
            }
        }

        private static string bytes_text (Bytes bytes) {
            var text = new StringBuilder ();
            text.append_len ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
            return text.str;
        }

        /* "<hash>  <name>" per line; a file with a single hash speaks for its one asset */
        public static string checksum_for (string list, string name) {
            string only = "";
            var hashes = 0;
            foreach (unowned var line in list.split ("\n")) {
                var words = line.strip ().split_set (" \t");
                if (words.length == 0 || !Regex.match_simple ("\\A[A-Fa-f0-9]{64}\\z", words[0])) {
                    continue;
                }
                hashes++;
                only = words[0].down ();
                var file = words[words.length - 1];
                if (words.length > 1 && (file == name || file == "*" + name)) {
                    return words[0].down ();
                }
            }
            return hashes == 1 ? only : "";
        }

        /* Releases are served over TLS; only a test server on this computer may do without */
        private Soup.Message download_message (string url) throws EngineError {
            var allowed = url.has_prefix ("https://")
                          || (releases.has_prefix ("http://127.0.0.1:") && url.has_prefix ("http://127.0.0.1:"));
            var message = allowed ? new Soup.Message ("GET", url) : null;
            if (message == null) {
                throw new EngineError.UNAVAILABLE ("Refusing to download from %s".printf (url));
            }
            return message;
        }

        /* Saves @url to @path and returns its SHA-256 */
        private async string download (string url, string path, Cancellable? cancellable) throws Error {
            var message = download_message (url);
            var input = yield session.send_async (message, Priority.DEFAULT, cancellable);
            if (message.status_code != 200) {
                throw new EngineError.UNAVAILABLE ("HTTP %u for %s".printf (message.status_code, url));
            }
            var output = yield File.new_for_path (path).replace_async (null, false, PRIVATE, Priority.DEFAULT,
                                                                       cancellable);
            var sum = new Checksum (SHA256);
            int64 total = 0;
            while (true) {
                var chunk = yield input.read_bytes_async (128 * 1024, Priority.DEFAULT, cancellable);
                if (chunk.get_size () == 0) {
                    break;
                }
                total += (int64) chunk.get_size ();
                if (total > LARGEST_DOWNLOAD) {
                    throw new EngineError.VERIFY ("%s is larger than it should be".printf (url));
                }
                sum.update (chunk.get_data (), chunk.get_size ());
                size_t written;
                yield output.write_all_async (chunk.get_data (), Priority.DEFAULT, cancellable, out written);
            }
            yield output.close_async (Priority.DEFAULT, cancellable);
            return sum.get_string ();
        }

        private async void unzip (string archive, string member, string path, Cancellable? cancellable)
                throws Error {
            var output = File.new_for_path (path);
            var process = new Subprocess (STDOUT_PIPE, "unzip", "-p", archive, member);
            var target = yield output.replace_async (null, false, PRIVATE, Priority.DEFAULT, cancellable);
            yield target.splice_async (process.get_stdout_pipe (), CLOSE_SOURCE | CLOSE_TARGET, Priority.DEFAULT,
                                       cancellable);
            yield process.wait_check_async (cancellable);
        }

        /* Runs yt-dlp. @url is only ever a canonical address, a search or the home page, all made here. With @cookies
         * the account's are presented to YouTube; otherwise none are. */
        private async string run (string[] options, string url, bool strict, Cancellable? cancellable,
                                  bool cookies = false) throws Error {
            if (!cookies) {
                return yield spawn (options, url, strict, cancellable, false);
            }
            if (account == null || !account.signed_in) {
                throw new EngineError.UNAVAILABLE (_("Not signed in to YouTube"));
            }
            while (cookies_busy) {
                ulong id = cookies_free.connect (() => run.callback ());
                yield;
                disconnect (id);
                if (cancellable != null) {
                    cancellable.set_error_if_cancelled ();
                }
            }
            cookies_busy = true;
            try {
                return yield spawn (options, url, strict, cancellable, true);
            } finally {
                release_cookies ();
            }
        }

        private void release_cookies () {
            cookies_busy = false;
            // After this one returns, so that whoever waits runs from the main loop
            Idle.add (() => {
                cookies_free ();
                return Source.REMOVE;
            });
        }

        private async string spawn (string[] options, string url, bool strict, Cancellable? cancellable,
                                    bool cookies) throws Error {
            string[] arguments = { engine_path, "--ignore-config", "--no-warnings" };
            if (cookies) {
                arguments += "--cookies";
                arguments += account.cookie_file;
            } else {
                arguments += "--no-cookies";
            }
            string[] fixed = {
                "--no-cookies-from-browser",
                "--cache-dir", Path.build_filename (cache, "yt-dlp"),
                "--js-runtimes", "deno:" + runtime_path,
                "--socket-timeout", "20"
            };
            foreach (unowned var option in fixed) {
                arguments += option;
            }
            foreach (unowned var option in options) {
                arguments += option;
            }
            if (strict) {
                arguments += "--add-headers";
                arguments += "YouTube-Restrict:Strict";
            }
            arguments += "--";
            arguments += url;

            if (cancellable != null) {
                cancellable.set_error_if_cancelled ();
            }
            var launcher = new SubprocessLauncher (STDOUT_PIPE | STDERR_PIPE);
            launcher.setenv ("DENO_DIR", Path.build_filename (cache, "deno"), true);
            launcher.setenv ("DENO_NO_UPDATE_CHECK", "1", true);
            var process = launcher.spawnv (arguments);

            // SIGTERM, which the standalone binary passes on to the program it unpacks
            ulong cancel_id = 0;
            if (cancellable != null) {
                cancel_id = cancellable.cancelled.connect (() => process.send_signal (Posix.Signal.TERM));
            }
            var slow = false;
            uint timer = Timeout.add_seconds (RUN_SECONDS, () => {
                slow = true;
                process.send_signal (Posix.Signal.TERM);
                return Source.CONTINUE;
            });
            string? output = null, errors = null;
            try {
                yield process.communicate_utf8_async (null, null, out output, out errors);
            } finally {
                Source.remove (timer);
                if (cancel_id != 0) {
                    cancellable.disconnect (cancel_id);
                }
            }
            if (cancellable != null) {
                cancellable.set_error_if_cancelled ();
            }
            if (slow) {
                throw new EngineError.EXTRACT (_("YouTube took too long to answer"));
            }
            if (!process.get_successful ()) {
                var reason = "";
                foreach (unowned var line in (errors ?? "").split ("\n")) {
                    if (line.has_prefix ("ERROR:")) {
                        reason = line.substring ("ERROR:".length).strip ();
                    }
                }
                throw new EngineError.EXTRACT (reason != "" ? reason : _("The video engine failed"));
            }
            return output ?? "";
        }

        /* The tallest picture up to cap pixels high */
        public async Streams resolve (Link link, bool strict, Cancellable? cancellable = null,
                                      int cap = Quality.TOP) throws Error {
            yield ensure (false, cancellable);
            string[] options = {
                "--no-playlist", "-j", "-f", Quality.format (cap), "-S", Quality.order (cap),
                "--extractor-args", CLIENTS
            };
            return parse_streams (yield run (options, link.url, strict, cancellable));
        }

        public async GenericArray<Video> list (Channel channel, uint max, bool strict, Cancellable? cancellable = null)
                throws Error {
            yield ensure (false, cancellable);
            string[] options = { "--flat-playlist", "-j", "--playlist-end", max.to_string () };
            var videos = parse_entries (yield run (options, channel.url, strict, cancellable));
            for (var i = 0; i < videos.length; i++) {
                // A channel's own list does not repeat the channel on every entry
                if (channel.kind == CHANNEL) {
                    videos[i].channel_id = channel.id;
                    videos[i].channel = channel.title;
                }
            }
            return videos;
        }

        public async GenericArray<Video> search (string term, uint max, bool strict, Cancellable? cancellable = null)
                throws Error {
            yield ensure (false, cancellable);
            string[] options = { "--flat-playlist", "-j" };
            var query = "ytsearch%u:%s".printf (max, term.strip ());
            return parse_entries (yield run (options, query, strict, cancellable));
        }

        /* YouTube's home page for the signed-in account: what it would suggest, from what that account has watched */
        public async GenericArray<Video> feed (uint max, bool strict, Cancellable? cancellable = null) throws Error {
            if (account == null || !account.signed_in) {
                throw new EngineError.UNAVAILABLE (_("Not signed in to YouTube"));
            }
            yield ensure (false, cancellable);
            string[] options = { "--flat-playlist", "-j", "--playlist-end", max.to_string () };
            return parse_entries (yield run (options, ":ytrec", strict, cancellable, true));
        }

        /* Tells YouTube a video was watched, so that what it suggests next takes it into account. Nothing is
         * downloaded, and a failure is of no importance to anyone. */
        public async void mark_watched (Link link, bool strict, Cancellable? cancellable = null) {
            if (link.kind != VIDEO || account == null || !account.signed_in) {
                return;
            }
            try {
                yield ensure (false, cancellable);
                string[] options = { "--no-playlist", "--simulate", "--mark-watched", "--quiet" };
                yield run (options, link.url, strict, cancellable, true);
            } catch (Error e) {
                debug ("Not marked as watched: %s", e.message);
            }
        }

        /* The channel or playlist behind an address */
        public async Channel lookup (Link link, bool strict, Cancellable? cancellable = null) throws Error {
            yield ensure (false, cancellable);
            string[] options = { "--flat-playlist", "-J", "--playlist-end", "1" };
            return parse_channel (yield run (options, link.url, strict, cancellable), link);
        }

        private static unowned Json.Object parse_object (Json.Parser parser, string text) throws Error {
            parser.load_from_data (text);
            unowned var root = parser.get_root ();
            if (root == null || root.get_node_type () != OBJECT) {
                throw new EngineError.EXTRACT (_("The video engine gave an answer that can't be read"));
            }
            return root.get_object ();
        }

        /* A member that may be missing or null */
        private static string text_of (Json.Object object, string name) {
            unowned var node = object.get_member (name);
            return node != null && node.get_value_type () == typeof (string) ? node.get_string () : "";
        }

        private static double number_of (Json.Object object, string name) {
            unowned var node = object.get_member (name);
            if (node == null) {
                return 0;
            }
            var type = node.get_value_type ();
            if (type == typeof (int64)) {
                return (double) node.get_int ();
            }
            return type == typeof (double) ? node.get_double () : 0;
        }

        private static Video parse_video (Json.Object object) {
            var video = new Video () {
                id = text_of (object, "id"),
                title = text_of (object, "title"),
                channel_id = text_of (object, "channel_id"),
                channel = text_of (object, "channel"),
                duration = (uint) double.max (0, number_of (object, "duration")),
                age_limit = (int) number_of (object, "age_limit")
            };
            if (video.channel == "") {
                video.channel = text_of (object, "uploader");
            }
            var live = text_of (object, "live_status");
            video.is_live = live == "is_live" || live == "is_upcoming";

            // Shorts are upright and brief, and search results say so in their address
            var width = number_of (object, "width");
            var height = number_of (object, "height");
            video.is_short = text_of (object, "url").contains ("/shorts/")
                             || (width > 0 && height > width && video.duration <= 180);
            return video;
        }

        /* One JSON object per line, as --flat-playlist -j prints them. Entries that aren't videos are left out. */
        public static GenericArray<Video> parse_entries (string output) throws Error {
            var videos = new GenericArray<Video> ();
            foreach (unowned var line in output.split ("\n")) {
                if (line.strip () == "") {
                    continue;
                }
                var parser = new Json.Parser ();
                var video = parse_video (parse_object (parser, line));
                if (Link.parse (video.url) != null && video.title != "" && video.title != "[Private video]"
                        && video.title != "[Deleted video]") {
                    videos.add (video);
                }
            }
            return videos;
        }

        private static void read_headers (Json.Object format, HashTable<string, string> headers) {
            unowned var node = format.get_member ("http_headers");
            if (node == null || node.get_node_type () != OBJECT) {
                return;
            }
            node.get_object ().foreach_member ((object, name, value) => {
                if (value.get_value_type () == typeof (string)) {
                    headers[name] = value.get_string ();
                }
            });
        }

        private static string stream_url (Json.Object format) throws EngineError {
            var url = text_of (format, "url");
            if (!url.has_prefix ("https://") && !url.has_prefix ("http://")) {
                throw new EngineError.EXTRACT (_("This video can't be played here"));
            }
            return url;
        }

        /* The -j answer for one video: either one stream with sound, or two in requested_formats */
        public static Streams parse_streams (string output) throws Error {
            var parser = new Json.Parser ();
            unowned var object = parse_object (parser, output);
            var streams = new Streams () { video = parse_video (object) };
            if (Link.parse (streams.video.url) == null) {
                throw new EngineError.EXTRACT (_("The video engine gave an answer that can't be read"));
            }

            unowned var all = object.get_member ("formats");
            if (all != null && all.get_node_type () == ARRAY) {
                var list = all.get_array ();
                for (uint i = 0; i < list.get_length (); i++) {
                    unowned var format = list.get_object_element (i);
                    var height = (int) number_of (format, "height");
                    if (text_of (format, "vcodec") != "none" && text_of (format, "protocol").has_prefix ("m3u8")
                            && height >= Quality.LEVELS[Quality.LEVELS.length - 1] && height <= Quality.TOP) {
                        streams.heights = Quality.with_height (streams.heights, height);
                    }
                }
            }

            unowned var requested = object.get_member ("requested_formats");
            if (requested == null || requested.get_node_type () != ARRAY) {
                streams.video_uri = stream_url (object);
                streams.height = (int) number_of (object, "height");
                read_headers (object, streams.video_headers);
                return streams;
            }
            var formats = requested.get_array ();
            for (uint i = 0; i < formats.get_length (); i++) {
                unowned var format = formats.get_object_element (i);
                if (text_of (format, "vcodec") != "none" && streams.video_uri == "") {
                    streams.video_uri = stream_url (format);
                    streams.height = (int) number_of (format, "height");
                    read_headers (format, streams.video_headers);
                } else if (streams.audio_uri == "") {
                    streams.audio_uri = stream_url (format);
                    read_headers (format, streams.audio_headers);
                }
            }
            if (streams.video_uri == "") {
                throw new EngineError.EXTRACT (_("This video can't be played here"));
            }
            return streams;
        }

        public static Channel parse_channel (string output, Link link) throws Error {
            var parser = new Json.Parser ();
            unowned var object = parse_object (parser, output);
            var channel = new Channel ();
            if (link.kind == PLAYLIST) {
                channel.kind = PLAYLIST;
                channel.id = link.id;
                channel.title = text_of (object, "title");
            } else {
                channel.id = text_of (object, "channel_id");
                channel.title = text_of (object, "channel");
                if (channel.title == "") {
                    channel.title = text_of (object, "title");
                }
            }
            if (!Regex.match_simple ("\\A[A-Za-z0-9_-]{2,64}\\z", channel.id) || channel.title == "") {
                throw new EngineError.EXTRACT (_("No channel or playlist was found at that address"));
            }
            return channel;
        }
    }
}
