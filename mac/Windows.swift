// Açıq pəncərələrin siyahısı və seçilən pəncərənin planşet ekranına köçürülməsi.
// Başqa proqramın pəncərəsini tərpətmək üçün macOS “Erişilebilirlik” icazəsi istəyir.
import AppKit
import ApplicationServices

struct OpenWindow: Identifiable, @unchecked Sendable {
    let id: Int, pid: pid_t, app: String, title: String, element: AXUIElement
    var icon: NSImage? { NSRunningApplication(processIdentifier: pid)?.icon }
}

enum Windows {
    static var allowed: Bool { AXIsProcessTrusted() }
    /// macOS öz sualını yalnız bir dəfə göstərir, ona görə lazımi ayar səhifəsini də birbaşa açırıq.
    static func ask() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)      // tətbiqi siyahıya salır
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    private static func get(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    private static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = get(e, kAXPositionAttribute), let s = get(e, kAXSizeAttribute) else { return nil }
        var o = CGPoint.zero, z = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &o); AXValueGetValue(s as! AXValue, .cgSize, &z)
        return CGRect(origin: o, size: z)
    }

    /// Planşetdə olmayan pəncərələr. Yalnız indi görünən səhifələrdəkilər gəlir, macOS qalanlarını vermir.
    static func list(except display: CGRect) -> [OpenWindow] {
        var out: [OpenWindow] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != getpid() {
            let a = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(a, 0.4)                 // donmuş proqram siyahını saxlamasın
            for w in get(a, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
                guard get(w, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole, let f = frame(w), f.width > 200, f.height > 150,
                      !display.contains(CGPoint(x: f.midX, y: f.midY)) else { continue }
                let t = get(w, kAXTitleAttribute) as? String ?? ""
                out.append(OpenWindow(id: out.count, pid: app.processIdentifier, app: app.localizedName ?? "", title: t, element: w))
            }
        }
        return out
    }

    /// Pəncərəni planşet ekranına qoyur. Tam ekrandadırsa, əvvəl ondan çıxarır.
    static func move(_ w: OpenWindow, to display: CGRect) async -> Bool {
        let e = w.element
        AXUIElementSetMessagingTimeout(e, 1)
        if get(e, "AXFullScreen") as? Bool == true {
            AXUIElementSetAttributeValue(e, "AXFullScreen" as CFString, kCFBooleanFalse)
            try? await Task.sleep(for: .seconds(1.5))
        }
        var o = CGPoint(x: display.minX, y: display.minY + 30), z = CGSize(width: display.width, height: display.height - 30)
        guard let p = AXValueCreate(.cgPoint, &o), let s = AXValueCreate(.cgSize, &z) else { return false }
        for _ in 0..<4 {
            AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, p)
            AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, s)
            AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, p)
            try? await Task.sleep(for: .milliseconds(400))
            if let f = frame(e), display.contains(CGPoint(x: f.midX, y: f.midY)) {
                AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, s)      // köhnə ekranın hündürlüyü ilə məhdudlaşmışdı
                return true
            }
        }
        return false
    }
}
