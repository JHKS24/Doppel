// SPDX-License-Identifier: GPL-3.0-or-later
package io.github.muntashirakon.adb;

import java.io.IOException;
import java.security.GeneralSecurityException;
import java.security.PrivateKey;

/** One signature from the phone's already-paired key; never offers a new public key. */
final class AdbLocalTcpAuth {
    private final PrivateKey key;
    private boolean sent;

    AdbLocalTcpAuth(PrivateKey key) { this.key = key; }
    boolean signatureSent() { return sent; }

    byte[] respond(AdbProtocol.Message message) throws IOException {
        if (sent || message.command != AdbProtocol.A_AUTH
                || message.arg0 != AdbProtocol.ADB_AUTH_TOKEN || message.arg1 != 0
                || message.payload == null || message.payload.length != 20) {
            throw new IOException("The phone's paired ADB key was not accepted");
        }
        sent = true;
        try {
            return AdbProtocol.generateAuth(AdbProtocol.ADB_AUTH_SIGNATURE,
                    AndroidPubkey.adbAuthSign(key, message.payload));
        } catch (GeneralSecurityException error) {
            throw new IOException("Unable to sign the local ADB challenge", error);
        }
    }
}
