/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* The Google account YouTube is signed in with. There is no client ID: the person signs in to YouTube's own page and
 * the cookies that page sets are kept in a file only this user can read, for the video engine to present. */
namespace Marquee {
    public class Account : Object {
        private string directory;

        /* Signed in or out, here or by another window */
        public signal void changed ();

        public string cookie_file {
            owned get { return Path.build_filename (directory, "cookies.txt"); }
        }

        public bool signed_in {
            get { return FileUtils.test (cookie_file, FileTest.IS_REGULAR); }
        }

        public Account (string directory) {
            this.directory = directory;
        }

        /* Whether a page on @host may be shown in the sign-in window. Google's sign-in moves between its own sites
         * and nowhere else. */
        public static bool trusted_host (string host) {
            var name = host.down ();
            foreach (unowned var suffix in new string[] { "youtube.com", "gstatic.com", "googleusercontent.com",
                                                          "ggpht.com", "googleapis.com" }) {
                if (name == suffix || name.has_suffix ("." + suffix)) {
                    return true;
                }
            }
            return Regex.match_simple ("(\\A|\\.)google\\.(com|[a-z]{2}|co\\.[a-z]{2}|com\\.[a-z]{2})\\z", name);
        }

        /* Only the cookies of the two sites the engine talks to are kept */
        public static bool wanted_domain (string domain) {
            var name = domain.down ();
            return name.has_suffix ("youtube.com") || name.has_suffix ("google.com");
        }

        /* One line of a Netscape cookie file, as yt-dlp reads them. @expires is in seconds, 0 for the session. */
        public static string cookie_line (string domain, string path, bool secure, bool http_only, int64 expires,
                                          string name, string value) {
            // Names and values can't hold tabs or line breaks, and a hostile page's cookie must not add lines
            if (name.contains ("\t") || name.contains ("\n") || name.contains ("\r") || value.contains ("\t")
                    || value.contains ("\n") || value.contains ("\r") || domain.contains ("\t")
                    || domain.contains ("\n") || path.contains ("\t") || path.contains ("\n")) {
                return "";
            }
            return "%s%s\t%s\t%s\t%s\t%lld\t%s\t%s\n".printf (http_only ? "#HttpOnly_" : "", domain,
                                                             domain.has_prefix (".") ? "TRUE" : "FALSE", path,
                                                             secure ? "TRUE" : "FALSE", expires, name, value);
        }

        /* Whether the cookies of a page are those of a signed-in account */
        public static bool has_login (string[] names) {
            foreach (unowned var name in names) {
                if (name == "SAPISID" || name == "__Secure-3PAPISID") {
                    return true;
                }
            }
            return false;
        }

        /* Keeps the cookies, as the whole of a cookie file's lines */
        public void store (string lines) throws Error {
            DirUtils.create_with_parents (directory, 0700);
            FileUtils.set_contents_full (cookie_file, "# Netscape HTTP Cookie File\n" + lines,
                                         -1, FileSetContentsFlags.CONSISTENT, 0600);
            changed ();
        }

        public void sign_out () {
            if (signed_in) {
                FileUtils.unlink (cookie_file);
                changed ();
            }
        }
    }
}
