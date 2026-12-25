// Testin Mac tərəfi: əsl Link.swift planşetin əsl Link.java kodu ilə danışır.
import CryptoKit
import Foundation
import Network

@main
struct MacSide {
    static func main() async {
        do { try await run() } catch { print("✘ \(error.localizedDescription)"); exit(1) }
    }

    static func run() async throws {
        let args = CommandLine.arguments            // java, class qovluğu
        let java = Process(), pipe = Pipe()
        java.executableURL = URL(fileURLWithPath: args[1])
        java.arguments = ["-cp", args[2], "az.ekran.yansitma.TabletSide", "yes", "yes", "yes", "no", "yes"]
        java.standardOutput = pipe
        try java.run()
        defer { java.terminate() }
        Task { try? await Task.sleep(for: .seconds(40)); print("✘ vaxt bitdi"); java.terminate(); exit(1) }

        var lines = pipe.fileHandleForReading.bytes.lines.makeAsyncIterator()
        func next(_ prefix: String) async throws -> String {
            while let l = try await lines.next() {
                if l.hasPrefix("FAIL") { throw Fail(l) }
                if l.hasPrefix(prefix) { return String(l.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces) }
            }
            throw Fail("planşet tərəfi dayandı, gözlənilən: \(prefix)")
        }
        let port = NWEndpoint.Port(try await next("PORT"))!
        print("✔ yerli şəbəkə yoxlaması")

        let file = FileManager.default.temporaryDirectory.appending(path: "ekran-test-\(getpid()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let pairings = Pairings(file: file)
        let q = DispatchQueue(label: "test")
        func open(_ askCode: @escaping () async -> String?) async throws -> Link {
            let l = Link(to: .hostPort(host: "127.0.0.1", port: port), queue: q)
            do { try await l.connect(name: "Sınaq Mac", pairings: pairings, askCode: askCode) } catch { l.close(); throw error }
            return l
        }
        func readCode() async -> String? { try? await next("CODE").split(separator: " ").first.map(String.init) }
        func mustFail(_ what: String, _ askCode: @escaping () async -> String?) async throws {
            do { _ = try await open(askCode) } catch { print("✔ \(what)"); return }
            throw Fail("rədd edilməli idi: \(what)")
        }

        // 1. İlk tanışlıq və hər iki istiqamətdə şifrəli məlumat (böyük kadr da daxil).
        let first = try await open(readCode)
        guard first.fps1920 == 240, first.fps2304 == 66, first.fps2560 == 0, first.sharpWidth == 2304 else { throw Fail("dekoder məlumatı səhv oxundu") }
        for size in [1, 5_000, 1_500_000] {
            let d = Data.random(size)
            q.async { first.send(d) }
            guard try await first.receive() == Data(SHA256.hash(data: d)) else { throw Fail("\(size) bayt düzgün çatmadı") }
        }
        first.close()
        print("✔ ilk tanışlıq və şifrəli məlumat")

        // 2. Tanış cihazdan kod istənmir.
        var asked = false
        let second = try await open { asked = true; return nil }
        second.close()
        guard !asked else { throw Fail("tanış planşet üçün kod istəndi") }
        print("✔ tanış planşet kodsuz qoşulur")

        // 3–4. Səhv kod və planşetdə rədd: açar yadda qalmamalıdır.
        pairings.forgetAll()
        try await mustFail("səhv kod rədd edilir") { let c = await readCode() ?? ""; return c == "000000" ? "000001" : "000000" }
        try await mustFail("planşetdə “Rədd et” qoşulmanı dayandırır", readCode)
        let saved = try String(contentsOf: file, encoding: .utf8)
        guard saved.contains("\"keys\":{}") else { throw Fail("uğursuz tanışlıqdan sonra açar qalıb") }

        // 5. Uğursuz cəhdlərdən sonra yenidən tanışlıq işləyir.
        try await open(readCode).close()
        print("✔ yenidən tanışlıq")
    }
}
