#ifndef RELAY_INSTALLATION_IDENTITY_H
#define RELAY_INSTALLATION_IDENTITY_H
#ifdef ANDROID_RELAY_CLONE
#define RELAY_CHROME_SUITE "local.androidrelay.screen.clone"
#define RELAY_CHROME_CHANGED "local.androidrelay.mirrorChromeChanged.clone"
#else
#define RELAY_CHROME_SUITE "local.androidrelay.screen"
#define RELAY_CHROME_CHANGED "local.androidrelay.mirrorChromeChanged"
#endif
#endif
