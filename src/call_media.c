#include "call_media.h"

#ifdef VOICE_CALLS
#define GST_USE_UNSTABLE_API
#ifdef VIDEO_CALLS
#include <gdk/gdk.h>
#include <gst/app/gstappsink.h>
#include <gst/video/video.h>
#endif
#include <gst/gst.h>
#include <gst/webrtc/webrtc.h>
#include <json-glib/json-glib.h>

typedef enum {
	WAIT_CAPS, REMOTE_OFFER, CREATE_OFFER, CREATE_ANSWER,
	SET_LOCAL, GATHER_ICE, REMOTE_ANSWER, ESTABLISHED
} Negotiation;

struct ParlaCallMedia {
	GstElement *pipeline, *rtc, *volume;
	GstPad *send_pad;
#ifdef VIDEO_CALLS
	GstElement *camera, *camera_gate;
	GstAppSink *preview, *remote_video;
	GstPad *video_send_pad;
	gboolean video, camera_enabled;
	guint video_payload;
#endif
	guint video_index;
	GstBus *bus;
	GstWebRTCSessionDescription *offer;
	GstPromise *promise;
	gint *promise_done;
	Negotiation step;
	gint64 ice_deadline;
	gboolean connected;
};

static gboolean
have_plugins (const gchar *const *plugins)
{
	for (; *plugins != NULL; plugins++) {
		g_autoptr(GstElementFactory) factory = gst_element_factory_find (*plugins);
		if (factory == NULL)
			return FALSE;
	}
	return TRUE;
}

gboolean
parla_call_media_supported (void)
{
	static gsize available;
	if (g_once_init_enter (&available)) {
		const gchar *plugins[] = {
			"webrtcbin", "nicesrc", "dtlssrtpenc", "srtpenc",
			"autoaudiosrc", "autoaudiosink", "opusenc", "opusdec",
			"rtpopuspay", "rtpopusdepay", "audioconvert", "audioresample",
			"volume", "queue", NULL
		};
		gboolean supported = gst_init_check (NULL, NULL, NULL) && have_plugins (plugins);
		g_once_init_leave (&available, supported ? 1 : 2);
	}
	return available == 1;
}

#ifdef VIDEO_CALLS
gboolean
parla_call_media_video_supported (void)
{
	static gsize available;
	if (g_once_init_enter (&available)) {
		const gchar *plugins[] = {
			"v4l2src", "decodebin", "videoconvert", "videoscale", "videorate",
			"vp8enc", "vp8dec", "rtpvp8pay", "rtpvp8depay",
			"appsink", "tee", "valve", NULL
		};
		gboolean supported = parla_call_media_supported () && have_plugins (plugins);
		g_once_init_leave (&available, supported ? 1 : 2);
	}
	return available == 1;
}
#endif

/* Promise callbacks run on GStreamer threads. Only the GLib main loop
 * advances negotiation or owns the call. The promise owns the flag. */
static void
promise_changed (GstPromise *promise, gpointer done)
{
	(void) promise;
	g_atomic_int_set ((gint *) done, TRUE);
}

static void
negotiate (ParlaCallMedia *call, Negotiation step, const gchar *action,
           GstWebRTCSessionDescription *description)
{
	call->step = step;
	call->promise_done = g_new0 (gint, 1);
	call->promise = gst_promise_new_with_change_func (promise_changed,
		call->promise_done, g_free);
	g_signal_emit_by_name (call->rtc, action, description, call->promise);
}

static GstWebRTCSessionDescription *
read_sdp (const gchar *text, GstWebRTCSDPType type)
{
	if (!g_str_has_prefix (text, "v=0") || strlen (text) > 65536)
		return NULL;

	g_autoptr(GstSDPMessage) sdp = NULL;
	if (gst_sdp_message_new_from_text (text, &sdp) != GST_SDP_OK)
		return NULL;

	return gst_webrtc_session_description_new (type, g_steal_pointer (&sdp));
}

/* Preserve the offered m-line index and payload type. A zero port in a
 * bundle-only offer m-line still carries media on the BUNDLE transport. */
