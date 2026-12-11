# Desk Tap Morse

Tap Morse code into the desk and watch a MacBook turn it into text with its built-in accelerometer. The app plots the vibration signal and marks each detected tap as you go.

## Try it

Place your MacBook on a firm desk and tap the surface close to it, using the same spot for each tap. One tap means a dot (`.`). Two quick taps, about 0.2 seconds apart, mean a dash (`-`). Leave about one second between symbols within a letter.

| Control | Action |
| --- | --- |
| `M` | Switch between automatic and manual spacing. The app starts in automatic mode. Pause about 3 seconds after a letter and 5 seconds after a word. |
| `Enter` | Finish a letter in manual mode. |
| `Space` | Insert a word space in manual mode. |
| `↑` / `↓` | Increase or decrease sensitivity. |
| **Backspace** or `Delete` | Erase the last pending tap or symbol, or the last character of the decoded text. |
| `........` | Erase the last decoded character using Morse’s eight-dot error signal. In automatic mode, tap eight singles about a second apart, then wait three seconds. In manual mode, finish the signal with `Enter`. |
| `P` / `C` | Pause or resume / clear. |
| `⌘C` | Copy the decoded text. |
| `⌃⌘F` | Toggle full screen. You can also use the window’s green button or drag an edge to resize. |

To try **HI** with automatic spacing, tap `....`, wait three seconds, then tap `..`. Keep still for another three seconds. If the app counts extra taps, press `↓`. If it misses taps, press `↑`.

![Practice animation showing the tap timing for HI](assets/tap-along-hi.gif)

*Practice animation showing the intended rhythm.*

## Build and run

- Apple Silicon MacBook with a compatible built-in accelerometer. Hands-free entry of `H` was verified on an M5 Pro MacBook Pro running macOS 27.2.1. The full `HI GAURAV` sequence was verified by feeding timed tap events to the decoder. Other models and macOS versions need testing.
- The build targets macOS 14 or later and uses Apple's Xcode Command Line Tools. Run `xcode-select --install` if you need them. The deployment target is the build minimum.

From this directory:

```sh
make run
```

The build uses the macOS SDK and produces `build/DeskTapMorse.app`. This is a source release. For local packaging, `make release` produces an ad-hoc-signed app ZIP and SHA-256 checksum.

## How it works

The app enables accelerometer reporting through IOKit, filters out the slow-moving baseline, and listens for sharp changes in motion. Timing converts detected impacts into dots and dashes. The decoder maps each finished sequence to a letter, digit, or period. Sensor readings and decoded text are processed in memory on the Mac. `⌘C` copies the decoded text to the system clipboard. The app requires no microphone, external sensor, or network connection. The accelerometer interface is undocumented and may change with macOS updates. Other vibrations on the desk can also register as taps.

## Related work

- [MacTap](https://mactap.vercel.app/) uses a MacBook’s motion sensor to detect desk knocks and trigger shortcuts.
- IBM’s 2008 [Data Input Using Knocks patent application](https://patents.google.com/patent/US20080136678A1/en) describes decoding taps made on an electronic device into characters, including Morse input using a built-in accelerometer.
- A 2026 [Photonics Research experiment](https://doi.org/10.1364/PRJ.580019) demonstrated Morse input on a desk fitted with a custom vibration sensor.

## Credits

- [olvvier/apple-silicon-accelerometer](https://github.com/olvvier/apple-silicon-accelerometer) documents the Apple Silicon sensor, report layout, and scale.
- [Tai Groot (taigrr)](https://github.com/taigrr/apple-silicon-accelerometer) is credited for the upstream sensor wake-up approach referenced in [godigi’s driver-wake debugging](https://github.com/AbdullahFID/MacSlapApp/issues/2#issuecomment-4556499615) for [AbdullahFID/MacSlapApp](https://github.com/AbdullahFID/MacSlapApp).
- [Cody Collier's No Speaker](https://github.com/os6/nospeaker) inspired the idea of demonstrating a Mac's built-in hardware in an unexpected way.
- The character map follows [ITU-R M.1677-1](https://www.itu.int/rec/R-REC-M.1677-1-200910-I/en). The app uses one tap for a dot and two quick taps for a dash.

## License

[MIT](LICENSE). See [third-party notices](THIRD_PARTY_NOTICES.md) for upstream copyright and license information.

Apple, MacBook, and macOS are trademarks of Apple Inc. Desk Tap Morse is an independent project.
