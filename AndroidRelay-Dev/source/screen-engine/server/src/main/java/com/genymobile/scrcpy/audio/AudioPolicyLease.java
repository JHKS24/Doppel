package com.genymobile.scrcpy.audio;

final class AudioPolicyLease implements AutoCloseable {
    private Runnable unregister;
    void registered(Runnable cleanup) { if (unregister != null) throw new IllegalStateException("policy already registered"); unregister = cleanup; }
    @Override public void close() { if (unregister != null) { unregister.run(); unregister = null; } }
}
