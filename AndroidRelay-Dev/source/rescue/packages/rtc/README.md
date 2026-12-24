# Native RTC source and licenses

libdatachannel v0.24.4, commit `8e330edebfe766b44f59be427e0454fd18964d4e`:
https://github.com/paullouisageneau/libdatachannel/tree/v0.24.4 (MPL-2.0).
Its pinned submodules include libjuice (MPL-2.0), usrsctp and libsrtp
(BSD-3-Clause), and plog (MIT).

Mbed TLS 3.6.7, commit `068ff080b369adfac81509f9b57b2afabaf82dc5`:
https://github.com/Mbed-TLS/mbedtls/tree/mbedtls-3.6.7
(Apache-2.0 selected from the dual license).

`Scripts/build_rtc_transport.sh macos|android` fetches and verifies the pinned
source trees in `.deps` and builds the wrapper in this directory. Source trees
remain unmodified. License texts accompany both apps. Approved release library
hashes and source revisions are in `Scripts/release-inputs.json`.
