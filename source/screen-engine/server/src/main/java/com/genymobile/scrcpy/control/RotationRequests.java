package com.genymobile.scrcpy.control;

import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.IntConsumer;

final class RotationRequests implements AutoCloseable {
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final IntConsumer rotate;

    RotationRequests(IntConsumer rotate) {
        this.rotate = rotate;
    }

    synchronized void submit(int displayId) {
        if (worker.isShutdown()) return;
        worker.execute(() -> rotate.accept(displayId));
    }

    @Override public synchronized void close() {
        worker.shutdownNow();
    }
}
