namespace Dc {

#if !WINDOWS && !ANDROID && !SAILFISHOS
    /** Decode one still frame per preview. Keep the player and its audio
        pipeline out of chat and gallery rows until the user presses Play. */
    internal class VideoThumbnail : Object {
        private const string PATH_KEY = "parla-video-thumbnail";
        private static HashTable<string, Gdk.Texture>? cache = null;
        private static Queue<Source>? waiting = null;
        private static int active = 0;

#if MACOS
        [CCode (cname = "parla_video_thumbnail_async",
                finish_name = "parla_video_thumbnail_finish",
                cheader_filename = "platform.h")]
        private static extern async Gdk.Pixbuf? generate (string path,
                                                        Cancellable? cancellable = null);
#else
        private static async Gdk.Pixbuf? generate (string path) {
            var file = File.new_for_path (path);
            try {
                var info = yield file.query_info_async ("standard::type,thumbnail::path,thumbnail::is-valid",
                    FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
                if (info.get_file_type () != FileType.REGULAR) return null;
                string? cached = info.get_attribute_byte_string ("thumbnail::path");
                if (cached != null && info.get_attribute_boolean ("thumbnail::is-valid")) {
                    var input = yield File.new_for_path (cached).read_async ();
                    return yield new Gdk.Pixbuf.from_stream_at_scale_async (input, 520, 520, true);
                }
            } catch (Error e) {
                return null;
            }
            uint timeout = 0;
            try {
                string? ffmpeg = Environment.find_program_in_path ("ffmpeg");
                if (ffmpeg == null) return null;
                // Local containers only. Never resolve a playlist or network
                // input, start a hardware decoder, or write private frames to disk.
                string[] argv = {
                    ffmpeg, "-nostdin", "-v", "error", "-hwaccel", "none",
                    "-threads", "1", "-protocol_whitelist", "fd",
                    "-format_whitelist", "mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,mpeg,mpegts,avi,asf,ogg,flv",
                    "-fd", "0", "-i", "fd:", "-frames:v", "1",
                    "-an", "-sn", "-dn", "-filter_threads", "1",
                    "-vf", "scale='min(520,iw)':'min(520,ih)':force_original_aspect_ratio=decrease",
                    "-threads", "1", "-c:v", "png", "-f", "image2pipe", "pipe:1"
                };
                var launcher = new SubprocessLauncher (
                    SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_SILENCE);
                launcher.unsetenv ("FFREPORT");
                launcher.set_stdin_file_path (path);
                var proc = SubprocessUtil.spawnv (launcher, argv);
                timeout = Timeout.add_seconds (5, () => {
                    timeout = 0;
                    proc.force_exit ();
                    return Source.REMOVE;
                });
                Bytes? frame;
                yield proc.communicate_async (null, null, out frame, null);
                if (!proc.get_successful () || frame == null) return null;
                return yield new Gdk.Pixbuf.from_stream_async (new MemoryInputStream.from_bytes (frame));
            } catch (Error e) {
                return null;  // Play remains available without a thumbnail.
            } finally {
                if (timeout != 0) Source.remove (timeout);
            }
        }
#endif

        public static void bind (Gtk.Picture picture, string path) {
            unbind (picture);
            picture.set_data<string> (PATH_KEY, path);
            picture.map.connect (on_map);
            picture.paintable = cache != null ? cache.lookup (path) : null;
            if (picture.get_mapped ()) on_map (picture);
        }

        public static void unbind (Gtk.Picture picture) {
            if (picture.get_data<string> (PATH_KEY) == null) return;
            picture.map.disconnect (on_map);
            picture.steal_data<string> (PATH_KEY);
            picture.paintable = null;
        }

        private static void on_map (Gtk.Widget widget) {
            var picture = (Gtk.Picture) widget;
            // Map can fire repeatedly while the first frame is still decoding.
            picture.map.disconnect (on_map);
            var path = picture.get_data<string> (PATH_KEY);
            if (path != null && picture.paintable == null) load.begin (path, picture);
        }

        public static async void load (string path, Gtk.Picture? target) {
            bool bound = target != null && target.get_data<string> (PATH_KEY) != null;
            // Keep the weak ref local: valac clears owned struct parameters
            // both on return and when freeing the async task (double clear).
            WeakRef picture_ref = WeakRef (target);
            target = null;
            if (cache == null) cache = new HashTable<string, Gdk.Texture> (
                str_hash, str_equal);
            Gdk.Texture? texture = cache.lookup (path);
            if (texture == null) {
                // Slots are handed directly to waiters on the GTK main context.
                if (active == 2) {
                    if (waiting == null) waiting = new Queue<Source> ();
                    var resume = new IdleSource ();
                    resume.set_callback (load.callback);
                    waiting.push_tail (resume);
                    yield;
                } else {
                    active++;
                }
                try {
                    var current = picture_ref.get () as Gtk.Picture;
                    if (current == null || (bound && current.get_data<string> (PATH_KEY) != path))
                        return;
                    current = null;
                    texture = cache.lookup (path);
                    if (texture == null) {
                        var pixbuf = yield generate (path);
                        if (pixbuf == null) return;
                        texture = texture_from_pixbuf (pixbuf);
                        if (cache.size () >= 32) cache.remove_all ();
                        cache.insert (path, texture);
                    }
                } finally {
                    if (waiting != null && !waiting.is_empty ())
                        waiting.pop_head ().attach (MainContext.default ());
                    else
                        active--;
                }
            }
            var picture = picture_ref.get () as Gtk.Picture;
            if (picture != null && (!bound || picture.get_data<string> (PATH_KEY) == path))
                picture.paintable = texture;
        }
    }

#endif