static gboolean
find_track (GstWebRTCSessionDescription *description, const gchar *kind,
            const gchar *codec, guint *index, guint *payload)
{
	const GstSDPMessage *sdp = description->sdp;
	for (guint m = 0; m < gst_sdp_message_medias_len (sdp); m++) {
		const GstSDPMedia *media = gst_sdp_message_get_media (sdp, m);
		if (g_strcmp0 (gst_sdp_media_get_media (media), kind) != 0 ||
		    gst_sdp_media_get_attribute_val (media, "inactive") != NULL ||
		    (gst_sdp_media_get_port (media) == 0 &&
		     !(description->type == GST_WEBRTC_SDP_TYPE_OFFER &&
		       gst_sdp_media_get_attribute_val (media, "bundle-only") != NULL)))
			continue;
		for (guint i = 0; i < gst_sdp_media_formats_len (media); i++) {
			const gchar *format = gst_sdp_media_get_format (media, i);
			guint64 pt;
			if (!g_ascii_string_to_unsigned (format, 10, 96, 127, &pt, NULL))
				continue;
			g_autoptr(GstCaps) caps = gst_sdp_media_get_caps_from_media (media, pt);
			const gchar *encoding = caps == NULL ? NULL :
				gst_structure_get_string (gst_caps_get_structure (caps, 0), "encoding-name");
			if (encoding != NULL && g_ascii_strcasecmp (encoding, codec) == 0) {
				*index = m;
				*payload = pt;
				return TRUE;
			}
		}
	}
	return FALSE;
}

static gboolean
configure_ice (GstElement *rtc, const gchar *ice_json)
{
	g_autoptr(JsonParser) parser = json_parser_new ();
	if (!json_parser_load_from_data (parser, ice_json, -1, NULL))
		return FALSE;
	JsonNode *root = json_parser_get_root (parser);
	if (root == NULL || !JSON_NODE_HOLDS_ARRAY (root))
		return FALSE;

	JsonArray *servers = json_node_get_array (root);
	for (guint i = 0; i < json_array_get_length (servers); i++) {
		JsonNode *server_node = json_array_get_element (servers, i);
		if (!JSON_NODE_HOLDS_OBJECT (server_node))
			continue;
		JsonObject *server = json_node_get_object (server_node);
		JsonNode *urls_node = json_object_get_member (server, "urls");
		if (urls_node == NULL || !JSON_NODE_HOLDS_ARRAY (urls_node))
			continue;
		JsonArray *urls = json_node_get_array (urls_node);
		g_autofree gchar *user = g_uri_escape_string (
			json_object_get_string_member_with_default (server, "username", ""), NULL, FALSE);
		g_autofree gchar *password = g_uri_escape_string (
			json_object_get_string_member_with_default (server, "credential", ""), NULL, FALSE);
		for (guint j = 0; j < json_array_get_length (urls); j++) {
			const gchar *url = json_node_get_string (json_array_get_element (urls, j));
			const gchar *address = url == NULL ? NULL : strchr (url, ':');
			if (address == NULL)
				continue;
			if (g_str_has_prefix (url, "stun:")) {
				g_autofree gchar *uri = g_strdup_printf ("stun://%s", address + 1);
				g_object_set (rtc, "stun-server", uri, NULL);
			} else if (g_str_has_prefix (url, "turn:") || g_str_has_prefix (url, "turns:")) {
				g_autofree gchar *uri = g_strdup_printf ("%.*s://%s:%s@%s",
					(int) (address - url), url, user, password, address + 1);
				gboolean added;
				g_signal_emit_by_name (rtc, "add-turn-server", uri, &added);
			}
		}
	}
	return TRUE;
}

static void
link_incoming_track (GstElement *rtc, GstPad *pad, GstBin *pipeline)
{
	(void) rtc;
	if (GST_PAD_DIRECTION (pad) != GST_PAD_SRC)
		return;

	g_autoptr(GstWebRTCRTPTransceiver) transceiver = NULL;
	g_object_get (pad, "transceiver", &transceiver, NULL);
	if (transceiver == NULL)
		return;

	GstWebRTCKind kind;
	g_object_get (transceiver, "kind", &kind, NULL);
	const gchar *name;
	switch (kind) {
	case GST_WEBRTC_KIND_AUDIO: name = "audio_receive"; break;
	case GST_WEBRTC_KIND_VIDEO: name = "video_receive"; break;
	default: return;
	}
	g_autoptr(GstElement) receive = gst_bin_get_by_name (pipeline, name);
	if (receive != NULL) {
		g_autoptr(GstPad) sink = gst_element_get_static_pad (receive, "sink");
		gst_pad_link (pad, sink);
	}
}

