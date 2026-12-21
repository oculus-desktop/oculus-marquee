/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

namespace Marquee {
    /* A plain Gtk.Application on purpose: Adw.Application would start libadwaita, whose stylesheet replaces the system's.
     * libadwaita's widgets are still used, under Granite.init. */
    public class Application : Gtk.Application {
        private ParentalControlService? policy = null;

        public Application () {
            Object (application_id: Config.APP_ID, flags: ApplicationFlags.DEFAULT_FLAGS);
        }

        protected override void startup () {
            base.startup ();
            Granite.init ();
            // Adw.Application would load this for us; a plain application has to
            var style = new Gtk.CssProvider ();
            style.load_from_resource ("/com/oculusdesktop/Marquee/style.css");
            Gtk.StyleContext.add_provider_for_display (Gdk.Display.get_default (), style,
                                                       Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
            Gtk.Window.set_default_icon_name (Config.APP_ID);

            var quit_action = new SimpleAction ("quit", null);
            quit_action.activate.connect (() => quit ());
            add_action (quit_action);
            set_accels_for_action ("app.quit", { "<Control>q" });
        }

        protected override void activate () {
            if (active_window != null) {
                active_window.present ();
                return;
            }

            // The loader for yt-dlp's answers and the engine itself stay in this app's own directories
            var store = new AllowlistStore (Path.build_filename (Environment.get_user_config_dir (), "marquee"));
            var engine = new YtDlpManager (
                Path.build_filename (Environment.get_user_data_dir (), "marquee", "engine"),
                Path.build_filename (Environment.get_user_cache_dir (), "marquee")
            );
            var account = new Account (Path.build_filename (Environment.get_user_data_dir (), "marquee", "account"));
            engine.account = account;
            var sandboxed = FileUtils.test ("/.flatpak-info", EXISTS);
            policy = new ParentalControlService (
                store, (uint32) Posix.getuid (),
                sandboxed ? Config.APP_ID : "",
                sandboxed ? null : new DesktopAppInfo (Config.APP_ID + ".desktop")
            );
            notify["screensaver-active"].connect (() => policy.set_screen_locked (screensaver_active));

            open_window.begin (store, engine, account);
        }

        /* The window comes up once the rules are known, so nothing is shown under the wrong ones */
        private async void open_window (AllowlistStore store, YtDlpManager engine, Account account) {
            hold ();
            yield policy.start ();
            var activity = new ActivityClient ();
            var suggestions = new Suggestions (engine, new Related (), activity);
            var model = new SpeechModel (Path.build_filename (Environment.get_user_data_dir (), "marquee", "speech"));
            var window = new MainWindow (this, store, engine, policy, activity, account, suggestions,
                                         new VoiceSearch (model));
            var settings = new Settings (Config.APP_ID);
            settings.bind ("window-width", window, "default-width", DEFAULT);
            settings.bind ("window-height", window, "default-height", DEFAULT);
            settings.bind ("window-maximized", window, "maximized", DEFAULT);
            window.present ();
            release ();

            // Fetch or refresh the video engine while the user looks around
            engine.ensure.begin (false, null, (obj, res) => {
                try {
                    engine.ensure.end (res);
                } catch (Error e) {
                    warning ("%s", e.message);
                }
            });
        }

        public static int main (string[] args) {
            Intl.setlocale (LocaleCategory.ALL, "");
            Intl.bindtextdomain (Config.GETTEXT_PACKAGE, Config.LOCALEDIR);
            Intl.bind_textdomain_codeset (Config.GETTEXT_PACKAGE, "UTF-8");
            Intl.textdomain (Config.GETTEXT_PACKAGE);
            Gst.init (ref args);
            return new Application ().run (args);
        }
    }
}
