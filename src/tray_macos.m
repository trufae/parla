#include "tray_macos.h"

#if defined(__APPLE__)

#import <Cocoa/Cocoa.h>
#import <objc/message.h>
#import <objc/runtime.h>

#include <gtk/gtk.h>
#include <glib/gi18n-lib.h>
#include <gdk/macos/gdkmacos.h>

#include "tray_macos_icon.h"

/*
 * NSStatusItem-based tray for macOS. The item carries a template image
 * (black + alpha, embedded below as PNG bytes) so AppKit recolors it for
 * the light/dark menu bar and the highlighted state, and a plain NSMenu
 * mirroring the SNI dbusmenu on GNOME.
 *
 * AppKit delivers menu actions on the main thread but inside the
 * menu-tracking run loop; every callback is re-queued with g_idle_add so
 * the Vala handlers run in a normal GTK main-loop iteration instead.
 */

@interface ParlaTrayController : NSObject
- (void)toggleWindow:(id)sender;
- (void)toggleNotifications:(id)sender;
- (void)toggleOffline:(id)sender;
- (void)quit:(id)sender;
@end

static struct {
	ParlaMacosTrayAction window_toggle;
	ParlaMacosTrayAction window_show;
	ParlaMacosTrayAction quit;
	ParlaMacosTrayToggle notifications_toggle;
	ParlaMacosTrayToggle offline_toggle;
	gpointer user_data;

	ParlaTrayController *controller;
	NSStatusItem *item;
	NSMenuItem *toggle_menu_item;
	NSMenuItem *notifications_menu_item;
	NSMenuItem *offline_menu_item;
	BOOL window_visible;
	BOOL notifications_on;
	BOOL offline;
	BOOL offline_toggle_enabled;
} tray;

static gboolean
idle_window_show (gpointer data)
{
	if (tray.window_show != NULL) {
		tray.window_show (tray.user_data);
	}
	return G_SOURCE_REMOVE;
}

static gboolean
idle_window_toggle (gpointer data)
{
	if (tray.window_toggle != NULL) {
		tray.window_toggle (tray.user_data);
	}
	return G_SOURCE_REMOVE;
}

static gboolean
idle_quit (gpointer data)
{
	if (tray.quit != NULL) {
		tray.quit (tray.user_data);
	}
	return G_SOURCE_REMOVE;
}

static gboolean
idle_notifications_toggle (gpointer data)
{
	if (tray.notifications_toggle != NULL) {
		tray.notifications_toggle (GPOINTER_TO_INT (data), tray.user_data);
	}
	return G_SOURCE_REMOVE;
}

static gboolean
idle_offline_toggle (gpointer data)
{
	if (tray.offline_toggle != NULL) {
		tray.offline_toggle (GPOINTER_TO_INT (data), tray.user_data);
	}
	return G_SOURCE_REMOVE;
}

@implementation ParlaTrayController

- (void)toggleWindow:(id)sender
{
	/* Dispatch on the flag captured at click time: "Show Parla" is queued
	 * as a show, not a toggle, so a Dock click that shows the window
	 * before this idle runs cannot turn into an unexpected hide. */
	if (tray.window_visible) {
		g_idle_add (idle_window_toggle, NULL);
	} else {
		g_idle_add (idle_window_show, NULL);
	}
}

- (void)toggleNotifications:(id)sender
{
	g_idle_add (idle_notifications_toggle,
	            GINT_TO_POINTER (tray.notifications_on ? 0 : 1));
}

- (void)toggleOffline:(id)sender
{
	if (tray.offline_toggle_enabled) {
		g_idle_add (idle_offline_toggle, GINT_TO_POINTER (!tray.offline));
	}
}

- (void)quit:(id)sender
{
	g_idle_add (idle_quit, NULL);
}

@end

/*
 * Re-launching the bundle (Dock, Launchpad, Spotlight) while the process
 * is alive sends a reopen event to the running instance instead of
 * starting a new one. With the window hidden in the tray that event is
 * the only OS-level way back, so a dynamic subclass of GTK's application
 * delegate — the same pattern platform_macos.m uses for file drops —
 * turns it into a window_show callback. With the window visible the
 * event falls through to the original delegate.
 */

static char parla_tray_reopen_subclass_key;

