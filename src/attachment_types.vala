namespace Dc {

    /** Semantic Delta Chat view types for outgoing attachments. */
    public class AttachmentTypes : Object {

        /** Select the engine's handler for an ordinary attachment.
            Stickers are marked explicitly by the sticker action. */
        public static string? infer_outgoing_view_type (
                string? file_path, string? file_name = null) {
            if (is_webxdc (file_path) || is_webxdc (file_name)) {
                return "Webxdc";
            }
            if (is_vcard (file_path, file_name)) return "Vcard";
            // Core only strips EXIF when a photo starts out as an Image.
            string name = (file_name ?? file_path ?? "").down ();
            if (name.has_suffix (".jpg") || name.has_suffix (".jpeg")
                || name.has_suffix (".jpe") || name.has_suffix (".png")
                || name.has_suffix (".webp")) return "Image";
            return null;
        }

        public static bool is_vcard (string? path, string? name = null,
                                     string? mime = null) {
            string type = mime ?? "";
            int separator = type.index_of_char (';');
            if (separator >= 0) type = type.substring (0, separator);
            type = type.strip ().down ();
            return (path ?? "").down ().has_suffix (".vcf")
                || (name ?? "").down ().has_suffix (".vcf")
                || type == "text/vcard" || type == "text/x-vcard"
                || type == "text/directory";
        }

        public static bool is_webxdc (string? value) {
            return value != null && value.down ().has_suffix (".xdc");
        }

        public static bool is_tgs (string? path, string? name = null,
                                   string? mime = null) {
            string type = mime ?? "";
            int separator = type.index_of_char (';');
            if (separator >= 0) type = type.substring (0, separator);
            return (path ?? "").down ().has_suffix (".tgs")
                || (name ?? "").down ().has_suffix (".tgs")
                || type.strip ().down () == "application/x-tgsticker";
        }
    }
}
