package local.androidrelay.companion.guard.shell;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

final class GuardReleasePower {
    private static final Pattern STATE = Pattern.compile("\\bstate (OFF|ON|DOZE|DOZE_SUSPEND)\\b");

    static boolean mayAffectWholeDisplay(String otherPhase) {
        return otherPhase == null || "idle".equals(otherPhase) || "released".equals(otherPhase);
    }

    static boolean sleep(String[] inputCommand, String[] displayCommand) throws Exception {
        return sleep(inputCommand, displayCommand, 2_000);
    }

    static boolean sleep(String[] inputCommand, String[] displayCommand, long commandTimeoutMs) throws Exception {
        long deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(commandTimeoutMs);
        if (run(inputCommand, remaining(deadline)) == null) return false;
        while (remaining(deadline) > 0) {
            String display = run(displayCommand, remaining(deadline));
            if (display == null) return false;
            if (displayZeroIsOff(display)) return true;
            long pause = Math.min(50, remaining(deadline));
            if (pause > 0) Thread.sleep(pause);
        }
        return false;
    }

    private static boolean displayZeroIsOff(String text) {
        String found = null;
        for (String line : text.split("\\r?\\n")) {
            if (!line.trim().startsWith("Display id 0:")) continue;
            if (found != null) return false;
            Matcher match = STATE.matcher(line);
            if (!match.find()) return false;
            found = match.group(1);
            if (match.find()) return false;
        }
        return "OFF".equals(found) || "DOZE".equals(found) || "DOZE_SUSPEND".equals(found);
    }

    private static long remaining(long deadline) {
        return Math.max(0, TimeUnit.NANOSECONDS.toMillis(deadline - System.nanoTime()));
    }

    private static String run(String[] command, long timeoutMs) throws Exception {
        if (timeoutMs <= 0) return null;
        Process process = new ProcessBuilder(command).redirectErrorStream(true).start();
        ScheduledExecutorService deadline = Executors.newSingleThreadScheduledExecutor();
        AtomicBoolean expired = new AtomicBoolean();
        deadline.schedule(() -> { expired.set(true); process.destroyForcibly(); }, timeoutMs, TimeUnit.MILLISECONDS);
        try (InputStream input = process.getInputStream(); ByteArrayOutputStream bytes = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[4_096];
            int count;
            while ((count = input.read(buffer)) >= 0) {
                if (bytes.size() + count > 65_536) return null;
                bytes.write(buffer, 0, count);
            }
            if (!process.waitFor(100, TimeUnit.MILLISECONDS) || expired.get() || process.exitValue() != 0) return null;
            return new String(bytes.toByteArray(), StandardCharsets.UTF_8);
        } catch (java.io.IOException failure) {
            if (expired.get()) return null;
            throw failure;
        } finally {
            process.destroyForcibly();
            deadline.shutdownNow();
        }
    }
}
