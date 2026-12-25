# AOSP MMS PDU module

Unmodified Java PDU codec from Android's official ApiDemos sample, Apache-2.0.
Only encoding an outgoing MMS and parsing the carrier's bounded send confirmation use this module. No sample Activity, provider, SMS default-app receiver, APN override, or network implementation is imported.

- Source: https://github.com/aosp-mirror/platform_development/tree/88f7870b2c652922dc2afb01c076737e8bc50130/samples/ApiDemos/src/com/example/android/mmslib
- Immutable commit: `88f7870b2c652922dc2afb01c076737e8bc50130`
- 24 source files; each retains its original copyright/license header.
- Platform integration: https://developer.android.com/reference/android/telephony/SmsManager#sendMultimediaMessage(android.content.Context,android.net.Uri,java.lang.String,android.os.Bundle,android.app.PendingIntent)

The codec's source age is not evidence of carrier compatibility. Actual MMS delivery still requires an active supported SIM, carrier MMS configuration and a real receipt; local codec tests do not claim delivery.
