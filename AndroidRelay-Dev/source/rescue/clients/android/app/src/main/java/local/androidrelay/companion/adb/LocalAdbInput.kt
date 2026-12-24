package local.androidrelay.companion.adb

internal object LocalAdbInput {
    fun code(value: String): ByteArray {
        require(value.matches(Regex("[0-9]{6}"))) { "six_digit_code_required" }
        return value.toByteArray(Charsets.US_ASCII)
    }
    fun port(value: Int): Int { require(value in 1..65535) { "invalid_port" }; return value }
    fun startCommand(apk: String, nonce: String): String {
        require(apk.startsWith("/data/app/") && apk.endsWith("/base.apk") &&
            apk.matches(Regex("[A-Za-z0-9_./=+~\\-]+"))) { "invalid_apk_path" }
        require(nonce.matches(Regex("[a-f0-9]{64}"))) { "invalid_start_nonce" }
        return "CLASSPATH='$apk' /system/bin/nohup /system/bin/setsid -w /system/bin/app_process / " +
            "local.androidrelay.companion.clipboard.NativeClipboardMain --local $nonce " +
            "</dev/null 2>&1 & child=\$!; wait \$child; echo RELAY_HELPER_EXIT=\$?"
    }
}
