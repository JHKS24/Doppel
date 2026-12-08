// SPDX-License-Identifier: GPL-3.0-or-later
// Connection flow adapted from libadb-android 3.1.1 AdbConnection (Muntashir Al-Islam).
// Reuses libadb's packet codec; endpoint authentication is local PAKE/Binder identity, not web PKI.
package io.github.muntashirakon.adb;

import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.security.PrivateKey;
import java.security.cert.Certificate;
import java.security.cert.X509Certificate;

/**
 * App-specific, sequential ADB session. The app serializes all commands, so a permanent reader
 * thread and multiplexed stream queues are unnecessary. Every I/O runs inside an owned worker.
 * The instance exists before TCP connect and can be cancelled during connect, TLS, OPEN or a read.
 */
public final class CancellableAdbConnection implements Closeable {
    @FunctionalInterface public interface PayloadHandler {
        /** Return true when the command's completion marker has been received. */
        boolean onPayload(byte[] data) throws IOException;
    }
    private final Object lifecycle = new Object();
    private final CancellableSocket transport = new CancellableSocket();
    private final String host;
    private final int port;
    private final int api;
    private final KeyPair keys;
    private final String identityAuthority;
    private final int userId;
    private final boolean localTcp;
    private InputStream input;
    private OutputStream output;
    private int protocolVersion;
    private int maxData;
    private int nextStreamId;
    private byte[] peerIdentity;
    private final Object writes = new Object();
    private volatile boolean connected;
    private boolean busy;
    private boolean closed;
    private boolean disposed;

    public CancellableAdbConnection(String host, int port, PrivateKey privateKey,
            Certificate certificate, int api, String identityAuthority, int userId) {
        this(host, port, privateKey, certificate, api, identityAuthority, userId, false);
    }

    /** The existing adbd TCP listener is used only inside this phone, with its paired key. */
    public static CancellableAdbConnection forLocalTcp(int port, PrivateKey privateKey,
            Certificate certificate, int api, String identityAuthority, int userId) {
        return new CancellableAdbConnection("127.0.0.1", port, privateKey, certificate,
                api, identityAuthority, userId, true);
    }

    private CancellableAdbConnection(String host, int port, PrivateKey privateKey,
            Certificate certificate, int api, String identityAuthority, int userId, boolean localTcp) {
        if (port < 1 || port > 65535) throw new IllegalArgumentException("Invalid ADB port");
        this.host = host;
        this.port = port;
        this.keys = new KeyPair(privateKey, certificate);
        this.identityAuthority = identityAuthority;
        this.userId = userId;
        this.localTcp = localTcp;
        this.api = api;
        protocolVersion = AdbProtocol.getProtocolVersion(api);
        maxData = AdbProtocol.getMaxData(api);
    }

    public boolean isConnected() { return connected && !transport.isClosed(); }

    public void connect(long timeoutMillis) throws Exception {
        connect(timeoutMillis, AdbProtocol.getProtocolVersion(api), AdbProtocol.getMaxData(api), null);
    }

