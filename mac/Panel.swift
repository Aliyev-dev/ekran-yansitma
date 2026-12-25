// Menyu sətrindən açılan panelin görünüşü.
import ScreenCaptureKit
import SwiftUI

private extension Color {
    static let brand = Color(red: 0.10, green: 0.56, blue: 0.44)      // ağ yazı ilə oxunan yaşıl
}

/// Bütün düymələrin ortaq görünüşü: əsas, adi və qırmızı.
private struct Big: ButtonStyle {
    enum Kind { case main, plain, danger }
    var kind = Kind.plain, inset = 12.0
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        configuration.label
            .font(.body.weight(kind == .main ? .semibold : .medium))
            .lineLimit(1)
            .padding(.horizontal, inset)
            .frame(maxWidth: .infinity, minHeight: 38)
            .foregroundStyle(kind == .main ? Color.white : kind == .danger ? .red : .primary)
            .background(fill, in: shape)
            .overlay(shape.fill(.primary.opacity(configuration.isPressed ? 0.14 : hover && enabled ? 0.06 : 0)))
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.45)
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.12), value: hover)
    }
    private var fill: Color {
        switch kind {
        case .main: .brand
        case .plain: .primary.opacity(0.08)
        case .danger: .red.opacity(0.13)
        }
    }
}

