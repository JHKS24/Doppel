package com.genymobile.scrcpy.audio;

/** Exactly one registered audio policy. Cleanup remains retryable if Binder rejects it. */
final class AudioPolicyLease implements AutoCloseable {
    private Runnable unregister;
    void registered(Runnable cleanup) { if (unregister != null) throw new IllegalStateException("policy already registered"); unregister = cleanup; }
    @Override public void close() { if (unregister != null) { unregister.run(); unregister = null; } }
}
