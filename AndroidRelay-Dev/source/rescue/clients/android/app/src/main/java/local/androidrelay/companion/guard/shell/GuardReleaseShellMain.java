package local.androidrelay.companion.guard.shell;

import android.os.Bundle;
import android.os.Looper;
import org.json.JSONObject;
import java.util.UUID;

public final class GuardReleaseShellMain {
    public static void main(String[] args) {
        boolean ok = false;
        try {
            if (android.os.Process.myUid() != 2000 || args.length != 2 ||
                    !UUID.fromString(args[0]).toString().equalsIgnoreCase(args[0]) ||
                    !(args[1].equals("sleep") || args[1].equals("lock"))) throw new IllegalArgumentException();
            if (Looper.myLooper() == null) Looper.prepareMainLooper();
            try (GuardShellMain.ShellProvider provider = GuardShellMain.ShellProvider.acquire(GuardShellMain.providerAuthority())) {
                String otherAuthority = GuardShellMain.providerAuthority().equals("local.androidrelay.clone.guard")
                    ? "local.androidrelay.guard" : "local.androidrelay.clone.guard";
                String otherPhase = null;
                try (GuardShellMain.ShellProvider other = GuardShellMain.ShellProvider.acquireIfPresent(otherAuthority)) {
                    if (other != null) {
                        Bundle status = other.call("status", null, null);
                        if (status == null || status.containsKey("error")) throw new IllegalStateException();
                        otherPhase = new JSONObject(status.getString("response", "{}")).optString("phase", "unknown");
                    }
                }
                if (!GuardReleasePower.mayAffectWholeDisplay(otherPhase)) throw new IllegalStateException();
                Bundle extras = new Bundle(); extras.putString("action", args[1]);
                Bundle response = provider.call("releasePower", args[0], extras);
                if (response == null || response.containsKey("error") ||
                        !new JSONObject(response.getString("response", "{}")).optBoolean("ok")) throw new IllegalStateException();
                if (args[1].equals("sleep")) {
                    ok = GuardReleasePower.sleep(new String[] { "/system/bin/input", "keyevent", "223" },
                            new String[] { "/system/bin/cmd", "display", "get-displays" });
                } else ok = true;
            }
        } catch (Exception ignored) {  }
        System.out.println("{\"version\":1,\"ok\":" + ok + "}");
    }
}
