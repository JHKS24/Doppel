package com.genymobile.scrcpy.device;

import java.io.File;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.channels.FileLock;
import java.nio.channels.OverlappingFileLockException;
import java.util.function.IntConsumer;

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
                uncovered = null;
            }
            try {
                activity.accept(displayPowerOff || uncovered == null ? NO_CHANGE_LIGHTS : 0);
            } finally {
                if (uncovered != null) {
                    uncovered.release();
                }
            }
        }
    }
}
