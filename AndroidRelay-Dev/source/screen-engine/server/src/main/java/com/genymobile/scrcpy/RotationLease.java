package com.genymobile.scrcpy;

import com.genymobile.scrcpy.device.Device;
import com.genymobile.scrcpy.device.RotationOverride;
import com.genymobile.scrcpy.util.Ln;
import com.genymobile.scrcpy.util.Command;
import com.genymobile.scrcpy.util.Settings;
import com.genymobile.scrcpy.wrappers.ContentProvider;
import com.genymobile.scrcpy.wrappers.ServiceManager;
import com.genymobile.scrcpy.wrappers.WindowManager;

import android.os.Looper;
import android.system.Os;

import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.RandomAccessFile;
import java.nio.channels.FileLock;

/** Separate cleanup process: pipe EOF also restores rotation after server SIGKILL.
 * The per-display OS lock serializes predecessor restore and successor freeze.
 * No display policy changes occur before an explicit rotate command.
 */
public final class RotationLease {
    private static Process process;
    private static DataInputStream replies;
    private static DataOutputStream commands;
    private static int ownerDisplay;
    private static android.os.ParcelFileDescriptor serverJar;
    private static final RotationSetup setup = new RotationSetup(android.os.SystemClock::uptimeMillis, RotationLease::connect);

    private RotationLease() {
    }

    public static synchronized void start(int displayId) {
        if (serverJar != null) return;
        ownerDisplay = displayId;
        try {
            // CleanUp unlinks the path. Keep the original inode available for lazy setup/retry.
            serverJar = android.os.ParcelFileDescriptor.open(new java.io.File(Server.SERVER_PATH), android.os.ParcelFileDescriptor.MODE_READ_ONLY);
        } catch (IOException e) { Ln.e("Could not retain rotation cleanup code", e); }
    }

    private static boolean connect() {
        if (serverJar == null) return false;
        int displayId = ownerDisplay;
        try {
            ProcessBuilder builder = new ProcessBuilder("app_process", "/", RotationLease.class.getName(), String.valueOf(displayId));
            builder.environment().put("CLASSPATH", "/proc/" + android.os.Process.myPid() + "/fd/" + serverJar.getFd());
            process = builder.start();
            // ProcessBuilder.Redirect is not available on all supported Android
            // releases. Drain stderr so a child diagnostic cannot fill its pipe.
            InputStream errors = process.getErrorStream();
            Thread drain = new Thread(() -> {
                try {
                    byte[] bytes = new byte[1024];
                    while (errors.read(bytes) != -1) {
                        // No screen/user content is returned over this channel.
                    }
                } catch (IOException e) {
                    // Child exit closes the pipe.
                }
            }, "rotation-cleanup-errors");
            drain.setDaemon(true);
            drain.start();
            replies = new DataInputStream(process.getInputStream());
            commands = new DataOutputStream(process.getOutputStream());
            ownerDisplay = displayId;
            if (!awaitReply()) {
                throw new IOException("rotation cleanup unavailable");
            }
            return true;
        } catch (IOException e) {
            closeProcess();
            Ln.e("Could not prepare rotation cleanup", e);
            return false;
        }
    }

    public static synchronized void rotate(int displayId) {
        if (displayId < 0 || (ownerDisplay >= 0 && displayId != ownerDisplay) || !setup.ensure()) {
            Ln.w("Rotation cleanup is unavailable for this display");
            return;
        }
        try {
            ownerDisplay = displayId; // new virtual displays get their ID after startup
            commands.writeInt(displayId);
            commands.flush();
            if (!awaitReply()) {
                throw new IOException("rotation request rejected");
            }
        } catch (IOException e) {
            closeProcess(); setup.failed();
            Ln.e("Could not rotate display", e);
        }
    }

    public static synchronized void close() {
        closeProcess(); setup.failed();
        if (serverJar != null) {
            try { serverJar.close(); } catch (IOException e) { Ln.e("Could not close retained rotation code", e); }
            serverJar = null;
        }
    }

    private static void closeProcess() {
        if (commands != null) {
            try {
                commands.close();
            } catch (IOException e) {
                // EOF/closed pipe is the cleanup signal.
            }
        }
        commands = null;
        replies = null;
        process = null;
    }

    private static boolean awaitReply() throws IOException {
        long deadline = System.nanoTime() + 5_000_000_000L;
        while (System.nanoTime() < deadline) {
            if (replies.available() > 0) {
                return replies.read() == 1;
            }
            try {
                process.exitValue();
                return false;
            } catch (IllegalThreadStateException e) {
                // Still alive; never let a stuck binder call block control forever.
            }
            try {
                Thread.sleep(10);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                throw new IOException("rotation cleanup interrupted", e);
            }
        }
        return false;
    }

    @SuppressWarnings("deprecation")
    public static void main(String... args) throws Exception {
        try {
            runOwner(args);
        } finally {
            // Android binder/SDK threads can otherwise retain the lock process.
            System.exit(0);
        }
    }

