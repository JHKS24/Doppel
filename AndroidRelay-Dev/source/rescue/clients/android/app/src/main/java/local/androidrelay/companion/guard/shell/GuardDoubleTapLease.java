package local.androidrelay.companion.guard.shell;

final class GuardDoubleTapLease {
    static final String KEY = "double_tap_to_sleep";
    static final class Value {
        final String revision;
        final String value;
        Value(String revision, String value) { this.revision = revision; this.value = value; }
    }
    static final class Saved {
        final String original;
        final String ownedRevision;
        final String session;
        Saved(String original, String ownedRevision) { this(original, ownedRevision, null); }
        Saved(String original, String ownedRevision, String session) {
            this.original = original; this.ownedRevision = ownedRevision; this.session = session;
        }
    }
    interface Setting {
        Value read() throws Exception;
        void write(String value) throws Exception;
    }
    interface Journal {
        Saved read() throws Exception;
        void save(Saved saved) throws Exception;
        void clear() throws Exception;
    }
    private final Setting setting;
    private final Journal journal;
    private final String session;
    private Value covered;
    private boolean active;

    GuardDoubleTapLease(Setting setting, Journal journal) {
        this(setting, journal, null);
    }
    GuardDoubleTapLease(Setting setting, Journal journal, String session) {
        this.setting = setting;
        this.journal = journal;
        this.session = session;
    }
    void recover() throws Exception { release(); }
    void recoverAfterDeath(String deadSession) throws Exception {
        Saved saved = journal.read();
        if (saved != null && deadSession.equals(saved.session)) release();
    }
    void cover() throws Exception {
        if (active) return;
        recover();
        Value before = setting.read();
        if (before != null && !"0".equals(before.value) && !"1".equals(before.value))
            throw new IllegalStateException("double_tap_value_unavailable");
        if (before != null && "1".equals(before.value)) {
            journal.save(new Saved(before.value, null, session));
            setting.write("0");
            Value after = setting.read();
            if (after == null || !"0".equals(after.value) || after.revision.equals(before.revision))
                throw new IllegalStateException("double_tap_write_unconfirmed");
            journal.save(new Saved(before.value, after.revision, session));
            covered = after;
        } else {
            covered = before;
        }
        active = true;
    }
    boolean changed() throws Exception {
        if (!active) return false;
        Value current = setting.read();
        boolean same = covered == null ? current == null : current != null
            && covered.value.equals(current.value);
        return !same;
    }
    void release() throws Exception {
        active = false;
        Saved saved = journal.read();
        if (saved == null) return;
        Value current = setting.read();
        if (current != null && "0".equals(current.value)
            && (saved.ownedRevision == null || saved.ownedRevision.equals(current.revision))) {
            setting.write(saved.original);
            Value restored = setting.read();
            if (restored == null || !saved.original.equals(restored.value))
                throw new IllegalStateException("double_tap_restore_unconfirmed");
        }
        journal.clear();
    }
}
