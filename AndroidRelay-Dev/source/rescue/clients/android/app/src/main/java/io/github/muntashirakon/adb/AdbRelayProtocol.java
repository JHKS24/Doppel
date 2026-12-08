// SPDX-License-Identifier: GPL-3.0-or-later
package io.github.muntashirakon.adb;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashSet;
import java.util.Map;
import java.util.Set;

/** Packet translation, independent of sockets and Android. Authentication is the owner's job. */
final class AdbRelayProtocol {
    static final int MAX_DATA = 1_048_576;
    private static final int MAX_STREAMS = 256;
    private final Map<Integer, Integer> hostToPhone = new HashMap<>();
    private final Map<Integer, Integer> phoneToHost = new HashMap<>();
    private final Set<Integer> reverseOpens = new HashSet<>();
    private final Set<Integer> closedHosts = new LinkedHashSet<>();
    private final int reserved;
    private int next;

    AdbRelayProtocol(int reserved) { this.reserved = reserved; this.next = reserved; }

    // The Binder proof uses conventional ACKs. Exclude delayed_ack in BOTH
    // banners so that every later stream uses the same negotiated semantics.
    static byte[] identity(byte[] payload, boolean host) throws IOException {
        if (payload == null || payload.length == 0 || payload.length > 4096) throw new IOException("Invalid ADB identity");
        String value = new String(payload, StandardCharsets.UTF_8);
        boolean terminated = value.endsWith("\0");
        if ((value.indexOf('\0') >= 0 && value.indexOf('\0') != value.length() - 1) ||
            (host && !value.startsWith("host::"))) throw new IOException("Invalid ADB identity");
        String[] properties = (terminated ? value.substring(0, value.length() - 1) : value).split(";", -1);
        for (int i = 0; i < properties.length; i++) {
            int start = properties[i].indexOf("features=");
            if (start < 0) continue;
            String prefix = properties[i].substring(0, start + 9);
            String[] features = properties[i].substring(start + 9).split(",");
            properties[i] = prefix + String.join(",", Arrays.stream(features)
                .filter(feature -> !feature.equals("delayed_ack")).toArray(String[]::new));
        }
        return (String.join(";", properties) + (terminated ? "\0" : "")).getBytes(StandardCharsets.UTF_8);
    }

    private int allocate(int host) throws IOException {
        if (host == 0 || hostToPhone.containsKey(host) || hostToPhone.size() >= MAX_STREAMS || next == Integer.MAX_VALUE) {
            throw new IOException("Invalid ADB stream allocation");
        }
        int phone = ++next;
        closedHosts.remove(host);
        hostToPhone.put(host, phone); phoneToHost.put(phone, host);
        return phone;
    }

    synchronized byte[] fromHost(AdbProtocol.Message packet) throws IOException {
        if (packet.command == AdbProtocol.A_OPEN) {
            if (packet.arg1 != 0) throw new IOException("Unexpected delayed ADB open");
            return encode(packet, allocate(packet.arg0), 0);
        }
        requireStreamCommand(packet.command);
        if (packet.command == AdbProtocol.A_CLSE && packet.arg0 == 0) {
            reverseOpens.remove(packet.arg1);
            return encode(packet, 0, packet.arg1);
        }
        Integer local = hostToPhone.get(packet.arg0);
        if (local == null && packet.command == AdbProtocol.A_OKAY && reverseOpens.remove(packet.arg1)) {
            local = allocate(packet.arg0);
        }
        if (local == null) {
            if (packet.command == AdbProtocol.A_CLSE) return null; // Response to the peer's final close.
            // ADB closes a short-lived service immediately after its final
            // WRTE. Its ACK can still be in flight across the app relay.
            if ((packet.command == AdbProtocol.A_OKAY || packet.command == AdbProtocol.A_WRTE)
                    && closedHosts.contains(packet.arg0)) return null;
            throw new IOException("Unknown ADB host stream:" + Integer.toHexString(packet.command));
        }
        return encode(packet, local, packet.arg1);
    }

    synchronized byte[] fromPhone(AdbProtocol.Message packet) throws IOException {
        if (packet.command == AdbProtocol.A_OPEN) {
            if (packet.arg0 == 0 || packet.arg1 != 0 || reverseOpens.size() >= MAX_STREAMS || !reverseOpens.add(packet.arg0)) {
                throw new IOException("Invalid reverse ADB open");
            }
            return encode(packet, packet.arg0, 0);
        }
        requireStreamCommand(packet.command);
        // The identity proof's trailing CLSE must never reach a desktop stream.
        if (packet.arg1 > 0 && packet.arg1 <= reserved) return null;
        Integer host = phoneToHost.get(packet.arg1);
        if (host == null) {
            if (packet.command == AdbProtocol.A_CLSE) return null;
            throw new IOException("Unknown ADB phone stream");
        }
        if (packet.command == AdbProtocol.A_CLSE) {
            phoneToHost.remove(packet.arg1); hostToPhone.remove(host);
            if (closedHosts.size() >= MAX_STREAMS) closedHosts.remove(closedHosts.iterator().next());
            closedHosts.add(host);
        }
        return encode(packet, packet.arg0, host);
    }

    private static void requireStreamCommand(int command) throws IOException {
        if (command != AdbProtocol.A_OKAY && command != AdbProtocol.A_WRTE && command != AdbProtocol.A_CLSE) {
            throw new IOException("Unexpected ADB relay command");
        }
    }
    private static byte[] encode(AdbProtocol.Message p, int local, int remote) {
        return AdbProtocol.generateMessage(p.command, local, remote, p.payload);
    }

    /** A relay chunk can contain partial headers, multiple packets, or a partial payload. */
    static final class Framer {
        interface Receiver { void receive(AdbProtocol.Message packet) throws Exception; }
        private final byte[] header = new byte[24];
        private int headerUsed, packetUsed;
        private byte[] packet;
        int version = AdbProtocol.A_VERSION_SKIP_CHECKSUM;
        int maxData = MAX_DATA;
        void append(byte[] data, Receiver receiver) throws Exception {
            int cursor = 0;
            while (cursor < data.length) {
                if (packet == null) {
                    int count = Math.min(24 - headerUsed, data.length - cursor);
                    System.arraycopy(data, cursor, header, headerUsed, count);
                    cursor += count; headerUsed += count;
                    if (headerUsed < 24) continue;
                    ByteBuffer words = ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN);
                    int command = words.getInt(0), length = words.getInt(12);
                    if (length < 0 || length > maxData || words.getInt(20) != (command ^ -1)) {
                        throw new IOException("Invalid ADB frame");
                    }
                    packet = Arrays.copyOf(header, 24 + length); packetUsed = 24;
                }
                int count = Math.min(packet.length - packetUsed, data.length - cursor);
                System.arraycopy(data, cursor, packet, packetUsed, count);
                cursor += count; packetUsed += count;
                if (packetUsed == packet.length) {
                    byte[] complete = packet; packet = null; headerUsed = 0; packetUsed = 0;
                    receiver.receive(AdbProtocol.Message.parse(new ByteArrayInputStream(complete), version, maxData));
                }
            }
        }
    }
}
