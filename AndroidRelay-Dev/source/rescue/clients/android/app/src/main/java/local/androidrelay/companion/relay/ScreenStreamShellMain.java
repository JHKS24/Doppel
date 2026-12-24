package local.androidrelay.companion.relay;

import android.net.LocalSocket;
import android.net.LocalSocketAddress;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.CopyOnWriteArrayList;

public final class ScreenStreamShellMain {
    public static void main(String[] args) throws Exception {
        if (android.os.Process.myUid() != 2000 || (args.length != 2 && args.length != 3)
                || !args[0].matches("[0-7][0-9a-f]{7}") || !args[1].equals("--private-stdin-v2")) return;
        final boolean google = args.length == 3 && args[2].equals("google-video-v1");
        if (args.length == 3 && !google) return;
        final String target = "scrcpy_" + args[0];
        final String nonce = ScreenStreamAuthentication.readHandoff(System.in);
        final byte[] token = nonce.getBytes(StandardCharsets.US_ASCII);
        final CopyOnWriteArrayList<java.io.Closeable> resources = new CopyOnWriteArrayList<>();
        Runnable cleanup = () -> { for (java.io.Closeable item : resources) try { item.close(); } catch (Exception ignored) {} };
        Runtime.getRuntime().addShutdownHook(new Thread(cleanup));
        if (google) resources.add(ScreenCaptureShellBridge.attach(nonce));
        Thread lifetime = new Thread(() -> {
            try { while (System.in.read() != -1) {} } catch (Exception ignored) {}
            cleanup.run(); System.exit(0);
        }, "screen-stream-lifetime");
        lifetime.setDaemon(true); lifetime.start();
        ServerSocket listener = null;
        for (int port = 35556; port <= 35563; port++) {
            try { listener = new ServerSocket(port, 3, InetAddress.getByName("127.0.0.1")); break; }
            catch (java.net.BindException ignored) {}
        }
        if (listener == null) return;
        resources.add(listener);
        final long attachDeadline = System.nanoTime() + 30_000_000_000L;
        System.out.println("{\"streamPort\":" + listener.getLocalPort() + "}"); System.out.flush();
        int accepted = 0;
        try {
            while (accepted < 3) {
                long remaining = attachDeadline - System.nanoTime();
                if (remaining <= 0) break;
                listener.setSoTimeout((int) Math.max(1, (remaining + 999_999) / 1_000_000));
                Socket remote;
                try { remote = listener.accept(); }
                catch (SocketTimeoutException timeout) {
                    if (accepted == 0) throw timeout;
                    break;
                }
                boolean authenticated;
                try {
                    remote.setTcpNoDelay(true);
                    authenticated = ScreenStreamAuthentication.authenticate(remote, token, attachDeadline);
                } catch (java.io.IOException rejectedClient) { authenticated = false; }
                if (!authenticated) {
                    remote.close(); continue;
                }
                resources.add(remote);
                LocalSocket upstream = null;
                long deadline = System.nanoTime() + 15_000_000_000L;
                while (upstream == null && System.nanoTime() < deadline) {
                    LocalSocket attempt = new LocalSocket();
                    try { attempt.connect(new LocalSocketAddress(target, LocalSocketAddress.Namespace.ABSTRACT)); upstream = attempt; }
                    catch (Exception ignored) { attempt.close(); Thread.sleep(50); }
                }
                if (upstream == null) { remote.close(); resources.remove(remote); break; }
                resources.add(upstream); remote.setSoTimeout(0);
                if (google) {
                    byte[] preamble = new byte[65]; int received = 0;
                    while (received < preamble.length) {
                        int n = upstream.getInputStream().read(preamble, received, preamble.length - received);
                        if (n < 0) throw new java.io.EOFException(); received += n;
                    }
                }
                remote.getOutputStream().write(1); remote.getOutputStream().flush();
                LocalSocket local = upstream;
                Thread down = new Thread(() -> pump(local, remote, true), "screen-stream-down");
                Thread up = new Thread(() -> pump(local, remote, false), "screen-stream-up");
                down.start(); up.start(); accepted++;
                if (google) break;
            }
            listener.close();
            lifetime.join();
        } finally { cleanup.run(); }
    }

    private static void pump(LocalSocket local, Socket remote, boolean down) {
        try {
            InputStream input = down ? local.getInputStream() : remote.getInputStream();
            OutputStream output = down ? remote.getOutputStream() : local.getOutputStream();
            byte[] buffer = new byte[32768]; int count;
            while ((count = input.read(buffer)) != -1) output.write(buffer, 0, count);
        } catch (Exception ignored) {
        } finally {
            try { local.close(); } catch (Exception ignored) {}
            try { remote.close(); } catch (Exception ignored) {}
        }
    }
}
