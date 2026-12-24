package com.genymobile.scrcpy.control;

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
