package local.androidrelay.companion.guard.shell;

import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.LongSupplier;

final class GuardDoubleTapController {
    static final long PROGRESS_MS = 1000;
    interface Resource extends AutoCloseable {
        void recover() throws Exception;
        void cover() throws Exception;
        boolean changed() throws Exception;
        void close() throws Exception;
    }
    interface Factory { Resource open(Runnable changed) throws Exception; }
    private final Factory factory;
    private final LongSupplier now;
    private final ExecutorService worker;
    private final AtomicBoolean unsafe = new AtomicBoolean();
    private final AtomicBoolean ownerChanged = new AtomicBoolean();
    private final AtomicBoolean eventQueued = new AtomicBoolean();
    private volatile long deadline = Long.MAX_VALUE;
    private int pending;
    private boolean closing;
    private Future<Void> cleanup;
    private Resource resource;

    GuardDoubleTapController(Factory factory) { this(factory, () -> System.nanoTime() / 1_000_000); }
    GuardDoubleTapController(Factory factory, LongSupplier now) {
        this.factory = factory;
        this.now = now;
        worker = Executors.newSingleThreadExecutor(task -> {
            Thread thread = new Thread(task, "guard-double-tap"); thread.setDaemon(true); return thread;
        });
    }
    void prepare() throws Exception {
        await(submit(() -> { resource = factory.open(this::settingChanged); resource.recover(); return null; }, false));
    }
    void cover() throws Exception {
        await(submit(() -> { resource.cover(); return null; }, false));
    }
    boolean unsafe() {
        if (now.getAsLong() >= deadline) unsafe.set(true);
        return unsafe.get();
    }
    String releaseReason() { return ownerChanged.get() ? "disabled" : "system_interruption"; }
    private void settingChanged() {
        synchronized (this) {
            if (closing || !eventQueued.compareAndSet(false, true)) return;
            submit(() -> {
                eventQueued.set(false);
                if (resource != null && resource.changed()) { ownerChanged.set(true); unsafe.set(true); }
                return null;
            }, false);
        }
    }
    private synchronized Future<Void> submit(Callable<Void> task, boolean restore) {
        if (closing && !restore) throw new IllegalStateException("double_tap_closed");
        if (pending++ == 0) deadline = now.getAsLong() + PROGRESS_MS;
        return worker.submit(() -> {
            try {
                if (!restore && unsafe()) throw new TimeoutException("double_tap_unavailable");
                task.call();
                if (!restore && unsafe()) throw new TimeoutException("double_tap_unavailable");
                return null;
            } catch (Throwable error) {
                unsafe.set(true);
                throw error;
            } finally {
                synchronized (this) {
                    unsafe();
                    deadline = --pending == 0 ? Long.MAX_VALUE : now.getAsLong() + PROGRESS_MS;
                }
            }
        });
    }
    private void await(Future<Void> operation) throws Exception {
        try { operation.get(PROGRESS_MS, TimeUnit.MILLISECONDS); }
        catch (Exception error) { unsafe.set(true); throw error; }
    }
    synchronized Future<Void> beginRestore() {
            if (cleanup == null) {
                closing = true;
                cleanup = submit(() -> {
                    if (resource == null) throw new IllegalStateException("double_tap_restore_unconfirmed");
                    resource.close(); return null;
                }, true);
                worker.shutdown();
            }
            return cleanup;
    }
    boolean restore() {
        Future<Void> operation = beginRestore();
        try { await(operation); return true; }
        catch (Exception error) { return false; }
    }
}
