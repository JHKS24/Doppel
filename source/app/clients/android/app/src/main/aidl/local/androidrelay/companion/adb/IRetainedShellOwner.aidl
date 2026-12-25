package local.androidrelay.companion.adb;
import android.os.IBinder;
interface IRetainedShellOwner {
    boolean ready(in IBinder broker);
    boolean renew(in IBinder broker, long sequence);
    oneway void ended(in IBinder broker, int reason);
}
