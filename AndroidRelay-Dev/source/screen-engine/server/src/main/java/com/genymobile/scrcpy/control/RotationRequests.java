package com.genymobile.scrcpy.control;

import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.IntConsumer;

/** Rotation cleanup IPC must not hold the touch/key receiver while it waits. */
final class RotationRequests implements AutoCloseable {
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final IntConsumer rotate;

    RotationRequests(IntConsumer rotate) {
        this.rotate = rotate;
    }

    void submit(int displayId) {
        worker.execute(() -> rotate.accept(displayId));
    }

    @Override public void close() {
        worker.shutdownNow();
    }
}
