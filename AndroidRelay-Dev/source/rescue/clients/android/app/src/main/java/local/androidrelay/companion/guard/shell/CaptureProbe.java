package local.androidrelay.companion.guard.shell;

import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.os.Bundle;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;

final class CaptureProbe {
    static final class Cancellation {
        private Process process;
        private boolean cancelled;
        synchronized void bind(Process value) {
            if (cancelled) { value.destroyForcibly(); throw new IllegalStateException("terminated"); }
            process = value;
        }
        synchronized void clear(Process value) { if (process == value) process = null; }
        synchronized void cancel() { cancelled = true; if (process != null) process.destroyForcibly(); }
        synchronized void check() { if (cancelled) throw new IllegalStateException("terminated"); }
    }
    static boolean awaitContent(Bundle geometry, boolean expected) throws Exception {
        for (int attempt = 0; attempt < 3; attempt++) {
            if (hasVisibleContent(geometry) == expected) return true;
            if (attempt < 2) Thread.sleep(40);
        }
        return false;
    }
    static boolean hasVisibleContent(Bundle geometry) throws Exception {
        return inspect(geometry, false);
    }
    static boolean awaitFullBlack(Bundle geometry) throws Exception {
        return !inspect(geometry, true);
    }
    static boolean awaitFullBlack(Bundle geometry, Cancellation cancellation) throws Exception {
        return !inspect(geometry, true, cancellation);
    }

    private static boolean inspect(Bundle geometry, boolean wholeDisplay) throws Exception {
        return inspect(geometry, wholeDisplay, new Cancellation());
    }
    private static boolean inspect(Bundle geometry, boolean wholeDisplay, Cancellation cancellation) throws Exception {
        cancellation.check();
        Process process = new ProcessBuilder("/system/bin/screencap", "-p").start();
        cancellation.bind(process);
        ScheduledExecutorService timeout = Executors.newSingleThreadScheduledExecutor();
        timeout.schedule(process::destroyForcibly, 4, TimeUnit.SECONDS);
        Bitmap image = null;
        try (InputStream input = process.getInputStream(); ByteArrayOutputStream bytes = new ByteArrayOutputStream()) {
            byte[] block = new byte[32768]; int n;
            while ((n = input.read(block)) >= 0) {
                cancellation.check();
                if (bytes.size() + n > 32 * 1024 * 1024) throw new IllegalStateException("probe_too_large");
                bytes.write(block, 0, n);
            }
            cancellation.check();
            if (!process.waitFor(500, TimeUnit.MILLISECONDS) || process.exitValue() != 0) throw new IllegalStateException("probe_failed");
            byte[] png = bytes.toByteArray();
            BitmapFactory.Options options = new BitmapFactory.Options(); options.inJustDecodeBounds = true;
            BitmapFactory.decodeByteArray(png, 0, png.length, options);
            if (options.outWidth != geometry.getInt("width") || options.outHeight != geometry.getInt("height")) throw new IllegalStateException("display_changed");
            options.inJustDecodeBounds = false;
            image = BitmapFactory.decodeByteArray(png, 0, png.length, options);
            if (image == null) throw new IllegalStateException("probe_failed");
            int width = image.getWidth(), height = image.getHeight();
            Bitmap captured = image;
            return inspectPixels(width, height, wholeDisplay,
                (y, row) -> captured.getPixels(row, 0, width, 0, y, width, 1));
        } finally { if (image != null) image.recycle(); process.destroyForcibly(); cancellation.clear(process); timeout.shutdownNow(); }
    }

    interface PixelRows { void read(int y, int[] row); }

    static boolean inspectPixels(int width, int height, boolean wholeDisplay, PixelRows pixels) {
        int[] row = new int[width];
        if (wholeDisplay) {
            for (int y = 0; y < height; y += 2) {
                pixels.read(y, row);
                for (int x = 0; x < width; x += 2) {
                    int pixel = row[x];
                    if (Math.max((pixel >> 16) & 255, Math.max((pixel >> 8) & 255, pixel & 255)) > 24) return true;
                }
            }
            return false;
        }
        int tested = 0, visible = 0;
        for (int y = height / 5; y < height * 9 / 10; y += Math.max(1, height / 100)) {
            pixels.read(y, row);
            for (int x = width / 10; x < width * 9 / 10; x += Math.max(1, width / 100)) {
                int pixel = row[x];
                tested++;
                if (Math.max((pixel >> 16) & 255, Math.max((pixel >> 8) & 255, pixel & 255)) > 48) visible++;
            }
        }
        return tested >= 64 && visible * 100 >= tested;
    }
}
