package local.androidrelay.companion.guard.shell;

import java.util.function.BooleanSupplier;
import java.util.function.LongSupplier;
import java.util.concurrent.atomic.AtomicLong;

final class GuardPanelMonitor {
    private static final long CALL_BUDGET_MS = 750;
    private static final long TRANSITION_BUDGET_MS = 1000;
    private static final long MAINTENANCE_MS = 1000;
    private static final long SAFETY_CHECK_MS = 4000;
    interface Panel {
        String safetyReason() throws Exception;
        void keepAwake(long now) throws Exception;
        boolean committed(boolean dark) throws Exception;
        void applyOff() throws Exception;
        default void reapplyOff() throws Exception { applyOff(); }
        void restore() throws Exception;
        default void pause() throws InterruptedException { Thread.sleep(10); }
    }
    interface Work { void run() throws Exception; }

    private final LongSupplier clock;
    private final BooleanSupplier leaseLive;
    private final Panel panel;
    private GuardPanelRecovery recovery = new GuardPanelRecovery();
    private long lastChecked;
    private long nextMaintenance, nextSafety;
    private boolean displayChanged;
    private int transitionDepth;
    private final AtomicLong deadline = new AtomicLong(Long.MAX_VALUE);

    GuardPanelMonitor(LongSupplier clock, BooleanSupplier leaseLive, Panel panel) {
        this.clock = clock;
        this.leaseLive = leaseLive;
        this.panel = panel;
    }

    void reset() {
        recovery = new GuardPanelRecovery();
        lastChecked = clock.getAsLong();
        nextMaintenance = lastChecked + MAINTENANCE_MS;
        nextSafety = lastChecked + SAFETY_CHECK_MS;
        displayChanged = false;
    }
    void applied(long now) { recovery.applied(now); }

    void setDark(boolean dark) throws Exception {
        runTransition(() -> {
            if (panel.safetyReason() != null) throw new IllegalStateException("panel_unavailable");
            reset();
            panel.keepAwake(clock.getAsLong());
            if (dark) {
                panel.applyOff();
                applied(clock.getAsLong());
            } else panel.restore();
            while (!panel.committed(dark) && !expired()) panel.pause();
            if (!panel.committed(dark) || panel.safetyReason() != null) throw new IllegalStateException("panel_unavailable");
        });
    }

    void runTransition(Work work) throws Exception {
        boolean outer = transitionDepth == 0;
        if (outer) updateDeadline(clock.getAsLong() + TRANSITION_BUDGET_MS, false);
        transitionDepth++;
        try {
            if (!leaseLive.getAsBoolean()) throw new IllegalStateException("heartbeat_lost");
            work.run();
            if (outer) updateDeadline(Math.min(recovery.deadline(), maintenanceDeadline()), false);
        } catch (Exception error) {
            deadline.set(Long.MIN_VALUE);
            throw error;
        } finally { transitionDepth--; }
    }

    void beginCleanup() {
        try { updateDeadline(clock.getAsLong() + CALL_BUDGET_MS, true); }
        catch (IllegalStateException expired) {  }
    }

    void endCleanup() {
        try { updateDeadline(Long.MAX_VALUE, false); }
        catch (IllegalStateException expired) {  }
    }
    void displayChanged() { displayChanged = true; }
    long nextDelay(boolean dark) {
        long next = Math.min(nextMaintenance, nextSafety);
        if (displayChanged || (dark && recovery.recovering())) next = Math.min(next, lastChecked + GuardPanelRecovery.CHECK_MS);
        return Math.max(0, next - clock.getAsLong());
    }

    void tick(boolean dark) throws Exception {
        if (expired()) throw new IllegalStateException("panel_interrupted");
        if (!leaseLive.getAsBoolean()) throw new IllegalStateException("heartbeat_lost");
        long now = clock.getAsLong();
        boolean check = now >= nextSafety || ((displayChanged || (dark && recovery.recovering()))
            && now - lastChecked >= GuardPanelRecovery.CHECK_MS);
        boolean maintenance = now >= nextMaintenance;
        if (!check && !maintenance) return;
        long callDeadline = now + CALL_BUDGET_MS;
        if (recovery.deadline() != Long.MAX_VALUE)
            callDeadline = Math.min(callDeadline, recovery.deadline() + CALL_BUDGET_MS);
        updateDeadline(callDeadline, true);
        try {
            if (check) {
                lastChecked = now;
                displayChanged = false;
                nextSafety = now + SAFETY_CHECK_MS;
                String reason = panel.safetyReason();
                if (reason != null) throw new IllegalStateException(reason);
            }
            if (maintenance) nextMaintenance = now + MAINTENANCE_MS;
            panel.keepAwake(now);
            boolean off = !dark || !check || panel.committed(true);
            boolean requestOff = dark && (check ? recovery.needsOff(now, off)
                : !recovery.recovering() && recovery.renewalDue(now));
            if (requestOff) {
                if (off) panel.applyOff(); else panel.reapplyOff();
                applied(clock.getAsLong());
            }
            long next = recovery.deadline();
            if (next != Long.MAX_VALUE) next += CALL_BUDGET_MS;
            updateDeadline(Math.min(next, maintenanceDeadline()), false);
        } catch (Exception error) {
            String reason = error.getMessage();
            if (!(error instanceof IllegalStateException)
                    || !("screen_off".equals(reason) || "locked".equals(reason))) {
                deadline.set(Long.MIN_VALUE);
            }
            throw error;
        }
    }

    private long maintenanceDeadline() {
        return nextMaintenance + CALL_BUDGET_MS;
    }

    boolean expired() {
        long value = deadline.get();
        while (clock.getAsLong() >= value) {
            if (deadline.compareAndSet(value, Long.MIN_VALUE)) return true;
            value = deadline.get();
        }
        return false;
    }

    private void updateDeadline(long next, boolean preserveEarlier) {
        long value;
        do {
            value = deadline.get();
            if (clock.getAsLong() >= value) {
                deadline.compareAndSet(value, Long.MIN_VALUE);
                throw new IllegalStateException("panel_interrupted");
            }
            if (preserveEarlier) next = Math.min(next, value);
        } while (!deadline.compareAndSet(value, next));
        if (expired()) throw new IllegalStateException("panel_interrupted");
    }
}
