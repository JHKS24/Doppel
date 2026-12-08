package com.genymobile.scrcpy.device;

/** One cleanup owner holds the display lock for this policy's entire lifetime. */
public final class RotationOverride {
    public interface Display {
        int currentUserId();
        boolean frozen();
        int userRotation();
        int renderedRotation();
        void freeze(int rotation);
        void thaw();
        void restore(boolean frozen, int userRotation);
    }

    private final Display display;
    private final int ownerUserId;
    private boolean owned;
    private boolean originalFrozen;
    private int originalRotation;
    private int requestedRotation;

    public RotationOverride(Display display) {
        this(display, display.currentUserId());
    }

    public RotationOverride(Display display, int ownerUserId) {
        this.display = display;
        if (ownerUserId < 0) {
            throw new IllegalArgumentException("rotation_user_invalid");
        }
        this.ownerUserId = ownerUserId;
    }

    public void rotate() {
        if (display.currentUserId() != ownerUserId) {
            throw new IllegalStateException("rotation_user_changed");
        }
        boolean frozen = display.frozen();
        int userRotation = display.userRotation();
        int current = owned && frozen && userRotation == requestedRotation ? requestedRotation : display.renderedRotation();
        // A Settings/user intervention becomes the new baseline only after
        // another explicit button press; close must not overwrite it.
        if (!owned || !frozen || userRotation != requestedRotation) {
            originalFrozen = frozen;
            originalRotation = userRotation;
        }
        requestedRotation = (current & 1) ^ 1;
        owned = true;
        display.freeze(requestedRotation);
    }

    public void close() {
        if (!owned) {
            return;
        }
        owned = false;
        if (!display.frozen() || display.userRotation() != requestedRotation) {
            return;
        }
        display.restore(originalFrozen, originalRotation);
    }
}
