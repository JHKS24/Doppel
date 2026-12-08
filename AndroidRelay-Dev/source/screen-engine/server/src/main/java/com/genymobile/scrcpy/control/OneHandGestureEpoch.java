package com.genymobile.scrcpy.control;

/** A down/move/up sequence belongs to one input target and coordinate space.
 * SDK touches cannot migrate to a resized/repositioned viewport. Physical UHID
 * drags must tolerate those changes, because moving/resizing it is their job,
 * but must stop when the panel rotates or one-hand mode ends. */
final class OneHandGestureEpoch {
    private OneHandGeometry initial;

    void begin(OneHandGeometry geometry) {
        initial = geometry;
    }

    OneHandGeometry geometry() {
        return initial;
    }

    boolean accepts(OneHandGeometry current, boolean physical) {
        if (initial == null) {
            return current == null;
        }
        return physical ? initial.sameDisplay(current) : initial.sameTransform(current);
    }

    void clear() {
        initial = null;
    }
}
