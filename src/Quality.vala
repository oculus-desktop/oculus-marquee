/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Which picture size to ask YouTube for */
namespace Marquee {
    public class Quality : Object {
        /* The sizes offered, tallest first. Segmented streams go up to 1440p (VP9); 4K would be 40 Mbit/s or more. */
        public const int[] LEVELS = { 1440, 1080, 720, 480, 360 };
        public const int TOP = 1440;
        /* The plain streams are 1080p H.264 at most */
        private const int PLAIN_TOP = 1080;

        /* yt-dlp's format for the tallest picture up to a height. Segmented streams first: YouTube refuses many of the
         * plain addresses (403), at the start or partway in. */
        public static string format (int cap) {
            var height = cap.clamp (LEVELS[LEVELS.length - 1], TOP);
            return "bv*[height<=%d][protocol^=m3u8]+ba[protocol^=m3u8]".printf (height)
                + "/bv*[height<=%d][ext=mp4]+ba[ext=m4a]/b[ext=mp4]/best".printf (int.min (height, PLAIN_TOP));
        }

        /* H.264 where there is a choice: every computer can decode it */
        public static string order (int cap) {
            return "res:%d,vcodec:h264,acodec:m4a".printf (cap.clamp (LEVELS[LEVELS.length - 1], TOP));
        }

        /* What Auto asks for: as much as this computer can decode in hardware (VP9 is what 1440p comes as, and
         * decoding it in software is heavy), one step lower for every time playback has run dry on this connection. */
        public static int auto_cap (bool hardware_vp9, uint stalls) {
            var start = hardware_vp9 ? 0 : 1;
            var step = (int) uint.min (stalls, LEVELS.length);
            return LEVELS[int.min (start + step, LEVELS.length - 1)];
        }

        /* A list of heights, tallest first, with one more in it */
        public static int[] with_height (int[] heights, int height) {
            int[] result = {};
            var added = false;
            foreach (var known in heights) {
                if (known == height) {
                    return heights;
                }
                if (!added && height > known) {
                    result += height;
                    added = true;
                }
                result += known;
            }
            if (!added) {
                result += height;
            }
            return result;
        }

        public static string label (int height) {
            return "%dp".printf (height);
        }
    }
}
