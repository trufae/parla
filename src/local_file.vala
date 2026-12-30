namespace Dc {

    /* GTK's Android content files can return a non-null get_path() that is
       only a URI component. The RPC process needs an actual filesystem file. */
    public class LocalFile : Object {
        public string path { get; private set; default = ""; }
        public string name { get; private set; default = "attachment"; }
        public bool temporary { get; private set; default = false; }

        public static async FileInfo query_info (File file, string attributes) throws Error {
#if ANDROID
            // GTK's content resolver calls require an attached JNI thread.
            if (file.has_uri_scheme ("content"))
                return file.query_info (attributes, FileQueryInfoFlags.NONE);
#endif
            return yield file.query_info_async (attributes, FileQueryInfoFlags.NONE);
        }

        public static LocalFile from_path (string path) {
            var result = new LocalFile ();
            result.path = path;
            result.name = Path.get_basename (path);
            return result;
        }

        public static async LocalFile from_file (GLib.File file,
                                                  string? name = null) throws Error {
            var result = new LocalFile ();
            result.name = name ?? file.get_basename () ?? "attachment";
            string? path = file.is_native () ? file.get_path () : null;
            if (path != null) {
                result.path = path;
                return result;
            }

            if (name == null) {
                try {
                    var info = yield query_info (file, FileAttribute.STANDARD_DISPLAY_NAME);
                    string? display_name = info.get_display_name ();
                    if (display_name != null && display_name.length > 0)
                        result.name = display_name;
                } catch (Error e) {
                    // Some content providers allow reading but expose no metadata.
                }
            }
            string basename = Path.get_basename (result.name);
            int dot = basename.last_index_of_char ('.');
            string suffix = dot > 0 ? basename.substring (dot) : "";
            GLib.FileIOStream stream;
            var tmp = GLib.File.new_tmp ("parla-XXXXXX" + suffix, out stream);
            result.path = tmp.get_path ();
            result.temporary = true;
#if ANDROID
            if (file.has_uri_scheme ("content")) {
                // Open the resolver stream on the JNI thread. GTK's stream
                // implementation attaches worker threads for reading.
                var input = file.read ();
                yield stream.output_stream.splice_async (input,
                    OutputStreamSpliceFlags.CLOSE_SOURCE | OutputStreamSpliceFlags.CLOSE_TARGET);
                yield stream.close_async ();
                return result;
            }
#endif
            stream.close ();
            yield file.copy_async (tmp, FileCopyFlags.OVERWRITE,
                                   Priority.DEFAULT, null, null);
            return result;
        }

        /* Transfer cleanup to the composer's existing temporary-file owner. */
        public string take_path () {
            temporary = false;
            return path;
        }

        ~LocalFile () {
            if (temporary) FileUtils.unlink (path);
        }
    }
}
