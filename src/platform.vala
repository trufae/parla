namespace Dc.Platform {
#if MACOS
    [CCode (cheader_filename = "platform.h", cname = "parla_macos_show_link_cursor")]
    public extern void show_link_cursor ();
#endif

#if WINDOWS
    [CCode (cheader_filename = "platform.h", cname = "parla_win32_set_webxdc_association")]
    public extern bool set_webxdc_association (bool install) throws Error;
#endif

#if ANDROID
    [CCode (cheader_filename = "platform.h", cname = "parla_setup_android_environment")]
    public extern void setup_android_environment ();
#endif

    [CCode (has_target = false)]
    public delegate void RawMacosFileDropCallback (string path, double x,
                                                   double y, void* user_data);

    [CCode (has_target = false)]
    public delegate void RawAudioFinishedCallback (bool completed,
                                                   void* user_data);

    [CCode (has_target = false)]
    public delegate void RawAudioRecorderCallback (bool completed,
                                                   string? message,
                                                   void* user_data);

    [CCode (cheader_filename = "platform.h", cname = "parla_setup_macos_bundle_environment")]
    private extern void platform_setup_macos_bundle_environment ();

    [CCode (cheader_filename = "platform.h", cname = "parla_macos_fix_window_drag")]
    private extern void platform_macos_fix_window_drag ();

    [CCode (cheader_filename = "platform.h", cname = "parla_macos_install_file_drop_handler")]
    private extern void platform_macos_install_file_drop_handler (
        Gtk.Widget widget,
        RawMacosFileDropCallback callback,
        void* user_data);

    /* Native playback and voice-note recording backends. */
    [CCode (cheader_filename = "platform.h", cname = "parla_audio_backend_supported")]
    public extern bool audio_backend_supported ();

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_backend_new")]
    public extern void* audio_backend_new (
        string path, RawAudioFinishedCallback callback, void* user_data);

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_backend_play")]
    public extern bool audio_backend_play (void* handle);

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_backend_pause")]
    public extern void audio_backend_pause (void* handle);

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_backend_stop")]
    public extern void audio_backend_stop (void* handle);

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_backend_seek")]
    public extern void audio_backend_seek (void* handle,
                                                     int64 position_us);

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_backend_set_rate")]
    public extern void audio_backend_set_rate (void* handle,
                                                         double rate);

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_backend_get_position")]
    public extern int64 audio_backend_get_position (void* handle);

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_backend_get_duration")]
    public extern int64 audio_backend_get_duration (void* handle);

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_backend_is_playing")]
    public extern bool audio_backend_is_playing (void* handle);

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_backend_can_seek")]
    public extern bool audio_backend_can_seek (void* handle);

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_backend_free")]
    public extern void audio_backend_free (void* handle);

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_recorder_supported")]
    public extern bool audio_recorder_supported ();

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_recorder_new")]
    public extern void* audio_recorder_new (
        string path, RawAudioRecorderCallback callback, void* user_data);

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_recorder_stop")]
    public extern void audio_recorder_stop (void* handle);

    [CCode (cheader_filename = "platform.h", cname = "parla_audio_recorder_free")]
    public extern void audio_recorder_free (void* handle);

    /* Background/service mode is a freedesktop pattern: it depends on
       D-Bus-based single-instance ownership and activation. On macOS and
       Windows `--background` degrades to a normal launch. */
    public bool supports_background_mode () {
        return !is_macos () && !is_windows () && !is_sailfish ();
    }

    public void setup_macos_bundle_environment () {
        platform_setup_macos_bundle_environment ();
    }

    /* Makes dragging the header bar move the window reliably on macOS. */
    public void fix_macos_window_drag () {
        if (is_macos ()) platform_macos_fix_window_drag ();
    }

    public void install_macos_file_drop_handler (Gtk.Widget widget,
                                                 RawMacosFileDropCallback callback,
                                                 void* user_data) {
        if (!is_macos ()) return;
        platform_macos_install_file_drop_handler (widget, callback, user_data);
    }

    public bool has_primary_modifier (Gdk.ModifierType state) {
        var mask = is_macos () ? Gdk.ModifierType.META_MASK
                               : Gdk.ModifierType.CONTROL_MASK;
        return (state & mask) != 0;
    }


}
