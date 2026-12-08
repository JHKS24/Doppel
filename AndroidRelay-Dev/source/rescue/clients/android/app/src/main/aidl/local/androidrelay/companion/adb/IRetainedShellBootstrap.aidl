package local.androidrelay.companion.adb;

interface IRetainedShellBootstrap {
    boolean available(String apk, int ownerUid);
    boolean start(String apk, String nonce, int ownerUid);
}
