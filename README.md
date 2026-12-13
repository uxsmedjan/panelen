<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/icon-dark.png">
    <img src="docs/icon.png" width="128" height="128" alt="Panelpair app icon">
  </picture>
</p>

<h1 align="center">Panelpair</h1>

<p align="center">
  Follow your MacBook’s brightness on several displays, adjust each one independently,
  or switch one shared monitor between two Macs.
</p>

<p align="center">
  macOS 14+ · Apple Silicon · No dependencies · English and Swedish · MIT
</p>

---

## Features

- **One slider per screen.** Each panel remembers its own brightness curve, even when you change ports.
- **Follow MacBook.** Use the main toggle for the whole desk or change Follow for one screen under Settings.
- **Brightness Only.** Control dedicated displays across the full hardware range without reading or switching inputs.
- **Shared display.** Switch between two Macs, check which one owns the display and dim below the hardware minimum when supported.
- **Local by default.** Network discovery requires a single shared display and explicit opt-in.

## Requirements

- A Mac with Apple Silicon and macOS 14 or later. Panelpair is developed on macOS 27.
- Xcode 26 or later to build, for the Icon Composer icon and the String Catalog.
- Displays with DDC/CI enabled in their own menus. Each needs an independent path to the Mac and a unique, nonzero numeric EDID serial that matches the macOS display record.

## Install

There is no prebuilt release yet, so build it from source:

```sh
git clone https://github.com/uxsmedjan/panelpair.git
cd panelpair
./build.sh --install
```

The installer stages and verifies the app in `/Applications` before quitting an existing copy. It saves the previous bundle in `build/Panelpair-previous.zip`. If your account cannot write to Applications, run `./build.sh` and use Finder to copy the app. You can add Panelpair in **System Settings › General › Login Items**.

## Using it

Click the menu bar display glyph. The menu follows the macOS language setting. Panelpair supports English and Swedish.

### Several displays on one Mac

1. Connect the displays separately. Two identical models can appear as **Left** and **Right**. The labels follow the desktop arrangement.
2. Check **Settings › [display] › Brightness Only** for dedicated monitors. New displays found together start in this mode. Changing modes turns Follow off for that display.
3. Turn on **Follow MacBook**. The main switch applies to all listed panels. The individual controls under Settings let you pause or resume a single panel.
4. Adjust either slider to teach that display a preferred level at the current MacBook brightness. With Follow off, the slider controls that display manually. **Reset Brightness Curve** affects only the selected display.

The built-in display needs to be active for automatic brightness. Closing the lid leaves the manual controls available. Each monitor keeps its own range and write queue. A temporary failure on one does not stop the others.

### Moving from 0.2.x

Connect the shared display by itself. Use **Settings › Import Previous Settings for This Display** if available. This assigns your previous input, follow setting, discovery choice and curve to the selected display once. Panelpair keeps the old settings available for rollback. Check the input on each Mac before turning on Follow.

### Two Macs, one display

1. Connect both Macs to the display, each to its own input.
2. Install Panelpair on both Macs.
3. Turn off **Brightness Only** and enable **Settings › Find Other Macs on This Network** on both Macs.
4. Allow local network access when macOS asks.
5. If the menu asks you to choose this Mac's input, pick it under **Settings › This Mac's Input**.

The other Mac then appears in the menu while it runs Panelpair on the same network.

## How it works

**DDC/CI.** Panelpair talks to the display over DDC/CI with Apple's private `IOAVService` I²C functions, the technique [m1ddc](https://github.com/waydabber/m1ddc) uses. It reads and writes two MCCS controls: brightness (VCP `0x10`) and input source (VCP `0x60`).

| Input | VCP `0x60` value |
| --- | --- |
| DisplayPort | 15 |
| USB-C | 16 |
| HDMI 1 | 17 |
| HDMI 2 | 18 |

**Matching.** Panelpair reads EDID from each external AV service and matches manufacturer, product and numeric serial to exactly one active Core Graphics display. It never uses the order of the registry or the model name to decide where to write. Each local profile uses a digest of those fields. macOS display IDs only describe the current connection.

**Brightness sync.** The app observes the built-in panel once for the whole group. It uses private DisplayServices notifications when available, with periodic checks and a polling fallback. Each display maps the sample through its own curve, starting with `level^1.6`. The app coalesces new targets while gliding. Shared mode checks the input before automatic hardware writes and pauses if it cannot confirm ownership. Brightness Only skips this check. Use that mode only when this computer controls the panel.

**Dimming below the minimum.** One shared, unmirrored display with a usable gamma table can dim below the hardware minimum. The lowest fifth of Panelpair's brightness range therefore keeps the display at 0 and scales this Mac's gamma table instead, down to 35 % of the signal. Each step dims by the same ratio, and the dimming glides at about 50 frames a second, since it needs no DDC writes. The dimming changes only this Mac's picture, never the other Mac's, and macOS undoes it when Panelpair quits. Black stays as black as the display makes it, so the dimming lowers the brightness but not the glow of an IPS panel.

