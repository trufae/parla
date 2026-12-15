#include "call_media.h"

#include <string.h>

#ifdef VIDEO_CALLS
#include <gdk/gdk.h>
#endif

gchar *check_call_security (const gchar *offer, const gchar *answer, gboolean incoming, const gchar *data);

static ParlaCallMedia *
open_peer (gboolean video, const gchar *offer)
{
	const gchar *audio = "audiotestsrc is-live=true ! audioconvert ! audioresample";
#ifdef VIDEO_CALLS
	if (video)
		return parla_gst_video_call_open (audio, "videotestsrc is-live=true", offer, "[]");
#endif
	return parla_gst_call_media_open (audio, offer, "[]");
}

#ifdef VIDEO_CALLS
static void
check_camera_toggle (ParlaCallMedia *caller, ParlaCallMedia *callee)
{
	g_assert_true (parla_call_media_set_camera_enabled (caller, FALSE));
	g_assert_null (parla_call_media_pull_video_frame (caller, TRUE));
	/* Let packets already in the receiver's jitter buffer drain. */
	g_usleep (500 * G_TIME_SPAN_MILLISECOND);
	g_autoptr(GdkTexture) queued = parla_call_media_pull_video_frame (callee, FALSE);
	g_usleep (250 * G_TIME_SPAN_MILLISECOND);
	g_assert_null (parla_call_media_pull_video_frame (callee, FALSE));
	g_autoptr(GdkTexture) still_receiving = parla_call_media_pull_video_frame (caller, FALSE);
	g_assert_nonnull (still_receiving);

	g_assert_true (parla_call_media_set_camera_enabled (caller, TRUE));
	g_autoptr(GdkTexture) local = NULL;
	g_autoptr(GdkTexture) remote = NULL;
	gint64 deadline = g_get_monotonic_time () + 4 * G_TIME_SPAN_SECOND;
	while (g_get_monotonic_time () < deadline && (local == NULL || remote == NULL)) {
		g_autofree gchar *caller_sdp = NULL;
		g_autofree gchar *callee_sdp = NULL;
		g_assert_cmpint (parla_call_media_poll (caller, &caller_sdp), ==, PARLA_CALL_MEDIA_WAITING);
		g_assert_cmpint (parla_call_media_poll (callee, &callee_sdp), ==, PARLA_CALL_MEDIA_WAITING);
		if (local == NULL)
			local = parla_call_media_pull_video_frame (caller, TRUE);
		if (remote == NULL)
			remote = parla_call_media_pull_video_frame (callee, FALSE);
		g_usleep (20000);
	}
	g_assert_nonnull (local);
	g_assert_nonnull (remote);
}
#endif

static void
run_loopback (gboolean offer_video, gboolean answer_video)
{
	ParlaCallMedia *peers[] = { open_peer (offer_video, NULL), NULL };
	g_assert_nonnull (peers[0]);

	g_autofree gchar *offer = NULL, *answer = NULL, *expected = NULL;
	guint connected = 0;
	guint preview = 0, remote = 0;
	gint64 stop = 0;
	gint64 deadline = g_get_monotonic_time () + 12 * G_TIME_SPAN_SECOND;
	while (g_get_monotonic_time () < deadline) {
		for (guint i = 0; i < G_N_ELEMENTS (peers) && peers[i] != NULL; i++) {
			g_autofree gchar *data = NULL;
			ParlaCallMediaEvent event = parla_call_media_poll (peers[i], &data);
			g_assert_cmpint (event, !=, PARLA_CALL_MEDIA_FAILED);
			if (event == PARLA_CALL_MEDIA_LOCAL_SDP) {
				g_assert_nonnull (strstr (data, "a=candidate:"));
				if (i == 0) {
					offer = g_steal_pointer (&data);
					g_assert_cmpint (strstr (offer, "m=video") != NULL, ==, offer_video);
					peers[1] = open_peer (answer_video, offer);
					g_assert_nonnull (peers[1]);
				} else {
					answer = g_steal_pointer (&data);
					if (offer_video && !answer_video) {
						const gchar *video = strstr (answer, "\r\nm=video ");
						g_assert_nonnull (video);
						g_assert_nonnull (strstr (video, "\r\na=inactive\r\n"));
					}
					g_assert_true (parla_call_media_set_answer (peers[0], answer));
				}
			} else if (event == PARLA_CALL_MEDIA_CONNECTED) {
				g_autofree gchar *security = check_call_security (offer, answer, i == 1, data);
				if (!expected)
					expected = g_strdup (security);
				g_assert_cmpstr (security, ==, expected);
				connected |= 1 << i;
				parla_call_media_set_muted (peers[i], FALSE);
			} else if (event == PARLA_CALL_MEDIA_DISCONNECTED) {
				connected &= ~(1 << i);
				stop = 0;
			}
#ifdef VIDEO_CALLS
			g_autoptr(GdkTexture) local_frame = parla_call_media_pull_video_frame (peers[i], TRUE);
			g_autoptr(GdkTexture) remote_frame = parla_call_media_pull_video_frame (peers[i], FALSE);
			if (local_frame != NULL) {
				g_assert_cmpint (gdk_texture_get_width (local_frame), ==, 160);
				g_assert_cmpint (gdk_texture_get_height (local_frame), ==, 120);
				preview |= 1 << i;
			}
			if (remote_frame != NULL) {
				g_assert_cmpint (gdk_texture_get_width (remote_frame), ==, 640);
				g_assert_cmpint (gdk_texture_get_height (remote_frame), ==, 480);
				remote |= 1 << i;
			}
#endif
		}
		if (connected == 3 && stop == 0 && (!(offer_video && answer_video) || remote == 3))
			stop = g_get_monotonic_time () + G_TIME_SPAN_SECOND;
		if (stop != 0 && g_get_monotonic_time () >= stop)
			break;
		g_usleep (20000);
	}
	g_assert_cmpint (stop, >, 0);
	g_assert_cmpint (stop, <=, g_get_monotonic_time ());
	g_assert_cmpuint (preview, ==, offer_video ? (answer_video ? 3 : 1) : 0);
	g_assert_cmpuint (remote, ==, offer_video && answer_video ? 3 : 0);
	g_assert_cmpint (parla_call_media_has_video (peers[0]), ==, offer_video && answer_video);
#ifdef VIDEO_CALLS
	if (offer_video && answer_video)
		check_camera_toggle (peers[0], peers[1]);
#endif
	parla_call_media_free (peers[1]);
	parla_call_media_free (peers[0]);

	g_assert_null (open_peer (offer_video, "not SDP"));
}

static void
test_loopback (void)
{
	run_loopback (FALSE, FALSE);
}

#ifdef VIDEO_CALLS
static void
test_video_loopback (void)
{
	run_loopback (TRUE, TRUE);
}

static void
test_video_audio_only_answer (void)
{
	run_loopback (TRUE, FALSE);
}
#endif

int
main (int argc, char **argv)
{
	g_test_init (&argc, &argv, NULL);
	if (!parla_call_media_supported ())
		return 77;
	g_test_add_func ("/calls/loopback", test_loopback);
#ifdef VIDEO_CALLS
	if (parla_call_media_video_supported ()) {
		g_test_add_func ("/calls/video-loopback", test_video_loopback);
		g_test_add_func ("/calls/video-audio-only-answer", test_video_audio_only_answer);
	}
#endif
	return g_test_run ();
}
