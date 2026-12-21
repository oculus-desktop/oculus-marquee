/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

namespace Marquee {
    /* The model whisper.cpp recognises speech with, fetched the first time voice search is used and kept in the app's
     * data directory. It is one fixed file, so there is nothing to update. */
    public class SpeechModel : Object {
        public const string FILE = "ggml-small-q5_1.bin";
        public const string SOURCE = "https://huggingface.co/ggerganov/whisper.cpp";
        private const string REVISION = "5359861c739e955e79d9a303bcbc70fb988958b1";
        public const string SHA256 = "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb";
        private const int64 SIZE = 190085487;

        private string directory;
        private string source;
        private string checksum;
        private Soup.Session session;

        public string path {
            owned get { return Path.build_filename (directory, FILE); }
        }

        /* How much of the model has arrived, from 0 to 1 */
        public signal void progress (double fraction);

        /* Only a model that matched its checksum is ever given this name */
        public bool ready {
            get { return FileUtils.test (path, IS_REGULAR); }
        }

        public SpeechModel (string directory, string source = SOURCE, string checksum = SHA256) {
            this.directory = directory;
            this.source = source;
            this.checksum = checksum;
            session = new Soup.Session () { user_agent = "Marquee", timeout = 60 };
        }

        public async void fetch (Cancellable? cancellable = null) throws Error {
            if (ready) {
                return;
            }
            DirUtils.create_with_parents (directory, 0700);
            // A name of its own, so that a cancelled fetch still winding down can't remove this one's file
            var partial = "%s.%s.download".printf (path, Uuid.string_random ());
            try {
                var url = "%s/resolve/%s/%s".printf (source, REVISION, FILE);
                var received = new Download.Progress ();
                received.received.connect ((bytes) => progress ((double) bytes / SIZE));
                var actual = yield Download.to_file (session, url, source, partial, SIZE, cancellable, received);
                if (actual != checksum) {
                    throw new EngineError.VERIFY ("The checksum of %s does not match".printf (FILE));
                }
                if (FileUtils.rename (partial, path) != 0) {
                    throw new IOError.FAILED (strerror (errno));
                }
            } finally {
                FileUtils.unlink (partial);
            }
        }
    }
}
