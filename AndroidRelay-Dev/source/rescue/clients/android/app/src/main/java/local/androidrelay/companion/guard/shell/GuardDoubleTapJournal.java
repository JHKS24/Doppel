package local.androidrelay.companion.guard.shell;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.channels.FileLock;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.StandardCopyOption;

final class GuardDoubleTapJournal implements GuardDoubleTapLease.Journal, AutoCloseable {
    private final File state, pending;
    private final RandomAccessFile lockFile;
    private final FileLock lock;

    interface Pause { void await() throws Exception; }
    interface Restoration { void restore(GuardDoubleTapJournal journal) throws Exception; }
    static synchronized void restoreAfterDeath(File state, String session, Pause pause, Restoration restoration) throws Exception {
        try (GuardDoubleTapJournal journal = afterDeath(state, pause)) {
            GuardDoubleTapLease.Saved saved = journal.read();
            if (saved != null && session.equals(saved.session)) restoration.restore(journal);
        }
    }
    static GuardDoubleTapJournal afterDeath(File state, Pause pause) throws Exception {
        for (int attempt = 0; ; attempt++) {
            try { return new GuardDoubleTapJournal(state); }
            catch (IOException error) {
                if (!"double_tap_lease_busy".equals(error.getMessage()) || attempt == 10) throw error;
                pause.await();
            }
        }
    }

    GuardDoubleTapJournal(File state) throws IOException {
        this.state = state;
        pending = new File(state.getPath() + ".new");
        lockFile = new RandomAccessFile(state.getPath() + ".lock", "rw");
        try {
            lock = lockFile.getChannel().tryLock();
            if (lock == null) throw new IOException("double_tap_lease_busy");
        } catch (Exception error) {
            lockFile.close();
            throw new IOException("double_tap_lease_busy");
        }
    }
    public GuardDoubleTapLease.Saved read() throws IOException {
        byte[] data;
        try {
            if (Files.size(state.toPath()) > 128) throw new IOException("double_tap_record_invalid");
            data = Files.readAllBytes(state.toPath());
        } catch (NoSuchFileException missing) { return null; }
        String[] fields = new String(data, StandardCharsets.US_ASCII).split("\n", -1);
        boolean legacy = fields.length == 4 && "1".equals(fields[0]) && fields[3].isEmpty();
        boolean owned = fields.length == 5 && "2".equals(fields[0]) && validSession(fields[3]) && fields[4].isEmpty();
        if ((!legacy && !owned) || !"1".equals(fields[1])
            || !("-".equals(fields[2]) || fields[2].matches("[0-9]{1,20}")))
            throw new IOException("double_tap_record_invalid");
        return new GuardDoubleTapLease.Saved(fields[1], "-".equals(fields[2]) ? null : fields[2], owned ? fields[3] : null);
    }
    public void save(GuardDoubleTapLease.Saved saved) throws IOException {
        if (!"1".equals(saved.original) || (saved.ownedRevision != null && !saved.ownedRevision.matches("[0-9]{1,20}"))
            || (saved.session != null && !validSession(saved.session)))
            throw new IOException("double_tap_record_invalid");
        String text = (saved.session == null ? "1\n" : "2\n") + saved.original + "\n"
            + (saved.ownedRevision == null ? "-" : saved.ownedRevision) + "\n"
            + (saved.session == null ? "" : saved.session + "\n");
        try (FileOutputStream output = new FileOutputStream(pending)) {
            output.write(text.getBytes(StandardCharsets.US_ASCII));
            output.getFD().sync();
        }
        Files.move(pending.toPath(), state.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
    }
    public void clear() throws IOException {
        Files.deleteIfExists(state.toPath());
        Files.deleteIfExists(pending.toPath());
    }
    static boolean validSession(String value) {
        try { return java.util.UUID.fromString(value).toString().equals(value); }
        catch (IllegalArgumentException error) { return false; }
    }
    public void close() throws IOException {
        try { lock.release(); }
        finally { lockFile.close(); }
    }
}
