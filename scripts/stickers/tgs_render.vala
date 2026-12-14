// Stream straight RGBA frames to FFmpeg without staging frame images.
private static bool check_comp (Glottie.Animation animation, Glottie.Comp comp,
                                int depth, ref int layers_left) {
    if (depth < 0) return false;
    foreach (unowned Glottie.Layer layer in comp.layers) {
        if (--layers_left < 0) return false;
        if (layer.type != 0) continue;
        unowned Glottie.Comp? nested = animation.comp (layer.ref_id);
        if (nested != null && !check_comp (animation, nested, depth - 1, ref layers_left))
            return false;
    }
    return true;
}

private static void render (string path, int width, int height, double fps,
                            string[] encoder_args) throws Error {
    // The converter unpacks and size-checks the JSON before calling the renderer.
    string json;
    FileUtils.get_contents (path, out json);
    var limits = new Glottie.LottieLimits ();
    limits.max_framerate = 120;
    limits.max_side = 1024;
    limits.max_duration = double.MAX;
    var animation = Glottie.Lottie.from_json_text (json, limits);
    int layers_left = limits.max_layers;
    if (!animation.width.is_finite () || !animation.height.is_finite ()
        || !animation.framerate.is_finite () || !animation.in_point.is_finite ()
        || !animation.out_point.is_finite ()
        || !check_comp (animation, animation.root, limits.max_nesting, ref layers_left)) {
        throw new IOError.INVALID_DATA ("Invalid TGS composition");
    }

    int side = int.max (width, height);
    var renderer = new Glottie.Renderer (animation, side);
    // glottie centers the original canvas in a square. Strip the margins for
    // rectangular stickers so the byte stream matches the encoder dimensions.
    int left = (side - width) / 2;
    int top = (side - height) / 2;
    double step = fps > 0 ? animation.framerate / fps : 1;
    int frames = fps > 0 ? (int) Math.ceil ((animation.out_point - animation.in_point) / step) : 1;
    var encoder = new Subprocess.newv (encoder_args, SubprocessFlags.STDIN_PIPE);
    var input = encoder.get_stdin_pipe ();
    try {
        for (int i = 0; i < frames; i++) {
            uint8[] rgba = renderer.render (animation.in_point + i * step).to_rgba ();
            if (width == side && height == side) {
                input.write_all (rgba, null);
            } else {
                for (int row = 0; row < height; row++) {
                    int start = ((top + row) * side + left) * 4;
                    input.write_all (rgba[start:start + width * 4], null);
                }
            }
        }
        input.close ();
        encoder.wait_check ();
    } catch (Error error) {
        encoder.force_exit ();
        encoder.wait ();
        throw error;
    }
}

int main (string[] args) {
    int width = 0;
    int height = 0;
    double fps = 0;
    if (args.length < 6 || !int.try_parse (args[2], out width)
        || !int.try_parse (args[3], out height) || !double.try_parse (args[4], out fps)
        || width < 1 || width > 1024 || height < 1 || height > 1024
        || !fps.is_finite () || fps < 0 || fps > 60) {
        stderr.printf ("Usage: tgs-render INPUT.json WIDTH HEIGHT FPS ENCODER [ARGS...]\n");
        return 2;
    }

    try {
        render (args[1], width, height, fps, args[5:args.length]);
    } catch (Error error) {
        stderr.printf ("tgs-render: %s\n", error.message);
        if (error is Glottie.GlottieError.LOTTIE && error.message.has_suffix (" are not supported"))
            return 3;
        return 1;
    }
    return 0;
}