#ifdef VIDEO_CALLS
static void
link_camera_decoder (GstElement *decoder, GstPad *pad, GstElement *convert)
{
	(void) decoder;
	/* decodebin recreates its source pad every time the camera starts. */
	g_autoptr(GstPad) sink = gst_element_get_static_pad (convert, "sink");
	gst_pad_link (pad, sink);
}
#endif

static ParlaCallMedia *
open_call (const gchar *capture, const gchar *camera, const gchar *offer, const gchar *ice_json)
{
	if (!parla_call_media_supported ())
		return NULL;

	guint index = 0, payload = 111;
	g_autoptr(GstWebRTCSessionDescription) remote = NULL;
	if (offer != NULL) {
		remote = read_sdp (offer, GST_WEBRTC_SDP_TYPE_OFFER);
		if (remote == NULL || !find_track (remote, "audio", "OPUS", &index, &payload))
			return NULL;
	}

	guint video_index = G_MAXUINT;
	g_autofree gchar *video_pipeline = NULL;
#ifdef VIDEO_CALLS
	guint video_payload = 96;
	gboolean video = camera != NULL && (remote == NULL ||
		find_track (remote, "video", "VP8", &video_index, &video_payload));
	if (video) {
		if (remote == NULL)
			video_index = 1;
		video_pipeline = g_strdup_printf (
			" bin.( name=camera %s ! decodebin name=camera_decoder caps=video/x-raw "
			"videoconvert name=camera_convert ! videoscale ! videorate "
			"! capsfilter caps=\"video/x-raw,format=I420,width=640,height=480,framerate=24/1,pixel-aspect-ratio=1/1\" ) "
			"! valve name=camera_gate drop-mode=forward-sticky-events ! tee name=camera_split "
			"camera_split. ! queue leaky=downstream max-size-buffers=2 ! videoconvert ! videoscale "
			"! video/x-raw,format=RGB,width=160,height=120 ! appsink name=preview "
			"sync=false async=false max-buffers=1 drop=true "
			"camera_split. ! queue leaky=downstream max-size-buffers=2 "
			"! vp8enc deadline=1 cpu-used=6 target-bitrate=700000 keyframe-max-dist=48 "
			"! rtpvp8pay name=video_pay pt=%u picture-id-mode=15-bit ! rtc.sink_%u "
			"queue name=video_receive ! rtpvp8depay ! vp8dec ! videoconvert ! videoscale "
			"! video/x-raw,format=RGB,width=[1,1280],height=[1,720],pixel-aspect-ratio=1/1 "
			"! appsink name=remote_video sync=false async=false max-buffers=1 drop=true",
			camera, video_payload, video_index);
	}
#else
	(void) camera;
#endif
	g_autofree gchar *pipeline = g_strdup_printf (
		"webrtcbin name=rtc bundle-policy=max-bundle "
		"%s ! audio/x-raw,rate=48000,channels=1 ! volume name=mic mute=true "
		"! opusenc ! rtpopuspay name=pay pt=%u ! rtc.sink_%u "
		"queue name=audio_receive "
		"! rtpopusdepay ! opusdec ! audioconvert ! audioresample ! autoaudiosink%s",
		capture, payload, index, video_pipeline != NULL ? video_pipeline : "");
	g_autoptr(GError) error = NULL;
	g_autoptr(GstElement) bin = gst_parse_launch (pipeline, &error);
	if (bin == NULL || error != NULL) {
		g_warning ("Call pipeline: %s", error ? error->message : "unavailable");
		return NULL;
	}

	ParlaCallMedia *call = g_new0 (ParlaCallMedia, 1);
	call->pipeline = g_steal_pointer (&bin);
	call->rtc = gst_bin_get_by_name (GST_BIN (call->pipeline), "rtc");
	call->volume = gst_bin_get_by_name (GST_BIN (call->pipeline), "mic");
	call->bus = gst_element_get_bus (call->pipeline);
	call->offer = g_steal_pointer (&remote);
	call->video_index = video_index;
	g_autoptr(GstElement) pay = gst_bin_get_by_name (GST_BIN (call->pipeline), "pay");
	call->send_pad = gst_element_get_static_pad (pay, "src");
	g_signal_connect (call->rtc, "pad-added", G_CALLBACK (link_incoming_track), call->pipeline);
#ifdef VIDEO_CALLS
	if (video) {
		GstBin *pipeline_bin = GST_BIN (call->pipeline);
		g_autoptr(GstElement) video_pay = gst_bin_get_by_name (pipeline_bin, "video_pay");
		g_autoptr(GstElement) decoder = gst_bin_get_by_name (pipeline_bin, "camera_decoder");
		g_autoptr(GstElement) convert = gst_bin_get_by_name (pipeline_bin, "camera_convert");
		g_signal_connect_object (decoder, "pad-added", G_CALLBACK (link_camera_decoder), convert, 0);
		call->video_send_pad = gst_element_get_static_pad (video_pay, "src");
		call->camera = gst_bin_get_by_name (pipeline_bin, "camera");
		call->camera_gate = gst_bin_get_by_name (pipeline_bin, "camera_gate");
		call->preview = GST_APP_SINK (gst_bin_get_by_name (pipeline_bin, "preview"));
		call->remote_video = GST_APP_SINK (gst_bin_get_by_name (pipeline_bin, "remote_video"));
		call->video = call->camera_enabled = TRUE;
		call->video_payload = video_payload;
	}
#endif
	if (!configure_ice (call->rtc, ice_json) ||
	    gst_element_set_state (call->pipeline, GST_STATE_PLAYING) == GST_STATE_CHANGE_FAILURE) {
		parla_call_media_free (call);
		return NULL;
	}
	return call;
}

