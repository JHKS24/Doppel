package local.androidrelay.companion.relay;

import android.view.Surface;

interface IScreenCaptureService {
    int[] geometry();
    void start(in Surface surface, int width, int height);
    void stop();
}
