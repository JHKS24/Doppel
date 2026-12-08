package com.genymobile.scrcpy.control;

import com.genymobile.scrcpy.model.Point;

/** A single contact in natural panel coordinates; no application-scale transform. */
final class OneHandTouchReport {
    static byte[] encode(Point point, int width, int height, int rotation, boolean down) {
        if (width <= 1 || height <= 1 || rotation < 0 || rotation > 3) {
            throw new IllegalArgumentException("Invalid display geometry");
        }
        float x = Math.max(0, Math.min(1, (float) point.getX() / (width - 1)));
        float y = Math.max(0, Math.min(1, (float) point.getY() / (height - 1)));
        float nx, ny;
        switch (rotation) {
            case 1: nx = 1 - y; ny = x; break;
            case 2: nx = 1 - x; ny = 1 - y; break;
            case 3: nx = y; ny = 1 - x; break;
            default: nx = x; ny = y; break;
        }
        int hidX = Math.round(nx * 32767), hidY = Math.round(ny * 32767);
        return new byte[] {1, (byte) (down ? 1 : 0), 0,
                (byte) hidX, (byte) (hidX >> 8), (byte) hidY, (byte) (hidY >> 8), 1};
    }
}
