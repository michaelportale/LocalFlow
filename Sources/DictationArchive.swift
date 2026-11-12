import Foundation

/// Opt-in local store of finished dictations for evaluation. Nothing is written unless the user enables it.
///
/// Retention follows use, with hard caps as a backstop:
/// - a dictation is deleted once a review round has consumed it (`consumed.txt`, written by bench/round.py);
/// - unconsumed dictations older than `maxAge` are deleted;
/// - if the store exceeds `maxBytes`, the oldest dictations are deleted first.
/// Pruning runs at launch and after every save; there is no background schedule.
struct DictationArchive {
    struct Entry: Codable, Equatable {
        var id: String
        var created: Date
        var split: String
        var duration: Double
        var recognizer: String
        var cleanupVersion: String
        var app: String?
        var raw: String
        var delivered: String
        var edits: [String]
        var recognitionMs: Double?
        var releaseToPasteMs: Double?
        var outcome: String?
        /// The inserted text as the user left it in the field, when edit learning observed a change.
        var edited: String?
    }

    static let defaultDirectory = PersonalVocabulary.fileURL.deletingLastPathComponent().appendingPathComponent("Evaluation", isDirectory: true)
    static let enabledKey = "archiveEnabled"
    let directory: URL
    var maxBytes: Int64 = 500 * 1_048_576
    var maxAge: TimeInterval = 30 * 86_400

    init(directory: URL = defaultDirectory) { self.directory = directory }

    /// Half of all dictations are held out for blind evaluation; the split is fixed by the id.
    static func split(for id: String) -> String {
        var hash: UInt64 = 1469598103934665603
        for byte in id.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return hash % 2 == 0 ? "dev" : "holdout"
    }

    static func makeID(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date) + "-" + UUID().uuidString.prefix(6).lowercased()
    }

    func save(_ entry: Entry, samples: [Float]) throws {
        try prepareDirectory()
        try Self.wav(samples).write(to: url(entry.id, "wav"), options: .atomic)
        do { try write(entry) } catch {
            try? FileManager.default.removeItem(at: url(entry.id, "wav"))
            throw error
        }
        _ = try? prune()
    }

    func update(_ id: String, _ change: (inout Entry) -> Void) throws {
        guard var entry = try? JSONDecoder.archive.decode(Entry.self, from: Data(contentsOf: url(id, "json"))) else { return }
        change(&entry)
        try write(entry)
    }

    func entries() -> [Entry] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { try? JSONDecoder.archive.decode(Entry.self, from: Data(contentsOf: $0)) }
            .sorted { $0.created < $1.created }
    }

    struct Usage: Equatable { var count: Int; var bytes: Int64; var unreviewedHoldout: Int }

    func usage() -> Usage {
        let consumed = consumedIDs()
        let all = entries()
        return Usage(count: all.count, bytes: all.reduce(0) { $0 + size(of: $1.id) },
                     unreviewedHoldout: all.filter { $0.split == "holdout" && !consumed.contains($0.id) }.count)
    }

    /// Deletes consumed dictations, then anything past the age cap, then the oldest until under the size cap.
    @discardableResult
    func prune(now: Date = Date()) throws -> Int {
        let consumed = consumedIDs()
        var remaining: [(Entry, Int64)] = []
        var removed = 0
        for entry in entries() {
            if consumed.contains(entry.id) || now.timeIntervalSince(entry.created) > maxAge {
                delete(entry.id)
                removed += 1
            } else {
                remaining.append((entry, size(of: entry.id)))
            }
        }
        // Audio whose metadata never got written (crash, full disk) would escape the caps: delete it.
        let known = Set(remaining.map(\.0.id))
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "wav" && !known.contains(file.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
            removed += 1
        }
        var total = remaining.reduce(Int64(0)) { $0 + $1.1 }
        for (entry, bytes) in remaining where total > maxBytes {
            delete(entry.id)
            total -= bytes
            removed += 1
        }
        return removed
    }

    func deleteAll() throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    // MARK: Files

    private func url(_ id: String, _ ext: String) -> URL { directory.appendingPathComponent("\(id).\(ext)") }

    private func consumedIDs() -> Set<String> {
        let text = (try? String(contentsOf: directory.appendingPathComponent("consumed.txt"), encoding: .utf8)) ?? ""
        return Set(text.split(whereSeparator: \.isNewline).map { String($0.split(separator: " ").first ?? "") })
    }

    private func size(of id: String) -> Int64 {
        ["wav", "json"].reduce(Int64(0)) { total, ext in
            total + ((try? FileManager.default.attributesOfItem(atPath: url(id, ext).path)[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    private func delete(_ id: String) {
        for ext in ["wav", "json"] { try? FileManager.default.removeItem(at: url(id, ext)) }
    }

    private func prepareDirectory() throws {
        if (try? FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType) == .typeSymbolicLink {
            throw PersonalVocabulary.Failure.unsafePath
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func write(_ entry: Entry) throws {
        let target = url(entry.id, "json")
        try JSONEncoder.archive.encode(entry).write(to: target, options: .atomic)
        for ext in ["json", "wav"] { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url(entry.id, ext).path) }
    }

    /// 16 kHz mono 16-bit PCM WAV.
    static func wav(_ samples: [Float]) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(16_000)); append(UInt32(32_000)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        for sample in samples { append(Int16(max(-1, min(1, sample)) * 32_767)) }
        return data
    }
}

extension JSONEncoder {
    static let archive: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
}

extension JSONDecoder {
    static let archive: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
