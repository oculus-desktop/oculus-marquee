/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Fetching a file that is then checked against a known SHA-256: the video engine and the speech model */
namespace Marquee.Download {
    /* Says how far a download has come, for whoever wants to show it */
    public class Progress : Object {
        public signal void received (int64 bytes);
    }

    /* Downloads are made over TLS; only a test server on this computer, named by @base_url, may do without */
    public Soup.Message message (string url, string base_url) throws EngineError {
        var allowed = url.has_prefix ("https://")
                      || (base_url.has_prefix ("http://127.0.0.1:") && url.has_prefix ("http://127.0.0.1:"));
        var request = allowed ? new Soup.Message ("GET", url) : null;
        if (request == null) {
            throw new EngineError.UNAVAILABLE ("Refusing to download from %s".printf (url));
        }
        return request;
    }

    /* Saves @url to @path, giving up past @largest bytes, and returns its SHA-256 */
    public async string to_file (Soup.Session session, string url, string base_url, string path, int64 largest,
                                 Cancellable? cancellable, Progress? progress = null) throws Error {
        var request = message (url, base_url);
        var input = yield session.send_async (request, Priority.DEFAULT, cancellable);
        if (request.status_code != 200) {
            throw new EngineError.UNAVAILABLE ("HTTP %u for %s".printf (request.status_code, url));
        }
        var output = yield File.new_for_path (path).replace_async (null, false, PRIVATE, Priority.DEFAULT,
                                                                   cancellable);
        var sum = new Checksum (SHA256);
        int64 total = 0;
        while (true) {
            var chunk = yield input.read_bytes_async (128 * 1024, Priority.DEFAULT, cancellable);
            if (chunk.get_size () == 0) {
                break;
            }
            total += (int64) chunk.get_size ();
            if (total > largest) {
                throw new EngineError.VERIFY ("%s is larger than it should be".printf (url));
            }
            if (progress != null) {
                progress.received (total);
            }
            sum.update (chunk.get_data (), chunk.get_size ());
            size_t written;
            yield output.write_all_async (chunk.get_data (), Priority.DEFAULT, cancellable, out written);
        }
        yield output.close_async (Priority.DEFAULT, cancellable);
        return sum.get_string ();
    }
}