ParlaCallMedia *
parla_call_media_open (gpointer window, const gchar *offer, const gchar *ice_json)
{
	(void) window;
	return parla_gst_call_media_open (PARLA_GST_AUDIO_CAPTURE, offer, ice_json);
}

ParlaCallMedia *
parla_gst_call_media_open (const gchar *capture, const gchar *offer, const gchar *ice_json)
{
	return open_call (capture, NULL, offer, ice_json);
}

#ifdef VIDEO_CALLS
ParlaCallMedia *
parla_gst_video_call_open (const gchar *audio, const gchar *camera, const gchar *offer,
                          const gchar *ice_json)
{
	if (!parla_call_media_video_supported ())
		return NULL;
	return open_call (audio, camera, offer, ice_json);
}

ParlaCallMedia *
parla_call_media_open_video (const gchar *offer, const gchar *ice_json)
{
	return parla_gst_video_call_open (PARLA_GST_AUDIO_CAPTURE, "v4l2src",
		offer, ice_json);
}

gboolean
parla_call_media_has_video (ParlaCallMedia *call)
{
	return call->video;
}

gboolean
parla_call_media_set_camera_enabled (ParlaCallMedia *call, gboolean enabled)
{
	if (!call->video)
		return FALSE;
	if (call->camera_enabled == enabled)
		return TRUE;

	if (enabled) {
		gst_element_set_locked_state (call->camera, FALSE);
		if (!gst_element_sync_state_with_parent (call->camera)) {
			gst_element_set_locked_state (call->camera, TRUE);
			gst_element_set_state (call->camera, GST_STATE_NULL);
			return FALSE;
		}
		g_object_set (call->camera_gate, "drop", FALSE, NULL);
	} else {
		g_object_set (call->camera_gate, "drop", TRUE, NULL);
		/* Release the device while keeping the negotiated RTP track. */
		gst_element_set_locked_state (call->camera, TRUE);
		gst_element_set_state (call->camera, GST_STATE_NULL);
	}
	call->camera_enabled = enabled;
	return TRUE;
}

