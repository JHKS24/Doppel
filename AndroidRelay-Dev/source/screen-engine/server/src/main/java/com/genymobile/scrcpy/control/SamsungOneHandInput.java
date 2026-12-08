package com.genymobile.scrcpy.control;

import com.genymobile.scrcpy.display.DisplayInfo;
import com.genymobile.scrcpy.model.Point;
import com.genymobile.scrcpy.model.Size;
import com.genymobile.scrcpy.util.Ln;
import com.genymobile.scrcpy.wrappers.ContentProvider;
import com.genymobile.scrcpy.wrappers.ServiceManager;

import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.database.ContentObserver;
import android.provider.Settings;
import com.genymobile.scrcpy.FakeContext;
import com.genymobile.scrcpy.wrappers.DisplayManager;
import android.view.MotionEvent;
import java.io.IOException;
import java.util.HashSet;
import java.util.Set;
import java.util.function.Supplier;

/** Read-only OEM geometry cached until a setting or display change. No polling,
 * settings writes or logging of settings values/input positions. */
final class SamsungOneHandInput {
    private static final int OUTSIDE_ONE_HAND = 0x20000000;
    private final boolean samsung;
    private final Set<Long> pointers = new HashSet<>();
    private final OneHandTouchDevice touchDevice;
    private final Supplier<OneHandGeometry> suppliedGeometry;
    private final OneHandGestureEpoch gesture = new OneHandGestureEpoch();
    private int rotation;
    private boolean outside;
    private boolean nativeGesture;
    private boolean nativeCancelled;
    private Point nativePoint;
    private boolean cancelled;
    private boolean nativeUnavailable;
    private long nativeRetryAt;
    private boolean observersReady;
    private long observerRetryAt;
    private java.util.function.LongSupplier clock = System::nanoTime;
    private long primaryPointer;
    private final OneHandSettingsCache<GeometrySnapshot> geometryCache = new OneHandSettingsCache<>(() -> clock.getAsLong());
    private static final class GeometrySnapshot {
        final OneHandGeometry geometry;
        final int rotation;
        GeometrySnapshot(OneHandGeometry geometry, int rotation) { this.geometry = geometry; this.rotation = rotation; }
    }
    private HandlerThread observationThread;
    private ContentObserver settingsObserver;
    private DisplayManager.DisplayListenerHandle displayListener;

    SamsungOneHandInput() {
        samsung = "samsung".equalsIgnoreCase(Build.MANUFACTURER);
        touchDevice = new OneHandTouchDevice();
        suppliedGeometry = null;
        if (!samsung) return;
        initializeObservers();
    }

    private void initializeObservers() {
        if (observersReady || clock.getAsLong() < observerRetryAt) return;
        try {
        observationThread = new HandlerThread("relay-one-hand-settings");
        observationThread.start();
        Handler handler = new Handler(observationThread.getLooper());
        settingsObserver = new ContentObserver(handler) {
            @Override public void onChange(boolean selfChange) { geometryCache.invalidate(); }
        };
            android.content.ContentResolver resolver = FakeContext.get().getContentResolver();
            resolver.registerContentObserver(Settings.System.getUriFor("any_screen_running"), false, settingsObserver);
            resolver.registerContentObserver(Settings.System.getUriFor("reduce_screen_running_info"), false, settingsObserver);
            displayListener = ServiceManager.getDisplayManager().registerDisplayListener(
                displayId -> { if (displayId == 0) geometryCache.invalidateDisplay(snapshot -> snapshot.geometry != null); }, handler);
            if (displayListener == null) throw new IllegalStateException("one_hand_observer_unavailable");
            observersReady = true;
            geometryCache.invalidate();
        } catch (RuntimeException error) {
            closeObservers();
            observerRetryAt = clock.getAsLong() + 1_000_000_000L;
            Ln.w("One-hand settings observer unavailable");
        }
    }

    // The same adapter is exercised without providers, a HandlerThread or UHID.
    SamsungOneHandInput(Supplier<OneHandGeometry> geometry, OneHandTouchDevice device) {
        samsung = true; suppliedGeometry = geometry; touchDevice = device;
    }

    SamsungOneHandInput(Supplier<OneHandGeometry> geometry, OneHandTouchDevice device, java.util.function.LongSupplier clock) {
        this(geometry, device); this.clock = clock;
    }

    private OneHandGeometry geometry() {
        if (suppliedGeometry != null) { return suppliedGeometry.get(); }
        initializeObservers();
        GeometrySnapshot snapshot = geometryCache.get(() -> {
            OneHandGeometry value = readGeometry();
            return new GeometrySnapshot(value, rotation);
        }, observersReady);
        rotation = snapshot.rotation;
        return snapshot.geometry;
    }

    static final class Mapped {
        final Point point;
        final int flags;
        final boolean handled;
        final boolean cancelInjectedTouch;
        Mapped(Point point, int flags) { this(point, flags, false, false); }
        Mapped(Point point, int flags, boolean handled) {
            this(point, flags, handled, false);
        }
        Mapped(Point point, int flags, boolean handled, boolean cancelInjectedTouch) {
            this.point = point; this.flags = flags; this.handled = handled; this.cancelInjectedTouch = cancelInjectedTouch;
        }
    }

    Mapped mapTouch(Point point, int displayId, int action, long pointerId, boolean finger) {
        return mapTouch(point, displayId, action, pointerId, finger, 0);
    }

