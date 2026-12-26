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
        let original: [String: String]?

        static let empty = Table(version: 1, labels: [:], legacy: [], original: nil)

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
                guard digits.count == 5 || digits.count == 7 else { throw Failure.invalid }
                let vag = digits.count == 5 && digits.allSatisfy { (48...57).contains($0) }
                let sae = "PCBU".utf8.contains(digits[0]) && (48...51).contains(digits[1])
                    && digits.dropFirst(2).allSatisfy { (48...57).contains($0) || (65...70).contains($0) }
                guard vag || sae,
                      (1...256).contains(text.count),
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      text.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.invalid }
            }
            for (key, value) in table.original ?? [:] {
                guard table.labels[key] != nil, (1...256).contains(value.count),
                      value.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.invalid }
            }
            for key in table.legacy {
                guard key.count == 5, table.labels[key] != nil, key.first == "P" || key.first == "U",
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
    private var variants: [String: [String]]
    private let lock = NSLock()
    @Published private(set) var count: Int

    private convenience init() {
        let base = Self.bundled("DiagnosticCodes") ?? .empty
        let local = (try? Table.read(Self.installed)) ?? Self.bundled(Self.localName) ?? .empty
        self.init(base: base, local: local)
    }

    init(base: Table, local: Table) {
        core = base
        extra = local
        let keys = Set(base.labels.keys).union(local.labels.keys)
        variants = Self.groupVariants(keys)
        count = keys.count
    }

    // A KWP status such as 0x11 is not a UDS failure-type byte.
    // Keep full seven-character entries available separately for lookup.
    private static func groupVariants(_ keys: Set<String>) -> [String: [String]] {
        Dictionary(grouping: keys.filter { $0.count == 7 }.sorted(), by: { String($0.prefix(5)) })
    }

    func subcodes(of code: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return variants[code] ?? []
    }

    func alternative(_ code: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let translated = extra.original?[code] { return translated }
        if let main = core.labels[code], let other = extra.labels[code], main != other { return other }
        return nil
    }

    /// The caller can supply a printed code, the VAG decimal equivalent or
    /// the two original bytes prefixed by 0x, interpreted for its own module.
    static func normalize(_ input: String, module: DtcModule) -> String? {
        let key = input.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        if key.hasPrefix("0X"), key.count == 6, let word = Int(key.dropFirst(2), radix: 16),
           (1...65535).contains(word) {
            return Dtc.entries(from: [0x58, 1, word >> 8, word & 255, 0], module: module)?.first?.code
        }
        let number = key.hasPrefix("VAG") ? String(key.dropFirst(3)) : key
        if number.count <= 5, number.allSatisfy({ $0.isASCII && $0.isNumber }),
           let value = Int(number), (1...65535).contains(value) {
            return Dtc.legacyCode(value) ?? String(format: "%05d", value)
        }
        guard key.count == 5 || key.count == 7,
              key.range(of: #"^[PCBU][0-3][0-9A-F]{3}([0-9A-F]{2})?$"#, options: .regularExpression) != nil
        else { return nil }
        return key.count == 7 && key.hasSuffix("00") ? String(key.prefix(5)) : key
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
        if !subcodes(of: code).isEmpty {
            return "Для точного описания нужен подтип ошибки. Возможные варианты перечислены отдельно."
        }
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
        let keys = Set(core.labels.keys).union(table.labels.keys)
        guard keys.count > core.labels.count, keys.count >= count else { throw Failure.invalid }
        let grouped = Self.groupVariants(keys)
        let file = Self.installed
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: file, options: .atomic)
        lock.lock()
        extra = table
        variants = grouped
        lock.unlock()
        count = keys.count
    }
}
