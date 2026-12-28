package com.genymobile.scrcpy.control;

import android.net.LocalSocket;

import java.io.IOException;

public final class ControlChannel {

    private final LocalSocket socket;
    private final ControlMessageReader reader;
    private final DeviceMessageWriter writer;

    public ControlChannel(LocalSocket controlSocket) throws IOException {
        socket = controlSocket;
        reader = new ControlMessageReader(controlSocket.getInputStream());
        writer = new DeviceMessageWriter(controlSocket.getOutputStream());
    }

    public ControlMessage recv() throws IOException {
        return reader.read();
    }

    void shutdownInput() throws IOException {
        socket.shutdownInput();
    }

    public void send(DeviceMessage msg) throws IOException {
        writer.write(msg);
    }
}
