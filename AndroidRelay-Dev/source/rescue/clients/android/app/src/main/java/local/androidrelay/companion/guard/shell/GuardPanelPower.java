package local.androidrelay.companion.guard.shell;

import android.os.Binder;
import android.os.Bundle;
import android.os.IBinder;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Parcel;
import android.os.SystemClock;
import android.hardware.display.DisplayManager.DisplayListener;
import java.io.File;
import java.lang.reflect.Method;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;

final class GuardPanelPower extends Binder implements AutoCloseable {
    private static final String DESCRIPTOR = "local.androidrelay.guard.PanelPower.v1";
    private static final int OFF = 1, ON = 2;
    private static final int OS_LEASE_MS = 3000;
    private final IBinder token = new Binder();
    private final Object display, power, window;
    private final Method set, info, interactive, locked, userActivity;
    private final Consumer<String> interrupted;
    private GuardKeepActiveLease keepActive;
    private final GuardPanelMonitor progress;
    private HandlerThread monitorThread;
    private Handler monitor;
    private Object displayGlobal;
    private boolean listenerRegistered;
    private int allowedUid = -1;
    private boolean active, dark, changed, closed;
    private final DisplayListener displayListener = new DisplayListener() {
        public void onDisplayAdded(int id) { }
        public void onDisplayRemoved(int id) { if (id == 0) checkPanel(true); }
        public void onDisplayChanged(int id) { if (id == 0) checkPanel(true); }
    };
    private final Runnable poll = () -> checkPanel(false);

    GuardPanelPower(GuardShellMain.ShellProvider provider, String session, BooleanSupplier leaseLive, Consumer<String> interrupted) throws Exception {
        this.interrupted = interrupted;
        progress = new GuardPanelMonitor(SystemClock::elapsedRealtime, leaseLive, new GuardPanelMonitor.Panel() {
            public String safetyReason() throws Exception { return GuardPanelPower.this.safetyReason(); }
            public void keepAwake(long now) throws Exception { GuardPanelPower.this.keepAwake(now); }
            public boolean committed(boolean dark) throws Exception {
                return GuardPanelPower.this.committed() == (dark ? OFF : ON);
            }
            public void applyOff() throws Exception { GuardPanelPower.this.applyOff(); }
            public void reapplyOff() throws Exception {
                android.util.Log.i("RelayGuardPanel", "reapply_off");
                GuardPanelPower.this.applyOff();
            }
            public void restore() throws Exception { restoreOverride(); }
        });
        display = service("display", "android.hardware.display.IDisplayManager");
        power = service("power", "android.os.IPowerManager");
        window = service("window", "android.view.IWindowManager");
        set = Class.forName("android.hardware.display.IDisplayManager").getMethod(
            "setDisplayStateOverrideWithDisplayId", IBinder.class, int.class, int.class, int.class);
        info = Class.forName("android.hardware.display.IDisplayManager").getMethod("getDisplayInfo", int.class);
        interactive = Class.forName("android.os.IPowerManager").getMethod("isInteractive");
        userActivity = Class.forName("android.os.IPowerManager").getMethod("userActivity", int.class, long.class, int.class, int.class);
        locked = Class.forName("android.view.IWindowManager").getMethod("isKeyguardLocked");
        if (committed() != ON || !safe()) throw new IllegalStateException("panel_unavailable");
        Bundle data = new Bundle(); data.putBinder("bridge", this);
        Bundle response = provider.call("panelPower", session, data);
        allowedUid = response.getInt("ownerUid", -1);
        if (allowedUid < 0) throw new IllegalStateException("panel_unavailable");
    }

