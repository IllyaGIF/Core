<p align="center"><img src="package/core.png" width="96" alt="Core"></p>

# Core

[Русский](README.md)

A VPN for the whole jailbroken iPhone and iPad, from iOS 4.3 to modern versions.

## Features

- **WARP** over WireGuard, AmneziaWG and MASQUE
- **VLESS** including Reality, plus Hysteria2, TUIC, AnyTLS and ShadowTLS
- **Tor** with obfs4, Snowflake, meek and other bridges
- **Bypass** of blocking without a server
- subscriptions, link and QR code import, public servers
- rules for websites, apps and Wi-Fi networks
- VPN sharing with other devices
- terminal control with the `onegram-core` command
- automatic updates from GitHub releases

The interface is available in Russian and English.

## Installation

Add this repository to Cydia, Sileo or Zebra

```
https://illyagif-repo.pages.dev
```

and install the **Core** package.

| Package | Jailbreak | iOS | Processors |
| --- | --- | --- | --- |
| `iphoneos-arm` | rootful | 4.3 and newer | armv7, arm64 |
| `iphoneos-arm64` | rootless | 15.0 and newer | arm64 |

## Building

You need Linux, `make`, `dpkg-deb` and [Theos](https://theos.dev) with the Linux toolchain and the iOS 6.1, 10.3 and 13.7 SDKs in `$THEOS/sdks`.

```
make -j4
```

The packages appear in `build/`. If Theos is not in `~/theos`, pass its path: `make THEOS=/path/to/theos`.

`make release` also creates `build/core-update.txt`, the signed release description that Core uses to update itself. It needs an Ed25519 key: `UPDATE_KEY` sets its path, and its public part is in `shared/OGUpdateManifest.c`.

## Project layout

| Folder | Contents |
| --- | --- |
| `app` | the app |
| `client` | connection between the app and the service |
| `service` | the service that keeps the connection |
| `helper` | the root helper: network interface and routes |
| `engine` | protocols |
| `extension` | system VPN for newer iOS versions |
| `safari` | modern TLS for old Safari |
| `statusbar` | mode badge in the status bar |
| `platform`, `shared` | shared code |
| `package` | package files |
| `third_party` | third-party libraries |

## License

[GPL-3.0](LICENSE). Third-party licenses are listed in [NOTICE](NOTICE).
