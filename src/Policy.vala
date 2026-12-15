/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* The rules, with nothing to do with how the system's settings are read */
namespace Marquee {
    /* In order of strictness */
    public enum Mode {
        OPEN,
        RESTRICTED,
        APPROVED;

        public string to_name () {
            switch (this) {
                case RESTRICTED: return "restricted";
                case APPROVED: return "approved";
                default: return "open";
            }
        }

        public static Mode from_name (string name) {
            switch (name) {
                case "restricted": return RESTRICTED;
                case "approved": return APPROVED;
                default: return OPEN;
            }
        }

        public Mode strictest (Mode other) {
            return other > this ? other : this;
        }
    }

    public enum Block {
        NONE,
        /* A parent does not allow this app */
        APP,
        /* Outside the hours the account may be used */
        TIME,
        /* The screen is locked */
        LOCKED
    }

    namespace Policy {
        /* The levels of an age rating, numbered as libmalcontent numbers them */
        public const int UNKNOWN = 0;
        public const int NONE = 1;
        public const int MILD = 2;
        public const int MODERATE = 3;
        public const int INTENSE = 4;

        /* What one section of an age rating asks for */
        public Mode from_rating (string section, int level) {
            if (level == UNKNOWN || level >= INTENSE) {
                return Mode.OPEN;
            }
            var seen = section.has_prefix ("violence-") || section.has_prefix ("sex-")
                       || section.has_prefix ("language-");
            return seen && level <= MILD ? Mode.APPROVED : Mode.RESTRICTED;
        }

        public Mode from_web_filter (bool filtering, bool only_listed, bool safe_search) {
            if (only_listed) {
                return Mode.APPROVED;
            }
            return filtering || safe_search ? Mode.RESTRICTED : Mode.OPEN;
        }

        /* Whether @now is inside the daily hours, all in seconds since midnight, and how long until that changes */
        public bool in_window (uint start, uint end, uint now, out uint until_change) {
            const uint DAY = 24 * 60 * 60;
            if (now < start) {
                until_change = start - now;
                return false;
            }
            if (now < end) {
                until_change = end - now;
                return true;
            }
            until_change = DAY - now + start;
            return false;
        }

        /* Outside Open mode every video is looked at again before it plays */
        public bool video_allowed (Mode mode, Video video, bool approved) {
            if (mode == Mode.OPEN) {
                return true;
            }
            if (video.is_live || video.is_short || video.age_limit >= 18) {
                return false;
            }
            return mode != Mode.APPROVED || approved;
        }
    }
}
