/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* YouTube's own "up next" for a video, asked of the page the website itself uses. Only the video's ID is sent, and
 * no cookies, so this works without an account. YouTube changes the shape of its answer now and then; the reader
 * below is the one place that knows it. */
namespace Marquee {
    public class Related : Object {
        public const string ENDPOINT = "https://www.youtube.com/youtubei/v1/next?prettyPrint=false";
        private const int64 LARGEST = 8 * 1024 * 1024;

        private string endpoint;
        private Soup.Session session;

        public Related (string endpoint = ENDPOINT) {
            this.endpoint = endpoint;
            session = new Soup.Session () { user_agent = "Mozilla/5.0 (X11; Linux x86_64; rv:130.0) Gecko/20100101 Firefox/130.0",
                                            timeout = 30 };
        }

        public async GenericArray<Video> fetch (string video_id, Cancellable? cancellable = null) throws Error {
            if (!Regex.match_simple ("\\A[A-Za-z0-9_-]{11}\\z", video_id)) {
                throw new IOError.INVALID_ARGUMENT ("Not a video ID");
            }
            var builder = new Json.Builder ();
            builder.begin_object ();
            builder.set_member_name ("context").begin_object ().set_member_name ("client").begin_object ();
            builder.set_member_name ("clientName").add_string_value ("WEB");
            builder.set_member_name ("clientVersion").add_string_value ("2.20250101.00.00");
            builder.set_member_name ("hl").add_string_value ("en");
            builder.end_object ().end_object ();
            builder.set_member_name ("videoId").add_string_value (video_id);
            builder.end_object ();
            var generator = new Json.Generator () { root = builder.get_root () };

            var message = new Soup.Message ("POST", endpoint);
            message.request_headers.append ("Origin", "https://www.youtube.com");
            message.set_request_body_from_bytes ("application/json", new Bytes (generator.to_data (null).data));
            var bytes = yield session.send_and_read_async (message, Priority.DEFAULT, cancellable);
            if (message.status_code != 200 || bytes.get_size () > LARGEST) {
                throw new IOError.FAILED ("YouTube answered %u".printf (message.status_code));
            }
            return parse ((string) bytes.get_data (), (ssize_t) bytes.get_size ());
        }

        /* A member that is an object or array may be missing; a missing one reads as nothing */
        private static unowned Json.Object? object_of (Json.Object? object, string name) {
            if (object == null) {
                return null;
            }
            unowned var node = object.get_member (name);
            return node != null && node.get_node_type () == OBJECT ? node.get_object () : null;
        }

        private static string string_of (Json.Object? object, string name) {
            if (object == null) {
                return "";
            }
            unowned var node = object.get_member (name);
            return node != null && node.get_value_type () == typeof (string) ? node.get_string () : "";
        }

        /* "1:03:03" as seconds, 0 when it isn't a time */
        public static uint seconds_of (string clock) {
            uint total = 0;
            foreach (unowned var part in clock.strip ().split (":")) {
                if (!Regex.match_simple ("\\A[0-9]{1,2}\\z", part)) {
                    return 0;
                }
                total = total * 60 + (uint) int.parse (part);
            }
            return total;
        }

        /* The first channel ID anywhere under a node */
        private static string channel_id_in (Json.Node node) {
            switch (node.get_node_type ()) {
                case OBJECT:
                    var found = "";
                    var object = node.get_object ();
                    var id = string_of (object, "browseId");
                    if (Regex.match_simple ("\\AUC[A-Za-z0-9_-]{22}\\z", id)) {
                        return id;
                    }
                    object.foreach_member ((o, name, child) => {
                        if (found == "") {
                            found = channel_id_in (child);
                        }
                    });
                    return found;
                case ARRAY:
                    foreach (unowned var child in node.get_array ().get_elements ()) {
                        var id = channel_id_in (child);
                        if (id != "") {
                            return id;
                        }
                    }
                    return "";
                default:
                    return "";
            }
        }

        private static void read_badges (Json.Node node, Video video) {
            switch (node.get_node_type ()) {
                case OBJECT:
                    var object = node.get_object ();
                    var text = string_of (object, "text");
                    var style = string_of (object, "badgeStyle");
                    if (style.contains ("LIVE") || text.up () == "LIVE" || text.up () == "UPCOMING") {
                        video.is_live = true;
                    } else if (video.duration == 0) {
                        video.duration = seconds_of (text);
                    }
                    object.foreach_member ((o, name, child) => read_badges (child, video));
                    break;
                case ARRAY:
                    foreach (unowned var child in node.get_array ().get_elements ()) {
                        read_badges (child, video);
                    }
                    break;
                default:
                    break;
            }
        }

        /* The videos of an answer, in YouTube's order. Things that are not videos (mixes, playlists, the "more"
         * marker) are left out. */
        public static GenericArray<Video> parse (string text, ssize_t length = -1) throws Error {
            var parser = new Json.Parser ();
            parser.load_from_data (text, length);
            var videos = new GenericArray<Video> ();
            unowned var root = parser.get_root ();
            if (root == null || root.get_node_type () != OBJECT) {
                throw new IOError.FAILED ("YouTube's answer can't be read");
            }
            var outer = object_of (object_of (object_of (root.get_object (), "contents"),
                                              "twoColumnWatchNextResults"), "secondaryResults");
            var inner = object_of (outer, "secondaryResults");
            unowned var node = inner != null ? inner.get_member ("results") : null;
            if (node == null || node.get_node_type () != ARRAY) {
                throw new IOError.FAILED ("YouTube's answer has no suggestions");
            }
            unowned var list = node.get_array ();

            for (uint i = 0; i < list.get_length (); i++) {
                var item = object_of (list.get_object_element (i), "lockupViewModel");
                if (item == null || string_of (item, "contentType") != "LOCKUP_CONTENT_TYPE_VIDEO") {
                    continue;
                }
                var id = string_of (item, "contentId");
                var meta = object_of (object_of (item, "metadata"), "lockupMetadataViewModel");
                var title = string_of (object_of (meta, "title"), "content");
                if (!Regex.match_simple ("\\A[A-Za-z0-9_-]{11}\\z", id) || title == "") {
                    continue;
                }
                var video = new Video () { id = id, title = title };

                // The channel is the first line under the title
                unowned var rows = object_of (object_of (meta, "metadata"), "contentMetadataViewModel");
                unowned var row_list = rows != null ? rows.get_member ("metadataRows") : null;
                if (row_list != null && row_list.get_node_type () == ARRAY && row_list.get_array ().get_length () > 0) {
                    var first = row_list.get_array ().get_object_element (0);
                    unowned var parts = first != null ? first.get_member ("metadataParts") : null;
                    if (parts != null && parts.get_node_type () == ARRAY && parts.get_array ().get_length () > 0) {
                        video.channel = string_of (object_of (parts.get_array ().get_object_element (0), "text"),
                                                   "content");
                    }
                }
                var meta_node = item.get_member ("metadata");
                if (meta_node != null) {
                    video.channel_id = channel_id_in (meta_node);
                }
                var image = item.get_member ("contentImage");
                if (image != null) {
                    read_badges (image, video);
                }
                videos.add (video);
            }
            return videos;
        }
    }
}
