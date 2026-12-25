// Planşetlə şifrəli bağlantı. Planşetdəki qarşılığı: android/java/.../Link.java
import CryptoKit
import Foundation
import Network

struct Fail: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

extension Data {
    init(u32 v: UInt32) { self = Swift.withUnsafeBytes(of: v.bigEndian) { Data($0) } }
    init(u16 v: Int) { self = Swift.withUnsafeBytes(of: UInt16(v).bigEndian) { Data($0) } }
    func u32(_ at: Int) -> UInt32 { self[startIndex + at ..< startIndex + at + 4].reduce(0) { $0 << 8 | UInt32($1) } }
    func u16(_ at: Int) -> Int { Int(self[startIndex + at]) << 8 | Int(self[startIndex + at + 1]) }
    func cut(_ from: Int, _ count: Int) -> Data { Data(self[startIndex + from ..< startIndex + from + count]) }
    static func random(_ n: Int) -> Data { SymmetricKey(size: .init(bitCount: n * 8)).withUnsafeBytes { Data($0) } }
}

/// Cütləşdirilmiş planşetlərin açarları. Fayl yalnız istifadəçinin özünə açıqdır (0600).
final class Pairings {
    private struct Saved: Codable { var me: Data; var keys: [String: Data] }
    private let file: URL
    private var saved: Saved
    var me: Data { saved.me }

    init(file: URL) {
        self.file = file
        saved = (try? JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))) ?? Saved(me: .random(16), keys: [:])
        write()
    }
    subscript(id: Data) -> Data? {
        get { saved.keys[id.base64EncodedString()] }
        set { saved.keys[id.base64EncodedString()] = newValue; write() }
    }
    func forgetAll() { saved.keys = [:]; write() }
    private func write() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(saved).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

final class Link: @unchecked Sendable {
    private let conn: NWConnection
    private let queue: DispatchQueue
    private var sendKey: SymmetricKey!, recvKey: SymmetricKey!
    private var sendCount: UInt64 = 0, recvCount: UInt64 = 0
    /// Planşetin video çipinin bu enlərdə (16:10) açdığı kadr sayı; dəstəkləmirsə 0.
    private(set) var fps1920 = 0, fps2304 = 0, fps2560 = 0
    /// “Ən aydın” rejimin eni: çipin bacardığı ən böyük ölçü.
    var sharpWidth: Int? { fps2560 >= 30 ? 2560 : fps2304 >= 30 ? 2304 : nil }

