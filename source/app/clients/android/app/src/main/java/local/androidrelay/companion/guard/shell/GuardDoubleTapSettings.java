package local.androidrelay.companion.guard.shell;

import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.os.IBinder;
import android.os.Binder;
import android.os.Parcel;
import java.io.File;

public final class GuardDoubleTapSettings implements GuardDoubleTapController.Resource, GuardDoubleTapLease.Setting {
    private static final File STATE = new File("/data/local/tmp/androidrelay-cover-double-tap-0.state");
    private static final Uri URI = Uri.parse("content://settings/system/" + GuardDoubleTapLease.KEY);
    private final GuardDoubleTapJournal journal;
    private final GuardShellMain.ShellProvider provider;
    private final GuardDoubleTapLease lease;
    private GuardShellMain.ShellProvider observerProvider;
    private IBinder observerTransport;
    private volatile int observerOwnerUid = -1;

    static boolean supported(String manufacturer) { return "samsung".equalsIgnoreCase(manufacturer); }

    static GuardDoubleTapSettings open(String session, Runnable changed) throws Exception {
        GuardDoubleTapJournal journal = new GuardDoubleTapJournal(STATE);
        GuardShellMain.ShellProvider provider = null;
        GuardDoubleTapSettings settings = null;
        try {
            provider = GuardShellMain.ShellProvider.acquire("settings");
            settings = new GuardDoubleTapSettings(journal, provider, session);
            settings.observe(session, changed);
            return settings;
        } catch (Exception error) {
            try { if (settings != null) settings.closeObserver(true); }
            finally {
                try { journal.close(); }
                finally { if (provider != null) provider.close(); }
            }
            throw error;
        }
    }
    private GuardDoubleTapSettings(GuardDoubleTapJournal journal, GuardShellMain.ShellProvider provider, String session) {
        this.journal = journal;
        this.provider = provider;
        lease = new GuardDoubleTapLease(this, journal, session);
    }
    public static void restoreAfterDeath(String session) throws Exception {
        if (android.os.Process.myUid() != 2000 || !GuardDoubleTapJournal.validSession(session))
            throw new SecurityException("unauthorized");
        GuardDoubleTapJournal.restoreAfterDeath(STATE, session, () -> Thread.sleep(50), journal -> {
            try (GuardShellMain.ShellProvider provider = GuardShellMain.ShellProvider.acquire("settings")) {
                new GuardDoubleTapSettings(journal, provider, session).lease.recoverAfterDeath(session);
            }
        });
    }
    private void observe(String session, Runnable changed) throws Exception {
        observerTransport = new Binder() {
            @Override protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) {
                if (code != FIRST_CALL_TRANSACTION || Binder.getCallingUid() != observerOwnerUid) return false;
                data.enforceInterface("local.androidrelay.guard.doubleTapObserver");
                changed.run();
                return true;
            }
        };
        observerProvider = GuardShellMain.ShellProvider.acquire(GuardShellMain.providerAuthority());
        Bundle extras = new Bundle(); extras.putBinder("observer", observerTransport);
        extras.putString("session", session);
        Bundle result = observerProvider.call("doubleTapObserver", "register", extras);
        if (result == null || result.containsKey("error") || !result.getBoolean("registered"))
            throw new IllegalStateException("double_tap_observer_unavailable");
        observerOwnerUid = result.getInt("ownerUid", -1);
    }
    private void closeObserver(boolean unregister) throws Exception {
        if (observerProvider == null) return;
        try {
            if (unregister && observerTransport != null) {
                Bundle extras = new Bundle(); extras.putBinder("observer", observerTransport);
                observerProvider.call("doubleTapObserver", "unregister", extras);
            }
        } finally { observerProvider.close(); observerProvider = null; observerTransport = null; }
    }
    public GuardDoubleTapLease.Value read() throws Exception {
        try (Cursor cursor = provider.query(URI, new String[] { "_id", "value" })) {
            if (cursor == null) throw new IllegalStateException("double_tap_read_unavailable");
            if (!cursor.moveToFirst()) return null;
            String revision = cursor.getString(cursor.getColumnIndexOrThrow("_id"));
            String value = cursor.getString(cursor.getColumnIndexOrThrow("value"));
            if (revision == null || !revision.matches("[0-9]{1,20}") || value == null || cursor.moveToNext())
                throw new IllegalStateException("double_tap_read_invalid");
            return new GuardDoubleTapLease.Value(revision, value);
        }
    }
    public void write(String value) throws Exception {
        Bundle extras = new Bundle();
        extras.putInt("_user", 0);
        extras.putString("value", value);
        provider.call("PUT_system", GuardDoubleTapLease.KEY, extras);
    }
    public void recover() throws Exception { lease.recover(); }
    public void cover() throws Exception { lease.cover(); }
    public boolean changed() throws Exception { return lease.changed(); }
    public void close() throws Exception {
        boolean restored = false;
        try { lease.release(); restored = true; }
        finally {
            try {
                closeObserver(restored);
            } finally {
                try { provider.close(); }
                finally { journal.close(); }
            }
        }
    }
}