    [CCode (lower_case_cprefix = "parla_pixbuf_animation_",
            cheader_filename = "pixbuf_animation_compat.h")]
    namespace PixbufAnimationCompat {
        [CCode (cheader_filename = "pixbuf_animation_compat.h")]
        internal extern Gdk.PixbufAnimation load (string path) throws Error;
        [CCode (cheader_filename = "pixbuf_animation_compat.h")]
        internal extern unowned Gdk.Pixbuf get_static_image (
            Gdk.PixbufAnimation animation);
        [CCode (cheader_filename = "pixbuf_animation_compat.h")]
        internal extern Gdk.PixbufAnimationIter get_iter (
            Gdk.PixbufAnimation animation);
        [CCode (cheader_filename = "pixbuf_animation_compat.h")]
        internal extern unowned Gdk.Pixbuf iter_get_pixbuf (
            Gdk.PixbufAnimationIter iter);
        [CCode (cheader_filename = "pixbuf_animation_compat.h")]
        internal extern int iter_get_delay_time (Gdk.PixbufAnimationIter iter);
        [CCode (cheader_filename = "pixbuf_animation_compat.h")]
        internal extern bool iter_advance (Gdk.PixbufAnimationIter iter);
        [CCode (cheader_filename = "pixbuf_animation_compat.h")]
        internal extern bool is_static_image (Gdk.PixbufAnimation animation);
        [CCode (cheader_filename = "pixbuf_animation_compat.h")]
        internal extern int get_width (Gdk.PixbufAnimation animation);
        [CCode (cheader_filename = "pixbuf_animation_compat.h")]
        internal extern int get_height (Gdk.PixbufAnimation animation);
    }

    /** Static first frame of an image file, downscaled to fit max_px in
        both dimensions (never upscaled). PixbufAnimation copes with
        animated GIF/WebP, where Pixbuf.from_file_at_scale refuses
        multi-frame files (stickers, typically). */
    internal Gdk.Pixbuf scaled_frame_from_file (string path,
                                                int max_px) throws Error {
        var anim = PixbufAnimationCompat.load (path);
        return scaled_frame_from_animation (anim, max_px);
    }

    internal Gdk.Pixbuf scaled_frame_from_animation (
            Gdk.PixbufAnimation anim, int max_px) {
        Gdk.Pixbuf frame = PixbufAnimationCompat.get_static_image (anim);
        double scale = double.min (1.0, double.min (
            (double) max_px / frame.width,
            (double) max_px / frame.height));
        if (scale < 1.0) {
            frame = frame.scale_simple (
                int.max (1, (int) (frame.width * scale + 0.5)),
                int.max (1, (int) (frame.height * scale + 0.5)),
                Gdk.InterpType.BILINEAR);
        }
        return frame;
    }

    internal Gdk.Texture texture_from_pixbuf (Gdk.Pixbuf pixbuf) {
        var format = pixbuf.has_alpha
            ? Gdk.MemoryFormat.R8G8B8A8
            : Gdk.MemoryFormat.R8G8B8;

        return new Gdk.MemoryTexture (
            pixbuf.width,
            pixbuf.height,
            format,
            pixbuf.read_pixel_bytes (),
            pixbuf.rowstride);
    }
}