    /** Host capabilities are supplied only by the already authenticated app relay. */
    public void connect(long timeoutMillis, int hostVersion, int hostMaxData, byte[] hostIdentity) throws Exception {
        begin();
        boolean success = false;
        try {
            if (connected) throw new IOException("Already connected");
            CancellableSocket.Deadline deadline = new CancellableSocket.Deadline(timeoutMillis);
            transport.connect(host, port, deadline);
            updateStreams();
            protocolVersion = Math.min(hostVersion, AdbProtocol.getProtocolVersion(api));
            maxData = Math.min(hostMaxData, AdbProtocol.getMaxData(api));
            if (protocolVersion < AdbProtocol.A_VERSION_MIN || maxData < 4096) {
                throw new IOException("Invalid host ADB parameters");
            }
            write(hostIdentity == null ? AdbProtocol.generateConnect(api)
                : AdbProtocol.generateMessage(AdbProtocol.A_CNXN, protocolVersion, maxData, hostIdentity), deadline);
            boolean tls = false;
            AdbLocalTcpAuth localAuth = localTcp ? new AdbLocalTcpAuth(keys.getPrivateKey()) : null;
            while (true) {
                AdbProtocol.Message message = read(deadline);
                switch (message.command) {
                    case AdbProtocol.A_STLS:
                        if (tls || localTcp) throw new IOException("Unexpected TLS upgrade");
                        write(AdbProtocol.generateStls(), deadline);
                        transport.startTls(LocalAdbTls.create(keys.getPrivateKey(),
                                (X509Certificate) keys.getCertificate(), LocalAdbTls.Identity.COMMAND),
                                host, port, deadline);
                        updateStreams();
                        tls = true;
                        break;
                    case AdbProtocol.A_AUTH:
                        if (localAuth == null || tls) {
                            throw new IOException("TCP authentication is not permitted on the TLS endpoint");
                        }
                        write(localAuth.respond(message), deadline);
                        break;
                    case AdbProtocol.A_CNXN:
                        if ((!tls && (localAuth == null || !localAuth.signatureSent()))
                                || message.arg0 < AdbProtocol.A_VERSION_MIN || message.arg1 <= 0) {
                            throw new IOException("Invalid ADB connection parameters");
                        }
                        protocolVersion = Math.min(message.arg0, protocolVersion);
                        maxData = Math.min(message.arg1, maxData);
                        peerIdentity = message.payload == null ? new byte[0] : message.payload.clone();
                        transport.checkOpen();
                        deadline.remainingMillis();
                        // No application command is permitted until the OS identifies this peer
                        // as shell/root. stdout, a CNXN packet and a self-signed cert are not proof.
                        try (AdbShellIdentity.Challenge proof = AdbShellIdentity.begin(
                                identityAuthority, userId, deadline.remainingMillis())) {
                            final int[] received = {0};
                            readShellStream(proof.command(), deadline, data -> {
                                received[0] += data.length;
                                if (received[0] > 4096) throw new IOException("Oversized ADB identity response");
                                return false;
                            });
                            proof.requireAcknowledged();
                        }
                        transport.checkOpen();
                        deadline.remainingMillis();
                        connected = true;
                        success = true;
                        return;
                    default:
                        throw new IOException("Unexpected packet before ADB connection");
                }
            }
        } finally {
            if (!success) cancel();
            end();
        }
    }

    // The gateway has one reader and one serialized writer. It starts only after
    // connect() has completed paired-key authentication and the private Binder proof.
    void startRelay() throws IOException {
        begin();
        try {
            if (!isConnected()) throw new IOException("Not connected to ADB");
            transport.prepareStreaming();
        } catch (IOException error) { cancel(); end(); throw error; }
    }
    int relayVersion() { return protocolVersion; }
    int relayMaxData() { return maxData; }
    int relayReservedIDs() { return nextStreamId; }
    byte[] relayIdentity() { return peerIdentity.clone(); }
    AdbProtocol.Message readRelay() throws IOException {
        transport.checkOpen();
        AdbProtocol.Message message = AdbProtocol.Message.parse(input, protocolVersion, maxData);
        transport.checkOpen();
        return message;
    }
    void writeRelay(byte[] packet) throws IOException {
        synchronized (writes) {
            transport.checkOpen();
            output.write(packet);
            output.flush();
        }
    }
    void finishRelay() { cancel(); end(); }

    /** Reads one shell stream; late packets from a previously closed stream cannot satisfy this one. */
    public void readShell(String command, long timeoutMillis, PayloadHandler handler) throws IOException {
        readShell(command, new byte[0], timeoutMillis, handler);
    }

    /** Private stdin for a phone-owned, fixed helper. The caller owns cancellation. */
    public void readShell(String command, byte[] privateInput, long timeoutMillis, PayloadHandler handler) throws IOException {
        if (privateInput.length > 4096) throw new IOException("Helper input too large");
        readShell(command, new java.io.ByteArrayInputStream(privateInput), timeoutMillis, handler);
    }

    /** Streams a locally opened file to the fixed companion installer without a remote path. */
    public void readShell(String command, InputStream privateInput, long timeoutMillis, PayloadHandler handler) throws IOException {
        begin();
        boolean success = false;
        try {
            if (!isConnected()) throw new IOException("Not connected to ADB");
            readShellStream(command, new CancellableSocket.Deadline(timeoutMillis), handler, privateInput);
            success = true;
        } finally {
            if (!success) cancel();
            end();
        }
    }

    private void readShellStream(String command, CancellableSocket.Deadline deadline,
        PayloadHandler handler) throws IOException {
        readShellStream(command, deadline, handler, new java.io.ByteArrayInputStream(new byte[0]));
    }

