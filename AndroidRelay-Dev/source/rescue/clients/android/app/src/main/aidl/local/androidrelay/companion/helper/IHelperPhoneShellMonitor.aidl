package local.androidrelay.companion.helper;

interface IHelperPhoneShellMonitor {
    boolean commit(String nonce);
    boolean renew(String nonce, long sequence);
    oneway void cancel(String nonce);
}
