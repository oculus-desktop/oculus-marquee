/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* approved_channels.json: the channels and playlists followed (Open mode) or approved (the other modes), and what a
 * parent chose in Family Settings. The file belongs to the account, so it is not proof against somebody who knows
 * where it is. */
namespace Marquee {
    public class AllowlistStore : Object {
        private const int VERSION = 1;

        private string path;
        private GenericArray<Channel> channels = new GenericArray<Channel> ();
        /* A newer release wrote the file: leave it as it is */
        private bool read_only = false;

        /* What a parent added to what the system's settings ask for */
        public Mode parent_mode { get; private set; default = Mode.OPEN; }
        public bool allow_seek { get; private set; default = true; }
        public double max_volume { get; private set; default = 1.0; }
        /* What the age rating asked for the last time it could be read */
        public Mode rating_mode { get; private set; default = Mode.OPEN; }

        public signal void changed ();

        public AllowlistStore (string directory) {
            path = Path.build_filename (directory, "approved_channels.json");
            load ();
        }

        public uint length {
            get { return channels.length; }
        }

        public unowned Channel get_channel (uint index) {
            return channels[index];
        }

        public bool contains (ChannelKind kind, string id) {
            for (var i = 0; i < channels.length; i++) {
                if (channels[i].kind == kind && channels[i].id == id) {
                    return true;
                }
            }
            return false;
        }

        public bool add (Channel channel) throws Error {
            if (channel.id == "" || contains (channel.kind, channel.id)) {
                return false;
            }
            channels.add (channel);
            save ();
            changed ();
            return true;
        }

        public void remove (ChannelKind kind, string id) throws Error {
            for (var i = 0; i < channels.length; i++) {
                if (channels[i].kind == kind && channels[i].id == id) {
                    channels.remove_index (i);
                    save ();
                    changed ();
                    return;
                }
            }
        }

        public void set_family (Mode mode, bool seek, double volume) throws Error {
            parent_mode = mode;
            allow_seek = seek;
            max_volume = volume.clamp (0.0, 1.0);
            save ();
            changed ();
        }

        public void remember_rating (Mode mode) {
            if (mode == rating_mode) {
                return;
            }
            rating_mode = mode;
            try {
                save ();
            } catch (Error e) {
                warning ("Could not save %s: %s", path, e.message);
            }
        }

        private static string member (Json.Object object, string name) {
            return object.get_string_member_with_default (name, "");
        }

        private void load () {
            string text;
            try {
                FileUtils.get_contents (path, out text);
            } catch (FileError e) {
                return;
            }
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (text);
                unowned var root = parser.get_root ();
                if (root == null || root.get_node_type () != OBJECT) {
                    throw new IOError.INVALID_DATA ("Not an object");
                }
                unowned var object = root.get_object ();
                if (object.get_int_member_with_default ("version", 0) > VERSION) {
                    read_only = true;
                }
                parent_mode = Mode.from_name (member (object, "parent_mode"));
                rating_mode = Mode.from_name (member (object, "rating_mode"));
                allow_seek = object.get_boolean_member_with_default ("allow_seek", true);
                max_volume = object.get_double_member_with_default ("max_volume", 1.0).clamp (0.0, 1.0);

                var list = object.has_member ("channels") ? object.get_array_member ("channels") : null;
                for (uint i = 0; list != null && i < list.get_length (); i++) {
                    unowned var node = list.get_element (i);
                    if (node.get_node_type () != OBJECT) {
                        continue;
                    }
                    unowned var entry = node.get_object ();
                    var channel = new Channel () {
                        kind = member (entry, "kind") == "playlist" ? ChannelKind.PLAYLIST : ChannelKind.CHANNEL,
                        id = member (entry, "id"),
                        title = member (entry, "title")
                    };
                    if (Regex.match_simple ("\\A[A-Za-z0-9_-]{2,64}\\z", channel.id)) {
                        channels.add (channel);
                    }
                }
            } catch (Error e) {
                warning ("%s could not be read and was set aside: %s", path, e.message);
                FileUtils.rename (path, path + ".bad");
            }
        }

        private void save () throws Error {
            if (read_only) {
                throw new IOError.NOT_SUPPORTED (_("The channel list was written by a newer version of this app"));
            }
            var builder = new Json.Builder ();
            builder.begin_object ();
            builder.set_member_name ("version").add_int_value (VERSION);
            builder.set_member_name ("parent_mode").add_string_value (parent_mode.to_name ());
            builder.set_member_name ("rating_mode").add_string_value (rating_mode.to_name ());
            builder.set_member_name ("allow_seek").add_boolean_value (allow_seek);
            builder.set_member_name ("max_volume").add_double_value (max_volume);
            builder.set_member_name ("channels").begin_array ();
            for (var i = 0; i < channels.length; i++) {
                builder.begin_object ();
                builder.set_member_name ("kind").add_string_value (channels[i].kind.to_name ());
                builder.set_member_name ("id").add_string_value (channels[i].id);
                builder.set_member_name ("title").add_string_value (channels[i].title);
                builder.end_object ();
            }
            builder.end_array ();
            builder.end_object ();

            var generator = new Json.Generator () { root = builder.get_root (), pretty = true };
            DirUtils.create_with_parents (Path.get_dirname (path), 0700);
            // Written beside the file and renamed over it
            FileUtils.set_contents_full (path, generator.to_data (null), -1, CONSISTENT, 0600);
        }
    }
}