GdkTexture *
parla_call_media_pull_video_frame (ParlaCallMedia *call, gboolean local)
{
	if (!call->video || (local && !call->camera_enabled))
		return NULL;

	GstAppSink *sink = local ? call->preview : call->remote_video;
	g_autoptr(GstSample) sample = gst_app_sink_try_pull_sample (sink, 0);
	if (sample == NULL)
		return NULL;

	GstVideoInfo info;
	GstVideoFrame frame;
	if (!gst_video_info_from_caps (&info, gst_sample_get_caps (sample)) ||
	    !gst_video_frame_map (&frame, &info, gst_sample_get_buffer (sample), GST_MAP_READ))
		return NULL;

	guint width = GST_VIDEO_FRAME_WIDTH (&frame), height = GST_VIDEO_FRAME_HEIGHT (&frame);
	gsize row_size = width * 3;
	gint stride = GST_VIDEO_FRAME_PLANE_STRIDE (&frame, 0);
	const guint8 *source = GST_VIDEO_FRAME_PLANE_DATA (&frame, 0);
	guint8 *pixels = g_malloc_n (height, row_size);
	for (guint y = 0; y < height; y++)
		memcpy (pixels + y * row_size, source + (gssize) y * stride, row_size);
	gst_video_frame_unmap (&frame);
	g_autoptr(GBytes) bytes = g_bytes_new_take (pixels, height * row_size);
	return gdk_memory_texture_new (width, height, GDK_MEMORY_R8G8B8, bytes, row_size);
}
#endif

gboolean
parla_call_media_set_answer (ParlaCallMedia *call, const gchar *text)
{
	guint index, payload;
	g_autoptr(GstWebRTCSessionDescription) answer =
		read_sdp (text, GST_WEBRTC_SDP_TYPE_ANSWER);
	if (answer == NULL || !find_track (answer, "audio", "OPUS", &index, &payload))
		return FALSE;
#ifdef VIDEO_CALLS
	if (call->video && (!find_track (answer, "video", "VP8", &index, &payload) ||
	    index != call->video_index || payload != call->video_payload)) {
		parla_call_media_set_camera_enabled (call, FALSE);
		call->video = FALSE;
	}
#endif
	negotiate (call, REMOTE_ANSWER, "set-remote-description", answer);
	return TRUE;
}

void
parla_call_media_set_muted (ParlaCallMedia *call, gboolean muted)
{
	g_object_set (call->volume, "mute", muted, NULL);
}

static void
disable_other_video_tracks (GstSDPMessage *sdp, guint video_index)
{
	/* webrtcbin can create receive-only transceivers during create-answer. */
	for (guint i = 0; i < gst_sdp_message_medias_len (sdp); i++) {
		GstSDPMedia *media = &g_array_index (sdp->medias, GstSDPMedia, i);
		if (i == video_index || g_strcmp0 (gst_sdp_media_get_media (media), "video") != 0 ||
		    gst_sdp_media_get_port (media) == 0)
			continue;
		for (guint j = gst_sdp_media_attributes_len (media); j > 0; j--) {
			const gchar *key = gst_sdp_media_get_attribute (media, j - 1)->key;
			if (g_str_equal (key, "sendrecv") || g_str_equal (key, "sendonly") ||
			    g_str_equal (key, "recvonly") || g_str_equal (key, "inactive"))
				gst_sdp_media_remove_attribute (media, j - 1);
		}
		gst_sdp_media_add_attribute (media, "inactive", "");
	}
}