struct Panel: View {
    @ObservedObject var model: Model
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            switch model.phase {
            case .idle: idle
            case .connecting:
                note("Planşetdə sual görünürsə, “Qəbul et” bas.")
                Button("Ləğv et") { model.userStop() }.buttonStyle(Big())
            case .code: code
            case .choose, .live, .retry: sharing
            }
            if !model.error.isEmpty {
                Label { Text(model.error).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .font(.callout).foregroundStyle(.red)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }
            Divider()
            settings
        }
        .padding(18).frame(width: 380)
        .tint(.brand)
        .onAppear { model.refreshWindows() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in model.refreshWindows() }
    }

    // MARK: Başlıq

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: model.live ? "ipad.landscape.badge.play" : "ipad.landscape")
                .font(.title2).foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(model.phase == .retry ? Color.orange : .brand, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if [.connecting, .retry].contains(model.phase) || (model.phase == .idle && model.tablets.isEmpty) { ProgressView().controlSize(.small) }
        }
        .accessibilityElement(children: .combine)
    }
    private var title: String {
        model.phase == .idle ? "Ekran Yansıtma" : model.target?.name ?? "Planşet"
    }
    private var subtitle: String {
        switch model.phase {
        case .idle: model.tablets.isEmpty ? "Planşet axtarılır…" : "Planşeti seç"
        case .connecting: "Qoşulur…"
        case .code: "Tanışlıq kodu lazımdır"
        case .choose: "Qoşuldu. Nəyi göstərək?"
        case .live: "Ekran göndərilir"
        case .retry: "Əlaqə kəsildi, yenidən qoşulur…"
        }
    }

    // MARK: Mərhələlər

    @ViewBuilder private var idle: some View {
        if model.tablets.isEmpty { note("Planşetdə Ekran Yansıtma tətbiqini aç. İkisi eyni Wi-Fi-da olmalıdır.") }
        ForEach(model.tablets) { t in
            Button { model.userConnect(t) } label: { Label(t.name, systemImage: "play.fill") }.buttonStyle(Big(kind: .main))
        }
    }

    @ViewBuilder private var code: some View {
        note("Planşetdə görünən 6 rəqəmi yaz, planşetdə isə “Qəbul et” bas.")
        TextField("000000", text: $model.code)
            .textFieldStyle(.plain).multilineTextAlignment(.center)
            .font(.system(size: 30, weight: .semibold, design: .monospaced))
            .padding(.vertical, 8)
            .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.brand, lineWidth: typing ? 2 : 0))
            .focused($typing).onAppear { typing = true }
            .accessibilityLabel("Planşetdəki 6 rəqəmli kod")
            .onChange(of: model.code) { _, new in
                let digits = String(new.filter { ("0"..."9").contains($0) }.prefix(6))
                if digits != new { model.code = digits }
            }
            .onSubmit { model.submitCode() }
        HStack {
            Button("Ləğv et") { model.userStop() }.buttonStyle(Big())
            Button("Təsdiqlə") { model.submitCode() }.buttonStyle(Big(kind: .main)).disabled(model.code.count != 6)
        }
    }

    @ViewBuilder private var sharing: some View {
        if model.live {
            HStack(spacing: 8) {
                tile("\(model.stats.fps)", "kadr/s")
                tile("\(model.stats.delay) ms", "gecikmə")
                tile(String(format: "%.1f", model.stats.megabits), "Mbit/s")
                tile(model.stats.width == 0 ? "–" : "\(model.stats.width)×\(model.stats.height)", "ölçü")
            }
        }
        if model.ownOn { windows } else { sources }
        VStack(alignment: .leading, spacing: 6) {
            Picker("Görüntü", selection: $model.sharp) {
                Text("Axıcı").tag(false)
                Text("Ən aydın").tag(true)
            }.pickerStyle(.segmented).labelsHidden().disabled(model.sharpWidth == nil)
            caption(model.sharpWidth == nil ? "Bu planşetin video çipi daha aydın görüntünü açmır."
                    : model.sharp ? "\(size(model.sharpWidth)): yazı daha aydındır, Wi-Fi-a yük artır."
                    : "1920×1200: hərəkət daha axıcıdır.")
        }
        Button { model.userStop() } label: { Label("Dayandır", systemImage: "stop.fill") }.buttonStyle(Big(kind: .danger))
    }

    @ViewBuilder private var sources: some View {
        Button { model.useOwnDisplay() } label: { Label("Planşeti ayrıca ekran et", systemImage: "rectangle.badge.plus") }
            .buttonStyle(Big(kind: .main))
        if model.needsPermission {
            caption("Ayarlarda “Ekran Yansitma” düyməsini yandır, sonra tətbiqi yenidən aç. Qalanını özü edəcək.")
            HStack {
                Button("1. Ayarları aç") { model.openPermission() }.buttonStyle(Big())
                Button("2. Yenidən aç") { model.relaunch() }.buttonStyle(Big())
            }
        }
        caption("Və ya mövcud olanı göstər:")
        HStack(spacing: 8) {
            choice("Ekran", "display", .display)
            choice("Pəncərə", "macwindow", .window)
            choice("Proqram", "square.grid.2x2", .application)
        }
    }

    @ViewBuilder private var windows: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Planşet Mac-ın hansı tərəfindədir?").font(.headline)
            HStack(spacing: 6) {
                place(.left, "Solda", "arrow.left")
                place(.right, "Sağda", "arrow.right")
                place(.up, "Yuxarıda", "arrow.up")
                place(.down, "Aşağıda", "arrow.down")
            }
            caption("Pəncərəni başlığından tutub bu tərəfə sürüşdür, planşetə keçəcək.")
        }
        HStack {
            Text("Planşetə göndər").font(.headline)
            Spacer()
            Button { model.refreshWindows() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless).help("Siyahını yenilə").accessibilityLabel("Siyahını yenilə")
        }
        if !model.canMove {
            caption("Bir kliklə göndərmək üçün açılan ayarda + basıb Applications qovluğundan “Ekran Yansitma” seç. Siyahıda varsa, yandır.")
            Button("Ayarlarda icazəni aç") { model.askToMove() }.buttonStyle(Big())
        } else if model.windows.isEmpty {
            caption("Göndəriləcək açıq pəncərə yoxdur.")
        }
        if !model.windows.isEmpty {
            VStack(spacing: 6) {
                ForEach(model.windows.prefix(8)) { w in
                    Button { model.send(w) } label: {
                        HStack(spacing: 8) {
                            if let icon = w.icon { Image(nsImage: icon).resizable().frame(width: 20, height: 20) }
                            Text(w.title.isEmpty ? w.app : w.title).truncationMode(.tail)
                            Spacer(minLength: 4)
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(Big()).help("\(w.app): \(w.title)").accessibilityLabel("\(w.app) \(w.title), planşetə göndər")
                }
            }
        }
        Button("Başqa üsul seç") { model.leaveOwn() }.buttonStyle(.link).font(.callout)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("Planşet görünəndə özü qoşul", $model.auto)
            row("Mac açılanda işə düş", Binding(get: { model.atLogin }, set: { model.setAtLogin($0) }))
            HStack {
                Button("Planşetləri unut") { model.forget() }
                Spacer()
                Button("Çıx") { model.stop(); NSApp.terminate(nil) }
            }.buttonStyle(.link).font(.callout)
        }
    }

    // MARK: Hissələr

    private func size(_ width: Int?) -> String { width.map { "\($0)×\($0 * 10 / 16)" } ?? "" }
    private func row(_ text: String, _ on: Binding<Bool>) -> some View {
        HStack { Text(text); Spacer(); Toggle(text, isOn: on).labelsHidden().toggleStyle(.switch).controlSize(.small) }
    }
    private func note(_ t: String) -> some View { Text(t).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func caption(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func tile(_ value: String, _ name: String) -> some View {
        VStack(spacing: 1) {
            Text(value).font(.callout.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            Text(name).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 42)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityElement(children: .combine)
    }
    private func place(_ side: Side, _ name: String, _ icon: String) -> some View {
        Button { model.place(side) } label: {
            VStack(spacing: 3) { Image(systemName: icon); Text(name).font(.caption).minimumScaleFactor(0.8) }.padding(.vertical, 6)
        }
        .buttonStyle(Big(kind: model.side == side ? .main : .plain, inset: 4))
        .accessibilityLabel("Planşet \(name.lowercased())").accessibilityAddTraits(model.side == side ? .isSelected : [])
    }
    private func choice(_ name: String, _ icon: String, _ style: SCShareableContentStyle) -> some View {
        Button { model.pick(style) } label: {
            VStack(spacing: 4) { Image(systemName: icon).font(.title3); Text(name).font(.callout) }.padding(.vertical, 8)
        }.buttonStyle(Big())
    }
}
