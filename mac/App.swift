import Network
import ScreenCaptureKit
import ServiceManagement
import SwiftUI

@main
struct EkranApp: App {
    @StateObject private var model = Model()
    var body: some Scene {
        // Proqram menyu sətrində yaşayır. Pəncərə yalnız tətbiq ikinci dəfə açılanda çıxır.
        MenuBarExtra { Panel(model: model) } label: {
            Image(systemName: model.live ? "ipad.landscape.badge.play" : "ipad.landscape")
        }.menuBarExtraStyle(.window)
        Window("Ekran Yansıtma", id: "main") { Panel(model: model) }
            .windowResizability(.contentSize).defaultLaunchBehavior(.suppressed)
    }
}

struct Tablet: Identifiable, Hashable {
    let name: String, endpoint: NWEndpoint
    var id: String { name }
}

@MainActor
final class Model: NSObject, ObservableObject, SCContentSharingPickerObserver, SCStreamDelegate {
    enum Phase { case idle, connecting, code, choose, live, retry }
    @Published var tablets: [Tablet] = []
    @Published var phase = Phase.idle
    @Published var target: Tablet?
    @Published var error = ""
    @Published var stats = Stats()
    @Published var code = ""
    @Published var sharpAllowed = false
    @Published var sharp = UserDefaults.standard.bool(forKey: "sharp") {
        didSet {
            UserDefaults.standard.set(sharp, forKey: "sharp")
            if let link { streamer.attach(link, sharp: useSharp) }
            Task { await applyFilter() }
        }
    }
    var live: Bool { phase == .live }
    private var useSharp: Bool { sharp && sharpAllowed }

    private let pairings = Pairings(file: .applicationSupportDirectory.appending(path: "EkranYansitma/pairings.json"))
    private let streamer = Streamer()
    private var browser: NWBrowser?
    private var link: Link?
    private var job: Task<Void, Never>?
    private var stream: SCStream?
    private var filter: SCContentFilter?
    private var codeReply: CheckedContinuation<String?, Never>?
    private var awake: NSObjectProtocol?
    private var own: TabletDisplay?
    @Published var ownOn = false
    private var lastStop = Date.distantPast
    /// Planşetdə tətbiq açılanda özü qoşulur. “Dayandır” basılanda növbəti seçimə qədər gözləyir.
    @Published var auto = UserDefaults.standard.object(forKey: "auto") as? Bool ?? true {
        didSet { UserDefaults.standard.set(auto, forKey: "auto"); resume() }
    }
    @Published var atLogin = SMAppService.mainApp.status == .enabled
    private var paused = false, quiet = false
    @Published var needsPermission = false