static BOOL
parla_tray_call_super_reopen (id self, SEL selector, NSApplication *app,
                              BOOL has_visible)
{
	Class superclass = class_getSuperclass (object_getClass (self));
	if (superclass == Nil ||
	    class_getInstanceMethod (superclass, selector) == NULL) {
		return YES;
	}

	struct objc_super super_info = {
		.receiver = self,
		.super_class = superclass,
	};
	typedef BOOL (*MsgSendSuper)(struct objc_super *, SEL, NSApplication *, BOOL);
	return ((MsgSendSuper) objc_msgSendSuper) (&super_info, selector, app,
	                                           has_visible);
}

/* Show the window synchronously from the AppKit reopen callback. While the
 * window is hidden the GLib main loop does not wake up promptly to dispatch
 * a queued idle (up to ~12s), so deferring through g_idle_add is not fast
 * enough for a Dock click. The callback runs on the main thread during
 * ordinary AppKit event processing, where touching GTK is safe. */
static void
parla_tray_show_window_now (void)
{
	if (tray.window_visible) {
		return;
	}

	/* The setter keeps the tray menu title in sync with the flag; GTK's
	 * visible notify re-syncs both once the window is really on screen. */
	parla_macos_tray_set_window_visible (TRUE);

	if (tray.window_show != NULL) {
		tray.window_show (tray.user_data);
	}
}

static BOOL
parla_tray_should_handle_reopen (id self, SEL selector, NSApplication *app,
                                 BOOL has_visible)
{
	if (!tray.window_visible) {
		parla_tray_show_window_now ();
		return NO;
	}
	return parla_tray_call_super_reopen (self, selector, app, has_visible);
}

