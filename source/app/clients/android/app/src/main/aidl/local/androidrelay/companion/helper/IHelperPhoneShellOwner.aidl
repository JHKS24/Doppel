package local.androidrelay.companion.helper;

import android.os.IBinder;

interface IHelperPhoneShellOwner {
    boolean ready(in IBinder monitor, in byte[] identity);
    oneway void finished(in IBinder monitor, in byte[] result);
}