    override init() {
        super.init()
        let picker = SCContentSharingPicker.shared
        var c = SCContentSharingPickerConfiguration()
        c.allowedPickerModes = [.singleDisplay, .singleApplication, .singleWindow, .multipleApplications, .multipleWindows]
        c.excludedBundleIDs = [Bundle.main.bundleIdentifier ?? ""]
        picker.defaultConfiguration = c
        picker.add(self)
        streamer.onStats = { s in Task { @MainActor [weak self] in self?.stats = s } }
        streamer.onDead = { Task { @MainActor [weak self] in self?.link?.close() } }
        browse()
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in Task { @MainActor [weak self] in self?.resume() } }
    }

    func setAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { self.error = "Avtomatik açılma dəyişmədi: \(error.localizedDescription)" }
        atLogin = SMAppService.mainApp.status == .enabled
    }

    private func browse() {
        let b = NWBrowser(for: .bonjour(type: "_ekranyansitma._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { results, _ in
            let found = results.compactMap { r -> Tablet? in
                guard case .service(let name, _, _, _) = r.endpoint else { return nil }
                return Tablet(name: name, endpoint: r.endpoint)
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.tablets = found.sorted { $0.name < $1.name }
                self.resume()
            }
        }
        b.stateUpdateHandler = { state in
            guard case .failed = state else { return }
            Task { @MainActor [weak self] in try? await Task.sleep(for: .seconds(2)); self?.browse() }
        }
        b.start(queue: .main)
        browser = b
    }

    // MARK: Qoşulma

    /// Son planşet görünəndə ona özü qoşulur.
    private func resume() {
        guard phase == .idle, auto, !paused,
              let t = tablets.first(where: { $0.name == UserDefaults.standard.string(forKey: "lastTablet") }) else { return }
        connect(t)
        quiet = true
    }
    func userConnect(_ t: Tablet) { paused = false; connect(t) }
    func userStop() { paused = true; stop() }
    func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    func connect(_ t: Tablet) {
        stop()
        target = t
        quiet = false
        error = ""
        phase = .connecting                  // dərhal: yoxsa siyahı yenilənəndə ikinci dəfə qoşulur
        job = Task { await run(t) }
    }

    private func run(_ t: Tablet) async {
        var hadPicture = false, tries = 0
        while !Task.isCancelled {
            phase = hadPicture ? .retry : .connecting
            let l = Link(to: t.endpoint, queue: streamer.q)
            link = l
            do {
                try await l.connect(name: Host.current().localizedName ?? "Mac", pairings: pairings) { await self.askCode() }
                try Task.checkCancellation()
                tries = 0; paused = false
                sharpAllowed = l.fps2560 >= 30
                streamer.attach(l, sharp: useSharp)
                UserDefaults.standard.set(t.name, forKey: "lastTablet")
                if filter == nil {
                    phase = .choose
                    if auto || UserDefaults.standard.bool(forKey: "wantOwn"), CGPreflightScreenCaptureAccess() { useOwnDisplay() }
                } else { phase = .live; await applyFilter() }
                hadPicture = true
                while true { streamer.handle(try await l.receive()) }
            } catch {
                FileHandle.standardError.write(Data("\(Date()) bağlantı: \(error) ləğv=\(Task.isCancelled)\n".utf8))
                l.close()
                streamer.detach()
                if Task.isCancelled { return }
                tries += 1
                if !hadPicture || tries > 15 {
                    let text = error is CancellationError || quiet ? "" : error.localizedDescription
                    stop()
                    self.error = text
                    return
                }
                try? await Task.sleep(for: .seconds(2))     // Wi-Fi kəsildi: özü yenidən qoşulur
            }
        }
    }

    private func askCode() async -> String? {
        phase = .code
        paused = true; quiet = false         // kod alınmasa, hər 10 saniyədə yenidən soruşma
        code = ""
        return await withCheckedContinuation { codeReply = $0 }
    }
    func submitCode() { phase = .connecting; codeReply?.resume(returning: code); codeReply = nil }

    func stop() {
        job?.cancel(); job = nil
        codeReply?.resume(returning: nil); codeReply = nil
        link?.close(); link = nil
        streamer.detach(); streamer.clear()
        if let s = stream { Task { try? await s.stopCapture() } }
        stream = nil; filter = nil
        dropOwn()
        SCContentSharingPicker.shared.isActive = false
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = nil
        stats = Stats()
        phase = .idle
    }
    func forget() { stop(); pairings.forgetAll() }

    // MARK: Nə paylaşılır

    /// Planşeti ayrıca Mac ekranı edir: pəncərələri ora sürüşdürmək olur.
    func useOwnDisplay() {
        guard !ownOn else { return }
        error = ""
        // Bu ekranı seçim pəncərəsiz götürmək üçün “Ekran yazma” icazəsi lazımdır.
        guard CGPreflightScreenCaptureAccess() else {
            UserDefaults.standard.set(true, forKey: "wantOwn")
            if !needsPermission { CGRequestScreenCaptureAccess() }      // pəncərə hər basışda təkrar çıxmasın
            needsPermission = true
            return
        }
        needsPermission = false
        UserDefaults.standard.set(false, forKey: "wantOwn")
        guard let d = TabletDisplay(name: "Planşet ekranı") else {
            error = "Bu macOS versiyasında planşet ekranı yaradılmadı. Ekran, Pəncərə və Proqram işləyir."
            return
        }
        SCContentSharingPicker.shared.isActive = false      // macOS menyusundan təsadüfən dəyişməsin
        own = d; ownOn = true
        Task {
            do {
                var found: SCDisplay?
                for _ in 0..<20 where found == nil {        // macOS yeni ekranı bir az gec göstərir
                    try await Task.sleep(for: .milliseconds(250))
                    found = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false).displays.first { $0.displayID == d.id }
                }
                guard own === d, phase == .choose || phase == .live || phase == .retry else { return }
                guard let found else { throw Fail("yeni ekran tapılmadı") }
                if let s = stream { stream = nil; try? await s.stopCapture() }
                streamer.clear()
                filter = SCContentFilter(display: found, excludingWindows: [])
                if phase == .choose { phase = .live }
                await applyFilter()
                refreshWindows()
            } catch {
                guard own === d else { return }
                dropOwn()
                self.error = "Planşet ekranı açılmadı: \(error.localizedDescription)"
            }
        }
    }
    private func dropOwn() {
        if own != nil { log("planşet ekranı bağlandı, mərhələ=\(phase)") }
        own = nil; ownOn = false; windows = []
    }
    /// Planşet ekranından bilərəkdən çıxış: Ekran, Pəncərə, Proqram düymələri yalnız bundan sonra görünür.
    func leaveOwn() {
        let s = stream
        stream = nil; filter = nil
        if let s { Task { try? await s.stopCapture() } }
        streamer.clear(); dropOwn()
        phase = .choose
    }

    // MARK: Pəncərəni planşetə göndər

    @Published var windows: [OpenWindow] = []
    @Published var canMove = Windows.allowed
    func refreshWindows() {
        canMove = Windows.allowed
        guard let own, canMove else { windows = []; return }
        let area = CGDisplayBounds(own.id)
        Task { let l = await Task.detached { Windows.list(except: area) }.value; if ownOn { windows = l } }
    }
    func send(_ w: OpenWindow) {
        guard let own else { return }
        let area = CGDisplayBounds(own.id)
        error = ""
        Task {
            let ok = await Task.detached { await Windows.move(w, to: area) }.value
            if !ok { error = "\(w.app) pəncərəsi keçmədi. Onu əl ilə sürüşdür." }
            refreshWindows()
        }
    }
    private func log(_ t: String) { FileHandle.standardError.write(Data("\(Date()) \(t)\n".utf8)) }
    func openPermission() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    func pick(_ style: SCShareableContentStyle? = nil) {
        let p = SCContentSharingPicker.shared
        error = ""
        p.isActive = true
        // Paylaşma gedirsə, macOS pəncərəni yalnız həmin axın üçün açır; adi present() heç nə göstərmir.
        if let stream {
            p.setConfiguration(p.defaultConfiguration, for: stream)
            if let style { p.present(for: stream, using: style) } else { p.present(for: stream) }
        } else if let style { p.present(using: style) } else { p.present() }
    }

    private func config(_ f: SCContentFilter) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        let w = f.contentRect.width * CGFloat(f.pointPixelScale), h = f.contentRect.height * CGFloat(f.pointPixelScale)
        let (mw, mh): (CGFloat, CGFloat) = useSharp ? (2560, 1600) : (1920, 1200)
        let k = min(1, mw / max(w, 1), mh / max(h, 1))
        c.width = max(64, Int(w * k) / 2 * 2)
        c.height = max(64, Int(h * k) / 2 * 2)
        let top = useSharp ? link?.fps2560 : link?.fps1920
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(min(60, max(30, top ?? 30))))
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.queueDepth = 6
        c.showsCursor = true
        return c
    }

    private func applyFilter() async {
        guard let filter else { return }
        do {
            if let stream {
                try await stream.updateContentFilter(filter)
                try await stream.updateConfiguration(config(filter))
            } else {
                let s = SCStream(filter: filter, configuration: config(filter), delegate: self)
                try s.addStreamOutput(streamer, type: .screen, sampleHandlerQueue: streamer.q)
                stream = s
                try await s.startCapture()
                awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Ekran yansıdılır")
            }
        } catch {
            stream = nil; self.filter = nil
            streamer.clear()
            dropOwn()
            if phase == .live { phase = .choose }
            self.error = "Ekran götürülmədi, yenidən seç: \(error.localizedDescription)"
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in
            guard phase == .choose || phase == .live || phase == .retry else { return }
            if own != nil, let s = self.stream { self.stream = nil; try? await s.stopCapture(); streamer.clear() }
            self.filter = filter
            if phase == .choose { phase = .live }
            await applyFilter()
            dropOwn()          // pəncərələr özü Mac ekranına qayıdır
        }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {}
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in self.error = "Seçim pəncərəsi açılmadı: \(error.localizedDescription)" }
    }
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        // Seçilən pəncərə bağlandı və ya macOS paylaşmanı dayandırdı.
        Task { @MainActor in
            guard self.stream === stream else { return }
            log("axın dayandı: \(error)")
            self.stream = nil
            // Planşet ekranı açıqdırsa, onu bağlama (pəncərələr geri atılır), axını yenidən başlat.
            if own != nil, filter != nil, (error as NSError).code != SCStreamError.Code.userStopped.rawValue, Date().timeIntervalSince(lastStop) > 5 {
                lastStop = Date()
                try? await Task.sleep(for: .seconds(1))
                if own != nil, self.stream == nil, phase == .live { await applyFilter() }
                return
            }
            self.filter = nil
            streamer.clear()
            dropOwn()
            if phase == .live { phase = .choose; self.error = "Paylaşma dayandı. Başqa ekran və ya proqram seç." }
        }
    }
}