    Mapped mapTouch(Point point, int displayId, int action, long pointerId, boolean finger, long traceId) {
        // The owner of a DOWN also owns its release when secondary buttons
        // change the current event's mouse/finger classification.
        if (!samsung || displayId != 0 || (!finger && !pointers.contains(pointerId))) {
            return map(point, displayId, action);
        }
        final OneHandGeometry current;
        try { current = geometry(); }
        catch (RuntimeException error) { return new Mapped(point, 0, true, cancelGesture()); }
        // A new DOWN replaces a cancelled stream whose final
        // UP belonged to the old capture raster and was discarded by the mapper.
        if (cancelled && action == MotionEvent.ACTION_DOWN) { pointers.clear(); }
        if (action == MotionEvent.ACTION_DOWN) {
            if (pointers.isEmpty()) {
                gesture.begin(current);
                outside = current != null && !current.contains(point);
                primaryPointer = pointerId;
                nativeGesture = false;
                nativeCancelled = false;
                nativePoint = null;
                cancelled = false;
                if (nativeUnavailable && clock.getAsLong() >= nativeRetryAt) nativeUnavailable = false;
                if (outside && nativeUnavailable) cancelled = true;
                if (outside && !nativeUnavailable) {
                    try {
                        touchDevice.open();
                        nativeGesture = true;
                    } catch (IOException | RuntimeException ignored) {
                        nativeUnavailable = true;
                        nativeRetryAt = clock.getAsLong() + 1_000_000_000L;
                        cancelled = true;
                        Ln.w("One-hand outer gesture input unavailable");
                    }
                }
            }
            // The control protocol normally sends at most two contacts.
            if (pointers.size() < 16) { pointers.add(pointerId); }
        }
        boolean cancelSDK = false;
        if (!cancelled && !pointers.isEmpty() && !gesture.accepts(current, nativeGesture)) {
            cancelSDK = cancelGesture();
        }
        Mapped result = cancelled ? new Mapped(point, 0, true, cancelSDK) : mapped(point, gesture.geometry(), outside);
        if (nativeGesture && !cancelled) {
            if (!nativeCancelled) {
                boolean end = action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL;
                boolean second = pointerId != primaryPointer || pointers.size() > 1;
                try {
                    OneHandGeometry initial = gesture.geometry();
                    touchDevice.touch(point, initial, initial.rotation, !(end || second));
                    nativePoint = point;
                } catch (IOException | RuntimeException ignored) {
                    touchDevice.close();
                    nativeUnavailable = true;
                    nativeRetryAt = clock.getAsLong() + 1_000_000_000L;
                    nativeCancelled = true;
                    cancelled = true;
                    Ln.w("One-hand outer gesture input stopped");
                }
                if (end || second) { nativeCancelled = true; }
            }
            // Never replay a partially delivered gesture through SDK injection.
            result = new Mapped(point, 0, true);
        }
        if (action == MotionEvent.ACTION_CANCEL) { pointers.clear(); }
        if (action == MotionEvent.ACTION_UP) { pointers.remove(pointerId); }
        if (pointers.isEmpty()) {
            gesture.clear();
            nativeGesture = false;
            nativePoint = null;
        }
        return result;
    }

    /** Called on a stale capture raster too, before PositionMapper discards UP. */
    boolean cancelGesture() {
        if (pointers.isEmpty() || cancelled) { return false; }
        cancelled = true;
        if (nativeGesture) {
            if (!nativeCancelled && nativePoint != null) {
                OneHandGeometry initial = gesture.geometry();
                try { touchDevice.touch(nativePoint, initial, initial.rotation, false); }
                catch (IOException | RuntimeException error) { touchDevice.close(); }
            }
            nativeCancelled = true;
            return false;
        }
        return true;
    }

    Mapped map(Point point, int displayId, int action) {
        if (!samsung || displayId != 0) { return new Mapped(point, 0); }
        // Hover/scroll never replace the geometry of an active touch gesture.
        int savedRotation = rotation;
        final OneHandGeometry current;
        try { current = geometry(); }
        catch (RuntimeException error) { return new Mapped(point, 0, true, cancelGesture()); }
        rotation = savedRotation;
        return mapped(point, current, current != null && !current.contains(point));
    }

    private static Mapped mapped(Point point, OneHandGeometry geometry, boolean outside) {
        return geometry == null ? new Mapped(point, 0)
                : new Mapped(geometry.toLogical(point), outside ? OUTSIDE_ONE_HAND : 0);
    }

    // Observer retries do not own an active input gesture or its touch device.
    void closeObservers() {
        if (settingsObserver != null) {
            try { FakeContext.get().getContentResolver().unregisterContentObserver(settingsObserver); }
            catch (RuntimeException ignored) { /* Partial observer setup still owns the other resources. */ }
            settingsObserver = null;
        }
        if (displayListener != null) {
            try { ServiceManager.getDisplayManager().unregisterDisplayListener(displayListener); }
            catch (RuntimeException ignored) { /* Continue exact local cleanup. */ }
            displayListener = null;
        }
        if (observationThread != null) { observationThread.quitSafely(); observationThread = null; }
        observersReady = false;
    }

    void close() {
        closeObservers();
        touchDevice.close();
        pointers.clear();
        gesture.clear();
        nativeGesture = false;
        nativePoint = null;
    }

    private OneHandGeometry readGeometry() {
        try (ContentProvider provider = ServiceManager.getActivityManager().createSettingsProvider()) {
            if (!"1".equals(provider.getValue(ContentProvider.TABLE_SYSTEM, "any_screen_running"))) { return null; }
            String value = provider.getValue(ContentProvider.TABLE_SYSTEM, "reduce_screen_running_info");
            DisplayInfo display = ServiceManager.getDisplayManager().getDisplayInfo(0);
            if (display == null) { return null; }
            rotation = display.getRotation();
            Size size = display.getSize();
            return OneHandGeometry.parse(value, size.getWidth(), size.getHeight(), rotation);
        } catch (Exception error) {
            throw new IllegalStateException("one_hand_geometry_unavailable", error);
        }
    }
}
