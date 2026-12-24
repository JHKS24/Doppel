package local.androidrelay.companion.relay;

import java.io.Closeable;
import java.io.DataInputStream;
import java.io.IOException;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.security.MessageDigest;
import java.util.Set;
import java.util.HashSet;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.Semaphore;

public final class GatewayLoopback implements Closeable {
    public interface Handler { void run(Socket socket, int lane) throws Exception; }
    private final ServerSocket listener;
    private final byte[] token;
    private final Set<Integer> allowed;
    private final Set<Integer> admitted = new HashSet<>();
    private final CopyOnWriteArrayList<Socket> sockets = new CopyOnWriteArrayList<>();
    private final AtomicBoolean closed = new AtomicBoolean();
    private final Semaphore clients = new Semaphore(8);

    public GatewayLoopback(byte[] token, Set<Integer> allowed, Handler handler) throws IOException {
        if (token.length != 32) throw new IllegalArgumentException("invalid");
        this.token = token.clone(); this.allowed = new HashSet<>(allowed);
        listener = new ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"));
        Thread accept = new Thread(() -> {
            while (!closed.get()) {
                try {
                    Socket socket = listener.accept();
                    if (!clients.tryAcquire()) { socket.close(); continue; }
                    sockets.add(socket);
                    if (closed.get()) { socket.close(); sockets.remove(socket); clients.release(); break; }
                    Thread worker = new Thread(() -> {
                        int admittedLane = -1;
                        try (Socket owned = socket) {
                            owned.setTcpNoDelay(true); owned.setSoTimeout(2000);
                            DataInputStream input = new DataInputStream(owned.getInputStream());
                            byte[] supplied = new byte[32]; input.readFully(supplied);
                            int lane = input.readUnsignedByte();
                            if (!MessageDigest.isEqual(this.token, supplied) || !this.allowed.contains(lane)) return;
                            synchronized (admitted) { if (!admitted.add(lane)) return; }
                            admittedLane = lane;
                            owned.setSoTimeout(0);
                            handler.run(owned, lane);
                        } catch (Exception ignored) {
                        } finally {
                            if (admittedLane == 3) synchronized (admitted) { admitted.remove(3); }
                            sockets.remove(socket); clients.release();
                        }
                    }, "gateway-loopback-lane");
                    worker.setDaemon(true); worker.start();
                } catch (IOException ignored) { if (!closed.get()) closeQuietly(); }
            }
        }, "gateway-loopback-accept");
        accept.setDaemon(true); accept.start();
    }
    public int port() { return listener.getLocalPort(); }
    private void closeQuietly() { try { close(); } catch (IOException ignored) {} }
    @Override public void close() throws IOException {
        if (!closed.compareAndSet(false, true)) return;
        try { listener.close(); } finally {
            for (Socket socket : sockets) try { socket.close(); } catch (IOException ignored) {}
            sockets.clear();
        }
    }
}
