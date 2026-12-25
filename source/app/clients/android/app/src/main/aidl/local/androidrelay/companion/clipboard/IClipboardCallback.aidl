package local.androidrelay.companion.clipboard;
import android.os.ParcelFileDescriptor;
oneway interface IClipboardCallback {
    void onChanged(String text, long timestamp);
    void onImage(in ParcelFileDescriptor image, long timestamp);
    void onHealth(String state, long timestamp);
}
