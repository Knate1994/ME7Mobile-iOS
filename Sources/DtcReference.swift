import Foundation
import Combine

/// Code descriptions stay on the phone. The built-in definitions always win.
/// Both tables have the same schema; an optional personal table may be bundled
/// locally or loaded from Files. No filenames or paths are accepted from JSON.
final class DtcReference: ObservableObject {
    struct Table: Codable {
        let version: Int
        let labels: [String: String]
        let legacy: Set<String>

        static let empty = Table(version: 1, labels: [:], legacy: [])

        static func read(_ url: URL) throws -> Table {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard (1...6_000_000).contains(size) else { throw Failure.invalid }
            let bytes = try Data(contentsOf: url)
            guard bytes.count == size else { throw Failure.invalid }
            let table = try JSONDecoder().decode(Table.self, from: bytes)
            guard table.version == 1, (1...30000).contains(table.labels.count),
                  table.legacy.count <= 8000 else { throw Failure.invalid }
            for (key, text) in table.labels {
                let digits = Array(key.utf8)
                guard digits.count == 5 else { throw Failure.invalid }
                let vag = digits.allSatisfy { (48...57).contains($0) }
                let sae = "PCBU".utf8.contains(digits[0]) && (48...51).contains(digits[1])
                    && digits.dropFirst(2).allSatisfy { (48...57).contains($0) || (65...70).contains($0) }
                guard vag || sae,
                      (1...256).contains(text.count),
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      text.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.invalid }
            }
            for key in table.legacy {
                guard table.labels[key] != nil, key.first == "P" || key.first == "U",
                      key.dropFirst().allSatisfy({ $0.isNumber }) else { throw Failure.invalid }
            }
            return table
        }
    }

    enum Failure: Error { case invalid }
    static let shared = DtcReference()
    private static let localName = "CayenneDTC-RU"
    private static var installed: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(localName + ".json")
    }

    private static func bundled(_ name: String) -> Table? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json") else { return nil }
        return try? Table.read(url)
    }

    private let core: Table
    private var extra: Table
    private let lock = NSLock()
    @Published private(set) var count: Int

    private init() {
        let base = Self.bundled("DiagnosticCodes") ?? .empty
        let local = (try? Table.read(Self.installed)) ?? Self.bundled(Self.localName) ?? .empty
        core = base
        extra = local
        count = Set(base.labels.keys).union(local.labels.keys).count
    }

    // Reading runs on the ELM queue. The settings view installs a complete
    // table on the main queue, without mutating previously decoded words.
    static func isLegacyCode(_ code: String) -> Bool {
        let ref = shared
        ref.lock.lock()
        defer { ref.lock.unlock() }
        return ref.core.legacy.contains(code) || ref.extra.legacy.contains(code)
    }

    func isSupplementary(_ code: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return core.labels[code] == nil && extra.labels[code] != nil
    }

    func description(for code: String) -> String {
        if let text = core.labels[code] { return text }
        lock.lock()
        let text = extra.labels[code]
        lock.unlock()
        if let text { return text }
        let group: String
        switch code.first {
        case "P": group = "Двигатель или трансмиссия"
        case "C": group = "Ходовая часть"
        case "B": group = "Кузовное оборудование"
        case "U": group = "Связь между блоками"
        default: group = "Код VAG"
        }
        return "\(group). Точного описания нет. Сверь код с документацией по номеру блока."
    }

    @MainActor
    func install(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let table = try Table.read(url)
        let total = Set(core.labels.keys).union(table.labels.keys).count
        guard total > core.labels.count else { throw Failure.invalid }
        let file = Self.installed
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: file, options: .atomic)
        lock.lock()
        extra = table
        lock.unlock()
        count = total
    }
}
