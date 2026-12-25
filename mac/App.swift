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
    @Published var sharpWidth: Int?          // nil: planşet daha aydın görüntünü açmır
    @Published var sharp = UserDefaults.standard.bool(forKey: "sharp") {
        didSet {
            UserDefaults.standard.set(sharp, forKey: "sharp")
            if let link, live || phase == .choose { streamer.attach(link, sharp: useSharp != nil) }
            Task { await resize() }             // yenidən qoşulanda açar hələ yoxdur, onda run() özü tətbiq edir
        }
    }
    var live: Bool { phase == .live }
    private var useSharp: Int? { sharp ? sharpWidth : nil }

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
    private var resizing = false
    private var waiting: Task<Void, Never>?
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
        streamer.onStats = { [weak self] s in Task { @MainActor [weak self] in self?.stats = s } }
        streamer.onDead = { [weak self] in Task { @MainActor [weak self] in self?.link?.close() } }
        browse()
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in Task { @MainActor [weak self] in self?.resume() } }
    }

    func setAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { self.error = "Avtomatik açılma dəyişmədi: \(error.localizedDescription)" }
        atLogin = SMAppService.mainApp.status == .enabled
    }

    private func browse() {
        let b = NWBrowser(for: .bonjour(type: "_ekranyansitma._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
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
        b.stateUpdateHandler = { [weak self] state in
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
                sharpWidth = l.sharpWidth
                streamer.attach(l, sharp: useSharp != nil)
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
                if link === l { streamer.detach() }         // ləğv olunan köhnə qoşulma yenisini kəsməsin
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
    func submitCode() {
        guard code.count == 6, codeReply != nil else { return }
        phase = .connecting; codeReply?.resume(returning: code); codeReply = nil
    }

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
                let want = useSharp
                let f = try await ownFilter(d)
                guard own === d, phase == .choose || phase == .live || phase == .retry else { return }
                if let s = stream { stream = nil; try? await s.stopCapture() }
                streamer.clear()
                filter = f
                if phase == .choose { phase = .live }
                await applyFilter()
                if want != useSharp { await resize() }      // ekran açılarkən seçim dəyişib
                refreshWindows()
            } catch {
                guard own === d else { return }
                dropOwn()
                self.error = "Planşet ekranı açılmadı: \(error.localizedDescription)"
            }
        }
    }
    /// Planşet ekranını seçilən aydınlığa keçirir və onu götürmək üçün filtr hazırlayır.
    private func ownFilter(_ d: TabletDisplay) async throws -> SCContentFilter {
        await d.use(sharp: useSharp)
        for _ in 0..<20 {                           // macOS yeni ekranı və ölçüsünü bir az gec göstərir
            let all = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false).displays
            if let found = all.first(where: { $0.displayID == d.id }), found.width == Int(CGDisplayBounds(d.id).width) {
                restoreSide()                       // yeni ekranın və ya ölçünün yerini macOS dəyişə bilər
                return SCContentFilter(display: found, excludingWindows: [])
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw Fail("yeni ekran tapılmadı")
    }
    /// “Axıcı / Ən aydın” dəyişəndə.
    private func resize() async {
        guard !resizing else { return }             // gedən dəyişiklik aşağıda son seçimi özü götürür
        resizing = true
        defer { resizing = false }
        while true {
            let want = useSharp
            if let d = own, filter != nil {
                do {
                    let f = try await ownFilter(d)
                    guard own === d else { return }
                    filter = f
                } catch { self.error = "Görüntü ölçüsü dəyişmədi: \(error.localizedDescription)" }
            }
            await applyFilter()
            if want == useSharp { break }
        }
        refreshWindows()
    }
    private func dropOwn() {
        if own != nil { log("planşet ekranı bağlandı, mərhələ=\(phase)") }
        own = nil; ownOn = false; windows = []; side = nil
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
    /// Planşet Mac-ın hansı tərəfindədir. Seçim yadda qalır, növbəti qoşulmada da tətbiq olunur.
    @Published private(set) var side: Side?
    func place(_ s: Side) {
        guard let own else { return }
        error = ""
        if s.place(own.id) { UserDefaults.standard.set(s.rawValue, forKey: "side") } else { error = "Planşetin yeri dəyişmədi. Sistem Ayarları → Ekranlar bölməsindən yoxla." }
        refreshWindows()
    }
    private func restoreSide() {
        guard let own, let s = Side(rawValue: UserDefaults.standard.string(forKey: "side") ?? ""), Side.current(of: own.id) != s else { return }
        s.place(own.id)
    }

    /// Ayarı açır və icazə verilən kimi siyahını özü göstərir.
    func askToMove() {
        Windows.ask()
        waiting?.cancel()
        waiting = Task {
            for _ in 0..<180 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                if Windows.allowed { refreshWindows(); return }
            }
        }
    }
    func refreshWindows() {
        canMove = Windows.allowed
        if let own, !resizing, filter != nil {
            side = Side.current(of: own.id)
            if let side { UserDefaults.standard.set(side.rawValue, forKey: "side") }      // Sistem Ayarlarında dəyişibsə, onu saxla
        }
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
        let mw = CGFloat(useSharp ?? 1920), mh = mw * 10 / 16
        let k = min(1, mw / max(w, 1), mh / max(h, 1))
        c.width = max(64, Int(w * k) / 2 * 2)
        c.height = max(64, Int(h * k) / 2 * 2)
        let top = useSharp == 2560 ? link?.fps2560 : useSharp == 2304 ? link?.fps2304 : link?.fps1920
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