    private static Object service(String name, String type) throws Exception {
        Object binder = Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, name);
        return Class.forName(type + "$Stub").getMethod("asInterface", IBinder.class).invoke(null, binder);
    }

    synchronized void start() throws Exception {
        if (closed) throw new IllegalStateException("panel_unavailable");
        progress.runTransition(() -> {
            if (!safe()) throw new IllegalStateException("panel_unavailable");
            keepActive = new GuardKeepActiveLease(new File(GuardKeepActiveLease.PATH));
            active = true;
            startMonitor();
            keepAwake(SystemClock.elapsedRealtime());
            setDark(true);
        });
    }

    private synchronized void tick(boolean displayChanged) throws Exception {
        if (!active || closed) return;
        if (displayChanged) progress.displayChanged();
        progress.tick(dark);
        scheduleNext();
    }

    private void scheduleNext() {
        monitor.removeCallbacks(poll);
        monitor.postDelayed(poll, progress.nextDelay(dark));
    }

    boolean progressExpired() { return progress.expired(); }

    private void checkPanel(boolean displayChanged) {
        try { tick(displayChanged); }
        catch (Exception error) {
            String reason = error.getMessage();
            if (!"screen_off".equals(reason) && !"locked".equals(reason) && !"heartbeat_lost".equals(reason)) reason = "panel_interrupted";
            android.util.Log.w("RelayGuardPanel", reason);
            interrupted.accept(reason);
        }
    }

    private void startMonitor() throws Exception {
        monitorThread = new HandlerThread("guard-panel");
        monitorThread.start();
        monitor = new Handler(monitorThread.getLooper());
        Class<?> type = Class.forName("android.hardware.display.DisplayManagerGlobal");
        displayGlobal = type.getMethod("getInstance").invoke(null);
        long events = displayEvents(Build.VERSION.SDK_INT, type);
        type.getMethod("registerDisplayListener", DisplayListener.class, Handler.class, long.class, String.class)
            .invoke(displayGlobal, displayListener, monitor, events, "com.android.shell");
        listenerRegistered = true;
    }

    static long displayEvents(int sdk, Class<?> type) throws Exception {
        if (sdk >= 36) {
            return type.getField("INTERNAL_EVENT_FLAG_DISPLAY_BASIC_CHANGED").getLong(null)
                | type.getField("INTERNAL_EVENT_FLAG_DISPLAY_STATE").getLong(null)
                | type.getField("INTERNAL_EVENT_FLAG_DISPLAY_COMMITTED_STATE_CHANGED").getLong(null);
        }
        return 1L << 2;
    }

    private void keepAwake(long now) throws Exception {
        keepActive.pulse(now, flags -> userActivity.invoke(power, 0, SystemClock.uptimeMillis(), 0, flags));
    }

    private boolean safe() throws Exception {
        return safetyReason() == null;
    }

    private String safetyReason() throws Exception {
        if (!Boolean.TRUE.equals(interactive.invoke(power))) return "screen_off";
        return Boolean.TRUE.equals(locked.invoke(window)) ? "locked" : null;
    }

    private int committed() throws Exception {
        Object value = info.invoke(display, 0);
        return value.getClass().getField("committedState").getInt(value);
    }

    private void applyOff() throws Exception {
        changed = true;
        set.invoke(display, token, OFF, 0, OS_LEASE_MS);
    }

    private void restoreOverride() throws Exception {
        if (changed) {
            set.invoke(display, token, 0, 0, 1);
            changed = false;
        }
    }

    private void setDark(boolean value) throws Exception {
        if (!active || closed) throw new IllegalStateException("panel_unavailable");
        progress.setDark(value);
        dark = value;
        scheduleNext();
    }

    @Override protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) {
        int caller = Binder.getCallingUid();
        long identity = Binder.clearCallingIdentity();
        IBinder callback = null;
        boolean ok = false;
        try {
            synchronized (this) {
                if (caller != allowedUid ||
                    (code != FIRST_CALL_TRANSACTION && code != FIRST_CALL_TRANSACTION + 1)) return false;
                data.enforceInterface(DESCRIPTOR);
                boolean visible = data.readInt() == 1;
                callback = data.readStrongBinder();
                try {
                    if (code == FIRST_CALL_TRANSACTION + 1) close();
                    else setDark(!visible);
                    ok = true;
                } catch (Exception error) { close(); }
            }
            return true;
        } finally {
            try { sendReceipt(callback, ok); }
            finally { Binder.restoreCallingIdentity(identity); }
        }
    }

    private static void sendReceipt(IBinder callback, boolean ok) {
        if (callback == null) return;
        Parcel receipt = Parcel.obtain();
        try {
            receipt.writeInterfaceToken("local.androidrelay.guard.PanelPowerReply.v1");
            receipt.writeInt(ok ? 1 : 0);
            callback.transact(FIRST_CALL_TRANSACTION, receipt, null, IBinder.FLAG_ONEWAY);
        } catch (Exception ignored) {  }
        finally { receipt.recycle(); }
    }

    @Override public synchronized void close() {
        if (closed) return;
        progress.beginCleanup();
        active = false; closed = true; allowedUid = -1;
        try {
            if (monitor != null) monitor.removeCallbacksAndMessages(null);
            if (listenerRegistered) {
                listenerRegistered = false;
                try { displayGlobal.getClass().getMethod("unregisterDisplayListener", DisplayListener.class).invoke(displayGlobal, displayListener); }
                catch (Exception ignored) {  }
            }
            if (monitorThread != null) monitorThread.quitSafely();
            try { restoreOverride(); } catch (Exception ignored) {  }
            finally {
                if (keepActive != null) {
                    try { keepActive.close(); } catch (Exception ignored) {  }
                    keepActive = null;
                }
            }
        } finally { progress.endCleanup(); }
    }
}
