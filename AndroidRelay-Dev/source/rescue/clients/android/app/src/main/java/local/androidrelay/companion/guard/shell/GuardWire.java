package local.androidrelay.companion.guard.shell;

import java.io.Reader;
import java.io.IOException;

public final class GuardWire {
    public static final int MAX_LINE = 40;
    private GuardWire() {}
    public static String read(Reader input) throws IOException {
        StringBuilder line = new StringBuilder(); int value;
        while ((value = input.read()) != -1) {
            if (value == '\n') return line.toString();
            if (value == '\r') continue;
            if (value > 127 || line.length() >= MAX_LINE) throw new IOException("invalid_signal");
            line.append((char) value);
        }
        return line.length() == 0 ? null : line.toString();
    }
    public static long pulse(String line, long previous) {
        if (!line.startsWith("PULSE ")) throw new IllegalArgumentException("invalid_signal");
        String number = line.substring(6);
        if (number.length() == 0 || number.length() > 19) throw new IllegalArgumentException("invalid_signal");
        for (int i = 0; i < number.length(); ++i) if (number.charAt(i) < '0' || number.charAt(i) > '9') throw new IllegalArgumentException("invalid_signal");
        long value = Long.parseLong(number);
        if (value <= previous || value == Long.MAX_VALUE) throw new IllegalArgumentException("replayed_pulse");
        return value;
    }
}
