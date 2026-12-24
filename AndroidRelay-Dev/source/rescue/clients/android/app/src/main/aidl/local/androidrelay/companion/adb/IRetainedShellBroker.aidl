package local.androidrelay.companion.adb;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;
interface IRetainedShellBroker {
    Bundle openChild(String ownerNonce, String childID, int operation, in byte[] config);
    void acknowledgeChild(String ownerNonce, String childID);
    oneway void closeChild(String ownerNonce, String childID);
    oneway void destroy(String ownerNonce);
    Bundle installSelfUpdate(String ownerNonce, String childID, in byte[] profile, in ParcelFileDescriptor artifact);
    String phoneActivity(String ownerNonce, long mediaEpoch);
    boolean restoreGuardDoubleTap(String ownerNonce, String session);
    boolean writeAccessibilityServices(String ownerNonce, String before, String after);
}