static gboolean
advance_negotiation (ParlaCallMedia *call)
{
	if (call->step == WAIT_CAPS) {
		if (!gst_pad_has_current_caps (call->send_pad))
			return TRUE;
#ifdef VIDEO_CALLS
		if (call->video_send_pad != NULL && !gst_pad_has_current_caps (call->video_send_pad))
			return TRUE;
#endif
		if (call->offer != NULL) {
			negotiate (call, REMOTE_OFFER, "set-remote-description", call->offer);
			g_clear_pointer (&call->offer, gst_webrtc_session_description_free);
		} else {
			negotiate (call, CREATE_OFFER, "create-offer", NULL);
		}
		return TRUE;
	}
	if (!call->promise || !g_atomic_int_get (call->promise_done))
		return TRUE;

	g_autoptr(GstPromise) promise = g_steal_pointer (&call->promise);
	if (gst_promise_wait (promise) != GST_PROMISE_RESULT_REPLIED)
		return FALSE;
	const GstStructure *reply = gst_promise_get_reply (promise);
	if (reply != NULL && gst_structure_has_field (reply, "error"))
		return FALSE;

	switch (call->step) {
	case REMOTE_OFFER:
		negotiate (call, CREATE_ANSWER, "create-answer", NULL);
		break;
	case CREATE_OFFER:
	case CREATE_ANSWER: {
		g_autoptr(GstWebRTCSessionDescription) local = NULL;
		if (reply == NULL || !gst_structure_get (reply,
		    call->step == CREATE_OFFER ? "offer" : "answer",
		    GST_TYPE_WEBRTC_SESSION_DESCRIPTION, &local, NULL))
			return FALSE;
		if (call->step == CREATE_ANSWER)
			disable_other_video_tracks (local->sdp, call->video_index);
		negotiate (call, SET_LOCAL, "set-local-description", local);
		break;
	}
	case SET_LOCAL:
		call->step = GATHER_ICE;
		call->ice_deadline = g_get_monotonic_time () + 8 * G_TIME_SPAN_SECOND;
		break;
	case REMOTE_ANSWER:
		call->step = ESTABLISHED;
		break;
	default:
		g_assert_not_reached ();
	}
	return TRUE;
}

/* max-bundle puts all media on one transport. Don't pick an arbitrary
 * certificate or cipher if the pipeline has more than one. */
static GstElement *
single_element (GstElement *rtc, const gchar *factory)
{
	g_autoptr(GstIterator) it =
		gst_bin_iterate_all_by_element_factory_name (GST_BIN (rtc), factory);
	g_auto(GValue) item = G_VALUE_INIT;
	if (gst_iterator_next (it, &item) != GST_ITERATOR_OK)
		return NULL;
	g_autoptr(GstElement) element = g_value_dup_object (&item);
	g_value_reset (&item);
	return gst_iterator_next (it, &item) == GST_ITERATOR_DONE
		? g_steal_pointer (&element) : NULL;
}

static gchar *
peer_fingerprint (GstElement *rtc)
{
	g_autoptr(GstElement) decoder = single_element (rtc, "dtlsdec");
	if (!decoder)
		return NULL;
	g_autofree gchar *pem = NULL;
	g_object_get (decoder, "peer-pem", &pem, NULL);
	const gchar *header = "-----BEGIN CERTIFICATE-----";
	if (!pem || !g_str_has_prefix (pem, header))
		return NULL;
	gchar *body = pem + strlen (header);
	gchar *end = strstr (body, "-----END CERTIFICATE-----");
	if (!end)
		return NULL;
	*end = '\0';
	gsize length;
	g_autofree guchar *der = g_base64_decode (body, &length);
	return length ? g_compute_checksum_for_data (G_CHECKSUM_SHA256, der, length) : NULL;
}

static gchar *
call_security (GstElement *rtc)
{
	g_autofree gchar *fingerprint = peer_fingerprint (rtc);
	/* Read only the active encoder's algorithm names. The SRTP keys stay
	 * inside GStreamer. Older webrtcbin versions omit srtp-cipher in stats. */
	g_autoptr(GstElement) encoder = single_element (rtc, "srtpenc");
	g_autofree gchar *cipher = NULL, *auth = NULL;
	if (encoder) {
		g_auto(GValue) value = G_VALUE_INIT;
		g_object_get_property (G_OBJECT (encoder), "rtp-cipher", &value);
		cipher = gst_value_serialize (&value);
		g_value_unset (&value);
		g_object_get_property (G_OBJECT (encoder), "rtp-auth", &value);
		auth = gst_value_serialize (&value);
	}
	g_autoptr(JsonObject) info = json_object_new ();
	if (fingerprint)
		json_object_set_string_member (info, "peerSha256", fingerprint);
	if (cipher && auth) {
		g_autofree gchar *profile = g_strconcat (cipher, "/", auth, NULL);
		json_object_set_string_member (info, "srtpCipher", profile);
	}
	g_autoptr(JsonNode) node = json_node_new (JSON_NODE_OBJECT);
	json_node_set_object (node, info);
	return json_to_string (node, FALSE);
}

