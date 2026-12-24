# Doppel relay service

This small Rust service lets the phone reach the Mac from outside the local
network. It pairs the Mac and phone sockets of one channel and forwards their
binary messages. It does not receive the pairing key and cannot read the
messages, which are encrypted end to end by the apps.

## How the Mac app runs it

The Mac app bundles this service and `cloudflared`. When you turn on an
internet connection in Settings, the app installs them as user LaunchAgents:

- The relay always listens on loopback only (`ANDROID_RELAY_BIND`, for example
  `127.0.0.1:8788`).
- Cloudflare Tunnel: you create a tunnel in your own Cloudflare account and
  paste its token. The app stores the token in a private file and runs
  `cloudflared tunnel --no-autoupdate run --token-file <file>`.
- Tailscale: Doppel does not bundle Tailscale. If the Tailscale app is
  installed and signed in on the Mac, the app runs
  `tailscale serve --bg --https=8443 http://127.0.0.1:8788`. The phone must be
  signed in to the same tailnet.

Both routes end at the same loopback relay. Logs are launchd output files.
Removing the internet services keeps the enrollment database, admission
credential, tunnel token and logs.

## Environment

The service reads file paths, never secrets, from its environment:

- `ANDROID_RELAY_ENROLLMENT_FILE`: absolute path to the enrollment database.
- `ANDROID_RELAY_ADMISSION_FILE`: absolute path to the admission credential.
- `ANDROID_RELAY_BIND`: listen address, loopback only. Default `127.0.0.1:8787`.
- `ANDROID_RELAY_TRUSTED_PROXY`: optional. One proxy source IP that may supply
  `CF-Connecting-IP`. Without it, forwarded addresses are ignored.
- `RUST_LOG=info`: lifecycle events without message content.

A missing or damaged enrollment database stops startup. New installations get
an empty database and a random admission credential from the Mac app.

## Endpoints and limits

- `GET /health`
- `GET /v2/admission` and `POST /v2/channels`: enrollment, authenticated with
  the admission credential. Bodies are limited to 2048 bytes.
- `GET /v1/relay/{channel}/{role}` and `GET /v2/relay/{channel}/{role}`:
  WebSocket upgrade for the `mac`, `android`, `mac-control` and
  `android-control` roles.

There are at most 256 enrollments, 64 active channels, 128 role sockets and
16 sockets per channel owner. Each recipient queues at most 64 frames and
4 MiB. v1 frames are at most 2 MiB and v2 frames at most 1 MiB. Logs contain
channel aliases, roles, reasons, durations, byte counts and close codes, and
never URLs, bearer values, IP addresses or payloads.

## Build

```sh
cargo build --release --locked
```

`AndroidRelay-Dev/tools/clone_relay.sh` builds it for the Mac app and adds the
pinned `cloudflared` 2026.12.0 executable after checking its SHA-256.
