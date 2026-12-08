package local.androidrelay.companion.guard.shell;

final class GuardPanelRecovery {
    static final long CHECK_MS = 250;
    private long lastApplied;
    private long interruptedAt = -1;
    private long lastAttempt;
    private int attempts;

    void applied(long now) { lastApplied = now; }
    boolean recovering() { return interruptedAt >= 0; }
    boolean renewalDue(long now) { return now - lastApplied >= 800; }
    long deadline() { return interruptedAt < 0 ? Long.MAX_VALUE : interruptedAt + 3 * CHECK_MS; }

    boolean needsOff(long now, boolean committedOff) {
        if (committedOff) {
            interruptedAt = -1;
            attempts = 0;
            return renewalDue(now);
        }
        if (interruptedAt < 0) interruptedAt = now;
        if (now - interruptedAt >= 3 * CHECK_MS) throw new IllegalStateException("panel_interrupted");
        if (attempts > 0 && now - lastAttempt < CHECK_MS) return false;
        lastAttempt = now;
        attempts++;
        return true;
    }
}