ParlaCallMediaEvent
parla_call_media_poll (ParlaCallMedia *call, gchar **data)
{
	*data = NULL;
	GstMessage *message;
	while ((message = gst_bus_pop (call->bus)) != NULL) {
		g_autoptr(GstMessage) owned_message = message;
		if (GST_MESSAGE_TYPE (message) == GST_MESSAGE_LATENCY)
			gst_bin_recalculate_latency (GST_BIN (call->pipeline));
		if (GST_MESSAGE_TYPE (message) == GST_MESSAGE_ERROR ||
		    GST_MESSAGE_TYPE (message) == GST_MESSAGE_EOS) {
			g_warning ("Call media stopped at %s", GST_MESSAGE_SRC_NAME (message));
			return PARLA_CALL_MEDIA_FAILED;
		}
	}
	if (!advance_negotiation (call))
		return PARLA_CALL_MEDIA_FAILED;

	if (call->step == GATHER_ICE) {
		GstWebRTCICEGatheringState gathering;
		g_object_get (call->rtc, "ice-gathering-state", &gathering, NULL);
		if (gathering == GST_WEBRTC_ICE_GATHERING_STATE_COMPLETE ||
		    g_get_monotonic_time () >= call->ice_deadline) {
			g_autoptr(GstWebRTCSessionDescription) local = NULL;
			g_object_get (call->rtc, "local-description", &local, NULL);
			if (local == NULL)
				return PARLA_CALL_MEDIA_FAILED;
			*data = gst_sdp_message_as_text (local->sdp);
			call->step = ESTABLISHED;
			return PARLA_CALL_MEDIA_LOCAL_SDP;
		}
	}
	GstWebRTCPeerConnectionState state;
	g_object_get (call->rtc, "connection-state", &state, NULL);
	if (state == GST_WEBRTC_PEER_CONNECTION_STATE_FAILED ||
	    state == GST_WEBRTC_PEER_CONNECTION_STATE_CLOSED)
		return PARLA_CALL_MEDIA_FAILED;
	gboolean connected = state == GST_WEBRTC_PEER_CONNECTION_STATE_CONNECTED;
	if (connected != call->connected) {
		call->connected = connected;
		if (!connected)
			return PARLA_CALL_MEDIA_DISCONNECTED;
		*data = call_security (call->rtc);
		return PARLA_CALL_MEDIA_CONNECTED;
	}
	return PARLA_CALL_MEDIA_WAITING;
}

void
parla_call_media_free (ParlaCallMedia *call)
{
	gst_element_set_state (call->pipeline, GST_STATE_NULL);
	g_clear_pointer (&call->promise, gst_promise_unref);
	g_clear_pointer (&call->offer, gst_webrtc_session_description_free);
#ifdef VIDEO_CALLS
	gst_clear_object (&call->video_send_pad);
	gst_clear_object (&call->camera);
	gst_clear_object (&call->camera_gate);
	gst_clear_object (&call->preview);
	gst_clear_object (&call->remote_video);
#endif
	gst_object_unref (call->send_pad);
	gst_object_unref (call->bus);
	gst_object_unref (call->volume);
	gst_object_unref (call->rtc);
	gst_object_unref (call->pipeline);
	g_free (call);
}

#else
gboolean parla_call_media_supported (void) { return FALSE; }
ParlaCallMedia *parla_call_media_open (gpointer window, const gchar *offer, const gchar *ice_json) { return NULL; }
gboolean parla_call_media_set_answer (ParlaCallMedia *call, const gchar *sdp) { return FALSE; }
void parla_call_media_set_muted (ParlaCallMedia *call, gboolean muted) {}
ParlaCallMediaEvent parla_call_media_poll (ParlaCallMedia *call, gchar **data)
{
	*data = NULL;
	return PARLA_CALL_MEDIA_FAILED;
}
void parla_call_media_free (ParlaCallMedia *call) {}
#endif
