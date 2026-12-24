<img src="https://jhks24.github.io/doppel/assets/icon-256.png" width="96" alt="">

# Doppel

[한국어](README.ko.md)

Your Galaxy, on your Mac. Open the phone in a Mac window and use its apps, answer texts and notifications, and move photos and files without picking it up. You can also take phone calls on the Mac, and control the Mac from the phone.

<img src="https://jhks24.github.io/doppel/assets/card-en.jpg" width="840" alt="Writing on a Mac, with the Galaxy's screen open in front to answer a text">

[Download](https://jhks24.github.io/doppel/?lang=en#download), [Guide](https://jhks24.github.io/doppel/guide/?lang=en), [What's in 1.0.1](https://jhks24.github.io/doppel/releases.html?lang=en)

## What you need

- A Mac with Apple silicon (M1 or later) and macOS 14 or later
- An Android phone with Android 10 or later. Tested most on Galaxy phones
- A USB cable or wireless debugging (Android 11 or later) for the first connection

## Install

1. Open [Doppel-1.0.1.dmg](https://github.com/JHKS24/doppel-releases/releases/download/v1.0.1/Doppel-1.0.1.dmg) and drag Doppel into Applications. If macOS won't open it the first time, go to System Settings > Privacy & Security and press **Open Anyway**.
2. Connect your phone in Doppel. The Mac installs the phone app for you. To get it on the phone yourself, use [Doppel-1.0.1.apk](https://github.com/JHKS24/doppel-releases/releases/download/v1.0.1/Doppel-1.0.1.apk).

The [guide](https://jhks24.github.io/doppel/guide/?lang=en) covers the rest, step by step.

Calls and Dopp are in beta. Dopp needs macOS 26 or later and Apple Intelligence to read notifications.

## Source and license

This repository is the source of Doppel 1.0.1. [BUILDING.md](BUILDING.md) explains how to build the Mac and Android apps, and which lint rules and error codes the code follows.

- Apps: `AndroidRelay-Dev/source/rescue/clients`
- Relay for connecting away from home: [`AndroidRelay-Dev/source/rescue/services/relay`](AndroidRelay-Dev/source/rescue/services/relay/README.md)
- Screen engine, based on scrcpy: `AndroidRelay-Dev/source/screen-engine`
- Build scripts: `AndroidRelay-Dev/tools`

Doppel is free software under GPL-3.0-or-later. See [LICENSE](LICENSE) and the [third-party notices](AndroidRelay-Dev/source/rescue/THIRD_PARTY_NOTICES.md). Report problems in [Issues](https://github.com/JHKS24/doppel-releases/issues).
