package com.genymobile.scrcpy.control;

import com.genymobile.scrcpy.model.Point;
import com.genymobile.scrcpy.util.Ln;

import android.os.SystemClock;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.view.InputDevice;

import java.io.FileDescriptor;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;

class OneHandTouchDevice {
    private FileDescriptor fd;
    private Thread registering;
    private final ArrayDeque<byte[]> pending = new ArrayDeque<>();
    private int gestureStart;

    synchronized void open() throws IOException {
        gestureStart = pending.size();
        if (fd != null) { return; }
        String name = "Android Relay Remote Touch " + Os.getpid();
        try {
            fd = Os.open("/dev/uhid", OsConstants.O_RDWR | OsConstants.O_CLOEXEC, 0);
            byte[] descriptor = descriptor();
            ByteBuffer create = ByteBuffer.allocate(280 + descriptor.length).order(ByteOrder.nativeOrder());
            create.putInt(11);
            create.put(name.getBytes(StandardCharsets.UTF_8));
            create.position(260);
            create.putShort((short) descriptor.length).putShort((short) 0x06);
            create.putInt(0).putInt(0).putInt(0).putInt(0).put(descriptor);
            write(create.array());
            if (!registered(name)) {
                registering = new Thread(() -> awaitRegistration(name), "one-hand-touch");
                registering.start();
            }
        } catch (ErrnoException e) {
            close();
            throw new IOException("Remote touch unavailable", e);
        } catch (IOException | RuntimeException e) {
            close();
            throw e;
        }
    }

    private static boolean registered(String name) {
        for (int id : InputDevice.getDeviceIds()) {
            InputDevice device = InputDevice.getDevice(id);
            if (device != null && name.equals(device.getName()) && device.supportsSource(InputDevice.SOURCE_TOUCHSCREEN)) return true;
        }
        return false;
    }

    private void awaitRegistration(String name) {
        try {
            long deadline = SystemClock.uptimeMillis() + 1000;
            while (!registered(name)) {
                if (SystemClock.uptimeMillis() >= deadline) throw new IOException("Remote touch unavailable");
                Thread.sleep(10);
            }
            synchronized (this) {
                if (registering != Thread.currentThread()) return;
                while (!pending.isEmpty()) write(pending.removeFirst());
                registering = null;
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        } catch (IOException | RuntimeException e) {
            synchronized (this) {
                if (registering != Thread.currentThread()) return;
                close();
            }
            Ln.w("One-hand outer gesture input unavailable");
        }
    }

    synchronized void touch(Point point, OneHandGeometry geometry, int rotation, boolean down) throws IOException {
        byte[] report = OneHandTouchReport.encode(point, geometry.width, geometry.height, rotation, down);
        ByteBuffer input = ByteBuffer.allocate(6 + report.length).order(ByteOrder.nativeOrder());
        input.putInt(12).putShort((short) report.length).put(report);
        if (registering == null) write(input.array());
        else pending.addLast(input.array());
    }

    synchronized void cancel(Point point, OneHandGeometry geometry) throws IOException {
        if (registering != null) {
            while (pending.size() > gestureStart) pending.removeLast();
        } else touch(point, geometry, geometry.rotation, false);
    }

    private void write(byte[] bytes) throws IOException {
        if (fd == null) { throw new IOException("Remote touch closed"); }
        try {
            if (Os.write(fd, bytes, 0, bytes.length) != bytes.length) {
                throw new IOException("Incomplete remote touch report");
            }
        } catch (ErrnoException e) {
            throw new IOException("Remote touch unavailable", e);
        }
    }

    synchronized void close() {
        if (registering != null) {
            registering.interrupt();
            registering = null;
            pending.clear();
        }
        if (fd != null) {
            try { Os.close(fd); } catch (ErrnoException ignored) { }
            fd = null;
        }
    }

    private static byte[] descriptor() {
        String[] hex = ("05 0D 09 04 A1 01 85 01 09 22 A1 02 09 42 15 00 25 01 75 01 95 01 81 02 "
                + "75 07 95 01 81 03 09 51 25 0F 75 08 95 01 81 02 05 01 09 30 09 31 16 00 00 "
                + "26 FF 7F 75 10 95 02 81 02 C0 05 0D 09 54 15 00 25 01 75 08 95 01 81 02 C0").split(" ");
        byte[] result = new byte[hex.length];
        for (int i = 0; i < hex.length; i++) { result[i] = (byte) Integer.parseInt(hex[i], 16); }
        return result;
    }
}
