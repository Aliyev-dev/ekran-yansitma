// Planşet ekranının Mac ekranına görə yeri: pəncərə məhz o tərəfə sürüşdürüləndə planşetə keçir.
import CoreGraphics

enum Side: String, CaseIterable {
    case left, right, up, down

    /// Əsas götürülən ekran: Mac-ın öz ekranı, bağlıdırsa, menyu sətri olan ekran.
    private static func others(than id: CGDirectDisplayID) -> (mac: CGDirectDisplayID, rest: [CGDirectDisplayID])? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &n) == .success else { return nil }
        let all = ids.prefix(Int(n)).filter { $0 != id }
        guard let mac = all.first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? all.first(where: { CGDisplayIsMain($0) != 0 }) ?? all.first else { return nil }
        return (mac, all.filter { $0 != mac })
    }

    /// Ekranın indiki yeri (Sistem Ayarlarında dəyişdirilmiş də ola bilər).
    static func current(of id: CGDirectDisplayID) -> Side? {
        guard let mac = others(than: id)?.mac else { return nil }
        let m = CGDisplayBounds(mac), t = CGDisplayBounds(id)
        if t.maxX <= m.minX { return .left }
        if t.minX >= m.maxX { return .right }
        return t.midY < m.midY ? .up : .down
    }

    /// Mac ekranına bitişik yer, ortadan düzləndirilmiş.
    func rect(for size: CGSize, beside m: CGRect) -> CGRect {
        let o = switch self {
        case .left: CGPoint(x: m.minX - size.width, y: m.midY - size.height / 2)
        case .right: CGPoint(x: m.maxX, y: m.midY - size.height / 2)
        case .up: CGPoint(x: m.midX - size.width / 2, y: m.minY - size.height)
        case .down: CGPoint(x: m.midX - size.width / 2, y: m.maxY)
        }
        return CGRect(origin: CGPoint(x: o.x.rounded(), y: o.y.rounded()), size: size)
    }

    /// Planşeti bu tərəfə qoyur. Orada başqa ekran (məsələn, televizor) varsa, onu planşetin arxasına çəkir.
    @discardableResult
    func place(_ id: CGDirectDisplayID) -> Bool {
        guard let (mac, rest) = Side.others(than: id) else { return false }
        let t = rect(for: CGDisplayBounds(id).size, beside: CGDisplayBounds(mac))
        var c: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&c) == .success else { return false }
        CGConfigureDisplayOrigin(c, id, Int32(t.minX), Int32(t.minY))
        for other in rest {
            let o = CGDisplayBounds(other)
            guard o.intersects(t) else { continue }
            let p = switch self {
            case .left: CGPoint(x: t.minX - o.width, y: o.minY)
            case .right: CGPoint(x: t.maxX, y: o.minY)
            case .up: CGPoint(x: o.minX, y: t.minY - o.height)
            case .down: CGPoint(x: o.minX, y: t.maxY)
            }
            CGConfigureDisplayOrigin(c, other, Int32(p.x), Int32(p.y))
        }
        return CGCompleteDisplayConfiguration(c, .permanently) == .success
    }
}
