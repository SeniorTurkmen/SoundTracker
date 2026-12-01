# SoundTracker

A macOS menu bar app that controls the volume of each app separately and routes it to a different output device. For example, Zoom plays through your headphones while Spotify plays through your speakers. An iPhone and iPad companion app controls the Mac's audio remotely over the local network.

- **Per-app audio:** volume, mute and output device for every app. Settings are saved per bundle ID.
- **Automatic detection:** apps that play audio or use the microphone appear in the list on their own. Helper processes are mapped to their parent app.
- **Zero added latency:** apps left at default settings are not touched.
- **Remote control:** a list view on iPhone, a mixer console on iPad. The connection stays on the local network and is encrypted.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-dark.png">
    <img src="docs/screenshots/mac-light.png" width="340" alt="SoundTracker menu bar window on macOS: output devices with volume sliders, per-app volume and output routing, and the iPhone / iPad remote control switch with a pairing code">
  </picture>
  &nbsp;&nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/iphone-dark.png">
    <img src="docs/screenshots/iphone-light.png" width="300" alt="SoundTracker on iPhone, connected to a Mac: output devices and per-app volume sliders with their routed output devices">
  </picture>
</p>
<p align="center"><sub>Mac menu bar app (left) and iPhone remote (right). Screenshots use sample data.</sub></p>

## Install

Download the latest `SoundTracker-<version>.dmg` from [Releases](https://github.com/SeniorTurkmen/SoundTracker/releases), open it and drag **SoundTracker** to **Applications**. It needs macOS 15 or later and runs on Apple silicon and Intel Macs.

> [!IMPORTANT]
> Release builds are not notarized yet, so macOS blocks the first launch. Try to open the app once, then click **Open Anyway** in **System Settings → Privacy & Security**. Or run:
>
> ```sh
> xattr -dr com.apple.quarantine /Applications/SoundTracker.app
> ```

The iPhone / iPad app is not distributed yet; build it from source as described below.

## Requirements

- macOS 15 or later
- Xcode 26 or later (Swift 6)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)
- iOS / iPadOS 18 or later for the mobile app

## Build and run

The Xcode project is generated from `project.yml` and is not checked in:

```sh
xcodegen generate
xcodebuild -project SoundTracker.xcodeproj -scheme SoundTrackerMac -derivedDataPath build build
open build/Build/Products/Debug/SoundTracker.app
```

The app has no Dock icon and lives only in the menu bar. On first launch macOS asks for permission to access system audio. If it was not granted, use the **İzin iste** (Request permission) or **Ayarları aç** (Open Settings) buttons in the menu. No audio is recorded. Turn on **Girişte başlat** (Launch at login) to start it automatically.

> [!NOTE]
> The app's interface is currently in Turkish.

To build the iPhone / iPad app for the simulator:

```sh
xcodebuild -project SoundTracker.xcodeproj -scheme SoundTrackerMobile \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

To install on a real device, select your own Team for the `SoundTrackerMobile` target in Xcode. A free Apple ID is enough.

## Remote control (iPhone / iPad)

iOS does not allow access to other apps' audio, so the mobile app controls the Mac instead:

1. On the Mac, open SoundTracker from the menu bar and turn on **iPhone / iPad'den kontrol** (Control from iPhone / iPad). A 6-digit pairing code appears.
2. Open SoundTracker on the iPhone or iPad. Macs on the same network are listed via Bonjour (`_soundtracker._tcp`). Pick the Mac and enter the code.
3. The code is stored in the Keychain, and the app reconnects to the last Mac automatically on later launches. Regenerating the code on the Mac disconnects paired devices and asks for the code again.

> [!WARNING]
> A 6-digit code is fine for a local network, but someone who records the handshake could brute-force the code offline, and PSK mode has no forward secrecy. Keep remote control off on networks you don't trust, or regenerate the code regularly.

## Testing

```sh
cd Packages/SoundKit && swift test
```

There are test targets for `SoundCore`, `SoundEngineMac` and `SoundRemote`.

## Architecture

App code lives under `Apps/`; shared logic lives in the `Packages/SoundKit` Swift package.

| Module | Platform | Responsibility |
|---|---|---|
| `SoundCore` | All | Models, the `AudioEngine` protocol, `SoundStore` (UI state), settings persistence, `MockAudioEngine` |
| `SoundEngineMac` | macOS | Core Audio: device list and volume, process → app mapping, process taps and private aggregate devices |
| `SoundUI` | All | Shared SwiftUI components (`VolumeControl`, `DeviceRow`, `AppRowView`, `RouteMenu`, `ChannelStrip`) |
| `SoundRemote` | All | Remote control protocol: `RemoteServer` on the Mac; `RemoteBrowser`, `RemoteAudioEngine` and `RemoteSettingsRepository` on iOS |
| `Apps/SoundTrackerMac` | macOS | `MenuBarExtra` (`LSUIElement`, no Dock icon) and the remote control switch |
| `Apps/SoundTrackerMobile` | iOS / iPadOS 18+ | Remote control UI |

### Per-app audio flow

```
app processes ─► CATapDescription (mutedWhenTapped)
                  ─► private aggregate [target output + tap]
                  ─► IOProc: output = tap × gain ─► target device
```

- Helper processes are mapped to their parent app (e.g. `com.microsoft.teams2.modulehost`, which plays Teams call audio).
- Core Audio does not always send per-process run-state notifications, so the state is also polled once per second.
- If SoundTracker quits or crashes, the taps go away and macOS restores the original audio path.
- **Bluetooth guard:** with devices like AirPods, macOS switches the default output to that device when an aggregate's IO starts or stops, sometimes a few seconds later. `MacAudioEngine` remembers the default the user chose. A switch to a Bluetooth device whose tap was started or stopped in the last 8 seconds is treated as a side effect and the choice is written back. Other changes (System Settings, plugging or unplugging devices) are accepted.

### Remote protocol

- The mobile app uses `SoundStore` exactly like the Mac does; only the engine differs: `RemoteAudioEngine`. The Mac drives its menu store through `RemoteServer`.
- Every change sends the full state (a few KB). To keep sliders from jumping, a local change takes precedence over incoming snapshots for 0.6 seconds.
- The connection uses TLS 1.2 PSK. The key is derived from the code with `HMAC-SHA256(code, "SoundTracker")`. A wrong code fails the handshake, and all traffic is encrypted.
- Messages are JSON frames with a 4-byte length prefix.

## Distribution

The app is distributed outside the App Store, with Developer ID only. Local builds are ad-hoc signed. For a release, set `DEVELOPMENT_TEAM` and `CODE_SIGN_IDENTITY = "Developer ID Application"` in `project.yml`, then notarize with `notarytool`.

The app uses two private SPIs:

- `TCCAccessPreflight`: to read the audio capture permission status
- `responsibility_get_pid_responsible_for_pid`: to map browser helper processes to their parent app

## Roadmap

- [x] iOS / iPadOS remote control
- [ ] Profiles
- [ ] EQ
- [ ] Level meters