struct Panel: View {
    @ObservedObject var model: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.phase {
            case .idle:
                Text("Hansı planşetə göndərək?").font(.headline)
                if model.tablets.isEmpty {
                    HStack { ProgressView().controlSize(.small); Text("Planşet axtarılır…") }
                    Text("Planşetdə Ekran Yansıtma tətbiqini aç. İkisi eyni Wi-Fi-da olmalıdır.").foregroundStyle(.secondary)
                }
                ForEach(model.tablets) { t in
                    Button { model.userConnect(t) } label: { Label(t.name, systemImage: "ipad.landscape").frame(maxWidth: .infinity) }
                        .controlSize(.large)
                }
            case .connecting:
                HStack { ProgressView().controlSize(.small); Text("\(model.target?.name ?? "") ilə qoşulur…") }
                Text("Planşetdə sual görünürsə, “Qəbul et” bas.").foregroundStyle(.secondary)
                Button("Ləğv et") { model.userStop() }
            case .code:
                Text("Planşetdə görünən kodu yaz").font(.headline)
                TextField("6 rəqəm", text: $model.code).font(.title2.monospacedDigit()).onSubmit { model.submitCode() }
                HStack {
                    Button("Təsdiqlə") { model.submitCode() }.buttonStyle(.borderedProminent).disabled(model.code.count < 6)
                    Button("Ləğv et") { model.userStop() }
                }
            case .choose, .live, .retry:
                Label(title, systemImage: model.live ? "checkmark.circle.fill" : "circle.dotted").font(.headline)
                if model.live {
                    Text("\(model.stats.width)×\(model.stats.height) · \(model.stats.fps) kadr/s · gecikmə \(model.stats.delay) ms · \(model.stats.megabits, specifier: "%.1f") Mbit/s")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Button { model.useOwnDisplay() } label: {
                    Label(model.ownOn ? "Planşet ekranı açıqdır" : "Planşet ekranı (ayrıca ekran)", systemImage: "rectangle.badge.plus").frame(maxWidth: .infinity)
                }.controlSize(.large).buttonStyle(.borderedProminent).disabled(model.ownOn)
                Text(model.ownOn ? "Buradakı pəncərə Mac-da səhifə dəyişəndə də işləyir." : "Mac-da səhifə dəyişəndə donmur.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.needsPermission {
                    Text("1. Ayarlarda “Ekran Yansitma” düyməsini yandır.\n2. Tətbiqi yenidən aç, qalanını özü edəcək.").font(.caption).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("1. Ayarları aç") { model.openPermission() }
                        Button("2. Yenidən aç") { model.relaunch() }
                    }
                }
                if model.ownOn {
                    Text("Planşetə göndər:").font(.headline)
                    if !model.canMove {
                        Text("Pəncərəni planşetə sürüşdür. Bir kliklə göndərmək üçün isə bir dəfə icazə lazımdır.").font(.caption).fixedSize(horizontal: false, vertical: true)
                        Button("İcazə pəncərəsini aç") { Windows.ask() }
                    } else if model.windows.isEmpty {
                        Text("Göndəriləcək açıq pəncərə yoxdur.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(model.windows.prefix(8)) { w in
                        Button { model.send(w) } label: {
                            Text(w.title.isEmpty ? w.app : "\(w.app): \(w.title)").lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    Button("Planşet ekranını bağla, başqa üsul seç") { model.leaveOwn() }.buttonStyle(.link).font(.caption)
                } else {
                    Text("Və ya mövcud olanı göstər:")
                    HStack {
                        choice("Ekran", "display", .display)
                        choice("Pəncərə", "macwindow", .window)
                        choice("Proqram", "square.grid.2x2", .application)
                    }
                }
                Picker("Görüntü", selection: $model.sharp) {
                    Text("Axıcı").tag(false)
                    Text("Ən aydın").tag(true)
                }.pickerStyle(.segmented).disabled(!model.sharpAllowed)
                Button("Dayandır", role: .destructive) { model.userStop() }
            }
            if !model.error.isEmpty { Text(model.error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Divider()
            Toggle("Planşet görünəndə özü qoşul", isOn: $model.auto)
            Toggle("Mac açılanda işə düş", isOn: Binding(get: { model.atLogin }, set: { model.setAtLogin($0) }))
            HStack {
                Button("Planşetləri unut") { model.forget() }
                Spacer()
                Button("Çıx") { model.stop(); NSApp.terminate(nil) }
            }.buttonStyle(.link)
        }.padding(20).frame(width: 380)
            .onAppear { model.refreshWindows() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in model.refreshWindows() }
    }
    private func choice(_ name: String, _ icon: String, _ style: SCShareableContentStyle) -> some View {
        Button { model.pick(style) } label: { Label(name, systemImage: icon).frame(maxWidth: .infinity) }
            .controlSize(.large)
    }
    private var title: String {
        switch model.phase {
        case .live: "\(model.target?.name ?? "") planşetinə göndərilir"
        case .retry: "Əlaqə kəsildi, yenidən qoşulur…"
        default: "Qoşuldu. Nəyi göstərək?"
        }
    }
}
