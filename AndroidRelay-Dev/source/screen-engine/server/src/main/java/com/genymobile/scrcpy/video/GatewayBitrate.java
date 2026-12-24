package com.genymobile.scrcpy.video;

import android.media.MediaCodec;
import android.os.Bundle;

public final class GatewayBitrate {
    private static MediaCodec encoder;
    interface Encoder {
        void bitrate(int value);
        void syncFrame();
    }
    private static Encoder active;
    private static boolean syncPending;
    private static int target;
    private static int ceilingSize, requestedSize;
    private static CaptureControl resetControl;
    public static synchronized void initializeProfile(int size, CaptureControl control) {
        ceilingSize = size; requestedSize = size; resetControl = control;
    }
    public static int requestProfile(int bitrate, int size) {
        CaptureControl control;
        synchronized (GatewayBitrate.class) {
            if (bitrate < 64000 || bitrate > 20000000 || size < 320 || (ceilingSize > 0 && size > ceilingSize) || resetControl == null) return 0;
            if (size == requestedSize) {
                if (bitrate == target) return size;
                return apply(bitrate) == bitrate ? size : 0;
            }
            target = bitrate;
            requestedSize = size; control = resetControl;
        }
        control.reset(CaptureControl.RESET_REASON_CLIENT_RESET);
        return size;
    }
    public static synchronized boolean requestSyncFrame() {
        if (resetControl == null) return false;
        if (active == null || resetControl.isResetRequested()) {
            syncPending = true;
            return true;
        }
        try {
            active.syncFrame();
            return true;
        } catch (IllegalArgumentException | IllegalStateException error) {
            return false;
        }
    }

    public static synchronized int requestedSize() { return requestedSize; }
    public static synchronized void closeProfile() {
        resetControl = null; active = null; encoder = null; syncPending = false;
    }

    private GatewayBitrate() {}
    public static synchronized void initialize(int value) { target = value; }
    public static synchronized int target() { return target; }
    public static synchronized boolean attach(MediaCodec value, int configuredBitrate) {
        encoder = value;
        return attachEncoder(new Encoder() {
            @Override public void bitrate(int bitrate) {
                Bundle parameters = new Bundle();
                parameters.putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, bitrate);
                value.setParameters(parameters);
            }
            @Override public void syncFrame() {
                Bundle parameters = new Bundle();
                parameters.putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0);
                value.setParameters(parameters);
            }
        }, configuredBitrate);
    }
    static synchronized boolean attachEncoder(Encoder value, int configuredBitrate) {
        if (target != configuredBitrate) {
            try { value.bitrate(target); }
            catch (IllegalArgumentException | IllegalStateException error) {
                return false;
            }
        }
        active = value;
        boolean pending = syncPending;
        syncPending = false;
        if (pending) {
            try { value.syncFrame(); }
            catch (IllegalArgumentException | IllegalStateException error) {
            }
        }
        return true;
    }
    public static synchronized void detach(MediaCodec value) {
        if (encoder == value) { encoder = null; active = null; }
    }
    public static synchronized int apply(int value) {
        if (value < 64000 || value > 20000000 || resetControl == null) return 0;
        if (value == target) return target;
        try {
            if (active != null && !resetControl.isResetRequested()) active.bitrate(value);
            target = value;
            return target;
        } catch (IllegalArgumentException | IllegalStateException error) {
            return 0;
        }
    }
}
