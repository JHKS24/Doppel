package local.androidrelay.companion.relay;

import android.os.Process;
import dalvik.system.PathClassLoader;
import org.json.JSONObject;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.Arrays;
import java.net.Socket;
import java.util.zip.ZipFile;

public final class GatewayShellMain {
    static ArrayList<String> videoOptions(JSONObject config, int sdk) throws Exception {
        ArrayList<String> options = new ArrayList<>();
        bounded(options, config, "maxSize", "max_size", 320, 2560);
        bounded(options, config, "maxFps", "max_fps", 1, 60);
        bounded(options, config, "bitRate", "video_bit_rate", 64000, 20000000);
        String codec = config.getString("codec");
        if (!codec.equals("h264") && !codec.equals("h265")) throw new IOException("invalid");
        options.add("video_codec=" + codec);
        if (sdk >= 29) options.add("video_codec_options=max-bframes=0");
        return options;
    }
    public static void main(String[] args) throws Exception {
        if (Process.myUid() != 2000 || args.length != 1 || !args[0].startsWith("/data/app/")
                || !args[0].endsWith("/base.apk")) throw new SecurityException();
        DataInputStream input = new DataInputStream(System.in);
        int size = input.readInt();
        if (size < 1 || size > 4096) throw new IOException("size");
        byte[] body = new byte[size]; input.readFully(body);
        JSONObject config = new JSONObject(new String(body, StandardCharsets.UTF_8));
        String id = config.getString("scid");
        if (!id.matches("[0-7][0-9a-f]{7}")) throw new IOException("invalid");
        File server = File.createTempFile("android-relay-gateway-", ".jar", new File("/data/local/tmp"));
        Runtime.getRuntime().addShutdownHook(new Thread(() -> server.delete()));
        try (ZipFile apk = new ZipFile(args[0]); InputStream src = apk.getInputStream(apk.getEntry("assets/screen-engine/scrcpy-server"));
             FileOutputStream dest = new FileOutputStream(server)) {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            byte[] chunk = new byte[32768]; int count; int total = 0;
            while ((count = src.read(chunk)) != -1) {
                total += count; if (total > 2 * 1024 * 1024) throw new IOException("size");
                dest.write(chunk, 0, count); digest.update(chunk, 0, count);
            }
            StringBuilder hash = new StringBuilder();
            for (byte b : digest.digest()) hash.append(String.format("%02x", b));
            if (!hash.toString().equals(config.getString("sha256"))) throw new IOException("corrupt");
        }
        if (!server.setReadOnly()) throw new IOException("permission");
        Thread lifetime = new Thread(() -> {
            try { while (input.read() != -1) {} } catch (IOException ignored) { }
            System.exit(0);
        }, "gateway-owner-lifetime");
        lifetime.setDaemon(true); lifetime.start();
        ArrayList<String> options = new ArrayList<>();
        options.add("4.1"); options.add("scid=" + id); options.add("tunnel_forward=true");
        options.add("cleanup=false"); options.add("clipboard_autosync=false");
        options.add("power_on=false");
        boolean audioOnly = config.getBoolean("audioOnly");
        if (config.optString("media").equals("relay-video-core-v1")) throw new IOException("unsupported_operation");
        boolean realtimeVideo = !audioOnly && config.optString("media").equals("google-video-v1");
        System.setProperty("doppel.input.route", realtimeVideo ? "3" : "2");
        options.add("video=" + (!audioOnly && !realtimeVideo)); options.add("control=" + !audioOnly);
        options.add("audio=" + (!realtimeVideo && (audioOnly || config.getBoolean("audio"))));
        if (audioOnly) {
            String mode = config.getString("captureMode");
            if (!mode.equals("device") && !mode.equals("systemOutput") && !mode.equals("microphone")) throw new IOException("invalid");
            options.add("audio_source=" + (mode.equals("microphone") ? "mic" : mode.equals("systemOutput") || android.os.Build.VERSION.SDK_INT < 33 ? "output" : "playback"));
            options.add("audio_codec=opus");
            int channels = config.getInt("channels");
            if (channels < 1 || channels > 2) throw new IOException("invalid");
            options.add("audio_codec_options=channel-count=" + channels + ",sample-rate=48000");
        } else if (!realtimeVideo) {
            JSONObject initial = new JSONObject(config.toString());
            initial.put("bitRate", config.optInt("initialBitRate", config.getInt("bitRate")));
            options.addAll(videoOptions(initial, android.os.Build.VERSION.SDK_INT));
        }
        System.setProperty("java.class.path", screenServerClasspath(server));
        PathClassLoader loader = new PathClassLoader(server.getAbsolutePath(), ClassLoader.getSystemClassLoader());
        String secret = config.getString("gatewayToken");
        if (!secret.matches("[0-9a-f]{64}")) throw new IOException("invalid");
        byte[] token = new byte[32];
        for (int i = 0; i < token.length; i++) token[i] = (byte) Integer.parseInt(secret.substring(i * 2, i * 2 + 2), 16);
        HashSet<Integer> lanes = new HashSet<>(realtimeVideo ? Arrays.asList(2) : audioOnly ? Arrays.asList(1) :
            config.getBoolean("audio") ? Arrays.asList(0, 1, 2, 3) : Arrays.asList(0, 2, 3));
        try (ScreenCaptureShellBridge capture = realtimeVideo ? ScreenCaptureShellBridge.attachForGateway(config.getString("captureToken")) : null;
             GatewayLoopback bridge = new GatewayLoopback(token, lanes, (remote, lane) -> {
            if (lane == 3) {
                Class<?> quality = loader.loadClass("com.genymobile.scrcpy.video.GatewayBitrate");
                java.lang.reflect.Method apply = quality.getMethod("apply", int.class);
                java.lang.reflect.Method profile = quality.getMethod("requestProfile", int.class, int.class);
                java.lang.reflect.Method sync = quality.getMethod("requestSyncFrame");
                DataInputStream requests = new DataInputStream(remote.getInputStream());
                DataOutputStream replies = new DataOutputStream(remote.getOutputStream());
                replies.write(1); replies.flush();
                while (true) {
                    int value = requests.readInt();
                    if (value == -1381192498) {
                        replies.writeInt((Boolean) sync.invoke(null) ? 1 : 0); replies.flush();
                        continue;
                    }
                    if (value == -1381192497) {
                        int bitRate = requests.readInt(), maxSize = requests.readInt();
                        if (bitRate < 64000 || bitRate > config.getInt("bitRate") || maxSize < 320 || maxSize > config.getInt("maxSize")) break;
                        int admitted = (Integer) profile.invoke(null, bitRate, maxSize);
                        replies.writeInt(admitted == 0 ? 0 : bitRate); replies.writeInt(admitted); replies.flush();
                        continue;
                    }
                    if (value < 64000 || value > 20000000) break;
                    replies.writeInt((Integer) apply.invoke(null, value)); replies.flush();
                }
            } else forward(remote, "scrcpy_" + id);
        })) {
            System.out.println("{\"gatewayPort\":" + bridge.port() + "}"); System.out.flush();
            loader.loadClass("com.genymobile.scrcpy.Server").getMethod("main", String[].class)
                .invoke(null, (Object) options.toArray(new String[0]));
        }
    }
    static String screenServerClasspath(File server) {
        return server.getAbsolutePath() + File.pathSeparator + System.getProperty("java.class.path");
    }
    private static void forward(Socket remote, String name) throws Exception {
        android.net.LocalSocket local = null;
        long deadline = System.nanoTime() + 8_000_000_000L;
        while (local == null && System.nanoTime() < deadline) {
            android.net.LocalSocket next = new android.net.LocalSocket();
            try { next.connect(new android.net.LocalSocketAddress(name, android.net.LocalSocketAddress.Namespace.ABSTRACT)); local = next; }
            catch (IOException error) { next.close(); Thread.sleep(20); }
        }
        if (local == null) throw new IOException("unavailable");
        android.net.LocalSocket connected = local;
        try (android.net.LocalSocket owned = connected) {
            remote.getOutputStream().write(1); remote.getOutputStream().flush();
            Thread input = new Thread(() -> {
                try { copy(remote.getInputStream(), connected.getOutputStream()); }
                catch (IOException ignored) {} finally { try { connected.close(); remote.close(); } catch (IOException ignored) {} }
            }, "gateway-loopback-control");
            input.setDaemon(true); input.start();
            copy(owned.getInputStream(), remote.getOutputStream());
        }
    }
    private static void copy(InputStream input, OutputStream output) throws IOException {
        byte[] bytes = new byte[32768]; int count;
        while ((count = input.read(bytes)) >= 0) { if (count > 0) { output.write(bytes, 0, count); output.flush(); } }
    }
    private static void bounded(ArrayList<String> options, JSONObject config, String key, String name, int min, int max) throws Exception {
        int value = config.getInt(key);
        if (value < min || value > max) throw new IOException("invalid");
        options.add(name + "=" + value);
    }
}
