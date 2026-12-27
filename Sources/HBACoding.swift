import Foundation
import Combine

/// These are part numbers, not physical sides. Both have been seen at a shared address.
enum HBAProfile: String, CaseIterable, Codable, Identifiable {
    case aa = "7L5 941 005 AA"
    case n = "7L5 941 005 N"

    var id: String { rawValue }
    var key: String { "hba.choice.v1." + rawValue.replacingOccurrences(of: " ", with: "") }

    var passport: [Int] {
        let part = rawValue.utf8.map(Int.init)
        return [0x61,0x80,0x30,0x31,0x30,0x31,0x02,0x09] + part + Array(repeating: 0, count: 18 - part.count)
    }

    static func match(_ bytes: [Int]) -> Self? {
        allCases.first { $0.passport == bytes }
    }

    // Only the offline layout uses the two slots from the 955 Launch example.
    // Once a block responds its exact identity takes precedence over that layout.
    static func candidates(module: DtcModule, ids: [KaiID]) -> [Self] {
        guard module.lighting else { return [] }
        if ids.isEmpty { return module == .leftHeadlight ? [.aa, .n] : [.n, .aa] }
        let matches = ids.compactMap { match($0.bytes) }
        guard matches.count == ids.count, Set(matches).count == matches.count else { return [] }
        return allCases.filter { matches.contains($0) }
    }
}

struct HBAChoice: Codable, Equatable {
    enum Side: String, Codable, CaseIterable { case left = "Левая", right = "Правая" }
    enum Equipment: String, Codable, CaseIterable { case steel = "Пружины", air = "Пневма" }

    let profile: HBAProfile
    var side: Side?
    var equipment: Equipment?
    var isEmpty: Bool { side == nil && equipment == nil }

    var variant: String? {
        guard let side, let equipment else { return nil }
        let position = side == .left ? "Левый" : "Правый"
        let suspension = equipment == .air ? "с регулировкой уровня кузова" : "без регулировки уровня кузова"
        return "\(position) блок \(suspension)"
    }
}

/// Deliberately independent of the diagnostic link. Never changes the car or an observation.
final class HBAChoices: ObservableObject {
    private let defaults: UserDefaults
    @Published private var saved: [HBAProfile:HBAChoice] = [:]
    @Published private(set) var unreadable: Set<HBAProfile> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for profile in HBAProfile.allCases {
            guard defaults.object(forKey: profile.key) != nil else { continue }
            if let data = defaults.data(forKey: profile.key),
               let item = try? JSONDecoder().decode(HBAChoice.self, from: data), item.profile == profile {
                saved[profile] = item
            } else {
                unreadable.insert(profile)
            }
        }
    }

    subscript(profile: HBAProfile) -> HBAChoice { saved[profile] ?? HBAChoice(profile: profile) }

    func save(_ choice: HBAChoice) {
        let profile = choice.profile
        guard !unreadable.contains(profile), let data = try? JSONEncoder().encode(choice) else { return }
        defaults.set(data, forKey: profile.key)
        saved[profile] = choice
    }

    func reset(_ profile: HBAProfile) {
        defaults.removeObject(forKey: profile.key)
        saved.removeValue(forKey: profile)
        unreadable.remove(profile)
    }
}

struct HBAReading: Identifiable {
    let profile: HBAProfile
    let address: Int
    let c8: [Int]
    let c1: [Int]
    var id: HBAProfile { profile }

    // On these exact 0101 units C8 echoes the address. It is not a physical mounting check.
    var addressSide: HBAChoice.Side? {
        guard c8 == [0x61,0xC8,0x06,address,0,0xE9,0x8F] else { return nil }
        switch address {
        case 0x71: return .left
        case 0x72: return .right
        default: return nil
        }
    }

    func comparison(_ choice: HBAChoice) -> String {
        guard let addressSide else { return "C8 расходится с адресом связи" }
        guard choice.profile == profile, let side = choice.side else { return "C8 совпадает с адресом" }
        return addressSide == side ? "Адрес соответствует выбору" : "Адрес отличается от выбора"
    }
}

enum HBACheck {
    case idle
    case reading
    case failed(String)
    case checked([HBAReading])

    // No generic service or write command can be requested by this check.
    enum Group: Int { case passport = 0x80, side = 0xC8, suspension = 0xC1
        var command: String { "21" + hx(rawValue) }
        var length: Int {
            switch self { case .passport: return 26; case .side: return 7; case .suspension: return 5 }
        }
    }

    static func readPair(read: (Int, Group) throws -> [Response]) throws -> [HBAReading] {
        func one(_ address: Int, _ group: Group) throws -> [Int] {
            let context = "HBA \(hx(address)) · \(hx(group.rawValue))"
            let frames = try read(address, group)
            guard frames.allSatisfy({ $0.errors.isEmpty }) else { throw KaiFailure("\(context) · Ошибка связи") }
            let replies = frames.drop(while: { $0.bytes == [0x7F,0x21,0x78] })
            guard replies.count <= 1 else { throw KaiFailure("\(context) · Несколько ответов на одном адресе") }
            guard let data = replies.first?.bytes, data.count == group.length,
                  data.starts(with: [0x61,group.rawValue]) else {
                throw KaiFailure("\(context) · Нет полного ответа")
            }
            return data
        }
        let addresses = [0x71,0x72]
        var profiles: [HBAProfile] = []
        var failures: [String] = []
        for address in addresses {
            do {
                let initial = try one(address, .passport)
                guard let part = HBAProfile.match(initial) else {
                    throw KaiFailure("HBA \(hx(address)) · Неизвестный паспорт или версия ПО")
                }
                for _ in 0..<2 {
                    guard try one(address, .passport) == initial else {
                        throw KaiFailure("HBA \(hx(address)) · Паспорт меняется")
                    }
                }
                profiles.append(part)
            } catch ElmError.closed { throw ElmError.closed }
            catch { failures.append(String(describing: error)) }
        }
        guard failures.isEmpty else { throw KaiFailure(failures.joined(separator: "\n")) }
        guard Set(profiles).count == 2 else { throw KaiFailure("На обоих адресах один номер фары") }

        var readings: [HBAReading] = []
        for (address, part) in zip(addresses, profiles) {
            let before = try one(address, .passport)
            guard before == part.passport else { throw KaiFailure("HBA \(hx(address)) · Ответила другая фара") }
            let side = try one(address, .side)
            let suspension = try one(address, .suspension)
            guard try one(address, .passport) == before else {
                throw KaiFailure("HBA \(hx(address)) · Паспорт изменился во время проверки")
            }
            readings.append(HBAReading(profile: part, address: address, c8: side, c1: suspension))
        }
        return readings
    }
}
