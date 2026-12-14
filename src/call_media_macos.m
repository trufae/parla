#include "call_media.h"

#import <WebKit/WebKit.h>
#include <gio/gio.h>
#include <gtk/gtk.h>
#include <gdk/macos/gdkmacos.h>

static NSString *const call_page = @"file:///parla-call/index.html";

@interface ParlaCallWebView : WKWebView
@end

@implementation ParlaCallWebView
- (NSView *)hitTest:(NSPoint)point
{
	(void) point;
	return nil;
}
@end

@interface ParlaWebKitCall : NSObject <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler> {
@public
	WKWebView *view;
	WKContentWorld *world;
	NSDictionary *arguments;
	gchar *local_sdp, *security;
	ParlaCallMediaEvent state, reported;
	BOOL started, closed;
}
- (void)close;
@end

@implementation ParlaWebKitCall

- (void)close
{
	closed = YES;
	[view setNavigationDelegate:nil];
	[view setUIDelegate:nil];
	[[[view configuration] userContentController] removeScriptMessageHandlerForName:@"parlaCall"
		contentWorld:world];
	if (started)
		[view evaluateJavaScript:@"stopCall()" inFrame:nil inContentWorld:world completionHandler:nil];
	[view setMicrophoneCaptureState:WKMediaCaptureStateNone completionHandler:nil];
	[view stopLoading];
	[view removeFromSuperview];
	[view release];
	view = nil;
}

- (void)dealloc
{
	[world release];
	[arguments release];
	g_free (local_sdp);
	g_free (security);
	[super dealloc];
}

- (void)webView:(WKWebView *)webview decidePolicyForNavigationAction:(WKNavigationAction *)action
    decisionHandler:(void (^)(WKNavigationActionPolicy))decision
{
	(void) webview;
	BOOL local = !started && [[action targetFrame] isMainFrame] &&
		[[[[action request] URL] absoluteString] isEqualToString:call_page];
	decision (local ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)webview
    requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)origin
    initiatedByFrame:(WKFrameInfo *)frame type:(WKMediaCaptureType)type
    decisionHandler:(void (^)(WKPermissionDecision))decision
{
	BOOL local = !closed && webview == view && [frame isMainFrame]
		&& [[origin protocol] isEqualToString:@"file"]
		&& [[[view URL] absoluteString] isEqualToString:call_page];
	decision (local && type == WKMediaCaptureTypeMicrophone
		? WKPermissionDecisionGrant : WKPermissionDecisionDeny);
}

- (void)webView:(WKWebView *)webview didFinishNavigation:(WKNavigation *)navigation
{
	(void) navigation;
	if (closed || started) return;
	started = YES;
	[webview callAsyncJavaScript:@"return await startCall(ice, offer)"
		arguments:arguments inFrame:nil inContentWorld:world
		completionHandler:^(id result, NSError *error) {
			if (closed) return;
			if (error || ![result isKindOfClass:[NSString class]]) {
				state = PARLA_CALL_MEDIA_FAILED;
				return;
			}
			local_sdp = g_strdup ([(NSString *)result UTF8String]);
		}];
}

