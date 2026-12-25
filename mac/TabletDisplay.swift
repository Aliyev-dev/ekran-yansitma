// Planşet üçün ayrıca Mac ekranı. Buradakı pəncərə həmişə görünən sayılır,
// ona görə Mac-da başqa məkana keçəndə proqram onu çəkməyi dayandırmır.
import CoreGraphics
import Foundation

final class TabletDisplay {
    private let display: CGVirtualDisplay          // obyekt silinəndə ekran da yox olur
    var id: CGDirectDisplayID { display.displayID }

    init?(name: String) {
        // macOS yenilənib bu sinifləri silibsə, çökmək əvəzinə nil qaytar.
        for c in ["CGVirtualDisplay", "CGVirtualDisplayDescriptor", "CGVirtualDisplaySettings", "CGVirtualDisplayMode"] where NSClassFromString(c) == nil { return nil }
        let d = CGVirtualDisplayDescriptor()
        d.queue = .main
        d.name = name
        d.maxPixelsWide = 1920; d.maxPixelsHigh = 1200
        d.sizeInMillimeters = CGSize(width: 518, height: 324)      // real ölçü yazılsa, macOS Retina sayıb 960×600 seçir
        d.vendorID = 0xE4A1; d.productID = 2; d.serialNum = 1      // sabit: macOS yerini yadda saxlasın
        guard let v = CGVirtualDisplay(descriptor: d) else { return nil }
        let s = CGVirtualDisplaySettings()
        s.modes = [(1920, 1200), (1680, 1050), (1440, 900), (1280, 800)].map { CGVirtualDisplayMode(width: $0.0, height: $0.1, refreshRate: 60) }
        s.hiDPI = 0
        guard v.apply(s), v.displayID != 0 else { return nil }
        display = v
    }
}
