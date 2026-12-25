# Third-Party Notices

TabletKit's own code is under the [Mozilla Public License 2.0](LICENSES/MPL-2.0.txt). It includes data from the projects below, and learned report layouts from others.

## Data included

### OpenTabletDriver

[`OpenTabletDriverDevices.swift`](Sources/TabletKit/Registry/OpenTabletDriverDevices.swift) is converted from the tablet configurations in [OpenTabletDriver](https://github.com/OpenTabletDriver/OpenTabletDriver). It lists Huion, XP-Pen, Gaomon, UGEE, and Parblo tablets: names, IDs, sizes, ranges, button counts, and firmware codes. That file, and no other, is under OpenTabletDriver's license, the [GNU Lesser General Public License, version 3 or later](LICENSES/LGPL-3.0-or-later.txt), which builds on the [GNU General Public License](LICENSES/GPL-3.0-or-later.txt). Copyright belongs to OpenTabletDriver's contributors.

An app that includes TabletKit includes this file, so it has to follow the LGPL's terms for the file. Version 3 of the GPL allows LGPL code. To leave the file out, delete it and remove `openTabletDriverDevices` from `VendorDeviceRegistry.knownDevices`; TabletKit then no longer names those tablets, takes UGEE and Parblo tablets for XP-Pen ones, and doesn't switch on tablets with vendor ID `0x5543`. The tests that look them up fail.

Some Wacom rows in `WacomDeviceRegistry+Devices.swift`, marked "from OTD", took their IDs and ranges from the same project.

### wacom-hid-descriptors

`Tests/Fixtures/InterfaceRouting/corpus-linuxwacom.json` is derived from [wacom-hid-descriptors](https://github.com/linuxwacom/wacom-hid-descriptors) and is available under the [Open Database License 1.0](https://opendatacommons.org/licenses/odbl/1-0/). See the [notice beside it](Tests/Fixtures/InterfaceRouting/NOTICE-linuxwacom.md). One descriptor in `Tests/TabletKitTests/Session/TabletInputTests.swift`, from the Cintiq 24HD Touch, comes from the same database. Only tests use these.

### libwacom

Some tablet sizes in `WacomDeviceRegistry+Devices.swift` come from [libwacom](https://github.com/linuxwacom/libwacom), under this license:

> Copyright © 2011 Red Hat, Inc.
>
> Permission to use, copy, modify, distribute, and sell this software
> and its documentation for any purpose is hereby granted without
> fee, provided that the above copyright notice appear in all copies
> and that both that copyright notice and this permission notice
> appear in supporting documentation, and that the name of Red Hat
> not be used in advertising or publicity pertaining to distribution
> of the software without specific, written prior permission.  Red
> Hat makes no representations about the suitability of this software
> for any purpose.  It is provided "as is" without express or implied
> warranty.
>
> THE AUTHORS DISCLAIM ALL WARRANTIES WITH REGARD TO THIS SOFTWARE,
> INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS, IN
> NO EVENT SHALL THE AUTHORS BE LIABLE FOR ANY SPECIAL, INDIRECT OR
> CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS
> OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT,
> NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF OR IN
> CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

### Test reports

- Three tablet answers in `UCLogicTabletInfoTests.swift` and `UCLogicSessionTests.swift` come from the Linux kernel's `hid-uclogic-params-test.c`, by José Expósito, under GPL-2.0-or-later.
- Single reports and short descriptors in several decoder tests come from recordings in [hid-devices](https://github.com/bentiss/hid-devices), as do some interface lists in `Tests/Fixtures/InterfaceRouting/corpus.json`.

## Report layouts

Many decoders were written with the help of the Linux kernel and [input-wacom](https://github.com/linuxwacom/input-wacom), which are under GPL-2.0-or-later. They show which byte holds which value. The Swift code here was written for TabletKit. Comments name the Linux function that documents a layout, so a reader can check it.
