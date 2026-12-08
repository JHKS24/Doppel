package com.genymobile.scrcpy.video;

public class CaptureControl {

    public static final int RESET_REASON_TERMINATED = 1;
    public static final int RESET_REASON_DISPLAY_PROPERTIES_CHANGED = 1 << 1;
    public static final int RESET_REASON_CLIENT_RESET = 1 << 2;
    public static final int RESET_REASON_CLIENT_RESIZED = 1 << 3;
    public static final int RESET_REASON_VIDEO_PAUSED = 1 << 4;

    private int reset = 0;

    private boolean videoPaused;
    // Interrupt only this session's running encoder, never the controller/socket.
    private Runnable runningEncoder;

    public synchronized boolean isResetRequested() {
        return reset != 0;
    }

    public synchronized int awaitCapture() throws InterruptedException {
        while (videoPaused && (reset & RESET_REASON_TERMINATED) == 0) {
            wait();
        }
        int value = reset;
        reset = 0;
        return value;
    }

    public synchronized void setVideoPaused(boolean paused) {
        if (videoPaused == paused) {
            return;
        }
        videoPaused = paused;
        if (paused) {
            reset(RESET_REASON_VIDEO_PAUSED);
        } else {
            // Pause already requested one reset, even if its stop is in flight.
            notifyAll();
        }
    }

    public synchronized void reset(int reason) {
        assert reason != 0;
        boolean alreadyRequested = reset != 0;
        reset |= reason;
        if (!alreadyRequested && runningEncoder != null) {
            runningEncoder.run();
        }
        notifyAll(); // Termination must wake an encoder waiting while hidden.
    }

    public synchronized void setRunningEncoder(Runnable runningEncoder) {
        this.runningEncoder = runningEncoder;
    }
}