    init(to endpoint: NWEndpoint, queue: DispatchQueue) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let params = NWParameters(tls: nil, tcp: tcp)
        params.serviceClass = .interactiveVideo
        conn = NWConnection(to: endpoint, using: params)
        self.queue = queue
    }

    func close() { conn.cancel() }

    // MARK: Baytlar

    private func open() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            conn.stateUpdateHandler = { [conn] state in
                let result: Result<Void, Error>
                switch state {
                case .ready: result = .success(())
                case .failed(let e): result = .failure(e)
                case .cancelled: result = .failure(Fail("Planşet cavab vermədi."))
                case .waiting(let e):               // səbəbi jurnala yaz, bağlantı özü yenidən cəhd edir
                    let why = conn.currentPath.map { "\($0.status) \($0.unsatisfiedReason)" } ?? ""
                    FileHandle.standardError.write(Data("\(Date()) gözləyir: \(e) \(why)\n".utf8))
                    return
                default: return
                }
                conn.stateUpdateHandler = nil        // davam yalnız bir dəfə çağırıla bilər
                c.resume(with: result)
            }
            conn.start(queue: queue)
        }
    }

    private func read(_ n: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { c in
            conn.receive(minimumIncompleteLength: n, maximumLength: n) { data, _, _, error in
                if let data, data.count == n { c.resume(returning: data) }
                else { c.resume(throwing: error ?? Fail("Planşet bağlantını kəsdi.")) }
            }
        }
    }

    private func readRaw(max: Int) async throws -> Data {
        let n = Int(try await read(4).u32(0))
        guard n > 0, n <= max else { throw Fail("Planşetdən anlaşılmaz cavab gəldi.") }
        return try await read(n)
    }

    private func writeRaw(_ d: Data) {
        conn.send(content: Data(u32: UInt32(d.count)) + d, completion: .contentProcessed { [conn] in if $0 != nil { conn.cancel() } })
    }

    private static func nonce(_ n: UInt64) -> AES.GCM.Nonce {
        try! AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: n.bigEndian) { Data($0) })
    }

    /// Yalnız `queue` üzərindən çağırılır: sayğac heç vaxt təkrarlanmamalıdır.
    func send(_ d: Data) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let box = try? AES.GCM.seal(d, using: sendKey, nonce: Self.nonce(sendCount)) else { return }
        sendCount += 1
        writeRaw(box.ciphertext + box.tag)
    }

    private func sendAsync(_ d: Data) async {
        await withCheckedContinuation { c in queue.async { self.send(d); c.resume() } }
    }

    func receive() async throws -> Data {
        let d = try await readRaw(max: 4096)
        guard d.count > 16 else { throw Fail("Korlanmış mesaj.") }
        let box = try AES.GCM.SealedBox(nonce: Self.nonce(recvCount), ciphertext: d.dropLast(16), tag: d.suffix(16))
        recvCount += 1
        return try AES.GCM.open(box, using: recvKey)
    }

    // MARK: Tanışlıq

    /// Hər bağlantıda yeni ECDH açarı yaranır. İlk dəfə planşetdəki 6 rəqəmli kod
    /// ortada başqa cihazın olmadığını sübut edir, sonra yadda saxlanan açar bunu edir.
    func connect(name: String, pairings: Pairings, askCode: @escaping () async -> String?) async throws {
        var timer = deadline(8)
        defer { timer.cancel() }
        try await open()

        let mine = P256.KeyAgreement.PrivateKey()
        let pub = mine.publicKey.x963Representation, nonce = Data.random(16)
        let m1 = Data("EKR1".utf8) + pairings.me + Data(SHA256.hash(data: pub + nonce)) + Data(name.utf8.prefix(100))
        writeRaw(m1)
        let m2 = try await readRaw(max: 256)
        guard m2.count == 102 else { throw Fail("Planşetdəki tətbiqin versiyası uyğun deyil.") }
        let m3 = pub + nonce
        writeRaw(m3)

        let theirs = try P256.KeyAgreement.PublicKey(x963Representation: m2.cut(0, 65))
        let tablet = m2.cut(81, 16)
        fps1920 = m2.u16(98) & 0xff; fps2304 = m2.u16(98) >> 8      // 1.1-ə qədər yuxarı bayt həmişə 0 idi
        fps2560 = m2.u16(100)

        var hash = SHA256()
        for m in [m1, m2, m3] { hash.update(data: Data(u32: UInt32(m.count))); hash.update(data: m) }
        let th = Data(hash.finalize())
        let keys = try mine.sharedSecretFromKeyAgreement(with: theirs)
            .hkdfDerivedSymmetricKey(using: SHA256.self, salt: th, sharedInfo: Data("ekran1".utf8), outputByteCount: 96)
            .withUnsafeBytes { Data($0) }
        sendKey = SymmetricKey(data: keys.cut(0, 32))
        recvKey = SymmetricKey(data: keys.cut(32, 32))

        let old = m2[m2.startIndex + 97] == 1 ? pairings[tablet] : nil
        let key = SymmetricKey(data: old ?? .random(32))
        let proof = Data(HMAC<SHA256>.authenticationCode(for: Data("mac".utf8) + th, using: key))
        await sendAsync(Data([10, old == nil ? 0 : 1]) + proof)
        let reply = try await receive()
        guard reply.count >= 2, reply[0] == 11 else { throw Fail("Planşetdən anlaşılmaz cavab gəldi.") }
        if reply[1] == 1 {
            guard old != nil, reply.count == 34,
                  HMAC<SHA256>.isValidAuthenticationCode(reply.cut(2, 32), authenticating: Data("tab".utf8) + th, using: key)
            else { throw Fail("Planşet özünü təsdiqləyə bilmədi.") }
            return
        }

        timer.cancel(); timer = deadline(90)
        let code = String(format: "%06d", Data(SHA256.hash(data: Data("sas".utf8) + th)).u32(0) % 1_000_000)
        guard let typed = await askCode() else { throw CancellationError() }
        guard typed.filter(\.isNumber) == code else { throw Fail("Kod uyğun gəlmədi. Yenidən qoşul, planşetdə yeni kod görünəcək.") }
        await sendAsync(Data([12]))
        guard try await receive().first == 13 else { throw Fail("Planşetdə qoşulma qəbul edilmədi.") }
        pairings[tablet] = keys.cut(64, 32)
    }

    private func deadline(_ s: Double) -> Task<Void, Never> {
        Task { [conn] in
            try? await Task.sleep(for: .seconds(s))
            if !Task.isCancelled { conn.cancel() }
        }
    }
}
