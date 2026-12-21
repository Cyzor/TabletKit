// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: MPL-2.0

extension WacomEvidence {
    /// Rows using the `.intuosV3` report format.
    static let intuosV3: Table = [
        0x0100: [  // Wacom One S (CTC-4110WL)
            .penPosition: .init(.hardware, [.testerHardware, .openTabletDriver]),
            .pressure: .init(.hardware, [.testerHardware, .openTabletDriver]),
        ],
        0x0102: [  // Wacom One M (CTC-6110WL)
            .penPosition: .init(.sourced, [.openTabletDriver]),
            .pressure: .init(.sourced, [.openTabletDriver]),
        ],
        0x0103: [  // Wacom One M (CTC-6110WL, Bluetooth)
            .penPosition: .init(.sourced, [.openTabletDriver]),
            .pressure: .init(.sourced, [.openTabletDriver]),
        ],
        0x0109: [  // Wacom CTK-4120
            .penPosition: .init(.recorded, [.publicRecording, .openTabletDriver]),
            .pressure: .init(.recorded, [.publicRecording, .openTabletDriver]),
            .tilt: .init(.recorded, [.publicRecording]),
        ],
        0x010A: [  // Wacom CTK-6120
            .penPosition: .init(.recorded, [.publicRecording]),
            .pressure: .init(.recorded, [.publicRecording]),
            .tilt: .init(.recorded, [.publicRecording]),
        ],
        0x040F: [  // Wacom One 14 (DTC-141)
            .penPosition: .init(.hardware, [.testerHardware]),
            .pressure: .init(.hardware, [.testerHardware]),
        ],
        0x0423: [  // Wacom One 14 Touch (DTH142)
            .penPosition: .init(.sourced, [.descriptorCorpus]),
            .pressure: .init(.sourced, [.descriptorCorpus]),
            .touch: .init(.sourced, [.descriptorCorpus]),
        ],
        0x0428: [  // Wacom One 14 Touch (DTH142E)
            .penPosition: .init(.sourced, [.descriptorCorpus]),
            .pressure: .init(.sourced, [.descriptorCorpus]),
            .touch: .init(.sourced, [.descriptorCorpus]),
        ],
        0x03E6: [  // Wacom Cintiq 16 gen 3 (DTK-168)
            .penPosition: .init(.recorded, [.publicRecording]),
            .pressure: .init(.recorded, [.publicRecording]),
            .tilt: .init(.recorded, [.publicRecording]),
        ],
        0x03F0: [  // Wacom Movink 13 (DTH-135)
            .penPosition: .init(.sourced, [.openTabletDriver]),
            .pressure: .init(.sourced, [.openTabletDriver]),
            .tabletButtons: .init(.sourced, [.libwacom]),
        ],
        0x03F5: [  // Intuos Pro S gen 3 (PTK-470)
            .penPosition: .init(.sourced, [.openTabletDriver]),
            .pressure: .init(.sourced, [.openTabletDriver]),
            .tabletButtons: .init(.sourced, [.libwacom]),
            .bluetooth: .init(.sourced, [.libwacom]),
        ],
        0x03F7: [  // Intuos Pro M gen 3 (PTK-670)
            .penPosition: .init(.sourced, [.openTabletDriver]),
            .pressure: .init(.sourced, [.openTabletDriver]),
            .bluetooth: .init(.sourced, [.libwacom]),
        ],
        0x03F9: [  // Intuos Pro L gen 3 (PTK-870)
            .penPosition: .init(.hardware, [.maintainerHardware, .openTabletDriver]),
            .pressure: .init(.hardware, [.maintainerHardware, .openTabletDriver]),
            .tilt: .init(.hardware, [.maintainerHardware]),
            .eraser: .init(.hardware, [.maintainerHardware]),
            .tabletButtons: .init(.hardware, [.maintainerHardware]),
            .dial: .init(.hardware, [.maintainerHardware]),
            .bluetooth: .init(.hardware, [.maintainerHardware, .libwacom]),
        ],
    ]
}
