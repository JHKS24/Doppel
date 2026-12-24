package local.androidrelay.companion.guard.shell;

import java.io.DataInputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.Collections;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import local.androidrelay.companion.relay.GatewayLoopback;
import org.json.JSONObject;

public final class GuardGatewayShellMain {
    public static void main(String[] args) throws Exception {
        if (android.os.Process.myUid() != 2000 || args.length != 0) throw new SecurityException();
        DataInputStream input = new DataInputStream(System.in);
        int size = input.readInt();
        if (size < 1 || size > 1024) throw new IllegalArgumentException();
        byte[] bytes = new byte[size]; input.readFully(bytes);
        JSONObject config = new JSONObject(new String(bytes, StandardCharsets.UTF_8));
        String session = config.getString("session");
        if (!java.util.UUID.fromString(session).toString().equals(session)) throw new IllegalArgumentException();
        if (config.has("action")) {
            GuardReleaseShellMain.main(new String[] {session, config.getString("action")});
            return;
        }
        String secret = config.getString("gatewayToken");
        if (!secret.matches("[0-9a-f]{64}")) throw new IllegalArgumentException();
        byte[] token = new byte[32];
        for (int i = 0; i < token.length; i++) token[i] = (byte) Integer.parseInt(secret.substring(i * 2, i * 2 + 2), 16);
        CompletableFuture<Socket> accepted = new CompletableFuture<>();
        CountDownLatch finished = new CountDownLatch(1);
        try (GatewayLoopback bridge = new GatewayLoopback(token, Collections.singleton(0), (socket, lane) -> {
            socket.getOutputStream().write(1); socket.getOutputStream().flush();
            accepted.complete(socket);
            finished.await();
        })) {
            Thread lifetime = new Thread(() -> {
                try { while (input.read() != -1) {} } catch (IOException ignored) { }
                accepted.completeExceptionally(new IOException("closed"));
                try { bridge.close(); } catch (IOException ignored) { }
            }, "gateway-guard-owner");
            lifetime.setDaemon(true); lifetime.start();
            System.out.println("{\"gatewayPort\":" + bridge.port() + "}"); System.out.flush();
            try (Socket socket = accepted.get(8, TimeUnit.SECONDS)) {
                System.setIn(socket.getInputStream());
                System.setOut(new PrintStream(socket.getOutputStream(), true, "UTF-8"));
                GuardShellMain.main(config.getBoolean("physicalRoot")
                    ? new String[] {session, "--physical-root"} : new String[] {session});
            } finally { finished.countDown(); }
        }
    }
}
