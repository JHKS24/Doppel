package local.androidrelay.companion.guard.shell;

final class GuardCoverVerification {
    interface Operations {
        void suppressDoubleTap() throws Exception;
        void cover() throws Exception;
        void promote() throws Exception;
        boolean black() throws Exception;
        void exclude() throws Exception;
        void activate() throws Exception;
        default void checkRunning() throws Exception { }
        default long nowMillis() { return System.nanoTime() / 1_000_000; }
        default void pause() throws Exception { Thread.sleep(200); }
    }
    static void run(boolean physical, Operations ops) throws Exception {
        ops.suppressDoubleTap();
        ops.checkRunning();
        ops.cover();
        ops.checkRunning();
        if (physical) ops.promote();
        long deadline = ops.nowMillis() + 8_000;
        while (true) {
            ops.checkRunning();
            if (ops.black()) break;
            ops.checkRunning();
            if (ops.nowMillis() >= deadline) throw new IllegalStateException("cover_not_black");
            ops.pause();
        }
        ops.checkRunning();
        ops.exclude();
        ops.activate();
    }
}
