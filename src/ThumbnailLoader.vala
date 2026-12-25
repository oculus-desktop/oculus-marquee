/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Thumbnails, fetched as they are shown and kept for this run */
namespace Marquee {
    public class ThumbnailLoader : Object {
        private const uint KEPT = 300;
        private const size_t LARGEST = 2 * 1024 * 1024;

        private Soup.Session session = new Soup.Session () { user_agent = "Marquee", timeout = 30 };
        private HashTable<string, Gdk.Texture> textures = new HashTable<string, Gdk.Texture> (str_hash, str_equal);

        private const string HOST = "https://i.ytimg.com/";

        private string host;

        /* Tests serve the pictures themselves, so that nothing reaches the network */
        public ThumbnailLoader (string? host = null) {
            this.host = host ?? HOST;
        }

        public async Gdk.Texture load (string url, Cancellable cancellable) throws Error {
            var texture = textures[url];
            if (texture != null) {
                return texture;
            }
            var message = new Soup.Message ("GET", url.has_prefix (HOST) ? host + url.substring (HOST.length) : url);
            var bytes = yield session.send_and_read_async (message, Priority.LOW, cancellable);
            if (message.status_code != 200 || bytes.get_size () > LARGEST) {
                throw new IOError.FAILED ("No thumbnail at %s".printf (url));
            }
            texture = Gdk.Texture.from_bytes (bytes);
            if (textures.length >= KEPT) {
                textures.remove_all ();
            }
            textures[url] = texture;
            return texture;
        }
    }
}
