// SPDX-License-Identifier: GPL-3.0-or-later
package io.github.muntashirakon.adb;

import java.io.Closeable;
import java.io.IOException;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

public final class PhoneAdbGateway implements Closeable {
    @FunctionalInterface public interface Owner { void own(Closeable operation) throws IOException; }
    @FunctionalInterface public interface Connector {
        CancellableAdbConnection connect(int version, int maxData, byte[] identity, Owner owner) throws Exception;
    }
    @FunctionalInterface public interface Sender { void send(byte[] packet) throws IOException; }
    private final Connector connector;
    private final Sender sender;
    private final AdbRelayProtocol.Framer frames = new AdbRelayProtocol.Framer();
    private final CountDownLatch ready = new CountDownLatch(1);
    private volatile boolean closed;
    private Closeable operation;
    private volatile CancellableAdbConnection connection;
    private AdbRelayProtocol translation;
    private boolean hello;

    public PhoneAdbGateway(Connector connector, Sender sender) { this.connector = connector; this.sender = sender; }

    private synchronized void own(Closeable value) throws IOException {
        if (closed) { value.close(); throw new IOException("ADB gateway closed"); }
        operation = value;
    }

    public void accept(byte[] bytes) throws Exception {
        if (closed) throw new IOException("ADB gateway closed");
        frames.append(bytes, packet -> {
            if (!hello) {
                if (packet.command != AdbProtocol.A_CNXN || packet.arg0 < AdbProtocol.A_VERSION_MIN || packet.arg1 < 4096) {
                    throw new IOException("ADB gateway requires CNXN");
                }
                hello = true;
                CancellableAdbConnection session = connector.connect(packet.arg0,
                    Math.min(packet.arg1, AdbRelayProtocol.MAX_DATA), AdbRelayProtocol.identity(packet.payload, true), this::own);
                synchronized (this) {
                    if (closed) { session.close(); throw new IOException("ADB gateway closed"); }
                    operation = session;
                    session.startRelay();
                    translation = new AdbRelayProtocol(session.relayReservedIDs());
                    frames.version = session.relayVersion(); frames.maxData = session.relayMaxData();
                    connection = session;
                }
                sender.send(AdbProtocol.generateMessage(AdbProtocol.A_CNXN, frames.version, frames.maxData,
                    AdbRelayProtocol.identity(session.relayIdentity(), false)));
                ready.countDown();
            } else {
                CancellableAdbConnection session = connection;
                if (session == null || closed) throw new IOException("ADB gateway unavailable");
                byte[] translated = translation.fromHost(packet);
                if (translated != null) session.writeRelay(translated);
            }
        });
    }

    public void read() throws Exception {
        try {
            if (!ready.await(40, TimeUnit.SECONDS) || closed) throw new IOException("ADB gateway handshake incomplete");
            CancellableAdbConnection session = connection;
            while (!closed) {
                byte[] translated = translation.fromPhone(session.readRelay());
                if (translated != null) sender.send(translated);
            }
        } finally {
            close();
            CancellableAdbConnection session = connection;
            if (session != null) session.finishRelay();
        }
    }

    @Override public void close() {
        Closeable current;
        synchronized (this) {
            if (closed) return;
            closed = true; current = operation; operation = null;
        }
        if (current instanceof CancellableAdbConnection) ((CancellableAdbConnection) current).cancel();
        else if (current != null) try { current.close(); } catch (IOException ignored) { }
        ready.countDown();
    }
}
