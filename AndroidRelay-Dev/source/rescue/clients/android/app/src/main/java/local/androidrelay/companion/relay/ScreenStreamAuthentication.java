package local.androidrelay.companion.relay;

import java.io.DataInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import org.json.JSONObject;

public final class ScreenStreamAuthentication {
    private ScreenStreamAuthentication() {}

    public static String readHandoff(InputStream input) throws Exception {
        DataInputStream data = new DataInputStream(input);
        int length = data.readInt();
        if (length < 1 || length > 4096) throw new IOException("invalid_handoff");
        byte[] bytes = new byte[length];
        data.readFully(bytes);
        JSONObject value = new JSONObject(new String(bytes, StandardCharsets.UTF_8));
        String nonce = value.optString("nonce");
        Object version = value.opt("version"), expiry = value.opt("expiresAfterMs");
        if (value.length() != 5 || !"helperHandoff".equals(value.optString("type"))
                || !(version instanceof Number) || ((Number) version).doubleValue() != 2
                || !(expiry instanceof Number) || ((Number) expiry).doubleValue() != value.optInt("expiresAfterMs")
                || !"screenStart".equals(value.optString("operation")) || value.has("descriptor")
                || value.optInt("expiresAfterMs") < 1000 || value.optInt("expiresAfterMs") > 5000
                || !nonce.matches("[0-9a-f]{64}")) throw new IOException("invalid_handoff");
        return nonce;
    }

    public static boolean authenticate(Socket client, byte[] expected, long attachDeadlineNanos) {
        try {
            byte[] supplied = new byte[64];
            long deadline = Math.min(attachDeadlineNanos, System.nanoTime() + 1_000_000_000L);
            int offset = 0;
            while (offset < supplied.length) {
                long remaining = deadline - System.nanoTime();
                if (remaining <= 0) return false;
                client.setSoTimeout((int) Math.max(1, (remaining + 999_999) / 1_000_000));
                int count = client.getInputStream().read(supplied, offset, supplied.length - offset);
                if (count < 0) return false;
                offset += count;
            }
            return MessageDigest.isEqual(expected, supplied);
        } catch (IOException rejectedClient) {
            return false;
        }
    }
}
