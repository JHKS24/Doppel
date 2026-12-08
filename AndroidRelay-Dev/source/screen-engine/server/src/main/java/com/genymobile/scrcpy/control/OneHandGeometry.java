package com.genymobile.scrcpy.control;

import com.genymobile.scrcpy.model.Point;

/** One viewport in CURRENT display coordinates, after the capture PositionMapper.
 * Samsung publishes offsetX;offsetY;scale;gesture-area. The last four values are
 * a gesture trigger, not the viewport. DisplayInfo has already applied rotation:
 * neither its dimensions nor these offsets may be rotated a second time. */
final class OneHandGeometry {
    final float x;
    final float y;
    final float scale;
    final int width;
    final int height;
    final int rotation;

    private OneHandGeometry(float x, float y, float scale, int width, int height, int rotation) {
        this.x = x; this.y = y; this.scale = scale;
        this.width = width; this.height = height; this.rotation = rotation;
    }

    static OneHandGeometry parse(String value, int width, int height) {
        return parse(value, width, height, 0);
    }

    static OneHandGeometry parse(String value, int width, int height, int rotation) {
        if (value == null || value.length() > 256 || width <= 1 || height <= 1 || rotation < 0 || rotation > 3) {
            return null;
        }
        String[] parts = value.split(";", -1);
        if (parts.length != 7) {
            return null;
        }
        try {
            float x = Float.parseFloat(parts[0]), y = Float.parseFloat(parts[1]), scale = Float.parseFloat(parts[2]);
            if (!Float.isFinite(x) || !Float.isFinite(y) || !Float.isFinite(scale)
                    || scale < 0.2f || scale >= 1f || x < 0 || y < 0
                    || x + width * scale > width + 2 || y + height * scale > height + 2) {
                return null;
            }
            return new OneHandGeometry(x, y, scale, width, height, rotation);
        } catch (NumberFormatException ignored) {
            return null;
        }
    }

    boolean contains(Point point) {
        return point.getX() >= x && point.getX() < x + width * scale
                && point.getY() >= y && point.getY() < y + height * scale;
    }

    Point toLogical(Point point) {
        int logicalX = Math.round((point.getX() - x) / scale);
        int logicalY = Math.round((point.getY() - y) / scale);
        // A fractional last viewport pixel may round to width/height. It still
        // belongs to the inside target, never to the opposite edge or a margin.
        // Outside coordinates intentionally remain outside for OEM input flags.
        if (contains(point)) {
            logicalX = Math.max(0, Math.min(width - 1, logicalX));
            logicalY = Math.max(0, Math.min(height - 1, logicalY));
        }
        return new Point(logicalX, logicalY);
    }

    boolean sameDisplay(OneHandGeometry other) {
        return other != null && width == other.width && height == other.height && rotation == other.rotation;
    }

    boolean sameTransform(OneHandGeometry other) {
        return sameDisplay(other) && x == other.x && y == other.y && scale == other.scale;
    }
}
