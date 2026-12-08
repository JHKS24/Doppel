// SPDX-License-Identifier: GPL-3.0-or-later
package io.github.muntashirakon.adb;

import java.io.IOException;
import java.util.Arrays;

/** Incremental shell-v2 frames; ADB WRTE boundaries need not match shell frames. */
final class AdbShellV2 {
    interface Output { boolean accept(byte[] data) throws IOException; }
    private final byte[] header = new byte[5];
    private int headerBytes;
    private int kind;
    private int remaining;
    private boolean exited;
    private int exitCode = -1;

    boolean append(byte[] bytes, Output output) throws IOException {
        int offset = 0;
        while (offset < bytes.length) {
            if (exited) throw new IOException("Data after ADB shell exit");
            if (headerBytes < 5) {
                int count = Math.min(5 - headerBytes, bytes.length - offset);
                System.arraycopy(bytes, offset, header, headerBytes, count);
                offset += count; headerBytes += count;
                if (headerBytes < 5) continue;
                kind = header[0] & 255;
                long length = (header[1] & 255L) | ((header[2] & 255L) << 8)
                    | ((header[3] & 255L) << 16) | ((header[4] & 255L) << 24);
                if ((kind != 1 && kind != 2 && kind != 3) || length > 1_048_576
                        || (kind == 3 && length != 1)) throw new IOException("Invalid ADB shell frame");
                remaining = (int) length;
                if (remaining == 0) { headerBytes = 0; continue; }
            }
            int count = Math.min(remaining, bytes.length - offset);
            if (count == 0) continue;
            if (kind == 3) { exitCode = bytes[offset] & 255; exited = true; }
            else if (output.accept(Arrays.copyOfRange(bytes, offset, offset + count))) return true;
            remaining -= count; offset += count;
            if (remaining == 0) headerBytes = 0;
        }
        return false;
    }

    void requireSuccess() throws IOException {
        if (!exited || headerBytes != 0 || remaining != 0) throw new IOException("Incomplete ADB shell stream");
        if (exitCode != 0) throw new IOException("ADB shell command failed with exit " + exitCode);
    }
}
