<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/icon-dark.png">
    <img src="docs/icon.png" width="128" height="128" alt="Panelen app icon">
  </picture>
</p>

<h1 align="center">Panelen</h1>

<p align="center">
  A tiny macOS menu bar app that switches one external display between two Macs
  and keeps its brightness in step with your MacBook.
</p>

<p align="center">
  macOS 14+ · Apple Silicon · No dependencies · English and Swedish · MIT
</p>

---

## Features

- **Switch Macs in one click.** Choose which Mac the display shows, right from the menu bar.
- **Follow MacBook.** The display's brightness tracks the built-in display, including auto-brightness and the brightness keys.
- **Darker than the display's minimum.** The lowest part of the brightness range dims the picture in software, so the display can get nearly as dark as the MacBook.
- **A curve that learns.** Drag the slider while following, and the app remembers how bright you like the display at that level.
- **Finds the other Mac.** With discovery on, the other Mac appears in the menu by itself, with its own name.
- **Native and small.** A standard macOS menu with system controls, a template glyph for light and dark menu bars, and a Liquid Glass app icon. About 1,300 lines of Swift with no third-party code.

## Requirements

- A Mac with Apple Silicon and macOS 14 or later. Panelen is developed on macOS 27.
- Xcode 26 or later to build, for the Icon Composer icon and the String Catalog.
- A display that supports DDC/CI, with DDC/CI turned on in the display's own menu.

## Install

There is no prebuilt release yet, so build it from source:

```sh
git clone https://github.com/uxsmedjan/panelen.git
cd panelen
./build.sh --install
```

`--install` builds the app, copies it to `/Applications` and starts it. To start Panelen at login, add `/Applications/Panelen.app` under **System Settings › General › Login Items**. Panelen lives only in the menu bar and has no Dock icon.

## Using it

Click the display glyph in the menu bar.

| Menu item | What it does |
| --- | --- |
| Brightness slider | Sets the display's brightness. The lowest fifth dims below the display's own minimum. |
| **Follow MacBook** | Makes the display follow the built-in display's brightness. |
| *Your Macs* | The checked Mac is the one the display shows. Choose the other to switch. |
| **Settings › This Mac's Input** | The display input this Mac is connected to. Picked automatically on first launch. |
| **Settings › Find Other Macs on This Network** | Turns discovery of the other Mac on or off. Off by default. |
| **Settings › Reset Brightness Curve** | Forgets what the curve has learned. |

The menu is in English, or in Swedish when Swedish comes first in your language settings. You can also pick a language for Panelen alone under **System Settings › General › Language & Region › Applications**.

### Two Macs, one display

1. Connect both Macs to the display, each to its own input.
2. Install Panelen on both Macs.
3. On both Macs, turn on **Settings › Find Other Macs on This Network**.
4. Allow local network access when macOS asks.
5. If the menu asks you to choose this Mac's input, pick it under **Settings › This Mac's Input**.

The other Mac then appears in the menu while it runs Panelen on the same network.

## How it works

**DDC/CI.** Panelen talks to the display over DDC/CI with Apple's private `IOAVService` I²C functions, the technique [m1ddc](https://github.com/waydabber/m1ddc) uses. It reads and writes two MCCS controls: brightness (VCP `0x10`) and input source (VCP `0x60`).

| Input | VCP `0x60` value |
| --- | --- |
| DisplayPort | 15 |
| USB-C | 16 |
| HDMI 1 | 17 |
| HDMI 2 | 18 |

**Brightness sync.** While following, the app reads the built-in brightness through the private `DisplayServices` framework. It reacts at once to that framework's change notifications and checks the level every five seconds as a fallback. Without notifications it polls instead, four times a second and twenty times a second while the level changes. It maps that level through a curve: `level^1.6` by default, an estimate rather than a measurement, plus any points you have taught it. Changes glide in many small steps instead of a few large ones: the first step reaches the display about 0.15 s after the change, and later steps follow about every 0.15 s. Before every step the app checks that the display shows this Mac, so two Macs never fight over it. It opts out of App Nap while following, which would otherwise delay the sync by up to two seconds, and it finds the display again after sleep or when displays change.

**Dimming below the minimum.** Many displays stay far brighter at their lowest setting than a MacBook. The lowest fifth of Panelen's brightness range therefore keeps the display at 0 and scales this Mac's gamma table instead, down to 35 % of the signal. Each step dims by the same ratio, and the dimming glides at about 50 frames a second, since it needs no DDC writes. The dimming changes only this Mac's picture, never the other Mac's, and macOS undoes it when Panelen quits. Black stays as black as the display makes it, so the dimming lowers the brightness but not the glow of an IPS panel.