**Finding the other Mac.** A display cannot report what is connected to its other inputs, so the Macs find each other with Bonjour instead. Each Mac advertises a `_panelpair._tcp` service whose TXT record carries its name, its input and a display identity. That identity is the first 8 bytes of a SHA-256 hash of the display's manufacturer and serial number. The Macs never open a connection to each other.

DDC reports the active input on every input. A Mac that starts for the first time while the display shows the other Mac would therefore guess the other Mac's input. When another Mac already claims a guessed input, Panelpair stops syncing and asks you to choose. An input you choose is never overridden.

## Privacy

Panelpair collects nothing and contacts no server. Network discovery is off until you turn it on. It stops while multiple displays are attached or the current display uses Brightness Only. While it is on, Panelpair announces this Mac's name, its input number and the hashed display identity to every device on the local network, including public Wi-Fi. The display's serial number never leaves the Mac.

## Compatibility

I tested detection and DDC reads on an Acer Predator XB323QK NV with an M5 Max MacBook Pro. Automated tests cover multiple simulated displays, including two identical models and swapped ports. Independent control of two physical AOC Q27E4CV displays still needs a desk test.

## Troubleshooting

- **Missing display.** Turn on DDC/CI in each display’s menu and try a direct cable. Run `/Applications/Panelpair.app/Contents/MacOS/Panelpair --probe` to check active screens, external services, unique matches and DDC replies. The command reads each matched panel without changing its settings or printing serials. Exit 1 means no matches. Exit 2 indicates a partial match or missing luminance.
- **Brightness works but input fails.** For a dedicated display, select **Brightness Only** and turn Follow back on. Keep input protection enabled for a display shared with another computer.
- **Wrong Mac or no peer.** Confirm the active input, network permission and discovery on both Macs. Discovery requires one uniquely recognized shared display. A guessed input that conflicts with the peer requires a manual choice.
- **Return to an earlier version.** Quit Panelpair, unpack the previous archive, then replace the app in Applications. Keep newer profiles if you plan to upgrade again.

## Limitations

- Panelpair uses private Apple interfaces. New macOS releases and some adapters may prevent control.
- The app skips ambiguous or missing hardware identities. A video signal alone does not establish DDC access.
- Multiple displays use hardware brightness only. Software dimming may conflict with other gamma tools.
- Shared input selection supports the four input codes above. Some monitors assign different codes to the same connectors.

## Development

```sh
./build.sh            # build build/Panelpair.app
./build.sh --install  # also replace /Applications/Panelpair.app and restart it
swift test            # run the tests
build/Panelpair.app/Contents/MacOS/Panelpair --probe  # print what the app sees, without the UI
```

| Path | Contents |
| --- | --- |
| `Sources/Panelpair/DDC.swift` | DDC/CI over `IOAVService` and the display identity |
| `Sources/Panelpair/Controller.swift` | Shared brightness sample, connection lifecycle and peer discovery |
| `Sources/Panelpair/DisplaySession.swift` | One monitor’s writer, input guard and manual adjustment |
| `Sources/Panelpair/DisplayIdentity.swift` | EDID validation and unambiguous screen matching |
| `Sources/Panelpair/DisplayProfile.swift` | Per-panel preferences and legacy import |
| `Sources/Panelpair/BrightnessCurve.swift` | The learned brightness curve |
| `Sources/Panelpair/BrightnessScale.swift` | The brightness range, with dimming below the display's minimum |
| `Sources/Panelpair/GammaDimmer.swift` | Dimming through the gamma table |
| `Sources/Panelpair/PeerDiscovery.swift` | Bonjour advertising and browsing |
| `Sources/Panelpair/StatusMenu.swift` | The menu and the brightness slider |
| `Sources/Panelpair/Glyph.swift` | The menu bar glyph, drawn in code |
| `Tests/PanelpairTests` | Curves, ranges, input switching, identity, profiles and connection races |
| `Resources/AppIcon.icon` | The app icon as an Icon Composer document |
| `Resources/Localizable.xcstrings` | The String Catalog, English source with Swedish |

`build.sh` compiles the icon with `actool` and the strings with `xcstringstool`. To preview an icon rendition, run Icon Composer's `ictool`:

```sh
"/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool" \
    Resources/AppIcon.icon --export-image --output-file dark.png \
    --platform macOS --rendition Dark --width 256 --height 256 --scale 2
```

## Credits

The DDC/CI approach follows [m1ddc](https://github.com/waydabber/m1ddc) by waydabber. Panelpair reimplements it in Swift and copies no code. The control codes come from the VESA Monitor Control Command Set (MCCS).

## License

Panelpair is released under the [MIT License](LICENSE).
