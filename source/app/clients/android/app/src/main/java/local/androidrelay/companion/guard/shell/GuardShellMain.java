package local.androidrelay.companion.guard.shell;

import android.annotation.TargetApi;
import android.content.AttributionSource;
import android.database.Cursor;
import android.net.Uri;
import android.os.Binder;
import android.os.Build;
import android.os.Bundle;
import android.os.IBinder;
import android.os.Looper;
import android.os.SystemClock;
import android.view.SurfaceControl;
import local.androidrelay.companion.RelayIdentity;
import org.json.JSONObject;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.util.UUID;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;

public final class GuardShellMain {
    static String providerAuthority() { return RelayIdentity.guardAuthority; }
    interface DeathRestoration { void restore(String session) throws Exception; }
    static boolean restoreAfterShellExit(String[] args, int uid, DeathRestoration restore) throws Exception {
        if (args.length != 2 || !"--restore-double-tap".equals(args[1])) return false;
        if (uid != 2000 || !GuardDoubleTapJournal.validSession(args[0])) throw new SecurityException("unauthorized");
        restore.restore(args[0]);
        return true;
    }
    private static final long LEASE_MS = 6000;
    private static volatile SurfaceFlagAdapter layer;
    private static volatile GuardPanelPower panel;
    private static volatile GuardDoubleTapController doubleTap;
    private static volatile GuardPhysicalInput physicalInput;
    private static volatile GuardCommandReader commands;
    private static final java.util.concurrent.atomic.AtomicReference<String> terminationReason = new java.util.concurrent.atomic.AtomicReference<>();
    private static final CaptureProbe.Cancellation captureCancellation = new CaptureProbe.Cancellation();
    private static final Object receiptLock = new Object();
    @SuppressWarnings("deprecation") public static void main(String[] args) {
        try {
            if (restoreAfterShellExit(args, android.os.Process.myUid(), session -> {
                hardExitAfter(1500);
                if (Looper.myLooper() == null) Looper.prepareMainLooper();
                GuardDoubleTapSettings.restoreAfterDeath(session);
            })) {
                android.util.Log.i("ScreenGuard", "double_tap_death_restore=complete");
                return;
            }
        } catch (Exception ignored) {
            android.util.Log.w("ScreenGuard", "double_tap_death_restore=pending");
            return;
        }
        if ((args.length != 1 && args.length != 2) || !validUUID(args[0]) ||
            (args.length == 2 && !"--physical-root".equals(args[1])) || android.os.Process.myUid() != 2000) {
            result("error", "unauthorized"); return;
        }
        if (Build.VERSION.SDK_INT < 31) { result("error", "sdk_unsupported"); return; }
        String session = args[0];
        boolean physicalRootProbe = args.length == 2;
        ScheduledExecutorService watchdog = Executors.newScheduledThreadPool(2);
        String stage = "provider_context";
        Runtime.getRuntime().addShutdownHook(new Thread(() -> {
            hardExitAfter(1500);
            detach();
        }, "guard-detach"));
        ShellProvider provider = null;
        GuardWindowMetadata metadata = null;
        try {
            if (Looper.myLooper() == null) Looper.prepareMainLooper();
            if (GuardDoubleTapSettings.supported(Build.MANUFACTURER)) {
                stage = "double_tap";
                doubleTap = new GuardDoubleTapController(changed -> GuardDoubleTapSettings.open(session, changed));
                watchdog.scheduleWithFixedDelay(() -> {
                    if (doubleTap.unsafe()) requestTermination(doubleTap.releaseReason());
                }, 500, 500, TimeUnit.MILLISECONDS);
                doubleTap.prepare();
                checkRunning();
            }
            stage = "provider_acquire";
            provider = ShellProvider.acquire(providerAuthority());
            try {
                metadata = new GuardWindowMetadata(provider, session);
                metadata.onSecurityWindow(() -> requestTermination("system_interruption"));
            } catch (Exception ignored) { }
            stage = "panel_power";
            try {
                panel = new GuardPanelPower(provider, session,
                    () -> commands != null && !commands.expired() && terminationReason.get() == null,
                    GuardShellMain::requestTermination);
            } catch (Exception ignored) { }
            if (physicalRootProbe && panel == null) throw new IllegalStateException("panel_unavailable");
            checkRunning();
            if (physicalRootProbe) {
                stage = "physical_input";
                physicalInput = GuardPhysicalInput.acquire(provider, session);
            }
            final GuardWindowMetadata watchedWindows = metadata;
            watchdog.scheduleWithFixedDelay(() -> {
                GuardCommandReader reader = commands;
                if (reader != null && reader.expired()) { requestTermination("heartbeat_lost"); return; }
                GuardPanelPower panelLease = panel;
                if (panelLease != null && checkPanelProgress(panelLease::progressExpired, GuardShellMain::requestTermination)) return;
                GuardPhysicalInput inputLease = physicalInput;
                if (inputLease != null && !inputLease.pulse()) {
                    requestTermination("input_incompatible"); return;
                }
            }, 500, 500, TimeUnit.MILLISECONDS);
            stage = "surface_call";
            Bundle geometry = checked(provider.call("surface", session, null));
            stage = "surface_bundle";
            SurfaceControl surface = geometry.getParcelable("surface");
            if (surface == null) throw new IllegalStateException("surface_unavailable");
            stage = "surface_flags";
            final SurfaceFlagAdapter ownedLayer = new SurfaceFlagAdapter(surface);
            layer = ownedLayer;
            commands = new GuardCommandReader(new BufferedReader(new InputStreamReader(System.in, StandardCharsets.US_ASCII)),
                () -> requestTermination("desktop_stop"));
            commands.renew(30000);
            if (terminationReason.get() != null) { commands.close(); throw new IllegalStateException("terminated"); }
            checkRunning();
            ownedLayer.exclude(false);
            stage = "verification";
            final ShellProvider guardProvider = provider;
            GuardCoverVerification.run(physicalRootProbe, new GuardCoverVerification.Operations() {
                public void suppressDoubleTap() throws Exception {
                    if (doubleTap != null) doubleTap.cover();
                    checkRunning();
                }
                public void cover() throws Exception {
                    if (!"verifying".equals(response(guardProvider.call("cover", session, null)).optString("phase")))
                        throw new IllegalStateException("cover_failed");
                }
                public void promote() throws Exception { ownedLayer.promoteToDisplayRoot(); }
                public boolean black() throws Exception { return CaptureProbe.awaitFullBlack(geometry, captureCancellation); }
                public void checkRunning() { GuardShellMain.checkRunning(); }
                public void exclude() throws Exception { ownedLayer.exclude(true); }
                public void activate() throws Exception {
                    checkRunning();
                    if (panel != null) panel.start();
                    JSONObject active = response(guardProvider.call("arm", session, null));
                    if (!"active".equals(active.optString("phase"))) throw new IllegalStateException("arm_failed");
                    if (panel != null) response(guardProvider.call("panelActive", session, null));
                    checkRunning();
                }
            });
            commands.activated();
            checkRunning();
            commands.renew(LEASE_MS);
            result("active", "protected");
            long sequence = 0;
            String line;
            while ((line = commands.read()) != null) {
                if (line.equals("STOP")) break;
                checkRunning();
                sequence = GuardWire.pulse(line, sequence);
                Bundle extras = new Bundle(); extras.putLong("sequence", sequence);
                JSONObject state = response(provider.call("pulse", session, extras));
                if (!"active".equals(state.optString("phase"))) break;
                commands.renew(LEASE_MS);
                result("active", "protected");
            }
        } catch (Throwable error) {
            if (terminationReason.get() == null) result("error", stage + "_unavailable");
        } finally {
            if (commands != null) commands.close();
            hardExitAfter(1500);
            boolean settingRestored = detach();
            if (metadata != null) metadata.close();
            boolean confirmed = false;
            String releaseReason = terminationReason.get() == null ? "restored" : terminationReason.get();
            if (provider != null) {
                try {
                    JSONObject stopped = response(provider.call("stop", session, null));
                    confirmed = "released".equals(stopped.optString("phase"));
                    String reason = stopped.optString("reason");
                    if (confirmed) releaseReason = GuardReleaseReceipt.reportedReason(releaseReason, reason, terminationReason.get() != null);
                    if (confirmed && stopped.has("allowed") && stopped.has("phonePermissionGranted")
                        && stopped.has("keyguardShowing") && stopped.has("callActive")) {
                        releaseReason = GuardReleaseReceipt.reason(releaseReason, stopped.getBoolean("allowed"),
                            stopped.getBoolean("phonePermissionGranted"), stopped.getBoolean("keyguardShowing"),
                            stopped.getBoolean("callActive"));
                    }
                }
                catch (Exception ignored) { }
                try { provider.close(); } catch (Exception ignored) { }
            }
            watchdog.shutdownNow();
            result(confirmed && settingRestored ? "released" : "restore_pending",
                !settingRestored ? "system_interruption" : confirmed ? releaseReason : "awaiting_device_timeout");
        }
    }
    private static void requestTermination(String reason) {
        if (!terminationReason.compareAndSet(null, reason)) return;
        captureCancellation.cancel();
        finishTermination(() -> hardExitAfter(1500), () -> result("restore_pending", reason), () -> {
            GuardCommandReader reader = commands;
            if (reader != null) reader.close();
        }, GuardShellMain::detach);
    }
    static boolean checkPanelProgress(java.util.function.BooleanSupplier expired, java.util.function.Consumer<String> terminate) {
        if (!expired.getAsBoolean()) return false;
        terminate.accept("panel_interrupted");
        return true;
    }
    static void finishTermination(Runnable deadline, Runnable report, Runnable wakeReader, Runnable detach) {
        deadline.run();
        report.run();
        wakeReader.run();
        detach.run();
    }
    private static void checkRunning() {
        if (doubleTap != null && doubleTap.unsafe()) requestTermination(doubleTap.releaseReason());
        if (terminationReason.get() != null) throw new IllegalStateException("terminated");
    }
    private static void hardExitAfter(long milliseconds) {
        Thread exit = new Thread(() -> {
            long deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(milliseconds);
            while (System.nanoTime() < deadline) {
                java.util.concurrent.locks.LockSupport.parkNanos(deadline - System.nanoTime());
            }
            Runtime.getRuntime().halt(0);
        }, "guard-final-deadline");
        exit.setDaemon(true); exit.start();
    }
    private static Bundle checked(Bundle result) {
        if (result == null || result.containsKey("error")) throw new IllegalStateException("guard_unavailable"); return result;
    }
    private static JSONObject response(Bundle result) throws Exception { return new JSONObject(checked(result).getString("response", "{}")); }
    private static boolean detach() {
        if (doubleTap != null) doubleTap.beginRestore();
        return finishGuardCleanup(() -> doubleTap == null || doubleTap.restore(), GuardShellMain::detachPanel);
    }
    static boolean finishGuardCleanup(java.util.function.BooleanSupplier restoreSetting, Runnable detachPanel) {
        detachPanel.run();
        return restoreSetting.getAsBoolean();
    }
    private static synchronized void detachPanel() {
        GuardPhysicalInput input = physicalInput; physicalInput = null;
        if (input != null) input.close();
        SurfaceFlagAdapter value = layer; layer = null;
        if (value != null) value.detach();
        GuardPanelPower power = panel;
        if (power != null) finishPanelCleanup(power::close, () -> panel = null);
    }
    static void finishPanelCleanup(Runnable close, Runnable forget) {
        try { close.run(); }
        finally { forget.run(); }
    }
    private static boolean validUUID(String text) { try { return UUID.fromString(text).toString().equalsIgnoreCase(text); } catch (Exception e) { return false; } }
    private static void result(String phase, String reason) {
        synchronized (receiptLock) {
            if (terminationReason.get() != null && !"restore_pending".equals(phase) && !"released".equals(phase)) return;
            System.out.println("{\"version\":1,\"phase\":\"" + phase + "\",\"reason\":\"" + reason + "\"}"); System.out.flush();
        }
    }

