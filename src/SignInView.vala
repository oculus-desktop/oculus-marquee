/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* YouTube's own sign-in page, in a web view that keeps nothing: its data lives in memory and goes with the page.
 * When the page has signed in, its cookies for YouTube and Google are copied to the account's cookie file, which is
 * all Marquee keeps. The password is only ever typed into Google's page. */
namespace Marquee {
    public class SignInView : Adw.NavigationPage {
        private const string START = "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F";
        /* A browser Google's sign-in accepts; it turns away pages that look embedded */
        private const string AGENT = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15";

        /* Where signing in begins. Tests replace it, so that nothing reaches the network. */
        public static string start = START;

        private Account account;
        private WebKit.WebView web;
        private bool checking = false;
        private bool finished = false;

        /* The cookies were kept */
        public signal void done ();

        public SignInView (Account account) {
            Object (title: _("Sign In to YouTube"), tag: "signin");
            this.account = account;

            var network = new WebKit.NetworkSession.ephemeral ();
            var settings = new WebKit.Settings () { user_agent = AGENT, enable_developer_extras = false };
            web = (WebKit.WebView) Object.new (typeof (WebKit.WebView), "network-session", network, "settings",
                                               settings, "hexpand", true, "vexpand", true, null);
            web.decide_policy.connect (on_decision);
            web.load_changed.connect (on_load);

            var note = new Adw.Banner (_("You sign in on Google’s own page. YouTube will use what you watch here to suggest more."));
            note.revealed = true;
            var toolbar = new Adw.ToolbarView () { content = web };
            toolbar.add_top_bar (new Adw.HeaderBar ());
            toolbar.add_top_bar (note);
            child = toolbar;
            Marble.Flat.page (toolbar);
            web.load_uri (start);
        }

        private static string? host_of (string address) {
            try {
                return Uri.parse (address, UriFlags.NONE).get_host ();
            } catch (UriError e) {
                return null;
            }
        }

        /* Pages of Google and YouTube only. A link that leaves them is not followed. */
        private bool on_decision (WebKit.PolicyDecision decision, WebKit.PolicyDecisionType type) {
            if (type != NAVIGATION_ACTION && type != NEW_WINDOW_ACTION) {
                return false;
            }
            var navigation = (WebKit.NavigationPolicyDecision) decision;
            var address = navigation.navigation_action.get_request ().get_uri ();
            var host = host_of (address);
            var secure = address.has_prefix ("https://");
            if (host == null || !secure || !Account.trusted_host (host)) {
                decision.ignore ();
                return true;
            }
            if (type == NEW_WINDOW_ACTION) {
                // One window: a link that asks for another is shown here
                decision.ignore ();
                web.load_uri (address);
                return true;
            }
            return false;
        }

        private void on_load (WebKit.LoadEvent event) {
            if (event != FINISHED || finished) {
                return;
            }
            var host = web.uri != null ? host_of (web.uri) : null;
            // Only once Google has sent the person back to YouTube is the sign-in complete
            if (host != null && (host == "youtube.com" || host.has_suffix (".youtube.com"))
                    && !host.has_prefix ("accounts.")) {
                keep.begin ();
            }
        }

        private async void keep () {
            if (checking || finished) {
                return;
            }
            checking = true;
            var lines = new StringBuilder ();
            string[] names = {};
            var seen = new HashTable<string, bool> (str_hash, str_equal);
            var manager = web.network_session.get_cookie_manager ();
            try {
                foreach (unowned var site in new string[] { "https://www.youtube.com/", "https://www.google.com/" }) {
                    var cookies = yield manager.get_cookies (site, null);
                    foreach (unowned var cookie in cookies) {
                        if (!Account.wanted_domain (cookie.get_domain ())) {
                            continue;
                        }
                        var key = "%s %s %s".printf (cookie.get_domain (), cookie.get_path (), cookie.get_name ());
                        if (seen.contains (key)) {
                            continue;
                        }
                        seen[key] = true;
                        var expires = cookie.get_expires ();
                        lines.append (Account.cookie_line (
                            cookie.get_domain (), cookie.get_path (), cookie.get_secure (), cookie.get_http_only (),
                            expires != null ? expires.to_unix () : 0, cookie.get_name (), cookie.get_value ()
                        ));
                        names += cookie.get_name ();
                    }
                }
                if (Account.has_login (names)) {
                    finished = true;
                    account.store (lines.str);
                    done ();
                }
            } catch (Error e) {
                warning ("Could not keep the sign-in: %s", e.message);
            }
            checking = false;
        }
    }
}
