/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

namespace Marquee {
    namespace Models {
        /* Explanations end like sentences, whoever wrote them */
        public string sentence (string text) {
            var trimmed = text.strip ();
            var ended = trimmed == "" || trimmed.has_suffix (".") || trimmed.has_suffix ("!")
                        || trimmed.has_suffix ("?") || trimmed.has_suffix ("…");
            return ended ? trimmed : trimmed + ".";
        }
    }

    public class Video : Object {
        public string id = "";
        public string title = "";
        public string channel_id = "";
        public string channel = "";
        public uint duration = 0;
        public bool is_live = false;
        public bool is_short = false;
        public int age_limit = 0;

        public string url {
            owned get { return "https://www.youtube.com/watch?v=" + id; }
        }

        public string thumbnail {
            owned get { return "https://i.ytimg.com/vi/%s/mqdefault.jpg".printf (id); }
        }
    }

    public enum ChannelKind {
        CHANNEL,
        PLAYLIST;

        public string to_name () {
            return this == PLAYLIST ? "playlist" : "channel";
        }
    }

    /* Something that can be followed or approved: a channel or a playlist */
    public class Channel : Object {
        public ChannelKind kind = CHANNEL;
        public string id = "";
        public string title = "";

        public string url {
            owned get {
                return kind == PLAYLIST
                    ? "https://www.youtube.com/playlist?list=" + id
                    : "https://www.youtube.com/channel/%s/videos".printf (id);
            }
        }
    }

    /* What the player needs: addresses of the streams and the headers they were given for */
    public class Streams : Object {
        public Video video;
        /* The picture's height, and the heights this video comes in (tallest first) */
        public int height = 0;
        public int[] heights = {};
        public string video_uri = "";
        /* Empty when the video stream has its own sound */
        public string audio_uri = "";
        public HashTable<string, string> video_headers = new HashTable<string, string> (str_hash, str_equal);
        public HashTable<string, string> audio_headers = new HashTable<string, string> (str_hash, str_equal);
    }

    public enum LinkKind {
        VIDEO,
        CHANNEL,
        PLAYLIST
    }

    /* A YouTube address somebody typed or pasted. Nothing else is ever handed to yt-dlp. */
    public class Link : Object {
        public LinkKind kind;
        /* The video or playlist ID, or the channel ID when the address carries it */
        public string id = "";
        /* The address in its one canonical form */
        public string url = "";

        private static bool matches (string pattern, string text) {
            return Regex.match_simple ("\\A(?:%s)\\z".printf (pattern), text);
        }

        private static Link? video (string id) {
            if (!matches ("[A-Za-z0-9_-]{11}", id)) {
                return null;
            }
            return new Link () { kind = VIDEO, id = id, url = "https://www.youtube.com/watch?v=" + id };
        }

        private static Link? playlist (string id) {
            if (!matches ("[A-Za-z0-9_-]{2,64}", id)) {
                return null;
            }
            return new Link () { kind = PLAYLIST, id = id, url = "https://www.youtube.com/playlist?list=" + id };
        }

        private static Link channel (string path, string id = "") {
            return new Link () { kind = CHANNEL, id = id, url = "https://www.youtube.com/%s/videos".printf (path) };
        }

        public static Link? parse (string text) {
            var address = text.strip ();
            if (address == "" || address.length > 2048 || address.contains (" ")) {
                return null;
            }
            var lower = address.down ();
            if (lower.has_prefix ("youtube.com/") || lower.has_prefix ("www.youtube.com/")
                    || lower.has_prefix ("m.youtube.com/") || lower.has_prefix ("youtu.be/")) {
                address = "https://" + address;
            }

            string? scheme, userinfo, host, query, fragment;
            string path;
            int port;
            try {
                Uri.split (address, UriFlags.NONE, out scheme, out userinfo, out host, out port, out path,
                           out query, out fragment);
            } catch (UriError e) {
                return null;
            }
            if (scheme == null || (scheme.down () != "https" && scheme.down () != "http") || userinfo != null
                    || host == null || (port != -1 && port != 80 && port != 443)) {
                return null;
            }

            var parts = path.split ("/");
            var first = parts.length > 1 ? parts[1] : "";
            var second = parts.length > 2 ? parts[2] : "";

            switch (host.down ()) {
                case "youtu.be":
                    return video (first);
                case "youtube.com":
                case "www.youtube.com":
                case "m.youtube.com":
                case "music.youtube.com":
                    break;
                default:
                    return null;
            }

            var values = new HashTable<string, string> (str_hash, str_equal);
            if (query != null) {
                try {
                    var found = Uri.parse_params (query);
                    found.foreach ((name, value) => values[name] = value);
                } catch (Error e) {
                    return null;
                }
            }

            switch (first) {
                case "watch":
                    return video (values["v"] ?? "");
                case "shorts":
                case "live":
                case "embed":
                    return video (second);
                case "playlist":
                    return playlist (values["list"] ?? "");
                case "channel":
                    return matches ("UC[A-Za-z0-9_-]{22}", second) ? channel ("channel/" + second, second) : null;
                case "c":
                case "user":
                    return second != "" ? channel (first + "/" + Uri.escape_string (second)) : null;
                default:
                    if (first.length > 1 && first.length <= 100 && first.has_prefix ("@")) {
                        return channel ("@" + Uri.escape_string (first.substring (1)));
                    }
                    return null;
            }
        }
    }
}