**Finding the other Mac.** A display cannot report what is connected to its other inputs, so the Macs find each other with Bonjour instead. Each Mac advertises a `_panelpair._tcp` service whose TXT record carries its name, its input and a display identity. That identity is the first 8 bytes of a SHA-256 hash of the display's manufacturer and serial number. The Macs never open a connection to each other.

DDC reports the active input on every input. A Mac that starts for the first time while the display shows the other Mac would therefore guess the other Mac's input. When another Mac already claims a guessed input, Panelen stops syncing and asks you to choose. An input you choose is never overridden.

## Privacy

Panelen collects nothing and contacts no server. Network discovery is off until you turn it on. While it is on, Panelen announces this Mac's name, its input number and the hashed display identity to every device on the local network, including public Wi-Fi. The display's serial number never leaves the Mac.

## Compatibility

Panelen is tested on one setup: an Acer Predator XB323QK NV connected over USB-C (DisplayPort Alt Mode) to a MacBook Pro with M5, on macOS 27.2. DDC support varies between displays, cables and docks. If Panelen works, or doesn't, with your display, an issue that names the model and connection helps others.

## Troubleshooting

- **"The display isn't responding."** Turn on DDC/CI in the display's menu. Then try a direct cable instead of a dock or adapter, since many docks don't pass DDC through.
- **The other Mac doesn't appear.**
  1. Check that discovery is on in Panelen on both Macs.
  2. Check that both Macs are on the same network.
  3. Check that Panelen may use the local network under **System Settings › Privacy & Security › Local Network**.
  4. Run `/Applications/Panelen.app/Contents/MacOS/Panelen --probe` on both Macs and compare the `identity` line. If the display reports a different identity on each input, the Macs cannot match it.
- **The wrong Mac is checked.** Choose the correct input under **Settings › This Mac's Input**.
- **The app icon looks blank in Finder or the Apps view.** Run `./build.sh --install` again. It re-registers the app with Launch Services.

## Limitations

- Panelen relies on private Apple APIs. A future macOS release can break DDC or brightness sync.
- It works on Apple Silicon only, and with one external display.
- Dimming below the display's minimum needs exactly one external display that is not mirrored. It can conflict with other apps that change the gamma table, such as f.lux.
- It switches between DisplayPort, USB-C, HDMI 1 and HDMI 2. Displays that number their inputs differently are not supported.

## Development

```sh
./build.sh            # build build/Panelen.app
./build.sh --install  # also replace /Applications/Panelen.app and restart it
swift test            # run the tests
build/Panelen.app/Contents/MacOS/Panelen --probe  # print what the app sees, without the UI
```

| Path | Contents |
| --- | --- |
| `Sources/Panelen/DDC.swift` | DDC/CI over `IOAVService` and the display identity |
| `Sources/Panelen/Controller.swift` | State, brightness sync, input switching and discovery |
| `Sources/Panelen/BrightnessCurve.swift` | The learned brightness curve |
| `Sources/Panelen/BrightnessScale.swift` | The brightness range, with dimming below the display's minimum |
| `Sources/Panelen/GammaDimmer.swift` | Dimming through the gamma table |
| `Sources/Panelen/PeerDiscovery.swift` | Bonjour advertising and browsing |
| `Sources/Panelen/StatusMenu.swift` | The menu and the brightness slider |
| `Sources/Panelen/Glyph.swift` | The menu bar glyph, drawn in code |
| `Tests/PanelenTests` | Tests for the brightness curve and range |
| `Resources/AppIcon.icon` | The app icon as an Icon Composer document |
| `Resources/Localizable.xcstrings` | The String Catalog, English source with Swedish |

`build.sh` compiles the icon with `actool` and the strings with `xcstringstool`. To preview an icon rendition, run Icon Composer's `ictool`:

```sh
"/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool" \
    Resources/AppIcon.icon --export-image --output-file dark.png \
    --platform macOS --rendition Dark --width 256 --height 256 --scale 2
```

## Credits

The DDC/CI approach follows [m1ddc](https://github.com/waydabber/m1ddc) by waydabber. Panelen reimplements it in Swift and copies no code. The control codes come from the VESA Monitor Control Command Set (MCCS).

## License

Panelen is released under the [MIT License](LICENSE).
