/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* What voice search decides without a microphone or a model: when the speaker has finished, and what to search for */
namespace Marquee.Speech {
    public const int RATE = 16000;
    /* The longest recording, in seconds */
    public const int LONGEST = 15;

    public enum Heard {
        /* Keep recording */
        LISTENING,
        /* Something was said, and it is over */
        FINISHED,
        /* Nothing was said */
        NOTHING
    }

    /* Finds the end of speech in mono samples at RATE by how loud they are against the room's noise */
    public class Endpoint : Object {
        private const int FRAME = RATE * 30 / 1000;
        private const double QUIETEST_SPEECH = 0.006;
        private const double LOUDEST_FLOOR = 0.02;
        /* Frames: a click is shorter than speech */
        private const int ONSET = 3;
        private const int TRAILING = 1200 / 30;
        private const int PATIENCE = 5000 / 30;
        private const int MOST = LONGEST * 1000 / 30;

        private double sum = 0;
        private int filled = 0;
        private int frames = 0;
        private int loud = 0;
        private int quiet = 0;
        private double floor = -1;
        private bool spoken = false;
        private Heard heard = LISTENING;

        public Heard feed (float[] samples) {
            foreach (var sample in samples) {
                if (heard != LISTENING) {
                    break;
                }
                sum += (double) sample * sample;
                if (++filled == FRAME) {
                    frame (Math.sqrt (sum / FRAME));
                    sum = 0;
                    filled = 0;
                }
            }
            return heard;
        }

        private void frame (double level) {
            frames++;
            // Falls with the room at once and rises slowly, so that speech is not taken for noise
            if (floor < 0 || level < floor) {
                floor = double.min (level, LOUDEST_FLOOR);
            }
            if (level > double.max (floor * 3, QUIETEST_SPEECH)) {
                quiet = 0;
                if (++loud >= ONSET) {
                    spoken = true;
                }
            } else {
                loud = 0;
                quiet++;
                floor = double.min (floor * 1.01 + 0.00001, LOUDEST_FLOOR);
            }

            if (spoken && (quiet >= TRAILING || frames >= MOST)) {
                heard = FINISHED;
            } else if (!spoken && frames >= PATIENCE) {
                heard = NOTHING;
            }
        }
    }

    /* The words to search for: without the recogniser's notes on noises, and without a sentence's full stop */
    public string clean (string transcript) {
        try {
            var text = new Regex ("\\[[^\\]]*\\]|\\([^)]*\\)|\\*[^*]*\\*|[♪♫\"“”]").replace (transcript, -1, 0, " ");
            text = new Regex ("\\s+").replace (text, -1, 0, " ").strip ();
            text = new Regex ("[.!,;:。！、]+$").replace (text, -1, 0, "").strip ();
            // Nothing but punctuation is nothing
            return new Regex ("[\\p{L}\\p{N}]").match (text) ? text : "";
        } catch (RegexError e) {
            error ("%s", e.message);
        }
    }

    /* The language to expect, from a locale such as "de_DE.UTF-8" */
    public string language (string locale) {
        var code = locale.split (".")[0].split ("@")[0].split ("_")[0].down ();
        return code.length == 2 || code.length == 3 ? code : "auto";
    }
}
