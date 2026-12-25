package local.androidrelay.companion.guard.shell;

import java.io.File;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.channels.FileLock;

final class GuardKeepActiveLease implements AutoCloseable {
    static final String PATH = "/data/local/tmp/androidrelay-panel-cover-0.lock";
    private final RandomAccessFile file;
    private final FileLock lock;
    private long lastActivity = -4000;

    interface Activity { void send(int flags) throws Exception; }

    void pulse(long now, Activity activity) throws Exception {
        if (!lock.isValid()) throw new IllegalStateException("cover_lease_closed");
        if (now - lastActivity < 4000) return;
        activity.send(1);
        lastActivity = now;
    }

    GuardKeepActiveLease(File path) throws Exception {
        file = new RandomAccessFile(path, "rw");
        try {
            FileLock acquired = null;
            for (int attempt = 0; attempt < 10 && acquired == null; attempt++) {
                acquired = file.getChannel().tryLock(0, 1, false);
                if (acquired == null) Thread.sleep(25);
            }
            if (acquired == null) throw new IOException("cover_lease_busy");
            lock = acquired;
        } catch (Exception error) {
            file.close();
            throw error;
        }
    }

    @Override public void close() throws IOException {
        try { if (lock.isValid()) lock.release(); }
        finally { file.close(); }
    }
}
