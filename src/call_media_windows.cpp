#include "call_media.h"

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <objbase.h>
#include <wrl/client.h>
#include <gtk/gtk.h>
#include <gdk/win32/gdkwin32.h>
#include <json-glib/json-glib.h>

#include "webview2_win32.hpp"

#include <memory>

namespace {
using Microsoft::WRL::ComPtr;
using namespace ParlaWebView2;

constexpr wchar_t call_origin[] = L"https://parla-call.invalid";
constexpr wchar_t call_page[] = L"https://parla-call.invalid/index.html";
constexpr wchar_t call_script[] = L"https://parla-call.invalid/call.js";
constexpr char call_html[] =
    "<!doctype html><meta charset=utf-8><script defer src='/call.js'></script>";

HMODULE webview2_loader ()
{
    // Keep the Microsoft loader available through outstanding COM callbacks.
    static HMODULE loader = LoadLibraryExW (L"WebView2Loader.dll", nullptr,
        LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    return loader;
}

template<typename Function>
Function loader_function (const char *name)
{
    HMODULE loader = webview2_loader ();
    FARPROC symbol = loader ? GetProcAddress (loader, name) : nullptr;
    Function result = nullptr;
    static_assert (sizeof (result) == sizeof (symbol));
    std::memcpy (&result, &symbol, sizeof (result));
    return result;
}

template<typename Interface>
HRESULT query (IUnknown *object, const IID &iid, ComPtr<Interface> &result)
{
    return object->QueryInterface (iid,
        reinterpret_cast<void **> (result.ReleaseAndGetAddressOf ()));
}

class CallView : public std::enable_shared_from_this<CallView> {
public:
    bool open (HWND parent, const char *offer, const char *ice);
    void close ();
    bool post (JsonObject *object);
    ParlaCallMediaEvent poll (gchar **data);

    ~CallView ()
    {
        close ();
        if (initialized) CoUninitialize ();
    }

private:
    HWND host = nullptr;
    ComPtr<ICoreWebView2Environment> environment;
    ComPtr<ICoreWebView2Controller> controller;
    ComPtr<ICoreWebView2> view;
    std::wstring start_command;
    std::string local_sdp;
    std::string security;
    ParlaCallMediaEvent state = PARLA_CALL_MEDIA_WAITING;
    ParlaCallMediaEvent reported = PARLA_CALL_MEDIA_WAITING;
    bool initialized = false, closed = false, started = false;

    bool create_controller (ICoreWebView2Environment *created);
    bool setup_view (ICoreWebView2Controller *created);
    HRESULT respond (ICoreWebView2WebResourceRequestedEventArgs *args);
    HRESULT message (ICoreWebView2WebMessageReceivedEventArgs *args);
    HRESULT permission (ICoreWebView2PermissionRequestedEventArgs *args);
    HRESULT navigate (ICoreWebView2NavigationStartingEventArgs *args);
    HRESULT new_window (ICoreWebView2NewWindowRequestedEventArgs *args);
    HRESULT navigation_finished (ICoreWebView2NavigationCompletedEventArgs *args);
    HRESULT process_failed (ICoreWebView2ProcessFailedEventArgs *);

    template<typename Handler, typename Args>
    HRESULT listen (HRESULT (STDMETHODCALLTYPE ICoreWebView2::*add) (Handler *, EventRegistrationToken *),
                    const IID &iid, HRESULT (CallView::*action) (Args *))
    {
        auto weak = weak_from_this ();
        ComPtr<Handler> handler;
        handler.Attach (new Callback<Handler, ICoreWebView2 *, Args *> (
            iid, [weak, action] (ICoreWebView2 *, Args *args) {
                auto self = weak.lock ();
                return self && !self->closed ? ((*self).*action) (args) : S_OK;
            }));
        EventRegistrationToken token {};
        return (view.Get ()->*add) (handler.Get (), &token);
    }

    static std::wstring encode (JsonObject *object)
    {
        g_autoptr(JsonNode) node = json_node_new (JSON_NODE_OBJECT);
        json_node_set_object (node, object);
        g_autofree gchar *text = json_to_string (node, FALSE);
        return utf8_to_wide (text);
    }
};

bool
CallView::open (HWND parent, const char *offer, const char *ice)
{
    initialized = SUCCEEDED (CoInitializeEx (nullptr, COINIT_APARTMENTTHREADED));
    if (!initialized)
        return false;
    // The tiny child keeps WebView2 active without covering the GTK controls.
    host = CreateWindowExW (WS_EX_TRANSPARENT | WS_EX_NOACTIVATE, L"STATIC",
        nullptr, WS_CHILD | WS_VISIBLE, 0, 0, 1, 1, parent, nullptr,
        GetModuleHandleW (nullptr), nullptr);
    if (!host)
        return false;

    g_autoptr(JsonObject) request = json_object_new ();
    json_object_set_string_member (request, "type", "start");
    json_object_set_string_member (request, "ice", ice);
    if (offer)
        json_object_set_string_member (request, "offer", offer);
    else
        json_object_set_null_member (request, "offer");
    start_command = encode (request);

    g_autofree gchar *folder = g_build_filename (g_get_user_cache_dir (), "parla", "call-webview2", nullptr);
    if (g_mkdir_with_parents (folder, 0700) != 0)
        return false;
    auto create = loader_function<CreateEnvironmentFn> ("CreateCoreWebView2EnvironmentWithOptions");
    if (!create)
        return false;

    auto self = shared_from_this ();
    ComPtr<ICoreWebView2EnvironmentOptions> options;
    options.Attach (new EnvironmentOptions (L"--autoplay-policy=no-user-gesture-required"));
    ComPtr<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler> handler;
    handler.Attach (new Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler,
        HRESULT, ICoreWebView2Environment *> (
        IID_ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler,
        [self] (HRESULT result, ICoreWebView2Environment *created) {
            if (!self->closed && (FAILED (result) || !created || !self->create_controller (created)))
                self->state = PARLA_CALL_MEDIA_FAILED;
            return S_OK;
        }));
    return SUCCEEDED (create (nullptr, utf8_to_wide (folder).c_str (), options.Get (), handler.Get ()));
}

bool
CallView::create_controller (ICoreWebView2Environment *created)
{
    environment = created;
    ComPtr<ICoreWebView2Environment10> env10;
    ComPtr<ICoreWebView2ControllerOptions> options;
    if (FAILED (query (created, IID_ICoreWebView2Environment10, env10)) ||
        FAILED (env10->CreateCoreWebView2ControllerOptions (options.GetAddressOf ())) ||
        FAILED (options->put_ProfileName (L"ParlaVoiceCall")) ||
        FAILED (options->put_IsInPrivateModeEnabled (TRUE)))
        return false;

    auto self = shared_from_this ();
    ComPtr<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler> handler;
    handler.Attach (new Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler,
        HRESULT, ICoreWebView2Controller *> (
        IID_ICoreWebView2CreateCoreWebView2ControllerCompletedHandler,
        [self] (HRESULT result, ICoreWebView2Controller *created) {
            if (self->closed) {
                if (created) created->Close ();
            } else if (FAILED (result) || !created || !self->setup_view (created)) {
                self->state = PARLA_CALL_MEDIA_FAILED;
            }
            return S_OK;
        }));
    return SUCCEEDED (env10->CreateCoreWebView2ControllerWithOptions (
        host, options.Get (), handler.Get ()));
}

bool
CallView::setup_view (ICoreWebView2Controller *created)
{
    controller = created;
    ComPtr<ICoreWebView2Controller2> controller2;
    ComPtr<ICoreWebView2Settings> settings;
    if (FAILED (controller->get_CoreWebView2 (view.GetAddressOf ())) ||
        FAILED (query (created, IID_ICoreWebView2Controller2, controller2)) ||
        FAILED (controller2->put_DefaultBackgroundColor ({0, 0, 0, 0})) ||
        FAILED (controller->put_Bounds ({0, 0, 1, 1})) ||
        FAILED (controller->put_IsVisible (TRUE)) ||
        FAILED (view->get_Settings (settings.GetAddressOf ())))
        return false;

    if (FAILED (settings->put_IsWebMessageEnabled (TRUE)) ||
        FAILED (settings->put_AreHostObjectsAllowed (FALSE)) ||
        FAILED (settings->put_AreDefaultScriptDialogsEnabled (FALSE)) ||
        FAILED (settings->put_IsBuiltInErrorPageEnabled (FALSE)) ||
        FAILED (settings->put_AreDevToolsEnabled (FALSE)) ||
        FAILED (settings->put_AreDefaultContextMenusEnabled (FALSE)) ||
        FAILED (view->AddWebResourceRequestedFilter (L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL)) ||
        FAILED (listen (&ICoreWebView2::add_WebResourceRequested,
            IID_ICoreWebView2WebResourceRequestedEventHandler, &CallView::respond)) ||
        FAILED (listen (&ICoreWebView2::add_WebMessageReceived,
            IID_ICoreWebView2WebMessageReceivedEventHandler, &CallView::message)) ||
        FAILED (listen (&ICoreWebView2::add_PermissionRequested,
            IID_ICoreWebView2PermissionRequestedEventHandler, &CallView::permission)) ||
        FAILED (listen (&ICoreWebView2::add_NavigationStarting,
            IID_ICoreWebView2NavigationStartingEventHandler, &CallView::navigate)) ||
        FAILED (listen (&ICoreWebView2::add_NewWindowRequested,
            IID_ICoreWebView2NewWindowRequestedEventHandler, &CallView::new_window)) ||
        FAILED (listen (&ICoreWebView2::add_NavigationCompleted,
            IID_ICoreWebView2NavigationCompletedEventHandler, &CallView::navigation_finished)) ||
        FAILED (listen (&ICoreWebView2::add_ProcessFailed,
            IID_ICoreWebView2ProcessFailedEventHandler, &CallView::process_failed)))
        return false;
    return SUCCEEDED (view->Navigate (call_page));
}

HRESULT
CallView::respond (ICoreWebView2WebResourceRequestedEventArgs *args)
{
    ComPtr<ICoreWebView2WebResourceRequest> request;
    LPWSTR uri = nullptr;
    if (SUCCEEDED (args->get_Request (request.GetAddressOf ())))
        request->get_Uri (&uri);

    g_autoptr(GBytes) script = nullptr;
    const void *bytes = nullptr;
    gsize length = 0;
    LPCWSTR headers = L"Content-Type: text/plain";
    if (uri && std::wcscmp (uri, call_page) == 0) {
        bytes = call_html;
        length = sizeof (call_html) - 1;
        headers = L"Content-Type: text/html; charset=utf-8\r\n"
            L"Content-Security-Policy: default-src 'none'; script-src 'self'; frame-ancestors 'none'";
    } else if (uri && std::wcscmp (uri, call_script) == 0) {
        script = g_resources_lookup_data ("/io/github/trufae/Parla/call-webrtc.js",
            G_RESOURCE_LOOKUP_FLAGS_NONE, nullptr);
        if (script)
            bytes = g_bytes_get_data (script, &length);
        headers = L"Content-Type: text/javascript; charset=utf-8";
    }
    CoTaskMemFree (uri);

    ComPtr<IStream> stream;
    ComPtr<ICoreWebView2WebResourceResponse> response;
    HRESULT result = CreateStreamOnHGlobal (nullptr, TRUE, stream.GetAddressOf ());
    if (SUCCEEDED (result) && bytes) {
        result = stream->Write (bytes, static_cast<ULONG> (length), nullptr);
        if (SUCCEEDED (result))
            result = stream->Seek ({}, STREAM_SEEK_SET, nullptr);
    }
    if (SUCCEEDED (result))
        result = environment->CreateWebResourceResponse (stream.Get (), bytes ? 200 : 403,
            bytes ? L"OK" : L"Forbidden", headers, response.GetAddressOf ());
    if (SUCCEEDED (result))
        result = args->put_Response (response.Get ());
    if (FAILED (result))
        state = PARLA_CALL_MEDIA_FAILED;
    return result;
}

HRESULT
CallView::message (ICoreWebView2WebMessageReceivedEventArgs *args)
{
    LPWSTR source = nullptr, value = nullptr;
    if (SUCCEEDED (args->get_Source (&source)) && source &&
        std::wcscmp (source, call_page) == 0)
        args->TryGetWebMessageAsString (&value);
    CoTaskMemFree (source);
    std::string message = wide_to_utf8 (value);
    CoTaskMemFree (value);
    if (state == PARLA_CALL_MEDIA_FAILED)
        return S_OK;
    if (message == "ready" && !started) {
        started = true;
        if (FAILED (view->PostWebMessageAsJson (start_command.c_str ())))
            state = PARLA_CALL_MEDIA_FAILED;
        start_command.clear ();
    } else if (message.size () <= 512 && message.compare (0, 10, "connected:") == 0) {
        security = message.substr (10);
        reported = PARLA_CALL_MEDIA_WAITING;
        state = PARLA_CALL_MEDIA_CONNECTED;
    } else if (message == "disconnected") {
        state = PARLA_CALL_MEDIA_DISCONNECTED;
    } else if (message == "failed" || message == "closed") {
        state = PARLA_CALL_MEDIA_FAILED;
    } else if (message.size () <= 65536 && message.compare (0, 3, "v=0") == 0) {
        local_sdp = std::move (message);
    }
    return S_OK;
}

HRESULT
CallView::permission (ICoreWebView2PermissionRequestedEventArgs *args)
{
    LPWSTR uri = nullptr;
    COREWEBVIEW2_PERMISSION_KIND kind {};
    bool allow = SUCCEEDED (args->get_Uri (&uri)) && uri &&
        (std::wcscmp (uri, call_page) == 0 || std::wcscmp (uri, call_origin) == 0 ||
         std::wcscmp (uri, L"https://parla-call.invalid/") == 0) &&
        SUCCEEDED (args->get_PermissionKind (&kind)) &&
        kind == COREWEBVIEW2_PERMISSION_KIND_MICROPHONE;
    CoTaskMemFree (uri);
    return args->put_State (allow ? COREWEBVIEW2_PERMISSION_STATE_ALLOW
                                  : COREWEBVIEW2_PERMISSION_STATE_DENY);
}

HRESULT
CallView::navigate (ICoreWebView2NavigationStartingEventArgs *args)
{
    LPWSTR uri = nullptr;
    bool allow = !started && SUCCEEDED (args->get_Uri (&uri)) && uri &&
        std::wcscmp (uri, call_page) == 0;
    CoTaskMemFree (uri);
    return args->put_Cancel (!allow);
}

HRESULT
CallView::new_window (ICoreWebView2NewWindowRequestedEventArgs *args)
{
    return args->put_Handled (TRUE);
}

HRESULT
CallView::navigation_finished (ICoreWebView2NavigationCompletedEventArgs *args)
{
    BOOL success = FALSE;
    if (FAILED (args->get_IsSuccess (&success)) || !success)
        state = PARLA_CALL_MEDIA_FAILED;
    return S_OK;
}

HRESULT
CallView::process_failed (ICoreWebView2ProcessFailedEventArgs *)
{
    state = PARLA_CALL_MEDIA_FAILED;
    return S_OK;
}

bool
CallView::post (JsonObject *object)
{
    return started && view && SUCCEEDED (view->PostWebMessageAsJson (encode (object).c_str ()));
}

ParlaCallMediaEvent
CallView::poll (gchar **data)
{
    *data = nullptr;
    if (state == PARLA_CALL_MEDIA_FAILED)
        return state;
    if (!local_sdp.empty ()) {
        *data = g_strdup (local_sdp.c_str ());
        local_sdp.clear ();
        return PARLA_CALL_MEDIA_LOCAL_SDP;
    }
    if (reported == state)
        return PARLA_CALL_MEDIA_WAITING;
    if (state == PARLA_CALL_MEDIA_CONNECTED) {
        *data = g_strdup (security.c_str ());
        security.clear ();
    }
    return reported = state;
}

void
CallView::close ()
{
    if (closed)
        return;
    closed = true;
    if (controller)
        controller->Close ();
    view.Reset ();
    controller.Reset ();
    environment.Reset ();
    if (host && IsWindow (host))
        DestroyWindow (host);
}

} // namespace

struct ParlaCallMedia {
    std::shared_ptr<CallView> call;
};

gboolean
parla_call_media_supported (void)
{
    using GetVersion = HRESULT (STDAPICALLTYPE *) (PCWSTR, LPWSTR *);
    static const bool available = [] {
        auto get_version = loader_function<GetVersion> ("GetAvailableCoreWebView2BrowserVersionString");
        LPWSTR version = nullptr;
        bool found = get_version && SUCCEEDED (get_version (nullptr, &version)) && version;
        CoTaskMemFree (version);
        return found;
    } ();
    return available;
}

ParlaCallMedia *
parla_call_media_open (gpointer owner, const gchar *offer, const gchar *ice_json)
{
    if (!parla_call_media_supported () || (offer && std::strlen (offer) > 65536))
        return nullptr;
    GdkSurface *surface = gtk_native_get_surface (GTK_NATIVE (owner));
    if (!GDK_IS_WIN32_SURFACE (surface))
        return nullptr;
    HWND window = gdk_win32_surface_get_handle (surface);
    auto call = std::make_shared<CallView> ();
    return window && call->open (window, offer, ice_json)
        ? new ParlaCallMedia {std::move (call)} : nullptr;
}

gboolean
parla_call_media_set_answer (ParlaCallMedia *handle, const gchar *sdp)
{
    if (!*sdp || std::strlen (sdp) > 65536)
        return FALSE;
    g_autoptr(JsonObject) command = json_object_new ();
    json_object_set_string_member (command, "type", "answer");
    json_object_set_string_member (command, "sdp", sdp);
    return handle->call->post (command);
}

void
parla_call_media_set_muted (ParlaCallMedia *handle, gboolean muted)
{
    g_autoptr(JsonObject) command = json_object_new ();
    json_object_set_string_member (command, "type", "mute");
    json_object_set_boolean_member (command, "muted", muted);
    handle->call->post (command);
}

ParlaCallMediaEvent
parla_call_media_poll (ParlaCallMedia *handle, gchar **data)
{
    return handle->call->poll (data);
}

void
parla_call_media_free (ParlaCallMedia *handle)
{
    handle->call->close ();
    delete handle;
}
