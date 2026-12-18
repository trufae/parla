namespace Dc {

    public class VoiceCall : Adw.Window {
        private enum State { INCOMING, PREPARING, RINGING, CONNECTING, CONNECTED, ENDED }
        internal const int RING_TIMEOUT = 125;

        private RpcClient rpc;
        private int account_id;
        private int chat_id;
        private int msg_id;
        private bool incoming;
        private bool video;
        private bool alerts_enabled;
        private bool caller_loaded;
        private CallRingtone? ringtone;
        private State state = State.PREPARING;
        private CallMedia? media;
        private CallVerification verification = new CallVerification ();
        private Cancellable setup = new Cancellable ();
        private uint timer;
        private uint frame_callback;
        private int64 deadline;
        private bool placing;
        private bool answer_submitted;
        private bool signal_late_end;
        private bool sending_end;
        private Json.Object? early_event;
        private Gtk.Label peer;
        private Gtk.Label status;
        private Gtk.Label ringing_profile;
        private Gtk.Image ringing_icon;
        private Gtk.Button answer;
        private Gtk.ToggleButton mute;
        private Gtk.ToggleButton camera_off;
        private Gtk.Button hangup;
        private Gtk.Label encryption;
        private CallVerificationButton verify_call;
        private Gtk.Overlay video_view;
        private Gtk.Picture remote_picture;
        private Gtk.Picture preview;

        public bool active { get { return state != State.ENDED; } }

        public static bool supported () { return CallMedia.supported (); }
        public static bool video_supported () { return CallMedia.video_supported (); }

        public VoiceCall (Gtk.Application app, RpcClient rpc, int account_id,
                          int chat_id, string? name, int msg_id, bool notify_incoming,
                          bool video = false, Gtk.Window? ringing_parent = null) {
            Object (application: app, title: video ? _("Video call") : _("Voice call"), default_width: 360,
                    resizable: false);
            this.rpc = rpc;
            this.account_id = account_id;
            this.chat_id = chat_id;
            this.msg_id = msg_id;
            this.video = video;
            incoming = msg_id != 0;

            var layout = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            layout.append (new Adw.HeaderBar ());
            var body = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            body.set_margin_start (24);
            body.set_margin_end (24);
            body.set_margin_top (16);
            body.set_margin_bottom (24);
            string incoming_title = video ? _("Incoming video call") : _("Incoming voice call");
            ringing_icon = new Gtk.Image.from_icon_name (video ? "camera-video-symbolic" : "call-start-symbolic");
            ringing_icon.pixel_size = 48;
            body.append (ringing_icon);
            peer = new Gtk.Label (name ?? incoming_title);
            peer.add_css_class ("title-2");
            peer.wrap = true;
            peer.max_width_chars = 28;
            body.append (peer);
            ringing_profile = new Gtk.Label (null);
            ringing_profile.wrap = true;
            ringing_profile.justify = Gtk.Justification.CENTER;
            ringing_profile.add_css_class ("dim-label");
            ringing_profile.visible = false;
            body.append (ringing_profile);
            status = new Gtk.Label (null);
            status.wrap = true;
            status.justify = Gtk.Justification.CENTER;
            body.append (status);

            video_view = new Gtk.Overlay ();
            video_view.visible = false;
            video_view.vexpand = true;
            video_view.add_css_class ("card");
            video_view.overflow = Gtk.Overflow.HIDDEN;
            remote_picture = new Gtk.Picture ();
            remote_picture.alternative_text = _("Remote video");
            remote_picture.set_size_request (240, 180);
            video_view.child = remote_picture;
            preview = new Gtk.Picture ();
            preview.alternative_text = _("Camera preview");
            preview.set_size_request (128, 96);
            preview.halign = Gtk.Align.END;
            preview.valign = Gtk.Align.END;
            preview.margin_end = 8;
            preview.margin_bottom = 8;
            preview.visible = false;
            video_view.add_overlay (preview);
            body.append (video_view);

            encryption = new Gtk.Label (null);
            encryption.halign = Gtk.Align.CENTER;
            encryption.wrap = true;
            encryption.justify = Gtk.Justification.CENTER;
            encryption.max_width_chars = 24;
            encryption.visible = false;
            body.append (encryption);

            var controls = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            controls.halign = Gtk.Align.CENTER;
            answer = new Gtk.Button.with_label (_("Answer"));
            answer.add_css_class ("suggested-action");
            answer.clicked.connect (() => { answer_incoming (account_id, msg_id); });
            controls.append (answer);
            mute = new Gtk.ToggleButton.with_label (_("Mute microphone"));
            mute.toggled.connect (sync_mute);
            controls.append (mute);
            camera_off = new Gtk.ToggleButton.with_label (_("Turn off camera"));
            camera_off.toggled.connect (toggle_camera);
            controls.append (camera_off);
            hangup = new Gtk.Button ();
            hangup.clicked.connect (() => { close (); });
            controls.append (hangup);
            body.append (controls);
            verify_call = new CallVerificationButton ();
            body.append (verify_call);
            layout.append (body);
            content = layout;

            close_request.connect (() => {
                if (active) finish (_("Call ended"), true);
                return false;
            });
            timer = Timeout.add (100, tick);
            if (incoming) {
                if (ringing_parent != null) {
                    if (ringing_parent.get_mapped ()) transient_for = ringing_parent;
                    modal = true;
                }
                title = incoming_title;
                update (State.INCOMING, _("Ringing"), RING_TIMEOUT);
                set_alerts_enabled (notify_incoming);
                load_peer.begin ();
                if (account_id != rpc.account_id) load_ringing_profile.begin ();
            } else {
                prepare.begin ();
            }
        }

        internal static bool can_call (Json.Object? chat, bool incoming) {
            if (chat == null || RpcParsers.parse_chat_kind (chat) != ChatKind.DIRECT)
                return false;
            bool legacy = chat.has_member ("isEncrypted");
            if (legacy && !json_bool (chat, "isEncrypted")) return false;
            // A request cannot send until accept_incoming_call accepts it.
            if (json_bool (chat, "isContactRequest")) return incoming;
            // Core 2.71 dropped isEncrypted. A missing key still prevents sending.
            return chat.has_member ("canSend") ? json_bool (chat, "canSend") : legacy;
        }

        private bool check_chat (Json.Object? chat) {
            if (!can_call (chat, incoming)) return false;
            encryption.label = chat.has_member ("isEncrypted")
                ? _("This call and this chat are end-to-end encrypted.")
                : _("This call and all your chats are end-to-end encrypted.");
            encryption.visible = true;
            return true;
        }

        private async void load_peer () {
            try {
                var chat = yield rpc.get_full_chat_by_id_for (account_id, chat_id, setup);
                if (chat != null && active)
                    peer.label = json_str (chat, "name") ?? peer.label;
                if (state == State.INCOMING) check_chat (chat);
            } catch (Error e) {}
            caller_loaded = true;
            if (state == State.INCOMING && alerts_enabled) notify_incoming_call ();
        }

        private async void load_ringing_profile () {
            try {
                var name = yield rpc.get_config ("displayname", account_id);
                if (state != State.INCOMING) return;
                if (name == null || name.strip () == "")
                    name = yield rpc.get_account_address (account_id);
                if (state == State.INCOMING && name != null && name.strip () != "") {
                    ringing_profile.label = _("For profile %s").printf (name);
                    ringing_profile.visible = true;
                }
            } catch (Error e) {}
        }

        private string notification_id () {
            return "incoming-call-%d-%d".printf (account_id, msg_id);
        }

        private void notify_incoming_call () {
            var notification = new Notification (video ? _("Incoming video call") : _("Incoming voice call"));
            notification.set_priority (NotificationPriority.URGENT);
            notification.set_icon (new ThemedIcon (video ? "camera-video-symbolic" : "call-start-symbolic"));
            notification.set_body (peer.label);
            var target = new Variant ("(ii)", account_id, msg_id);
            notification.set_default_action_and_target_value ("app.show-call", target);
            notification.add_button_with_target_value (_("Answer"), "app.answer-call", target);
            notification.add_button_with_target_value (_("Decline"), "app.decline-call", target);
            application?.send_notification (notification_id (), notification);
        }

        internal void set_alerts_enabled (bool enabled) {
            if (state != State.INCOMING || enabled == alerts_enabled) return;
            alerts_enabled = enabled;
            if (enabled) {
                ringtone = new CallRingtone (get_display ());
                if (caller_loaded) notify_incoming_call ();
            } else {
                ringtone?.stop ();
                ringtone = null;
                application?.withdraw_notification (notification_id ());
            }
        }

        internal void activate_notification (int account, int id, string action) {
            if (state != State.INCOMING || account != account_id || id != msg_id) return;
            if (action == "decline-call") {
                close ();
                return;
            }
            present ();
            if (action == "answer-call") answer_incoming (account, id);
        }

        private void update (State next, string message, int seconds = 0) {
            if (state == State.INCOMING && next != State.INCOMING) {
                set_alerts_enabled (false);
                modal = false;
                transient_for = null;
                ringing_profile.visible = false;
            }
            state = next;
            deadline = seconds == 0 ? 0 : get_monotonic_time () + seconds * TimeSpan.SECOND;
            status.label = message;
            ringing_icon.visible = next == State.INCOMING;
            answer.visible = next == State.INCOMING;
            mute.visible = next == State.CONNECTING || next == State.CONNECTED;
            camera_off.visible = next == State.CONNECTED && media != null && media.has_video ();
            if (next != State.CONNECTED) verify_call.set_code (null);
            if (next == State.ENDED) encryption.visible = false;
            hangup.label = next == State.INCOMING ? _("Decline")
                : next == State.ENDED ? _("Close") : _("Hang up");
            if (next == State.ENDED) hangup.remove_css_class ("destructive-action");
            else hangup.add_css_class ("destructive-action");
            sync_mute ();
        }

        private void media_connected (string data) {
            string? code;
            if (!verification.check (data, incoming, null, out code)) {
                finish (_("Call ended because the other device’s certificate did not match."), true);
                return;
            }
            update (State.CONNECTED, video && !media.has_video ()
                ? _("Connected with audio only") : _("Connected"));
            verify_call.set_code (code);
        }

        private void sync_mute () {
            if (media != null) media.set_muted (state != State.CONNECTED || mute.active);
        }

        private void toggle_camera () {
            if (media == null || !media.has_video ()) return;
            if (!media.set_camera_enabled (!camera_off.active)) {
                camera_off.active = true;
                status.label = _("Could not start the camera");
                return;
            }
            camera_off.label = camera_off.active ? _("Turn on camera") : _("Turn off camera");
            if (camera_off.active) {
                preview.paintable = null;
                preview.visible = false;
            }
        }

        private void show_video () {
            resizable = true;
            set_default_size (640, 540);
            video_view.visible = true;
            frame_callback = video_view.add_tick_callback (() => {
                var remote = media.pull_video_frame (false);
                if (remote != null) remote_picture.paintable = remote;
                var local = media.pull_video_frame (true);
                if (local != null) {
                    preview.paintable = local;
                    preview.visible = true;
                }
                return Source.CONTINUE;
            });
        }

        private void hide_video () {
            if (frame_callback != 0) video_view.remove_tick_callback (frame_callback);
            frame_callback = 0;
            video_view.visible = false;
            remote_picture.paintable = null;
            preview.paintable = null;
            preview.visible = false;
        }

        internal bool answer_incoming (int account, int id) {
            if (!incoming || !active || account != account_id || id != msg_id) return false;
            if (state == State.INCOMING) prepare.begin ();
            return true;
        }

        internal static string? ringing_call_offer (Json.Object? info) {
            if (info == null || (json_bool (info, "hasVideo") && !video_supported ())) return null;
            var state = json_obj (info, "state");
            if (state == null || json_str (state, "kind") != "Alerting") return null;
            string? offer = json_str (info, "sdpOffer");
            return offer != "" ? offer : null;
        }

        private async string? ringing_offer () throws Error {
            var info = yield rpc.get_call_info (account_id, msg_id, setup);
            string? offer = ringing_call_offer (info);
            if (offer != null && active && media == null) {
                video = json_bool (info, "hasVideo");
                title = video ? _("Video call") : _("Voice call");
            }
            if (offer == null && active) finish (_("This call is no longer ringing"), false);
            return offer;
        }

        private async void prepare () {
            update (State.PREPARING, _("Preparing call…"), 30);
            try {
                var chat = yield rpc.get_full_chat_by_id_for (account_id, chat_id, setup);
                if (!active) return;
                if (!check_chat (chat)) {
                    finish (_("Calls require an encrypted one-to-one chat"), false);
                    return;
                }
                string? offer = incoming ? (yield ringing_offer ()) : null;
                if (!active || (incoming && offer == null)) return;
                var ice = yield rpc.get_ice_servers (account_id, setup);
                if (!active) return;
                if (video) media = CallMedia.open_video (offer, ice);
                else media = CallMedia.open (this, offer, ice);
                if (offer != null) verification.set_remote (offer);
                if (media == null)
                    finish (media_start_error (), true);
                else if (media.has_video ())
                    show_video ();
            } catch (Error e) {
                if (active) finish (_("Could not prepare the call"), true);
            }
        }

        private string media_start_error () {
            return video ? _("Could not start the video call. Check the camera, microphone, and speakers.")
                : _("Could not start call audio. Check the microphone and speakers.");
        }

        private bool tick () {
            if (deadline != 0 && get_monotonic_time () >= deadline) {
                timer = 0;
                bool ringing = state == State.INCOMING || state == State.RINGING;
                finish (ringing ? _("No answer") : _("The call timed out"), !ringing);
                return Source.REMOVE;
            }
            if (media == null) return Source.CONTINUE;
            string? data;
            switch (media.poll (out data)) {
            case CallMediaEvent.WAITING:
                break;
            case CallMediaEvent.LOCAL_SDP:
                verification.set_local (data);
                send_description.begin (data);
                break;
            case CallMediaEvent.CONNECTED:
                media_connected (data);
                break;
            case CallMediaEvent.DISCONNECTED:
                update (State.CONNECTING, _("Reconnecting…"), 12);
                break;
            case CallMediaEvent.FAILED:
                timer = 0;
                finish (state == State.PREPARING ? media_start_error ()
                    : _("The call lost its media connection"), true);
                return Source.REMOVE;
            }
            return active ? Source.CONTINUE : Source.REMOVE;
        }

        private async void send_description (string sdp) {
            try {
                if (incoming) {
                    if ((yield ringing_offer ()) == null || !active) return;
                    update (State.CONNECTING, _("Connecting…"), 35);
                    answer_submitted = true;
                    yield rpc.accept_incoming_call (account_id, msg_id, sdp);
                } else {
                    placing = true;
                    msg_id = yield rpc.place_outgoing_call (account_id, chat_id, sdp, video);
                    placing = false;
                    if (!active) {
                        if (signal_late_end) end_remote.begin ();
                        return;
                    }
                    update (State.RINGING, _("Calling…"), RING_TIMEOUT);
                    if (early_event != null) handle_event (account_id, early_event);
                    early_event = null;
                }
            } catch (Error e) {
                placing = false;
                if (active) finish (_("Could not send call signaling"), true);
            }
        }

        internal static bool accepted_here (Json.Object event, bool answer_submitted) {
            // Before Core 2.46 the same event was emitted for local and linked devices.
            return event.has_member ("from_this_device")
                ? json_bool (event, "from_this_device") : answer_submitted;
        }

        public void handle_event (int account, Json.Object event) {
            if (!active || account != account_id) return;
            string? kind = json_str (event, "kind");
            // Core's call events use snake_case, unlike MsgFailed.
            bool failed = kind == "MsgFailed";
            int id = (int) json_int (event, failed ? "msgId" : "msg_id");
            if (id <= 0) return;
            if (placing && msg_id == 0 &&
                json_int (event, failed ? "chatId" : "chat_id") == chat_id) {
                early_event = event;
                return;
            }
            if (id != msg_id) return;

            switch (kind) {
            case "IncomingCallAccepted":
                if (!accepted_here (event, answer_submitted))
                    finish (_("Answered on another device"), false);
                break;
            case "OutgoingCallAccepted":
                if (!incoming && state == State.RINGING) {
                    string sdp = json_str (event, "accept_call_info") ?? "";
                    if (media != null && media.set_answer (sdp)) {
                        verification.set_remote (sdp);
                        if (!media.has_video ()) hide_video ();
                        update (State.CONNECTING, _("Connecting…"), 35);
                    } else
                        finish (_("The other device sent an incompatible answer"), true);
                }
                break;
            case "MsgFailed":
                if (!incoming && state == State.RINGING)
                    finish (_("Could not deliver the call"), true);
                break;
            case "CallEnded":
                finish (_("Call ended"), false);
                break;
            }
        }

        public void finish (string message, bool notify_peer) {
            if (!active) return;
            if (timer != 0) Source.remove (timer);
            timer = 0;
            update (State.ENDED, message);
            hide_video ();
            media = null;
            setup.cancel ();
            if (notify_peer) {
                signal_late_end = placing;
                if (msg_id > 0) end_remote.begin ();
            }
        }

        private async void end_remote () {
            sending_end = true;
            var cancel = new Cancellable ();
            uint timeout = 0;
            timeout = Timeout.add (3000, () => {
                timeout = 0;
                cancel.cancel ();
                return Source.REMOVE;
            });
            try {
                if (rpc.is_connected) yield rpc.end_call (account_id, msg_id, cancel);
            } catch (Error e) {
                if (!cancel.is_cancelled ()) warning ("Could not end voice call: %s", e.message);
            } finally {
                if (timeout != 0) Source.remove (timeout);
                sending_end = false;
            }
        }

        public async void shutdown () {
            finish (_("Call ended"), true);
            int64 until = get_monotonic_time () + 3 * TimeSpan.SECOND;
            if (sending_end || placing) {
                Timeout.add (25, () => {
                    if ((sending_end || placing) && get_monotonic_time () < until)
                        return Source.CONTINUE;
                    shutdown.callback ();
                    return Source.REMOVE;
                });
                yield;
            }
            destroy ();
        }
    }

    internal class CallVerificationButton : Gtk.Button {
        private string? code;
        private Adw.AlertDialog? dialog;

        public CallVerificationButton () {
            Object (label: _("Verify Call"), halign: Gtk.Align.CENTER, visible: false);
            add_css_class ("flat");
        }

        public void set_code (string? code) {
            if (this.code == code) return;
            dialog?.close ();
            dialog = null;
            this.code = code;
            visible = code != null;
        }

        public override void clicked () {
            if (code == null || dialog != null) return;
            dialog = new Adw.AlertDialog (_("Verify Call"),
                _("If you both use Parla, compare these eight emojis in order over a separate trusted channel. Hang up if they don’t match."));
            dialog.extra_child = verification_code_label (code);
            dialog.add_response ("close", _("Close"));
            dialog.close_response = "close";
            dialog.closed.connect ((closed) => {
                if (closed == dialog) dialog = null;
            });
            dialog.present (this);
        }
    }

    private class CallRingtone : Object {
        private Gdk.Display display;
        private File? audio_file;
        private void* player;
        private uint repeat;

        public CallRingtone (Gdk.Display display) {
            this.display = display;
            if (Platform.audio_backend_supported ()) {
                try {
                    var audio = resources_lookup_data ("/io/github/trufae/Parla/incoming-call.wav",
                        ResourceLookupFlags.NONE);
                    FileIOStream stream;
                    audio_file = File.new_tmp ("parla-call-XXXXXX.wav", out stream);
                    size_t written;
                    stream.output_stream.write_all (audio.get_data (), out written);
                    stream.close ();
                } catch (Error e) {
                    remove_audio_file ();
                }
            }
            play ();
            repeat = Timeout.add_seconds (3, () => {
                play ();
                return Source.CONTINUE;
            });
        }

        private void play () {
            if (player != null) return;
            if (audio_file != null) {
                player = Platform.audio_backend_new (audio_file.get_path (), playback_finished, this);
                if (player != null && Platform.audio_backend_play (player)) return;
                release_player ();
                remove_audio_file ();
            }
            display.beep ();
        }

        private static void playback_finished (bool completed, void* data) {
            unowned CallRingtone self = (CallRingtone) data;
            self.release_player ();
            if (!completed) {
                self.remove_audio_file ();
                self.display.beep ();
            }
        }

        private void release_player () {
            if (player == null) return;
            Platform.audio_backend_free (player);
            player = null;
        }

        private void remove_audio_file () {
            if (audio_file == null) return;
            try { audio_file.delete (); } catch (Error e) {}
            audio_file = null;
        }

        public void stop () {
            Source.remove (repeat);
            release_player ();
            remove_audio_file ();
        }
    }
}
