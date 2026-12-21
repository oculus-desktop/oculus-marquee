/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

namespace Marquee {
    /* One spoken search: record until the speaker stops, then recognise it on this computer. The recording is only
     * ever in memory. */
    public class VoiceSearch : Object {
        public enum State {
            IDLE,
            /* Fetching the speech model, the first time */
            PREPARING,
            LISTENING,
            WORKING
        }

        /* A microphone that gives nothing for this long is not there */
        private const int64 DEAF_AFTER = 3 * TimeSpan.SECOND;
        private const uint POLL_MILLISECONDS = 50;

        private SpeechModel model;
        private Cancellable? session = null;
        private Gst.Pipeline? pipeline = null;
        private Gst.App.Sink sink;
        private uint poll = 0;
        private Speech.Endpoint endpoint;
        private float[] recording;
        private int recorded;
        private int64 started;

        public State state { get; private set; default = IDLE; }
        /* How much of the speech model has arrived while PREPARING, from 0 to 1 */
        public double downloaded { get; private set; }

        /* What was said, ready to search for */
        public signal void heard (string text);
        /* Why there is no search */
        public signal void message (string text);

        public VoiceSearch (SpeechModel model) {
            this.model = model;
            model.progress.connect ((fraction) => downloaded = fraction);
        }

        public void toggle () {
            if (state == IDLE) {
                begin.begin ();
            } else {
                cancel ();
            }
        }

        /* Stops at once, and throws away what was recorded */
        public void cancel () {
            if (session == null) {
                return;
            }
            session.cancel ();
            finish ();
        }

        private void finish () {
            stop_recording ();
            recording = null;
            session = null;
            state = IDLE;
        }

        private void fail (string text) {
            finish ();
            message (text);
        }

        private async void begin () {
            var mine = new Cancellable ();
            session = mine;
            if (!model.ready) {
                downloaded = 0;
                state = PREPARING;
                try {
                    yield model.fetch (mine);
                } catch (Error e) {
                    if (!mine.is_cancelled ()) {
                        warning ("Could not fetch the speech model: %s", e.message);
                        fail (_("Voice search could not be downloaded"));
                    }
                    return;
                }
                if (mine.is_cancelled ()) {
                    return;
                }
            }
            listen ();
        }

        private void listen () {
            try {
                pipeline = (Gst.Pipeline) Gst.parse_launch (
                    "autoaudiosrc ! audioconvert ! audioresample ! appsink name=sink sync=false " +
                    "caps=audio/x-raw,format=F32LE,layout=interleaved,channels=1,rate=%d".printf (Speech.RATE));
            } catch (Error e) {
                warning ("Could not record: %s", e.message);
                fail (_("The microphone could not be used"));
                return;
            }
            sink = (Gst.App.Sink) pipeline.get_by_name ("sink");
            endpoint = new Speech.Endpoint ();
            recording = new float[Speech.RATE * Speech.LONGEST];
            recorded = 0;
            started = get_monotonic_time ();
            if (pipeline.set_state (PLAYING) == FAILURE) {
                fail (_("The microphone could not be used"));
                return;
            }
            state = LISTENING;
            poll = Timeout.add (POLL_MILLISECONDS, on_poll);
        }

        private bool on_poll () {
            var error = pipeline.get_bus ().pop_filtered (ERROR);
            if (error != null) {
                Error e;
                string details;
                error.parse_error (out e, out details);
                warning ("Could not record: %s", e.message);
                poll = 0;
                fail (_("The microphone could not be used"));
                return Source.REMOVE;
            }

            var heard_so_far = Speech.Heard.LISTENING;
            while (heard_so_far == LISTENING) {
                var sample = sink.try_pull_sample (0);
                if (sample == null) {
                    break;
                }
                Gst.MapInfo map;
                var buffer = sample.get_buffer ();
                if (!buffer.map (out map, READ)) {
                    continue;
                }
                unowned float[] samples = (float[]) map.data;
                samples.length = (int) (map.size / sizeof (float));
                var room = int.min (samples.length, recording.length - recorded);
                Memory.copy (&recording[recorded], samples, room * sizeof (float));
                recorded += room;
                heard_so_far = endpoint.feed (samples);
                buffer.unmap (map);
            }

            if (recorded == 0 && get_monotonic_time () - started > DEAF_AFTER) {
                poll = 0;
                fail (_("No sound is coming from the microphone"));
                return Source.REMOVE;
            }
            if (heard_so_far == LISTENING) {
                return Source.CONTINUE;
            }
            poll = 0;
            if (heard_so_far == NOTHING) {
                fail (_("Nothing was heard"));
            } else {
                recognise.begin ();
            }
            return Source.REMOVE;
        }

        private void stop_recording () {
            if (poll != 0) {
                Source.remove (poll);
                poll = 0;
            }
            if (pipeline != null) {
                pipeline.set_state (NULL);
                pipeline = null;
                sink = null;
            }
        }

        private async void recognise () {
            var mine = session;
            stop_recording ();
            state = WORKING;
            var samples = recording[0:recorded];
            recording = null;
            var path = model.path;
            var language = Speech.language (Intl.get_language_names ()[0]);
            string? transcript = null;
            SourceFunc resume = recognise.callback;
            new Thread<void> ("speech", () => {
                transcript = WhisperShim.transcribe (path, samples, language, mine);
                Idle.add ((owned) resume);
            });
            yield;

            // Cancelled, and perhaps another search begun since
            if (mine.is_cancelled ()) {
                return;
            }
            if (transcript == null) {
                fail (_("What you said could not be recognised"));
                return;
            }
            var text = Speech.clean (transcript);
            if (text == "") {
                fail (_("Nothing was heard"));
                return;
            }
            finish ();
            heard (text);
        }
    }
}