    @SuppressWarnings("deprecation")
    private static void runOwner(String... args) throws Exception {
        Os.setsid();
        Looper.prepareMainLooper();
        Ln.initLogLevel(Ln.Level.ERROR); // stdout is the binary reply channel
        Workarounds.apply();
        WindowManager wm = ServiceManager.getWindowManager();
        DataOutputStream out = new DataOutputStream(System.out);
        DataInputStream input = new DataInputStream(System.in);
        out.write(1);
        out.flush(); // classpath loaded before normal CleanUp unlinks the server
        final int displayId;
        try {
            displayId = input.readInt();
        } catch (EOFException e) {
            return; // no explicit button, therefore no display lease or policy writes
        }
        if (displayId < 0) {
            return;
        }
        final int userId = ServiceManager.getActivityManager().getCurrentUserIdStrict();
        RotationOverride policy = new RotationOverride(new RotationOverride.Display() {
            @Override
            public int currentUserId() { return ServiceManager.getActivityManager().getCurrentUserIdStrict(); }
            @Override
            public boolean frozen() {
                return displayId == 0 ? readSetting("accelerometer_rotation") == 0 : displayPolicy().startsWith("lock ");
            }
            @Override
            public int userRotation() {
                if (displayId == 0) {
                    return readSetting("user_rotation");
                }
                String value = displayPolicy();
                return value.startsWith("lock ") ? Integer.parseInt(value.substring(5)) : 0;
            }
            @Override
            public int renderedRotation() { return Device.getCurrentRotation(displayId); }
            @Override
            public void freeze(int rotation) {
                if (displayId == 0) {
                    writeSettings(true, rotation);
                } else {
                    wm.freezeRotation(displayId, rotation);
                }
            }
            @Override
            public void thaw() { wm.thawRotation(displayId); }
            @Override
            public void restore(boolean frozen, int rotation) {
                if (displayId == 0) {
                    // Read/write the requested policy, not asynchronous rendered
                    // orientation or the WindowManager observer's cached mode.
                    writeSettings(frozen, rotation);
                } else if (frozen) {
                    wm.freezeRotation(displayId, rotation);
                } else {
                    wm.thawRotation(displayId);
                }
            }
            private void writeSettings(boolean frozen, int rotation) {
                try (ContentProvider settings = ServiceManager.getActivityManager().createSettingsProvider()) {
                    // Concrete owner ID: a user switch between validation and
                    // write cannot redirect either field to the new user.
                    settings.putValue(Settings.TABLE_SYSTEM, "user_rotation", String.valueOf(rotation), userId);
                    settings.putValue(Settings.TABLE_SYSTEM, "accelerometer_rotation", frozen ? "0" : "1", userId);
                } catch (Exception e) {
                    throw new IllegalStateException("rotation_policy_write_failed", e);
                }
            }
            private int readSetting(String key) {
                try (ContentProvider settings = ServiceManager.getActivityManager().createSettingsProvider()) {
                    String value = settings.getValue(Settings.TABLE_SYSTEM, key, userId);
                    if (value == null) {
                        return 0; // platform defaults when no user value was stored
                    }
                    int parsed = Integer.parseInt(value);
                    if (parsed < 0 || parsed > ("user_rotation".equals(key) ? 3 : 1)) {
                        throw new IllegalStateException("rotation_policy_invalid");
                    }
                    return parsed;
                } catch (Exception e) {
                    throw new IllegalStateException("rotation_policy_unavailable", e);
                }
            }
            private String displayPolicy() {
                try {
                    String value = Command.execReadLine("wm", "user-rotation", "-d", String.valueOf(displayId));
                    if (!"free".equals(value) && (value == null || !value.matches("lock [0-3]"))) {
                        throw new IllegalStateException("rotation_policy_invalid");
                    }
                    return value;
                } catch (Exception e) {
                    throw new IllegalStateException("rotation_policy_unavailable", e);
                }
            }
        }, userId);
        // Lock is acquired only after the first button: untouched streams don't
        // block other viewers, and never modify the OS auto-rotation setting.
        try (RandomAccessFile owner = new RandomAccessFile("/data/local/tmp/androidrelay-rotation-" + displayId + ".lock", "rw")) {
            FileLock lease = null;
            try {
                while (true) {
                    if (lease == null) {
                        long deadline = System.nanoTime() + 2_000_000_000L;
                        while ((lease = owner.getChannel().tryLock()) == null && System.nanoTime() < deadline) {
                            Thread.sleep(20);
                        }
                        if (lease == null) {
                            out.write(0); out.flush(); break;
                        }
                    }
                    policy.rotate();
                    out.write(1); out.flush();
                    try {
                        if (input.readInt() != displayId) {
                            break;
                        }
                    } catch (EOFException e) {
                        break;
                    }
                }
            } finally {
                try {
                    policy.close();
                } finally {
                    if (lease != null) {
                        lease.release();
                    }
                }
            }
        }
    }
}
