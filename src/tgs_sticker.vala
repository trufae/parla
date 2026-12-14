namespace Dc {

    internal class TgsSticker : Object {
        private static Mutex parser_mutex;
        private Glottie.Animation animation;
        private Glottie.Renderer renderer;

        public double framerate {
            get { return animation.framerate; }
        }

        public TgsSticker (string path, int max_px) throws Error {
            var limits = new Glottie.LottieLimits ();
            var input = File.new_for_path (path).read ();
            var data = new uint8[limits.max_file_bytes + 1];
            size_t length;
            input.read_all (data, out length);
            if (length < 2 || length > limits.max_file_bytes
                || data[0] != 0x1f || data[1] != 0x8b) {
                throw new IOError.INVALID_DATA (_("Invalid TGS sticker"));
            }

            // glottie lazily initializes shared DEFLATE tables when parsing.
            parser_mutex.lock ();
            try {
                animation = Glottie.Lottie.from_bytes (data[:(int) length], limits);
            } finally {
                parser_mutex.unlock ();
            }
            int layers_left = limits.max_layers;
            if (!animation.width.is_finite () || !animation.height.is_finite ()
                || !animation.framerate.is_finite ()
                || !animation.in_point.is_finite () || !animation.out_point.is_finite ()
                || !check_comp (animation.root, limits.max_nesting, ref layers_left)) {
                throw new IOError.INVALID_DATA (_("Invalid TGS sticker"));
            }
            int side = (int) Math.ceil (double.max (animation.width, animation.height));
            renderer = new Glottie.Renderer (animation, int.min (side, max_px));
        }

        /* Precomps can refer to each other. Bound the depth and the total
           expanded layers before handing the composition to the renderer. */
        private bool check_comp (Glottie.Comp comp, int depth, ref int layers_left) {
            if (depth < 0) return false;
            foreach (unowned Glottie.Layer layer in comp.layers) {
                if (--layers_left < 0) return false;
                if (layer.type != 0) continue;
                unowned Glottie.Comp? nested = animation.comp (layer.ref_id);
                if (nested != null && !check_comp (nested, depth - 1, ref layers_left))
                    return false;
            }
            return true;
        }

        public Gdk.Texture render (double elapsed = 0) {
            double span = animation.out_point - animation.in_point;
            double offset = Math.floor (Math.fmod (elapsed * animation.framerate, span));
            var frame = renderer.render (animation.in_point + offset);
            var bytes = new Bytes.take (frame.to_rgba ());
            return new Gdk.MemoryTexture (frame.width, frame.height,
                Gdk.MemoryFormat.R8G8B8A8, bytes, frame.width * 4);
        }
    }

    internal class TgsPlayback : Object {
        private TgsSticker sticker;
        private ImageFramePaintable paintable;
        private bool playing;
        private bool mapped;
        private uint timer;
        private int64 started_at;
        private double elapsed;
        private bool rendering;
        private double frame_time;
        private Gdk.Texture? next_frame;

        public TgsPlayback (Gtk.Picture picture, TgsSticker sticker, bool playing) {
            this.sticker = sticker;
            this.playing = playing;
            paintable = new ImageFramePaintable (sticker.render ());
            picture.paintable = paintable;
            picture.map.connect (() => {
                mapped = true;
                update_timer ();
            });
            picture.unmap.connect (() => {
                mapped = false;
                update_timer ();
            });
        }

        public void toggle_playing () {
            playing = !playing;
            update_timer ();
        }

        private void update_timer () {
            if (playing && mapped) {
                if (timer != 0) return;
                started_at = get_monotonic_time ();
                uint interval = (uint) Math.ceil (1000.0 / double.max (
                    1.0, double.min (30.0, sticker.framerate)));
                timer = Timeout.add (interval, advance);
            } else if (timer != 0) {
                Source.remove (timer);
                timer = 0;
                elapsed += (get_monotonic_time () - started_at) / 1000000.0;
            }
        }

        private bool advance () {
            if (rendering) return Source.CONTINUE;
            rendering = true;
            frame_time = elapsed + (get_monotonic_time () - started_at) / 1000000.0;
            var task = new Task (this, null, (source, result) => {
                var playback = (TgsPlayback) source;
                if (playback.timer != 0)
                    playback.paintable.set_texture (playback.next_frame);
                playback.next_frame = null;
                playback.rendering = false;
            });
            task.run_in_thread ((work, source, data, cancel) => {
                var playback = (TgsPlayback) source;
                playback.next_frame = playback.sticker.render (playback.frame_time);
                work.return_boolean (true);
            });
            return Source.CONTINUE;
        }
    }
}