    @TargetApi(31)
    static final class ShellProvider implements AutoCloseable {
        private final String authority;
        private final int userId;
        private final IBinder token;
        private final Object activityManager;
        private final Object provider;
        private final Method call;
        private final Method remove;
        private final AttributionSource attribution;

        private ShellProvider(String authority, int userId, IBinder token, Object activityManager,
                              Object provider, Method call, Method remove) {
            this.authority = authority;
            this.userId = userId;
            this.token = token;
            this.activityManager = activityManager;
            this.provider = provider;
            this.call = call;
            this.remove = remove;
            AttributionSource.Builder builder = new AttributionSource.Builder(android.os.Process.myUid())
                    .setPackageName("com.android.shell");
            if (Build.VERSION.SDK_INT >= 34) builder.setPid(android.os.Process.myPid());
            this.attribution = builder.build();
        }

        static ShellProvider acquire(String authority) throws Exception { return acquire(authority, false); }
        static ShellProvider acquireIfPresent(String authority) throws Exception { return acquire(authority, true); }
        private static ShellProvider acquire(String authority, boolean optional) throws Exception {
            if (authority == null) throw new IllegalStateException("provider_unavailable");
            Class<?> activityManagerClass = Class.forName("android.app.ActivityManager");
            Class<?> activityManagerInterface = Class.forName("android.app.IActivityManager");
            Class<?> providerInterface = Class.forName("android.content.IContentProvider");

            Method getService = activityManagerClass.getDeclaredMethod("getService");
            Object activityManager = getService.invoke(null);
            IBinder token = new Binder();
            int userId = 0;
            Method acquire = activityManagerInterface.getMethod(
                    "getContentProviderExternal", String.class, int.class, IBinder.class, String.class);
            Object holder = acquire.invoke(activityManager, authority, userId, token, "*androidrelay*");
            if (holder == null) {
                if (optional) return null;
                throw new IllegalStateException("provider_unavailable");
            }
            Field providerField = holder.getClass().getField("provider");
            Object provider = providerField.get(holder);
            if (provider == null) throw new IllegalStateException("provider_unavailable");

            Method call = providerInterface.getMethod("call", AttributionSource.class, String.class,
                    String.class, String.class, Bundle.class);
            Method remove = activityManagerInterface.getMethod(
                    "removeContentProviderExternalAsUser", String.class, IBinder.class, int.class);
            return new ShellProvider(authority, userId, token, activityManager, provider, call, remove);
        }

        Bundle call(String method, String arg, Bundle extras) throws Exception {
            return (Bundle) call.invoke(provider, attribution, authority, method, arg, extras);
        }

        Cursor query(Uri uri, String[] projection) throws Exception {
            Method query = Class.forName("android.content.IContentProvider").getMethod("query", AttributionSource.class,
                Uri.class, String[].class, Bundle.class, Class.forName("android.os.ICancellationSignal"));
            return (Cursor) query.invoke(provider, attribution, uri, projection, null, null);
        }

        @Override public void close() throws Exception {
            remove.invoke(activityManager, authority, token, userId);
        }
    }
}
