namespace Dc {
    /* A touch has no preceding pointer motion. Run GtkLabel's link hit
       test at the contact point, since get_current_uri() can refer to the
       keyboard cursor instead. */
    private bool touch_on_label_link (Gtk.Gesture gesture, Gdk.EventSequence? sequence) {
        double x, y;
        var label = (Gtk.Label) gesture.get_widget ();
        if (!label.use_markup) return false;
        if (!gesture.get_point (sequence, out x, out y)) return false;
        var controllers = label.observe_controllers ();
        for (uint i = 0; i < controllers.get_n_items (); i++) {
            var motion = controllers.get_item (i) as Gtk.EventControllerMotion;
            if (motion != null) motion.motion (x, y);
        }
        var cursor = label.get_cursor ();
        return cursor != null && cursor.get_name () == "pointer";
    }

    /* GtkLabel's click and selection gestures can both claim a touch
       before the parent scroller reaches its drag threshold. */
    public void make_label_selectable (Gtk.Label label) {
        label.selectable = true;
        var controllers = label.observe_controllers ();
        for (uint i = 0; i < controllers.get_n_items (); i++) {
            var gesture = controllers.get_item (i) as Gtk.Gesture;
            if (!(gesture is Gtk.GestureDrag || gesture is Gtk.GestureClick)) continue;
            unowned var controller = gesture;
            gesture.begin.connect ((sequence) => {
                var event = controller.get_last_event (sequence);
                if (event == null) return;
                var device = event.get_device ();
                if (event.get_event_type () != Gdk.EventType.TOUCH_BEGIN &&
                        (device == null || device.source != Gdk.InputSource.TOUCHSCREEN))
                    return;
                if (controller is Gtk.GestureClick && touch_on_label_link (controller, sequence))
                    return;
                controller.set_state (Gtk.EventSequenceState.DENIED);
                Signal.stop_emission_by_name (controller, "begin");
            });
        }
    }
}