    private void readShellStream(String command, CancellableSocket.Deadline deadline,
        PayloadHandler handler, InputStream privateInput) throws IOException {
        if (nextStreamId == Integer.MAX_VALUE) throw new IOException("ADB stream IDs exhausted");
        int localId = ++nextStreamId;
        int remoteId = 0;
        // Samsung still allocates a PTY for legacy shell,raw. V2 is required to
        // preserve the raw pipe and a detached helper's lifetime on this device.
        byte[] destination = ("shell,v2,raw:" + command + "\u0000").getBytes(StandardCharsets.UTF_8);
        AdbShellV2 shell = new AdbShellV2();
        if (destination.length > maxData) throw new IOException("ADB command is too large");
        write(AdbProtocol.generateMessage(AdbProtocol.A_OPEN, localId, 0, destination), deadline);
        while (true) {
            AdbProtocol.Message message = read(deadline);
            if (message.arg1 != localId) {
                // A prior command may still have a CLSE in flight when the next command opens.
                if (message.command == AdbProtocol.A_WRTE && message.arg1 > 0) {
                    write(AdbProtocol.generateClose(message.arg1, message.arg0), deadline);
                }
                continue;
            }
            if (message.command == AdbProtocol.A_OKAY) {
                if (message.arg0 <= 0 || (remoteId != 0 && remoteId != message.arg0)) {
                    throw new IOException("Invalid ADB stream acknowledgement");
                }
                remoteId = message.arg0;
                byte[] chunk = new byte[Math.min(32763, maxData - 5)];
                int count = privateInput == null ? -1 : privateInput.read(chunk);
                if (count > 0) {
                    byte[] stdin = java.nio.ByteBuffer.allocate(5 + count)
                        .order(java.nio.ByteOrder.LITTLE_ENDIAN).put((byte) 0)
                        .putInt(count).put(chunk, 0, count).array();
                    write(AdbProtocol.generateMessage(AdbProtocol.A_WRTE, localId, remoteId, stdin), deadline);
                } else privateInput = null;
            } else if (message.command == AdbProtocol.A_WRTE) {
                if (remoteId == 0 || message.arg0 != remoteId) throw new IOException("Invalid ADB stream ID");
                boolean complete = shell.append(message.payload == null ? new byte[0] : message.payload, handler::onPayload);
                write(AdbProtocol.generateReady(localId, remoteId), deadline);
                if (complete) {
                    write(AdbProtocol.generateClose(localId, remoteId), deadline);
                    return;
                }
            } else if (message.command == AdbProtocol.A_CLSE) {
                if (remoteId != 0 && message.arg0 != remoteId) throw new IOException("Invalid ADB close ID");
                if (message.arg0 != 0) write(AdbProtocol.generateClose(localId, message.arg0), deadline);
                shell.requireSuccess();
                return;
            } else {
                throw new IOException("Unexpected ADB shell packet");
            }
        }
    }

    private void updateStreams() throws IOException {
        input = transport.activeSocket().getInputStream();
        output = transport.activeSocket().getOutputStream();
    }
    private AdbProtocol.Message read(CancellableSocket.Deadline deadline) throws IOException {
        transport.prepareRead(deadline);
        AdbProtocol.Message message = AdbProtocol.Message.parse(input, protocolVersion, maxData);
        transport.checkOpen();
        deadline.remainingMillis();
        return message;
    }
    private void write(byte[] packet, CancellableSocket.Deadline deadline) throws IOException {
        transport.checkOpen();
        deadline.remainingMillis();
        output.write(packet);
        output.flush();
    }
    private void begin() throws IOException {
        synchronized (lifecycle) {
            if (closed || busy) throw new IOException("ADB session is closed or already in use");
            busy = true;
        }
    }
    private void end() {
        boolean dispose;
        synchronized (lifecycle) {
            busy = false;
            dispose = claimDisposal();
        }
        if (dispose) transport.dispose();
    }
    private boolean claimDisposal() {
        if (closed && !busy && !disposed) {
            disposed = true;
            return true;
        }
        return false;
    }
    /** Nonblocking cancellation hook: do not close a TLS wrapper or destroy credentials here. */
    public void cancel() {
        synchronized (lifecycle) { closed = true; }
        connected = false;
        transport.close();
    }
    @Override public void close() {
        cancel();
        boolean dispose;
        synchronized (lifecycle) { dispose = claimDisposal(); }
        if (dispose) transport.dispose();
    }
}
