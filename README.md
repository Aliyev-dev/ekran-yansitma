# Ekran Yansıtma

English | [Azərbaycanca](README.az.md)

Turns an Android tablet into a wireless extra display for a Mac. The tablet appears in macOS as a real, separate monitor: drag a window to it and keep working.

It does not use AirPlay, so a TV can stay connected over AirPlay at the same time. I use it with three displays: the Mac, a TV and the tablet.

[![Download for Mac](sekiller/download-mac.svg)](https://github.com/Aliyev-dev/ekran-yansitma/releases/latest/download/EkranYansitma-Mac.zip) [![Download Android APK](sekiller/download-apk.svg)](https://github.com/Aliyev-dev/ekran-yansitma/releases/latest/download/EkranYansitma.apk)

You need both apps: one on the Mac (Apple Silicon, macOS 15 or later) and one on the tablet (Android 8 or later). See [Install](#install).

<p>
  <img src="sekiller/panel.png" width="340" alt="Mac menu bar panel with frame rate, latency, tablet position and picture mode">
  <img src="sekiller/kod.png" width="340" alt="Mac menu bar panel asking for the 6-digit pairing code shown on the tablet">
</p>

*The Mac menu bar panel, shown with sample data. The interface is in Azerbaijani.*

## Features

- A virtual display at 1920×1200, or Retina at 2304×1440 or 2560×1600, whichever the tablet's video chip can decode
- Finds the tablet on the local network and reconnects by itself after the first pairing
- Choose where the tablet sits: left, right, above or below the Mac
- Can also show an existing display, a window or an app instead
- End-to-end encrypted, no account or server
- No third-party libraries in the Mac and Android apps

## How it works

```mermaid
flowchart LR
  subgraph Mac [Mac · Swift]
    A[Virtual display] --> B[ScreenCaptureKit] --> C[H.264 encoder<br>VideoToolbox] --> D[AES-GCM]
  end
  subgraph Tablet [Android · Java]
    E[AES-GCM] --> F[MediaCodec] --> G[Screen]
  end
  D -- "TCP over Wi-Fi" --> E
  G -. "frame acknowledgements" .-> C
```

### Keeping latency low

The tablet acknowledges each frame once it is displayed. When four frames are still unacknowledged, the Mac stops encoding and keeps only the newest one, so a slow network lowers the frame rate instead of building up delay. The bitrate adapts between 2 and 25 Mbit/s.

This caused a problem of its own. If a Wi-Fi packet was lost while the Mac was waiting, TCP had no new data to reveal the loss, and the picture froze for about 0.2 s. The Mac now sends tiny probe messages when an acknowledgement is late, so the loss is noticed sooner.

Measured on a Redmi Pad 2 at 2304×1440 with constantly moving text, 25 seconds per run:

| | Before | After, run 1 | After, run 2 |
|---|---|---|---|
| Freezes over 0.1 s | 13 | 4 | 3 |
| Total time frozen | 2.8 s | 0.8 s | 0.7 s |

The tablet showed about 40–53 frames per second in these runs. Results depend on the Wi-Fi network.

### Security

- Every connection uses a fresh ECDH (P-256) key exchange. Keys are derived with HKDF and all data is encrypted with AES-GCM.
- On first pairing, the tablet shows a 6-digit code derived from the handshake. The Mac commits to its key before it sees the tablet's, so a device in the middle cannot search for a matching code.
- Later connections are authenticated with the key saved during pairing.
- The tablet only accepts connections from the local network.

The protocol is my own design and has not been independently audited.

## Install

1. **Mac:** download [EkranYansitma-Mac.zip](https://github.com/Aliyev-dev/ekran-yansitma/releases/latest/download/EkranYansitma-Mac.zip), unzip it and move **Ekran Yansitma** to Applications.
2. Open it. macOS blocks it the first time because the app is not notarized by Apple. Go to System Settings → Privacy & Security, scroll down and click **Open Anyway**. Only do this if you trust this project; you can also [build it from source](#build-from-source).
3. **Tablet:** download [EkranYansitma.apk](https://github.com/Aliyev-dev/ekran-yansitma/releases/latest/download/EkranYansitma.apk), open it and allow installs from your browser when Android asks.
4. Open both apps on the same Wi-Fi network.
5. Pick the tablet in the Mac's menu bar panel, type the 6-digit code and tap **Qəbul et** (Accept) on the tablet.

macOS asks for the Screen Recording and Local Network permissions. Accessibility is optional and only needed to send a window to the tablet with one click. After updating the Mac app you may have to grant these again.

## Build from source

| Command | Result | Needs |
|---|---|---|
| `mac/build.sh` | `dist/Ekran Yansitma.app` | Xcode |
| `android/build.sh` | `dist/EkranYansitma.apk` | Android Studio, SDK 36, build-tools 36.0.0 |
| `testler/run.sh` | Runs the Mac and tablet protocol code against each other, no tablet needed | Both |

The first Android build creates a signing key, `android/dev.keystore`. An APK you build yourself cannot update the downloaded one, so uninstall that first. Keep it private and backed up, because updates must be signed with the same key.

## Project layout

| Path | Contents |
|---|---|
| `mac/` | Mac app: virtual display, capture, encoding, panel |
| `android/` | Tablet app: pairing, decoding, display |
| `testler/` | Cross-language protocol test |
| `brauzer-versiyasi/` | The first version: WebRTC in a browser, with a Node.js server |

## Limitations

- No audio.
- The virtual display relies on `CGVirtualDisplay`, an undocumented macOS class, so a macOS update may break it.
