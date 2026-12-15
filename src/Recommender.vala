/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Videos to suggest. YouTube's own choices come first: its home page for a signed-in account, and what it lists as
 * "up next" for the videos just watched otherwise. Only when those give too little does the desktop's own record of
 * what was watched pick the searches. The pieces that don't touch the network are in the Recommender namespace. */
namespace Marquee {
    public class Recommender : Object {
        /* How many videos a list of suggestions holds */
        public const uint LENGTH = 40;
        /* Fewer than this from YouTube and the searches add to them */
        public const uint ENOUGH = 12;
        private const double HALF_LIFE_DAYS = 7.0;

        /* The ID of the video an address names, if it names one */
        public static string? video_id (string url) {
            var link = Link.parse (url);
            return link != null && link.kind == VIDEO ? link.id : null;
        }

        /* The newest distinct videos watched, newest first as the history is */
        public static string[] recent_videos (GenericArray<Watched> history, uint max) {
            string[] found = {};
            foreach (unowned var event in history.data) {
                var id = video_id (event.url);
                if (id != null && !(id in found)) {
                    found += id;
                    if (found.length >= max) {
                        break;
                    }
                }
            }
            return found;
        }

        /* The channels watched most, a week's worth of time making a view count half as much */
        public static string[] top_channels (GenericArray<Watched> history, int64 now, uint max) {
            var scores = new HashTable<string, double?> (str_hash, str_equal);
            foreach (unowned var event in history.data) {
                if (event.source == "") {
                    continue;
                }
                var age_days = double.max (0, (double) (now - event.time)) / (24.0 * 60.0 * 60.0);
                var weight = Math.pow (0.5, age_days / HALF_LIFE_DAYS);
                scores[event.source] = (scores[event.source] ?? 0.0) + weight;
            }
            var names = new GenericArray<string> ();
            scores.foreach ((name, score) => names.add (name));
            names.sort_with_data ((a, b) => {
                var difference = scores[b] - scores[a];
                return difference > 0 ? 1 : difference < 0 ? -1 : strcmp (a, b);
            });
            string[] top = {};
            for (var i = 0; i < names.length && i < max; i++) {
                top += names[i];
            }
            return top;
        }

        /* A title as a few words to search for: what is in brackets (Official Video, 4K) and punctuation go */
        public static string search_term (string title) {
            try {
                var bracketed = new Regex ("[\\(\\[][^\\)\\]]*[\\)\\]]");
                var plain = bracketed.replace (title, -1, 0, " ");
                var words = new Regex ("[^\\p{L}\\p{N}']+").replace (plain, -1, 0, " ").strip ().split (" ");
                string[] kept = {};
                foreach (unowned var word in words) {
                    if (word != "" && kept.length < 7) {
                        kept += word;
                    }
                }
                return string.joinv (" ", kept);
            } catch (RegexError e) {
                return "";
            }
        }

        /* The titles worth searching for: recent, distinct and really titles (an address stands in for one that
         * was not known) */
        public static string[] recent_terms (GenericArray<Watched> history, uint max) {
            string[] terms = {};
            foreach (unowned var event in history.data) {
                if (event.title.has_prefix ("http")) {
                    continue;
                }
                var term = search_term (event.title);
                if (term.length >= 4 && !(term in terms)) {
                    terms += term;
                    if (terms.length >= max) {
                        break;
                    }
                }
            }
            return terms;
        }

        /* The lists taken in turn, one video from each, without repeats and without what was already watched */
        public static GenericArray<Video> merge (GenericArray<GenericArray<Video>> lists, GenericArray<Watched> history,
                                           uint max = LENGTH) {
            var seen = new HashTable<string, bool> (str_hash, str_equal);
            foreach (unowned var event in history.data) {
                var id = video_id (event.url);
                if (id != null) {
                    seen[id] = true;
                }
            }
            var merged = new GenericArray<Video> ();
            for (uint round = 0; merged.length < max; round++) {
                var more = false;
                foreach (unowned var list in lists.data) {
                    if (round >= list.length) {
                        continue;
                    }
                    more = true;
                    var video = list[(int) round];
                    if (video.id != "" && !seen.contains (video.id) && merged.length < max) {
                        seen[video.id] = true;
                        merged.add (video);
                    }
                }
                if (!more) {
                    break;
                }
            }
            return merged;
        }
    }

    public class Suggestions : Object {
        private const uint SEEDS = 4;

        private YtDlpManager engine;
        private Related related;
        private ActivityClient activity;

        public Suggestions (YtDlpManager engine, Related related, ActivityClient activity) {
            this.engine = engine;
            this.related = related;
            this.activity = activity;
        }

        /* @signed_in asks YouTube's home page; @strict is the restricted setting, for searches */
        public async GenericArray<Video> load (bool signed_in, bool strict, Cancellable cancellable) {
            if (signed_in) {
                try {
                    var feed = yield engine.feed (Recommender.LENGTH, strict, cancellable);
                    if (feed.length > 0) {
                        return feed;
                    }
                } catch (Error e) {
                    debug ("Home page: %s", e.message);
                }
            }

            var history = new GenericArray<Watched> ();
            try {
                history = yield activity.history (80);
            } catch (Error e) {
                debug ("No history: %s", e.message);
            }
            var lists = new GenericArray<GenericArray<Video>> ();
            foreach (unowned var id in Recommender.recent_videos (history, SEEDS)) {
                if (cancellable.is_cancelled ()) {
                    break;
                }
                try {
                    lists.add (yield related.fetch (id, cancellable));
                } catch (Error e) {
                    debug ("Up next for %s: %s", id, e.message);
                }
            }
            var merged = Recommender.merge (lists, history);
            if (merged.length >= Recommender.ENOUGH || cancellable.is_cancelled () || history.length == 0) {
                return merged;
            }

            // Too little from YouTube: search for what was watched
            var now = new DateTime.now_utc ().to_unix ();
            foreach (unowned var name in Recommender.top_channels (history, now, 2)) {
                try {
                    var found = yield engine.search (name, 10, strict, cancellable);
                    var own = new GenericArray<Video> ();
                    foreach (unowned var video in found.data) {
                        if (video.channel == name) {
                            own.add (video);
                        }
                    }
                    lists.add (own);
                } catch (Error e) {
                    debug ("Search for %s: %s", name, e.message);
                }
            }
            foreach (unowned var term in Recommender.recent_terms (history, 2)) {
                try {
                    lists.add (yield engine.search (term, 10, strict, cancellable));
                } catch (Error e) {
                    debug ("Search for %s: %s", term, e.message);
                }
            }
            return Recommender.merge (lists, history);
        }
    }
}
