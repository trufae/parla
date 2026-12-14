#pragma once

#include <glib.h>

G_BEGIN_DECLS

#define PARLA_GST_AUDIO_CAPTURE "autoaudiosrc ! audioconvert ! audioresample"

typedef struct ParlaCallMedia ParlaCallMedia;
typedef struct _GdkTexture GdkTexture;

typedef enum {
	PARLA_CALL_MEDIA_WAITING,
	PARLA_CALL_MEDIA_LOCAL_SDP,
	PARLA_CALL_MEDIA_CONNECTED,
	PARLA_CALL_MEDIA_DISCONNECTED,
	PARLA_CALL_MEDIA_FAILED
} ParlaCallMediaEvent;

gboolean parla_call_media_supported (void);
ParlaCallMedia *parla_call_media_open (gpointer window, const gchar *offer, const gchar *ice_json);
#ifdef VOICE_CALLS
ParlaCallMedia *parla_gst_call_media_open (const gchar *capture, const gchar *offer,
                                         const gchar *ice_json);
#endif
#ifdef VIDEO_CALLS
ParlaCallMedia *parla_gst_video_call_open (const gchar *audio, const gchar *camera,
                                         const gchar *offer, const gchar *ice_json);
gboolean parla_call_media_video_supported (void);
ParlaCallMedia *parla_call_media_open_video (const gchar *offer, const gchar *ice_json);
gboolean parla_call_media_has_video (ParlaCallMedia *call);
gboolean parla_call_media_set_camera_enabled (ParlaCallMedia *call, gboolean enabled);
GdkTexture *parla_call_media_pull_video_frame (ParlaCallMedia *call, gboolean local);
#else
static inline gboolean parla_call_media_video_supported (void) { return FALSE; }
static inline ParlaCallMedia *
parla_call_media_open_video (const gchar *offer, const gchar *ice_json) { return NULL; }
static inline gboolean parla_call_media_has_video (ParlaCallMedia *call) { return FALSE; }
static inline gboolean
parla_call_media_set_camera_enabled (ParlaCallMedia *call, gboolean enabled) { return FALSE; }
static inline GdkTexture *
parla_call_media_pull_video_frame (ParlaCallMedia *call, gboolean local) { return NULL; }
#endif
gboolean parla_call_media_set_answer (ParlaCallMedia *call, const gchar *sdp);
void parla_call_media_set_muted (ParlaCallMedia *call, gboolean muted);
/* LOCAL_SDP carries the description. CONNECTED carries JSON
 * containing the live peer certificate's SHA-256 (hex) and SRTP profile. */
ParlaCallMediaEvent parla_call_media_poll (ParlaCallMedia *call, gchar **data);
void parla_call_media_free (ParlaCallMedia *call);

G_END_DECLS