static void
parla_tray_install_reopen_handler (void)
{
	id delegate = [NSApp delegate];
	if (delegate == nil ||
	    objc_getAssociatedObject (delegate, &parla_tray_reopen_subclass_key) != nil) {
		return;
	}

	Class original = object_getClass (delegate);
	char name[256];
	snprintf (name, sizeof (name), "ParlaTrayReopen_%s",
	          class_getName (original));

	Class subclass = objc_getClass (name);
	if (subclass == Nil) {
		subclass = objc_allocateClassPair (original, name, 0);
		if (subclass == Nil) {
			return;
		}
		class_addMethod (subclass,
		                 @selector (applicationShouldHandleReopen:hasVisibleWindows:),
		                 (IMP) parla_tray_should_handle_reopen, "c@:@c");
		objc_registerClassPair (subclass);
	}

	object_setClass (delegate, subclass);
	objc_setAssociatedObject (delegate, &parla_tray_reopen_subclass_key, @YES,
	                          OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static NSImage *
parla_tray_make_icon (void)
{
	NSData *base = [NSData dataWithBytesNoCopy:(void *) parla_tray_png_1x
	                                    length:parla_tray_png_1x_len
	                              freeWhenDone:NO];
	NSImage *icon = [[NSImage alloc] initWithData:base];
	if (icon == nil) {
		return nil;
	}

	NSData *retina = [NSData dataWithBytesNoCopy:(void *) parla_tray_png_2x
	                                      length:parla_tray_png_2x_len
	                                freeWhenDone:NO];
	NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:retina];
	if (rep != nil) {
		[rep setSize:NSMakeSize (18, 18)];
		[icon addRepresentation:rep];
	}

	[icon setSize:NSMakeSize (18, 18)];
	/* Template rendering is what makes the icon black-and-white and
	   correct in both menu-bar appearances. */
	[icon setTemplate:YES];
	return icon;
}

void
parla_macos_tray_init (ParlaMacosTrayAction window_toggle,
                       ParlaMacosTrayAction window_show,
                       ParlaMacosTrayAction quit,
                       ParlaMacosTrayToggle notifications_toggle,
                       ParlaMacosTrayToggle offline_toggle,
                       gpointer             user_data)
{
	tray.window_toggle = window_toggle;
	tray.window_show = window_show;
	tray.quit = quit;
	tray.notifications_toggle = notifications_toggle;
	tray.offline_toggle = offline_toggle;
	tray.user_data = user_data;
	tray.window_visible = YES;
	tray.notifications_on = YES;

	if (tray.controller == nil) {
		tray.controller = [ParlaTrayController new];
	}
	parla_tray_install_reopen_handler ();
}

static NSString *
parla_tray_toggle_title (void)
{
	return [NSString stringWithUTF8String:
		tray.window_visible ? _("Hide Parla") : _("Show Parla")];
}

static NSString *
parla_tray_offline_title (void)
{
	return [NSString stringWithUTF8String:tray.offline ? _("Go Online") : _("Go Offline")];
}

gboolean
parla_macos_tray_show (void)
{
	if (tray.item != nil) {
		return TRUE;
	}
	if (tray.controller == nil) {
		return FALSE; /* init not called */
	}

	NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Parla"];
	[menu setAutoenablesItems:NO];

	tray.toggle_menu_item =
		[menu addItemWithTitle:parla_tray_toggle_title ()
		                action:@selector (toggleWindow:)
		         keyEquivalent:@""];
	[tray.toggle_menu_item setTarget:tray.controller];

	tray.notifications_menu_item =
		[menu addItemWithTitle:[NSString stringWithUTF8String:_("Message Notifications")]
		                action:@selector (toggleNotifications:)
		         keyEquivalent:@""];
	[tray.notifications_menu_item setTarget:tray.controller];
	[tray.notifications_menu_item
		setState:tray.notifications_on ? NSControlStateValueOn
		                               : NSControlStateValueOff];

	tray.offline_menu_item =
		[menu addItemWithTitle:parla_tray_offline_title ()
		                action:@selector (toggleOffline:)
		         keyEquivalent:@""];
	[tray.offline_menu_item setTarget:tray.controller];
	[tray.offline_menu_item setEnabled:tray.offline_toggle_enabled];

	[menu addItem:[NSMenuItem separatorItem]];

	NSMenuItem *quit_item = [menu addItemWithTitle:[NSString stringWithUTF8String:_("Quit Parla")]
	                                        action:@selector (quit:)
	                                 keyEquivalent:@""];
	[quit_item setTarget:tray.controller];

	tray.item = [[[NSStatusBar systemStatusBar]
		statusItemWithLength:NSSquareStatusItemLength] retain];

	NSImage *icon = parla_tray_make_icon ();
	if (icon != nil) {
		[[tray.item button] setImage:icon];
		[icon release];
	} else {
		/* Never end up with an invisible-but-clickable item. */
		[[tray.item button] setTitle:@"Parla"];
	}
	[[tray.item button] setToolTip:@"Parla"];
	[tray.item setMenu:menu];
	[menu release];

	return TRUE;
}

void
parla_macos_tray_hide (void)
{
	if (tray.item == nil) {
		return;
	}
	[[NSStatusBar systemStatusBar] removeStatusItem:tray.item];
	[tray.item release];
	tray.item = nil;
	tray.toggle_menu_item = nil;
	tray.notifications_menu_item = nil;
	tray.offline_menu_item = nil;
}

void
parla_macos_window_set_visible (GtkWindow *window, gboolean visible)
{
	GdkSurface *surface = gtk_native_get_surface (GTK_NATIVE (window));
	if (!GDK_IS_MACOS_SURFACE (surface)) {
		return;
	}

	NSWindow *native = (NSWindow *) gdk_macos_surface_get_native_window (
		GDK_MACOS_SURFACE (surface));
	/* GtkWindow's unmap unrealizes its accessibility context while child
	 * contexts can retain the AccessKit adapter. Showing that same view
	 * then tries to install a second adapter and aborts. Keep the GTK
	 * window mapped and let AppKit hide/show the existing native window. */
	if (visible) {
		[native makeKeyAndOrderFront:nil];
	} else {
		[native orderOut:nil];
	}
}

void
parla_macos_window_set_alpha (GtkWindow *window, double alpha)
{
	GdkSurface *surface = gtk_native_get_surface (GTK_NATIVE (window));
	if (!GDK_IS_MACOS_SURFACE (surface)) {
		return;
	}
	NSWindow *native = (NSWindow *) gdk_macos_surface_get_native_window (
		GDK_MACOS_SURFACE (surface));
	[native setAlphaValue:alpha];
}

void
parla_macos_tray_set_window_visible (gboolean visible)
{
	tray.window_visible = visible ? YES : NO;
	[tray.toggle_menu_item setTitle:parla_tray_toggle_title ()];
}

void
parla_macos_tray_set_notifications_enabled (gboolean enabled)
{
	tray.notifications_on = enabled ? YES : NO;
	[tray.notifications_menu_item
		setState:tray.notifications_on ? NSControlStateValueOn
		                               : NSControlStateValueOff];
}

void
parla_macos_tray_set_offline_mode (gboolean offline, gboolean toggle_enabled)
{
	tray.offline = offline ? YES : NO;
	tray.offline_toggle_enabled = toggle_enabled ? YES : NO;
	[tray.offline_menu_item setTitle:parla_tray_offline_title ()];
	[tray.offline_menu_item setEnabled:tray.offline_toggle_enabled];
}

#endif
