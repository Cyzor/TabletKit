# TabletKit

**TabletKit** reads the raw data a drawing tablet sends over USB or Bluetooth and turns it into pen, button, and touch events. It powers [MockTab](https://mocktab.org), an open-source macOS driver for older Wacom tablets ([source](https://github.com/Cyzor/tablet-driver)). It has no dependencies beyond macOS's own IOKit, and it leaves moving the cursor to your app.

## Add It to Your Project

```swift
// Package.swift
.package(url: "https://github.com/Cyzor/TabletKit.git", branch: "main")
```

Then add `"TabletKit"` to your target's dependencies and `import TabletKit`. TabletKit releases continuously from `main`, and tags mark occasional checkpoints; [CHANGELOG.md](CHANGELOG.md) lists what changed since the last one. To stay on a tagged version instead, use `from: "0.6.0"`.

## Quick Start

```swift
import TabletKit

// Look up the tablet by its USB product ID (0x0357 is the Intuos Pro M).
guard let spec = WacomDeviceRegistry.spec(for: 0x0357) else { fatalError("unknown tablet") }

// One decoder per connected tablet. It knows the tablet's report format
// and remembers what it needs between reports.
var decoder = spec.makeDecoder()

// Call this from your HID report callback.
func handleReport(_ report: UnsafePointer<UInt8>, length: CFIndex) {
    let events = decoder.events(HIDReport(pointer: report, count: length))
    for event in events {
        switch event {
        case .pen(let point):
            // x and y are in tablet units; pressure runs 0 to 1.
            print("pen at (\(point.x), \(point.y)), pressure \(point.normalizedPressure)")
        case .pad(let pad):
            print("keys held: \(pad.buttons.indices.filter { pad.buttons[$0] })")
        case .touch(let frame):
            print("\(frame.contacts.count) fingers down")
        default:
            break
        }
    }
}
```

Besides pen, pad, and touch, a decoder reports a pen coming into range and leaving (`.tool`), dials turning (`.dial`), and device events such as battery level and wireless status (`.device`).

### Switch the Tablet On

Most Wacom tablets start in a reduced mode, where pressure, tilt, or a side button may be missing. Each registry entry lists the commands that switch it to full reports in `spec.initSteps`. Send them once after the tablet connects.

Or let a `TabletSession` do it: it finds tablets, switches them on, and hands you decoded events. The `tablet-session` sample does that in about forty lines. Run it with `swift run tablet-session`.

[Building a Minimal Driver](Sources/TabletKit/TabletKit.docc/BuildingAMinimalDriver.md) walks through finding the tablet, switching it on, and moving the cursor, with a working sample you can run.

## Supported Tablets

- `WacomDeviceRegistry` covers Wacom tablets, pen displays, and accessories.
- `VendorDeviceRegistry` covers Xencelabs, Huion, XP-Pen, and other brands. Look them up with `drivableProfile(forVendorID:productID:)`.
- [`registry.json`](registry.json) holds the same list for scripts, websites, and drivers on other platforms.

Decoder names like `IntuosV1` and `IntuosV3` count report formats, not Wacom product generations. `IntuosV1Decoder` handles the Intuos5, for example, and `Intuos3Decoder` has nothing to do with `IntuosV3Decoder`.

## Build and Test

```
swift test
```

Tests run against recordings from real tablets. No Xcode project is needed.

```
tools/build-docs.sh
```

This builds the documentation and prints where it saved it. Open that path to browse it.

Before 1.0, a minor version may require changes to your code. See the [changelog](CHANGELOG.md).

## Contributing

The TabletKit project welcomes tablet profiles, decoder additions, bug fixes with recordings, and corrections. Problems with the MockTab app itself belong in the [MockTab repo](https://github.com/Cyzor/tablet-driver). See [`Contributing.md`](Contributing.md).

## Thanks

- [OpenTabletDriver](https://github.com/OpenTabletDriver/OpenTabletDriver): the entries for Huion, XP-Pen, Gaomon, UGEE, and Parblo tablets, and some Wacom ones
- [libwacom](https://github.com/linuxwacom/libwacom): Wacom physical sizes, including corrections to the Linux kernel's figures
- [input-wacom](https://github.com/linuxwacom/input-wacom) and the Linux kernel, `hid-uclogic` included: how many tablets lay out their reports
- [wacom-hid-descriptors](https://github.com/linuxwacom/wacom-hid-descriptors) and [hid-devices](https://github.com/bentiss/hid-devices): descriptors and recordings from many tablets

## License

[MPL-2.0](LICENSES/MPL-2.0.txt), except for the list of tablets from OpenTabletDriver, which is under [LGPL-3.0-or-later](LICENSES/LGPL-3.0-or-later.txt), and some test data. [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) has the details, including how to leave that list out. TabletKit is an independent, community-built project. Wacom Co., Ltd. and other vendors don't endorse or sponsor it. Product names here only describe compatibility.
