/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Asks for an administrator's password, as changing the system's own parental controls does. polkit is spoken to
 * directly over D-Bus: the Flatpak runtime has no libpolkit. */
namespace Marquee {
    public class Authorization : Object {
        private const string ACTION = "com.endlessm.ParentalControls.AppFilter.ChangeOwn";
        private const string SERVICE = "org.freedesktop.PolicyKit1";
        private const string PATH = "/org/freedesktop/PolicyKit1/Authority";
        private const string INTERFACE = "org.freedesktop.PolicyKit1.Authority";
        private const uint ALLOW_INTERACTION = 1;

        private string temporary = "";

        /* Shows the password prompt if needed. False when it is turned down. */
        public async bool obtain () throws Error {
            var bus = yield Bus.get (BusType.SYSTEM);
            var subject = new VariantBuilder (new VariantType ("a{sv}"));
            subject.add ("{sv}", "name", new Variant.string (bus.unique_name));
            var parameters = new Variant ("((sa{sv})sa{ss}us)", "system-bus-name", subject, ACTION,
                                          new VariantBuilder (new VariantType ("a{ss}")), ALLOW_INTERACTION, "");
            var reply = yield bus.call (SERVICE, PATH, INTERFACE, "CheckAuthorization", parameters,
                                        new VariantType ("((bba{ss}))"), ALLOW_INTERACTIVE_AUTHORIZATION, int.MAX);
            var result = reply.get_child_value (0);
            var allowed = result.get_child_value (0).get_boolean ();
            string? id;
            if (result.get_child_value (2).lookup ("polkit.temporary_authorization_id", "s", out id)) {
                temporary = id;
            }
            return allowed;
        }

        /* Forgets the password that was given, so the next change asks again */
        public async void drop () {
            if (temporary == "") {
                return;
            }
            var id = temporary;
            temporary = "";
            try {
                var bus = yield Bus.get (BusType.SYSTEM);
                yield bus.call (SERVICE, PATH, INTERFACE, "RevokeTemporaryAuthorizationById",
                                new Variant ("(s)", id), null, NONE, -1);
            } catch (Error e) {
                warning ("Could not give back the authorization: %s", e.message);
            }
        }
    }
}
