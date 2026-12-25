package local.androidrelay.companion.relay;

import android.content.AttributionSource;
import android.hardware.display.DisplayManager;
import android.hardware.display.VirtualDisplay;
import android.os.Binder;
import android.os.Build;
import android.os.Bundle;
import android.os.IBinder;
import android.os.Looper;
import android.os.Process;
import android.view.Surface;
import local.androidrelay.companion.RelayIdentity;

public final class ScreenCaptureShellBridge extends IScreenCaptureService.Stub implements java.io.Closeable {
    static String providerAuthority() {
        return RelayIdentity.bridgeAuthority;
    }

    private volatile int ownerUid = -1;
    private VirtualDisplay display;
    private Surface ownedSurface;
    private int captureWidth, captureHeight;

    public static ScreenCaptureShellBridge attach(String token) throws Exception {
        return attach(token, true);
    }

    public static ScreenCaptureShellBridge attachForGateway(String token) throws Exception {
        return attach(token, false);
    }

    private static ScreenCaptureShellBridge attach(String token, boolean prepareLooper) throws Exception {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) throw new UnsupportedOperationException("google_video_requires_api_31");
        if (Process.myUid() != 2000 || !token.matches("[0-9a-f]{64}")) throw new SecurityException("shell_only");
        if (prepareLooper && Looper.getMainLooper() == null) Looper.prepareMainLooper();
        ScreenCaptureShellBridge bridge = new ScreenCaptureShellBridge();
        Object manager = Class.forName("android.app.ActivityManager").getMethod("getService").invoke(null);
        IBinder lease = new Binder();
        String authority = providerAuthority();
        Object holder = manager.getClass().getMethod("getContentProviderExternal", String.class, int.class,
            IBinder.class, String.class).invoke(manager, authority, 0, lease, "android-relay-screen");
        if (holder == null) throw new IllegalStateException("provider_missing");
        try {
            Object provider = holder.getClass().getField("provider").get(holder);
            java.lang.reflect.Method call = null;
            for (java.lang.reflect.Method method : provider.getClass().getMethods()) {
                if (method.getName().equals("call") && method.getParameterTypes().length == 5
                    && method.getParameterTypes()[0] == AttributionSource.class) { call = method; break; }
            }
            if (call == null) throw new IllegalStateException("provider_call_missing");
            call.setAccessible(true);
            AttributionSource attribution = new AttributionSource.Builder(Process.myUid())
                .setPackageName("com.android.shell").build();
            Bundle extras = new Bundle(); extras.putBinder("service", bridge);
            Bundle result = (Bundle) call.invoke(provider, attribution, authority, "attach_native_screen", token, extras);
            if (result == null || !result.getBoolean("success")) throw new SecurityException("screen_not_permitted");
            bridge.ownerUid = result.getInt("ownerUid", -1);
            if (bridge.ownerUid < 10000) throw new SecurityException("invalid_owner");
            return bridge;
        } finally {
            manager.getClass().getMethod("removeContentProviderExternalAsUser", String.class, IBinder.class, int.class)
                .invoke(manager, authority, lease, 0);
        }
    }

    private void requireOwner() {
        if (Binder.getCallingUid() != ownerUid) throw new SecurityException("capture_owner_only");
    }

    @Override public int[] geometry() {
        requireOwner();
        long identity = Binder.clearCallingIdentity();
        try {
            Class<?> type = Class.forName("android.hardware.display.DisplayManagerGlobal");
            Object manager = type.getMethod("getInstance").invoke(null);
            Object info = type.getMethod("getDisplayInfo", int.class).invoke(manager, 0);
            return new int[] { info.getClass().getField("logicalWidth").getInt(info),
                info.getClass().getField("logicalHeight").getInt(info), info.getClass().getField("rotation").getInt(info) };
        } catch (Exception e) { throw new IllegalStateException("display_geometry_unavailable", e); }
        finally { Binder.restoreCallingIdentity(identity); }
    }

    @Override public synchronized void start(Surface surface, int width, int height) {
        try {
            requireOwner();
            if (surface == null || !surface.isValid() || width < 64 || height < 64 || width > 4096 || height > 4096)
                throw new IllegalArgumentException("invalid_capture_size");
        } catch (RuntimeException e) {
            if (surface != null && surface != ownedSurface) surface.release();
            throw e;
        }
        long identity = Binder.clearCallingIdentity();
        try {
            VirtualDisplay candidate = (VirtualDisplay) DisplayManager.class.getMethod("createVirtualDisplay", String.class,
                int.class, int.class, int.class, Surface.class)
                .invoke(null, "Android Relay WebRTC", width, height, 0, surface);
            if (candidate == null) throw new IllegalStateException("capture_display_missing");
            VirtualDisplay previousDisplay = display;
            display = candidate;
            Surface previous = ownedSurface;
            ownedSurface = surface;
            captureWidth = width; captureHeight = height;
            if (previousDisplay != null) previousDisplay.release();
            if (previous != null && previous != surface) previous.release();
        } catch (Exception e) {
            if (surface != ownedSurface) surface.release();
            throw new IllegalStateException("capture_source_lost".equals(e.getMessage()) ? "capture_source_lost" : "capture_start_failed", e);
        } finally { Binder.restoreCallingIdentity(identity); }
    }

    @Override public synchronized void stop() {
        requireOwner();
        long identity = Binder.clearCallingIdentity();
        try { close(); } finally { Binder.restoreCallingIdentity(identity); }
    }

    @Override public synchronized void close() {
        if (display != null) { display.release(); display = null; }
        if (ownedSurface != null) { ownedSurface.release(); ownedSurface = null; }
    }
}
