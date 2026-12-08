package com.genymobile.scrcpy.device;

import java.io.File;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.channels.FileLock;
import java.nio.channels.OverlappingFileLockException;
import java.util.function.IntConsumer;

/** The guard shell and the screen server share ownership of physical display 0. */
public final class KeepActive {
    public static final String COVER_LOCK = "/data/local/tmp/androidrelay-panel-cover-0.lock";
    public static final int NO_CHANGE_LIGHTS = 1;

    private KeepActive() { }

    public static void pulse(File coverLock, boolean displayPowerOff, IntConsumer activity) throws IOException {
        try (RandomAccessFile file = new RandomAccessFile(coverLock, "rw")) {
            FileLock uncovered;
            try {
                uncovered = file.getChannel().tryLock(0, 1, true);
            } catch (OverlappingFileLockException e) {
                // An in-process owner is also a cover, just like an external shell owner.
                uncovered = null;
            }
            try {
                // Keep the shared lock through the ordinary pulse so cover startup cannot
                // race a previously selected flags=0 call. A crashed guard releases its lock.
                activity.accept(displayPowerOff || uncovered == null ? NO_CHANGE_LIGHTS : 0);
            } finally {
                if (uncovered != null) {
                    uncovered.release();
                }
            }
        }
    }
}
