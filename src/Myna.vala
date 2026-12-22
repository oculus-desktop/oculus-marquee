/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

namespace Marquee {
    /* The desktop's dictation (Myna) recognises the speech: its server listens on a socket in the user's runtime
     * directory, and one WebSocket connection is one recognition. The recording goes in as 16 kHz mono PCM and the
     * text comes back; nothing leaves the computer, and nothing is written to disk. */
    public class Myna : Object {
        public string socket_path { get; private set; }

        public Myna (string? socket_path = null) {
            this.socket_path = socket_path ?? Path.build_filename (Environment.get_user_runtime_dir (), "myna", "server.sock");
        }

        /* Whether dictation is turned on: the server's socket is there to connect to */
        public bool available {
            get { return FileUtils.test (socket_path, EXISTS); }
        }

        /* Starts a recognition. The server loads its model when it begins, so beginning while the speaker is still
         * talking hides the wait. */
        public Recognition begin (string language) {
            var recognition = new Recognition (socket_path, language);
            recognition.connect_and_start.begin ();
            return recognition;
        }

        public class Recognition : Object {
            private const string VERSION = "1";
            private const int CHUNK_BYTES = 32000;

            private string path;
            private string language;
            private Soup.Session session;
            private Soup.WebsocketConnection? connection = null;
            private Error? failure = null;
            private bool greeted = false;
            private bool terminal = false;
            private string transcript = "";
            private SourceFunc? waiting = null;
            private SourceFunc? ready = null;

            internal Recognition (string path, string language) {
                this.path = path;
                this.language = language;
                session = (Soup.Session) Object.new (typeof (Soup.Session), "remote-connectable", new UnixSocketAddress (path),
                                                     "timeout", 20u, null);
            }

            internal async void connect_and_start () {
                try {
                    var message = new Soup.Message ("GET", "ws://localhost/");
                    connection = yield session.websocket_connect_async (message, null, null, Priority.DEFAULT, null);
                    connection.max_incoming_payload_size = 1 << 20;
                    connection.message.connect (on_message);
                    connection.closed.connect (() => {
                        if (!terminal) {
                            finish_with (new IOError.CONNECTION_CLOSED ("The speech server closed the connection"));
                        }
                    });
                    connection.error.connect ((e) => finish_with (e));
                } catch (Error e) {
                    failure = e;
                    terminal = true;
                }
                if (ready != null) {
                    var resume = (owned) ready;
                    ready = null;
                    Idle.add ((owned) resume);
                }
            }

            private void finish_with (Error? e) {
                if (terminal) {
                    return;
                }
                terminal = true;
                failure = e;
                if (waiting != null) {
                    var resume = (owned) waiting;
                    waiting = null;
                    Idle.add ((owned) resume);
                }
            }

            private void on_message (int type, Bytes data) {
                if (type != Soup.WebsocketDataType.TEXT) {
                    return;
                }
                try {
                    var object = Json.from_string ((string) data.get_data ()).get_object ();
                    if (object.has_member ("type")) {
                        if (object.get_string_member ("type") == "session.created" && !greeted) {
                            greeted = true;
                            var start = new Json.Builder ();
                            start.begin_object ();
                            start.set_member_name ("type").add_string_value ("session.start");
                            start.set_member_name ("protocol_version").add_string_value (VERSION);
                            start.set_member_name ("config").begin_object ();
                            start.set_member_name ("audio_format").begin_object ();
                            start.set_member_name ("sample_rate_hz").add_int_value (Speech.RATE);
                            start.set_member_name ("channels").add_int_value (1);
                            start.set_member_name ("sample_width_bytes").add_int_value (2);
                            start.end_object ();
                            if (language != "auto" && language != "") {
                                start.set_member_name ("language").add_string_value (language);
                            }
                            start.end_object ().end_object ();
                            connection.send_text (Json.to_string (start.get_root (), false));
                        }
                        return;
                    }

                    var data_object = object.has_member ("data") ? object.get_object_member ("data") : new Json.Object ();
                    switch (object.get_string_member_with_default ("event", "")) {
                        case "transcription.done":
                            transcript = data_object.get_string_member_with_default ("text", "");
                            finish_with (null);
                            break;
                        case "transcription.error":
                            finish_with (new IOError.FAILED ("%s: %s".printf (
                                data_object.get_string_member_with_default ("code", "internal"),
                                data_object.get_string_member_with_default ("message", ""))));
                            break;
                        default:
                            break;
                    }
                } catch (Error e) {
                    debug ("Unreadable message from the speech server: %s", e.message);
                }
            }

            /* Sends the recording and returns what was said. Cancelling closes the connection, which stops it. */
            public async string recognise (float[] samples, Cancellable? cancellable) throws Error {
                if (connection == null && !terminal) {
                    ready = recognise.callback;
                    yield;
                }
                if (failure != null) {
                    throw failure;
                }

                var cancelled_id = cancellable != null ? cancellable.connect (() => {
                    if (connection != null && connection.state == Soup.WebsocketState.OPEN) {
                        connection.close (Soup.WebsocketCloseCode.GOING_AWAY, null);
                    }
                    finish_with (new IOError.CANCELLED ("Cancelled"));
                }) : 0;

                // The greeting comes first; the server takes audio only after the start message
                var waited = 0;
                while (!greeted && !terminal && waited < 200) {
                    Timeout.add (50, recognise.callback);
                    yield;
                    waited++;
                }

                if (!terminal) {
                    // PCM, signed 16-bit little endian
                    var pcm = new uint8[samples.length * 2];
                    for (var i = 0; i < samples.length; i++) {
                        var value = (int16) (samples[i].clamp (-1.0f, 1.0f) * 32767.0f);
                        pcm[2 * i] = (uint8) (value & 0xff);
                        pcm[2 * i + 1] = (uint8) ((value >> 8) & 0xff);
                    }
                    for (var at = 0; at < pcm.length && !terminal; at += CHUNK_BYTES) {
                        var size = int.min (CHUNK_BYTES, pcm.length - at);
                        connection.send_binary (pcm[at:at + size]);
                    }
                    if (!terminal) {
                        connection.send_text ("{\"type\": \"session.finish\"}");
                    }
                }

                if (!terminal) {
                    waiting = recognise.callback;
                    yield;
                }
                if (cancellable != null && cancelled_id != 0) {
                    cancellable.disconnect (cancelled_id);
                }
                close ();
                if (failure != null) {
                    throw failure;
                }
                return transcript;
            }

            /* Gives up: closing before a result aborts the recognition */
            public void close () {
                if (connection != null && connection.state == Soup.WebsocketState.OPEN) {
                    connection.close (Soup.WebsocketCloseCode.NORMAL, null);
                }
                terminal = true;
            }
        }
    }
}
