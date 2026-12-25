package local.androidrelay.companion.guard.shell;

import java.io.IOException;
import java.io.Reader;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

public final class GuardCommandReader implements AutoCloseable {
    private static final class Result {
        final String line;
        final IOException error;
        Result(String line, IOException error) { this.line = line; this.error = error; }
    }
    private final ArrayBlockingQueue<Result> queue = new ArrayBlockingQueue<>(1);
    private final AtomicBoolean closed = new AtomicBoolean();
    private final Thread worker;
    private volatile long deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(6000);
    public void renew(long milliseconds) {
        if (milliseconds <= 0 || milliseconds > 30000) throw new IllegalArgumentException("invalid_deadline");
        deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(milliseconds);
    }
    public boolean expired() { return System.nanoTime() >= deadline; }
    private volatile Runnable cancelSetup;
    public GuardCommandReader(Reader input) { this(input, null); }
    GuardCommandReader(Reader input, Runnable cancelSetup) {
        this.cancelSetup = cancelSetup;
        worker = new Thread(() -> {
            try {
                while (!closed.get()) {
                    String line = GuardWire.read(input);
                    Runnable cancel = this.cancelSetup;
                    if (cancel != null && (line == null || "STOP".equals(line))) {
                        cancel.run();
                        return;
                    }
                    queue.put(new Result(line, null));
                    if (line == null) return;
                }
            } catch (IOException error) {
                if (!closed.get()) try { queue.put(new Result(null, error)); }
                catch (InterruptedException ignored) { Thread.currentThread().interrupt(); }
            } catch (InterruptedException ignored) { Thread.currentThread().interrupt(); }
        }, "guard-command-reader");
        worker.setDaemon(true); worker.start();
    }
    void activated() { cancelSetup = null; }
    public String read() throws IOException {
        if (closed.get()) return null;
        try {
            Result result = queue.poll(Math.max(0, deadline - System.nanoTime()), TimeUnit.NANOSECONDS);
            if (result == null) throw new IOException("heartbeat_lost");
            if (closed.get()) return null;
            if (result.error != null) throw result.error;
            return result.line;
        } catch (InterruptedException error) {
            Thread.currentThread().interrupt(); throw new IOException("cancelled", error);
        }
    }
    @Override public void close() {
        if (!closed.compareAndSet(false, true)) return;
        if (Thread.currentThread() != worker) worker.interrupt();
        queue.clear(); queue.offer(new Result(null, null));
    }
}