- (void)webView:(WKWebView *)webview didFailProvisionalNavigation:(WKNavigation *)navigation
    withError:(NSError *)error
{
	(void) webview; (void) navigation; (void) error;
	if (!started) state = PARLA_CALL_MEDIA_FAILED;
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webview
{
	(void) webview;
	state = PARLA_CALL_MEDIA_FAILED;
}

- (void)userContentController:(WKUserContentController *)controller
    didReceiveScriptMessage:(WKScriptMessage *)message
{
	(void) controller;
	id value = [message body];
	if (closed || state == PARLA_CALL_MEDIA_FAILED || ![[message frameInfo] isMainFrame] ||
	    ![value isKindOfClass:[NSString class]])
		return;
	if ([value hasPrefix:@"connected:"] && [(NSString *)value length] <= 512) {
		g_free (security);
		security = g_strdup ([[value substringFromIndex:10] UTF8String]);
		reported = PARLA_CALL_MEDIA_WAITING;
		state = PARLA_CALL_MEDIA_CONNECTED;
	} else if ([value isEqualToString:@"disconnected"])
		state = PARLA_CALL_MEDIA_DISCONNECTED;
	else if ([value isEqualToString:@"failed"] || [value isEqualToString:@"closed"])
		state = PARLA_CALL_MEDIA_FAILED;
}

@end

gboolean
parla_call_media_supported (void)
{
	/* Without a usage string macOS can terminate the process on capture. */
	id usage = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSMicrophoneUsageDescription"];
	return [usage isKindOfClass:[NSString class]] && [(NSString *) usage length] > 0;
}

ParlaCallMedia *
parla_call_media_open (gpointer owner, const gchar *offer, const gchar *ice_json)
{
	if (!parla_call_media_supported () || (offer && strlen (offer) > 65536))
		return NULL;

	GdkSurface *surface = gtk_native_get_surface (GTK_NATIVE (owner));
	if (!GDK_IS_MACOS_SURFACE (surface))
		return NULL;
	NSWindow *window = (NSWindow *) gdk_macos_surface_get_native_window (GDK_MACOS_SURFACE (surface));
	NSView *content = [window contentView];
	if (content == nil)
		return NULL;

	g_autoptr(GBytes) bytes = g_resources_lookup_data ("/io/github/trufae/Parla/call-webrtc.js", 0, NULL);
	if (!bytes)
		return NULL;
	gsize length;
	const gchar *data = g_bytes_get_data (bytes, &length);
	NSString *script = [[[NSString alloc] initWithBytes:data length:length
		encoding:NSUTF8StringEncoding] autorelease];
	NSString *ice = [NSString stringWithUTF8String:ice_json];
	id offer_value = offer ? (id) [NSString stringWithUTF8String:offer] : [NSNull null];
	if (!script || !ice || !offer_value)
		return NULL;

	ParlaWebKitCall *call = [[ParlaWebKitCall alloc] init];
	call->arguments = [@{@"ice": ice, @"offer": offer_value} retain];
	call->world = [[WKContentWorld worldWithName:@"ParlaVoiceCall"] retain];
	WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
	[config setWebsiteDataStore:[WKWebsiteDataStore nonPersistentDataStore]];
	[config setMediaTypesRequiringUserActionForPlayback:WKAudiovisualMediaTypeNone];
	[config setAllowsAirPlayForMediaPlayback:NO];

	WKUserContentController *controller = [config userContentController];
	WKUserScript *user_script = [[WKUserScript alloc] initWithSource:script
		injectionTime:WKUserScriptInjectionTimeAtDocumentEnd forMainFrameOnly:YES
		inContentWorld:call->world];
	[controller addUserScript:user_script];
	[user_script release];
	[controller addScriptMessageHandler:call contentWorld:call->world name:@"parlaCall"];

	call->view = [[ParlaCallWebView alloc] initWithFrame:[content bounds] configuration:config];
	[config release];
	[call->view setNavigationDelegate:call];
	[call->view setUIDelegate:call];
	[call->view setAccessibilityHidden:YES];
	[call->view setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
	/* WebKit waits for a visible view before requesting the microphone.
	 * Keep the embedded view effectively transparent and non-interactive. */
	[call->view setAlphaValue:0.01];
	[content addSubview:call->view positioned:NSWindowBelow relativeTo:nil];
	[call->view loadHTMLString:@"<!doctype html><meta charset=utf-8>"
		"<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'\">"
		baseURL:[NSURL URLWithString:call_page]];
	return (ParlaCallMedia *) call;
}

gboolean
parla_call_media_set_answer (ParlaCallMedia *handle, const gchar *sdp)
{
	ParlaWebKitCall *call = (ParlaWebKitCall *) handle;
	if (!*sdp || strlen (sdp) > 65536)
		return FALSE;
	NSString *answer = [NSString stringWithUTF8String:sdp];
	if (!answer) return FALSE;
	[call->view callAsyncJavaScript:@"await setCallAnswer(sdp)"
		arguments:@{@"sdp": answer} inFrame:nil inContentWorld:call->world
		completionHandler:^(id result, NSError *error) {
			(void) result;
			if (error && !call->closed) call->state = PARLA_CALL_MEDIA_FAILED;
		}];
	return TRUE;
}

void
parla_call_media_set_muted (ParlaCallMedia *handle, gboolean muted)
{
	ParlaWebKitCall *call = (ParlaWebKitCall *) handle;
	[call->view callAsyncJavaScript:@"setCallMuted(muted)"
		arguments:@{@"muted": @(muted != FALSE)} inFrame:nil inContentWorld:call->world
		completionHandler:nil];
}

ParlaCallMediaEvent
parla_call_media_poll (ParlaCallMedia *handle, gchar **data)
{
	ParlaWebKitCall *call = (ParlaWebKitCall *) handle;
	*data = NULL;
	if (call->state == PARLA_CALL_MEDIA_FAILED)
		return call->state;
	if (call->local_sdp) {
		*data = g_steal_pointer (&call->local_sdp);
		return PARLA_CALL_MEDIA_LOCAL_SDP;
	}
	if (call->reported == call->state)
		return PARLA_CALL_MEDIA_WAITING;
	if (call->state == PARLA_CALL_MEDIA_CONNECTED)
		*data = g_steal_pointer (&call->security);
	return call->reported = call->state;
}

void
parla_call_media_free (ParlaCallMedia *handle)
{
	ParlaWebKitCall *call = (ParlaWebKitCall *) handle;
	[call close];
	[call release];
}
