package local.androidrelay.companion.clipboard;
import local.androidrelay.companion.clipboard.IClipboardCallback;
interface IClipboardService {
    void subscribe(IClipboardCallback callback) = 0;
    long setText(String text) = 1;
    long setImage(String uri) = 2;
    void captureAfter(long timestamp) = 3;
    int getWirelessAdbPort() = 4;
    long setSensitiveText(String text) = 5;
    long setSensitiveImage(String uri) = 6;
    boolean startRetainedShell(String apk, String nonce, int ownerUid) = 7;
    boolean canStartRetainedShell(String apk, int ownerUid) = 8;
    void destroy() = 16777114;
}
