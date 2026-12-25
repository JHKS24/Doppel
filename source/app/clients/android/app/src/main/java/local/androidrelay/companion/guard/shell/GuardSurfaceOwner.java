package local.androidrelay.companion.guard.shell;

final class GuardSurfaceOwner<R> {
    interface Operations<R> {
        R prepareRoot() throws ReflectiveOperationException;
        void publish(R root) throws ReflectiveOperationException;
        void exclude(R root, boolean enabled) throws ReflectiveOperationException;
        void detach(R root);
        void discard(R root);
    }

    private final Operations<R> operations;
    private R root;
    private boolean detached;

    GuardSurfaceOwner(Operations<R> operations) { this.operations = operations; }

    void promote() throws ReflectiveOperationException {
        synchronized (this) { requireLive(); }
        R prepared = operations.prepareRoot();
        synchronized (this) {
            if (detached) {
                operations.discard(prepared);
                throw new IllegalStateException("surface_detached");
            }
            root = prepared;
            operations.publish(root);
        }
    }

    synchronized void exclude(boolean enabled) throws ReflectiveOperationException {
        requireLive();
        operations.exclude(root, enabled);
    }

    synchronized void detach() {
        if (detached) return;
        detached = true;
        try { operations.detach(root); }
        finally { root = null; }
    }

    private void requireLive() {
        if (detached) throw new IllegalStateException("surface_detached");
    }
}
