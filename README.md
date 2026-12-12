# Lanes

A menu bar app for macOS that sends each app's sound to its own output. For example, YouTube in Chrome can play on one pair of Bluetooth headphones while Music or Safari plays on a Bluetooth speaker. An app can also play on **all outputs** at once. Any app you don't route keeps playing on the system output.

Needs macOS 14.4 or later on Apple silicon (built and tested on macOS 27). Website: [lanes.minnebo.ai](https://lanes.minnebo.ai).

## Download

Get `Lanes.zip` from the [latest release](https://github.com/remiminnebo/lanes/releases/latest), unzip it and move Lanes into Applications. The app isn't notarized by Apple yet, so macOS stops it the first time: click **Open Anyway** in System Settings > Privacy & Security, then open it again.

## Build and run

Only the Xcode Command Line Tools are needed.

```bash
./build.sh
open build/Lanes.app
```

To keep it, move `build/Lanes.app` into `/Applications` (or `~/Applications`), open it from there, and tick **Open at login** in the panel.

## Use

1. Click the branch icon in the menu bar.
2. The first time, click **Allow**. macOS asks for *System Audio Recording* permission, which is how an app can read another app's sound. Lanes passes the sound straight to the device and never records or saves it.
3. Next to an app, pick a device, or **All outputs** to play it on every speaker and pair of headphones at once. The app's sound moves there right away, and the app goes quiet on its old device.
4. **System output** at the top picks the device for every other app. Changing it there is the same as changing it in Control Center.
5. **Outputs** at the bottom works like a small mixing desk, with one strip per device:
   - **Fader:** the device's volume. It's the same volume as the volume keys and Control Center, so moving either one moves the other.
   - **Readout:** the volume in dB, as the device reports it.
   - **M:** mutes the device.
   - **Stereo LED meter:** green to −18 dBFS, amber to −6, red above. The fully lit bar is the average (RMS) level, the half-lit tip runs up to the peak, one segment stays behind as the peak hold, and the red lamp at the end of each row catches clipping.

   The meter shows the signal going into the device, whatever the volume is set to, so it stays readable at low volume. Muting a device dims its meter. Routed apps also get a small meter in their row.

Routes are remembered. If the device or the app isn't around, the route waits and starts again by itself when both are back. Until then the app plays on the system output.

## Good to know

- **Routing works per app, not per tab.** Every tab in a browser plays through that browser, so to split YouTube from other web audio, use two browsers: YouTube in Chrome, everything else in Safari (or the other way around).
- **Video and lip-sync.** A browser keeps video in sync by allowing for the delay of the device it thinks it's playing on. Once routed, it doesn't know about the Bluetooth delay (often 150–250 ms), so the sound can lag the picture a little. The fix is one click: when a browser is routed, its row shows **Fix**, which makes that device the system output and lets the browser follow it, so the browser knows the real delay again. In short: put the video device on **System output**, and route music apps to the other device.
- **All outputs** means the built-in speakers plus every Bluetooth, USB and HDMI/DisplayPort output that's connected at the moment. Devices that connect later join in by themselves. AirPlay is left out, because its delay of about two seconds would hold every other device back to match. Bluetooth plays about 0.2 s later than the built-in speakers. Core Audio sends each device its sound early by the delay that device reports, so they all play together. How tight the sync is depends on how honestly the Bluetooth device reports its delay. A browser on All outputs can't allow for that delay, so its video runs slightly ahead of the sound.
- **Two Bluetooth devices at once** work on macOS, but both share one Bluetooth radio. If the sound drops out, move the Mac closer to the devices or connect the Mac to 5 GHz Wi-Fi instead of 2.4 GHz.
- **Headsets with a microphone** (AirPods and most headphones) keep their full music quality: Lanes switches off the device's microphone channels for its own audio, so the headset doesn't fall back to its low-quality call mode.
- **Permission after rebuilding.** The build is signed ad hoc with a requirement that names only its bundle ID (`app.lanes.Lanes`), so macOS keeps the permission when you rebuild. The catch: any app signed with that same identifier would match too.
- **Quitting Lanes** gives every app back its normal output straight away.

## How it works

Lanes uses Core Audio process taps (macOS 14.2+). For each route it:

1. Finds every process that plays audio for the app. Browsers play from helper processes (Chrome's audio service, Safari's `com.apple.WebKit.GPU`); Lanes maps them to their app through the system's process-responsibility table.
2. Creates a private tap on those processes, mixed down to stereo, muted at the source while the tap runs.
3. Creates a private aggregate device: the target devices' outputs, with the first one driving the clock, plus the tap as input. Every other device and the tap get drift compensation, and Core Audio handles any sample rate conversion. With several devices, the aggregate writes each one ahead by its reported latency, so they play at the same moment. (Don't add `latency-out` "extra latency" to the faster device: the aggregate counts it as more delay to make up for and writes that device even earlier.)
4. Copies the tap's stereo to every device in a real-time IO callback. Each device gets its own left and right. The devices' own input streams are turned off, so no microphone opens.

The output meters run only while the panel is open. Each device gets an unmuted tap of its own output stream, covering every app except Lanes and the apps it reroutes (`CATapDescription(excludingProcesses:deviceUID:stream:)`; a global tap with `deviceUID` set afterwards still hears every device). The tap runs in an aggregate with no speaker attached. Rerouted apps are counted from their routes.

It watches the device list, the system output and the set of audio processes. When a browser starts a new audio helper or a headset reconnects, it rebuilds the route.

| File | What it does |
| --- | --- |
| `Sources/Lanes/Lane.swift` | One route: tap, aggregate device, IO callback |
| `Sources/Lanes/Router.swift` | Saved routes, and keeps them in step with apps and devices |
| `Sources/Lanes/Inventory.swift` | Output devices; audio processes grouped by app |
| `Sources/Lanes/Metering.swift` | Level measuring, per-device meter taps, meter ballistics |
| `Sources/Lanes/DeviceVolume.swift` | Device volume and mute |
| `Sources/Lanes/Permission.swift` | System Audio Recording permission check |
| `Sources/Lanes/Console.swift` | LED meter, fader, mute key, output strip |
| `Sources/Lanes/LanesApp.swift` | Menu bar panel |

### Demo

`demo/build-demo.sh` builds two tiny player apps, **MacBook Voice** and **Speaker Voice**, which sing a 65-second duet, taking turns. Route each one to a different device in Lanes (they show up while they play; they quit when done), then start both:

```bash
demo/build-demo.sh
open -g "build/demo/MacBook Voice.app" "build/demo/Speaker Voice.app"
```

### Diagnostics

```bash
defaults write app.lanes.Lanes diagnostics -bool true
/usr/bin/log stream --info --predicate 'subsystem == "app.lanes"'
```

Every 2 seconds, each route logs how many IO cycles have run, its loudest sample, and each target device's sample rate. When a route starts, it logs each device's reported delay and how far ahead the aggregate writes. A headset that drops to 16 or 24 kHz has switched to call mode. `open build/Lanes.app --args --window` shows the panel in a normal window.

## Releasing

`scripts/release.sh` makes a signed, notarized and stapled `build/release/Lanes-<version>.dmg`, the way the Flock app ships: a Developer ID signature with the hardened runtime, the app notarized and stapled, then the DMG signed, notarized and stapled, and Gatekeeper checks on both. `--publish` also tags the version and creates the GitHub release. The version comes from `Resources/Info.plist`.

It needs the Developer ID Application certificate in the login keychain and notary credentials saved once with `xcrun notarytool store-credentials minnebo-notary --apple-id <apple id> --team-id PVCW4PP6LW`. The DMG window is laid out through Finder, so the first run asks for permission to control Finder. The icon and the DMG background are drawn by `Resources/icon/make-icon.sh` and `scripts/dmg/draw-background.swift`.

## License

MIT. See [LICENSE](LICENSE). The website lives in `site/`.
