namespace Dc {
    [CCode (cheader_filename = "call_media.h", cname = "PARLA_GST_AUDIO_CAPTURE")]
    internal const string GSTREAMER_AUDIO_CAPTURE;

    [CCode (cheader_filename = "call_media.h", cname = "ParlaCallMediaEvent",
            cprefix = "PARLA_CALL_MEDIA_", has_type_id = false)]
    internal enum CallMediaEvent { WAITING, LOCAL_SDP, CONNECTED, DISCONNECTED, FAILED }

    [Compact]
    [CCode (cheader_filename = "call_media.h", cname = "ParlaCallMedia",
            cprefix = "parla_call_media_", free_function = "parla_call_media_free")]
    internal class CallMedia {
        public static bool supported ();
        public static bool video_supported ();
        [CCode (cname = "parla_call_media_open")]
        public static CallMedia? open ([CCode (type = "gpointer")] Gtk.Window window,
                                       string? offer, string ice_json);
        public static CallMedia? open_video (string? offer, string ice_json);
        public bool has_video ();
        public bool set_camera_enabled (bool enabled);
        public Gdk.Texture? pull_video_frame (bool local);
        public bool set_answer (string sdp);
        public void set_muted (bool muted);
        public CallMediaEvent poll (out string? data);
    }
}
