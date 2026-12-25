// Planşet üçün ayrıca Mac ekranı. Buradakı pəncərə həmişə görünən sayılır,
// ona görə Mac-da başqa məkana keçəndə proqram onu çəkməyi dayandırmır.
import CoreGraphics
import Foundation

@MainActor
final class TabletDisplay {
    private let display: CGVirtualDisplay          // obyekt silinəndə ekran da yox olur
    let id: CGDirectDisplayID

    init?(name: String) {
        // macOS yenilənib bu sinifləri silibsə, çökmək əvəzinə nil qaytar.
        for c in ["CGVirtualDisplay", "CGVirtualDisplayDescriptor", "CGVirtualDisplaySettings", "CGVirtualDisplayMode"] where NSClassFromString(c) == nil { return nil }
        let d = CGVirtualDisplayDescriptor()
        d.queue = .main
        d.name = name
        d.maxPixelsWide = 2560; d.maxPixelsHigh = 1600
        d.sizeInMillimeters = CGSize(width: 518, height: 324)      // real ölçü yazılsa, macOS özü xırda Retina rejimi seçir
        d.vendorID = 0xE4A1; d.productID = 3; d.serialNum = 1      // sabit: macOS yerini yadda saxlasın
        guard let v = CGVirtualDisplay(descriptor: d) else { return nil }
        let s = CGVirtualDisplaySettings()
        // Bütün rejimlər əvvəlcədən verilir: sonradan dəyişəndə macOS siyahını gec yeniləyir.
        s.modes = [(2560, 1600), (2304, 1440), (1920, 1200), (1680, 1050), (1440, 900), (1280, 800), (1152, 720)].map { CGVirtualDisplayMode(width: $0.0, height: $0.1, refreshRate: 60) }
        s.hiDPI = 1
        guard v.apply(s), v.displayID != 0 else { return nil }
        display = v
        id = v.displayID
    }

    /// Aydın: verilən piksel eni Retina kimi, yazı ölçüsü onun yarısı qədər. nil: axıcı, 1920×1200.
    /// İstifadəçinin Sistem Ayarlarında seçdiyi uyğun kiçik rejimə toxunmur.
    func use(sharp: Int?) async {
        func fits(_ m: CGDisplayMode) -> Bool {
            if let sharp { return m.pixelWidth == sharp && m.width == sharp / 2 }
            return m.width <= 1920 && m.pixelWidth == m.width
        }
        for _ in 0..<15 {
            if let now = CGDisplayCopyDisplayMode(id), fits(now) { return }
            let all = CGDisplayCopyAllDisplayModes(id, [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary) as? [CGDisplayMode] ?? []
            if let m = all.first(where: { fits($0) && $0.width == sharp.map { $0 / 2 } ?? 1920 }) { CGDisplaySetDisplayMode(id, m, nil) }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
}
