package local.androidrelay.companion.guard.shell;

import android.os.Binder;
import android.os.Bundle;
import android.os.IBinder;
import android.os.Parcel;
import android.system.Os;

final class GuardPhysicalInput extends Binder implements AutoCloseable {
    private static final String CONTROL = "local.androidrelay.guard.PhysicalInputOwner.v1";
    private static final String EVENTS = "local.androidrelay.guard.PhysicalInputEvents.v1";
    private volatile boolean closed;
    private int allowedUid = -1;
    private IBinder receiver;
    private Thread reader;

    static GuardPhysicalInput acquire(GuardShellMain.ShellProvider provider, String session) throws Exception {
        String apk = Os.getenv("CLASSPATH");
        if (apk == null || !apk.startsWith("/data/app/") || !apk.endsWith("/base.apk") || apk.contains(":"))
            throw new IllegalStateException("input_unavailable");
        System.load(apk + "!/lib/arm64-v8a/libguard_touch_input.so");
        if (!acquireNative()) return null;
        return new GuardPhysicalInput(provider, session);
    }

    private GuardPhysicalInput(GuardShellMain.ShellProvider provider, String session) throws Exception {
        try {
            Bundle extras = new Bundle(); extras.putBinder("bridge", this);
            Bundle response = provider.call("physicalInput", session, extras);
            allowedUid = response.getInt("ownerUid", -1);
            receiver = response.getBinder("events");
            if (allowedUid < 0 || receiver == null) throw new IllegalStateException("input_unavailable");
            receiver.linkToDeath(this::close, 0);
            reader = new Thread(this::read, "guard-physical-touch");
            reader.setDaemon(true); reader.start();
        } catch (Throwable error) { close(); throw error; }
    }

    private void read() {
        try {
            while (!closed) {
                long[] values = nextNative();
                if (values == null) break;
                if (values.length == 0) { Thread.sleep(5); continue; }
                if (values.length != 5) break;
                Parcel event = Parcel.obtain();
                try {
                    event.writeInterfaceToken(EVENTS);
                    event.writeInt((int)values[0]); event.writeLong(values[1]);
                    event.writeInt((int)values[2]); event.writeInt((int)values[3]); event.writeInt((int)values[4]);
                    if (!receiver.transact(FIRST_CALL_TRANSACTION, event, null, IBinder.FLAG_ONEWAY)) break;
                } finally { event.recycle(); }
            }
        } catch (Exception ignored) { }
        finally { close(); }
    }

    boolean pulse() { return !closed && pulseNative(); }

    @Override protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) {
        if (getCallingUid() != allowedUid || code != FIRST_CALL_TRANSACTION) return false;
        data.enforceInterface(CONTROL); close(); return true;
    }
    @Override public synchronized void close() {
        if (closed) return;
        closed = true; closeNative();
        if (reader != null && reader != Thread.currentThread()) reader.interrupt();
    }
    private static native boolean acquireNative();
    private static native boolean pulseNative();
    private static native long[] nextNative();
    private static native void closeNative();
}
