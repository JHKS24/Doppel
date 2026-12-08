package com.genymobile.scrcpy.control;

import java.util.concurrent.atomic.AtomicLong;
import java.util.function.Supplier;
import java.util.function.LongSupplier;
import java.util.function.Predicate;

/** One control-thread reader; settings/display callbacks only invalidate. */
final class OneHandSettingsCache<T> {
    private final AtomicLong revision = new AtomicLong();
    private final LongSupplier clock;
    private long cachedRevision = -1;
    private volatile T value;
    private volatile boolean initialized;
    private RuntimeException failure;
    private long retryAt;
    OneHandSettingsCache() { this(System::nanoTime); }
    OneHandSettingsCache(LongSupplier clock) { this.clock = clock; }
    void invalidate() { revision.incrementAndGet(); }
    void invalidateDisplay(Predicate<T> dependsOnDisplay) {
        if (!initialized || dependsOnDisplay.test(value)) invalidate();
    }
    T get(Supplier<T> read) {
        return get(read, true);
    }
    T get(Supplier<T> read, boolean cacheSuccess) {
        long current = revision.get();
        if (failure != null && current == cachedRevision && clock.getAsLong() < retryAt) throw failure;
        if (!cacheSuccess || cachedRevision != current || failure != null) {
            try {
                value = read.get();
                initialized = true;
                failure = null;
                cachedRevision = current;
            } catch (RuntimeException error) {
                failure = error;
                cachedRevision = current;
                retryAt = clock.getAsLong() + 1_000_000_000L;
                throw error;
            }
        }
        return value;
    }
}
