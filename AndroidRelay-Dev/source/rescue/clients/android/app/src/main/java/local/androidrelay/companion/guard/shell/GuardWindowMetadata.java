package local.androidrelay.companion.guard.shell;

import android.os.Binder;
import android.os.Bundle;
import android.os.IBinder;
import android.os.Parcel;
import android.os.SystemClock;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.List;
import java.util.function.Consumer;

final class GuardWindowMetadata extends Binder implements AutoCloseable {
    private static final String DESCRIPTOR = "local.androidrelay.guard.WindowMetadata.v1";
    private final Object listener;
    private final Method remove;
    private final Object accessibility;
    private final Method getWindowToken;
    private final Consumer<List<?>> consumer;
    private volatile List<Entry> entries = new ArrayList<>();
    private volatile boolean ready;
    private volatile long pipSeenAt = -10_000;
    private volatile boolean pipVisible;
    private volatile long splitChangedAt = -10_000;
    private volatile boolean splitVisible;
    private volatile boolean splitDecorVisible;
    private volatile boolean securityVisible;
    private volatile Runnable securityCallback;
    private volatile int allowedUid = -1;
    private static final class Entry {
        final IBinder token; final int role; final Object window; final String category;
        Entry(IBinder token, int role, Object window, String category) {
            this.token = token; this.role = role; this.window = window; this.category = category;
        }
        String describe() {
            try {
                Class<?> type = window.getClass();
                return category + " bounds=" + type.getField("bounds").get(window)
                    + " transform=" + type.getField("transform").get(window)
                    + " visible=" + type.getField("isVisible").get(window)
                    + " trusted=" + type.getField("isTrustedOverlay").get(window)
                    + " focus=" + flag("isFocusable") + " touch=" + flag("isTouchable");
            } catch (Exception ignored) { return category; }
        }
        private String flag(String name) {
            try { return String.valueOf(window.getClass().getField(name).getBoolean(window)); }
            catch (Exception ignored) { return "unknown"; }
        }
    }
    GuardWindowMetadata(GuardShellMain.ShellProvider provider, String session) throws Exception {
        Class<?> type = Class.forName("android.window.WindowInfosListenerForTest");
        listener = type.getConstructor().newInstance();
        remove = type.getMethod("removeWindowInfosListener", Consumer.class);
        Object service = Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "accessibility");
        accessibility = Class.forName("android.view.accessibility.IAccessibilityManager$Stub")
            .getMethod("asInterface", IBinder.class).invoke(null, service);
        getWindowToken = Class.forName("android.view.accessibility.IAccessibilityManager")
            .getMethod("getWindowToken", int.class, int.class);
        consumer = this::changed;
        type.getMethod("addWindowInfosListener", Consumer.class).invoke(listener, consumer);
        Bundle data = new Bundle(); data.putBinder("bridge", this);
        try {
            Bundle reply = provider.call("windowMetadata", session, data);
            allowedUid = reply.getInt("ownerUid", -1);
            if (allowedUid < 0) throw new IllegalStateException("metadata_unavailable");
        } catch (Exception error) { close(); throw error; }
    }
    private void changed(List<?> windows) {
        List<Entry> next = new ArrayList<>();
        boolean pip = false, split = false, decor = false, security = false;
        for (Object window : windows) {
            try {
                Class<?> type = window.getClass();
                if (type.getField("displayId").getInt(window) != 0) continue;
                boolean trusted = type.getField("isTrustedOverlay").getBoolean(window);
                boolean visible = type.getField("isVisible").getBoolean(window);
                String name = (String) type.getField("name").get(window);
                String title = name.replaceFirst("^[0-9a-fA-F]+ ", "");
                if (visible && (title.equals("BiometricPrompt") || title.equals("UdfpsControllerOverlay") ||
                    title.contains("com.samsung.android.biometrics.app.setting"))) security = true;
                int role = visible && title.equals("VolumeStarStandardWindow") ? 7 : !trusted && !title.equals("DividerPanel") ? 0 : title.equals("DividerPanel") ? 6 : title.equals("NotificationShade") ? 1 :
                    (title.equals("StatusBar") || title.matches("NavigationBar[0-9]*")) ? 2 :
                    title.equals("Embedded{PipMenuView}") ? 3 :
                    title.equals("Embedded{StageCoordinatorSplitDivider}") ? 4 :
                    title.matches("Embedded\\{View root of ReusableWindowDecorViewHost#[0-9]+\\}") ? 5 : 0;
                String category = role == 7 ? "volume_control" : role != 0 ? title : title.matches("(NavBarTouchConsumer|InputMethod|Drag and Drop|PointerLocation|OneHand.*|Magnification.*|Android Relay display-only protection)") ? title : "other_window";
                next.add(new Entry((IBinder) type.getField("windowToken").get(window), role, window, category));
                if (role == 3 && visible) pip = true;
                if (role == 4 && visible) split = true;
                if (role == 5 && visible) decor = true;
            } catch (ReflectiveOperationException ignored) {  }
        }
        entries = next;
        if (pip || pipVisible) pipSeenAt = SystemClock.elapsedRealtime();
        pipVisible = pip;
        if (split != splitVisible) splitChangedAt = SystemClock.elapsedRealtime();
        splitVisible = split;
        splitDecorVisible = decor;
        securityVisible = security;
        ready = !next.isEmpty();
        Runnable callback = securityCallback;
        if (hasSecurityWindow() && callback != null) callback.run();
    }
    void onSecurityWindow(Runnable callback) {
        securityCallback = callback;
        if (hasSecurityWindow()) callback.run();
    }
    boolean hasSecurityWindow() { return ready && securityVisible; }
    @Override protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) {
        if (code != IBinder.FIRST_CALL_TRANSACTION || Binder.getCallingUid() != allowedUid || reply == null) return false;
        data.enforceInterface(DESCRIPTOR);
        int[] ids = data.createIntArray();
        boolean trace = data.readInt() == 1;
        if (ids == null || ids.length > 64) return false;
        int[] roles = new int[ids.length];
        String[] descriptions = new String[ids.length];
        java.util.Arrays.fill(descriptions, "absent");
        List<Entry> snapshot = entries;
        for (int i = 0; i < ids.length; i++) {
            try {
                Object token = getWindowToken.invoke(accessibility, ids[i], 0);
                if (token != null) for (Entry entry : snapshot) {
                    if (token.equals(entry.token)) { roles[i] = entry.role; descriptions[i] = trace ? entry.describe() : ""; break; }
                }
            } catch (Exception ignored) {  }
        }
        reply.writeNoException(); reply.writeInt(ready ? 1 : 0);
        reply.writeInt(pipVisible || SystemClock.elapsedRealtime() - pipSeenAt <= 750 ? 1 : 0);
        reply.writeInt(splitVisible ? 1 : 0);
        reply.writeInt(splitDecorVisible ? 1 : 0);
        reply.writeInt(SystemClock.elapsedRealtime() - splitChangedAt <= 750 ? 1 : 0);
        reply.writeInt(securityVisible ? 1 : 0);
        reply.writeIntArray(roles);
        reply.writeStringArray(descriptions);
        return true;
    }
    @Override public void close() {
        ready = false; pipVisible = false; splitVisible = false; entries = new ArrayList<>(); allowedUid = -1;
        try { remove.invoke(listener, consumer); } catch (Exception ignored) { }
    }
}
