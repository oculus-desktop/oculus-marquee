/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* The desktop's activity log (oculus-activity). Where it is absent, nothing is recorded and there is no history. */
namespace Marquee {
    [DBus (name = "com.oculusdesktop.Activity1")]
    private interface ActivityService : Object {
        public abstract async void record (HashTable<string, Variant> event) throws Error;
        public abstract async HashTable<string, Variant>[] get_mine (int64 since, uint limit) throws Error;
    }

    public class Watched : Object {
        public string url = "";
        public string title = "";
        public string source = "";
        public int64 time = 0;
    }

    public class ActivityClient : Object {
        private const string NAME = "com.oculusdesktop.Activity1";
        private const string PATH = "/com/oculusdesktop/Activity1";
        private const int DAYS = 28;

        private ActivityService? service = null;

        private async ActivityService proxy () throws Error {
            if (service == null) {
                service = yield Bus.get_proxy<ActivityService> (BusType.SESSION, NAME, PATH,
                                                                DO_NOT_LOAD_PROPERTIES | DO_NOT_CONNECT_SIGNALS);
            }
            return service;
        }

        /* The same @key again extends the event already recorded */
        public async void record (Video video, uint seconds, string key) {
            var event = new HashTable<string, Variant> (str_hash, str_equal);
            event["verb"] = "watched";
            event["kind"] = "video";
            event["url"] = video.url;
            event["title"] = video.title;
            event["source"] = video.channel;
            event["seconds"] = new Variant.uint32 (seconds);
            event["key"] = key;
            try {
                yield (yield proxy ()).record (event);
            } catch (Error e) {
                debug ("Not recorded: %s", e.message);
            }
        }

        private static string text (HashTable<string, Variant> values, string name) {
            var value = values[name];
            return value != null && value.is_of_type (VariantType.STRING) ? value.get_string () : "";
        }

        /* What this app recorded, newest first */
        public async GenericArray<Watched> history (uint limit) throws Error {
            var since = new DateTime.now_utc ().add_days (-DAYS).to_unix ();
            var events = yield (yield proxy ()).get_mine (since, limit);
            var result = new GenericArray<Watched> ();
            foreach (unowned var values in events) {
                var time = values["time"];
                result.add (new Watched () {
                    url = text (values, "url"),
                    title = text (values, "title"),
                    source = text (values, "source"),
                    time = time != null && time.is_of_type (VariantType.INT64) ? time.get_int64 () : 0
                });
            }
            return result;
        }
    }
}
