import Foundation

struct KaiID: Equatable {
    let bytes: [Int]
    let part: String
    var software: String?
    var component: String?
    var coding: Int?
    var workshop: String?
    var raw: String { bytes.map { hx($0) }.joined(separator: " ") }
    var title: String { part + (software.map { " / " + $0 } ?? "") }

    static func decimal(_ coding: Int) -> String { String(format: "%07d", coding) }

    private static func field(_ bytes: ArraySlice<Int>, latin: Bool = false) -> String? {
        let cleaned = bytes.map { n -> UInt8 in
            if (32...126).contains(n) || (latin && (160...254).contains(n)) { return UInt8(n) }
            return 32
        }
        let text = String(bytes: cleaned, encoding: latin ? .windowsCP1252 : .ascii)?
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") ?? ""
        return text.isEmpty ? nil : text
    }

    init?(_ data: [Int], module: DtcModule) {
        guard data.count >= 6, data.allSatisfy({ (0...255).contains($0) }) else { return nil }
        bytes = data
        if module.lighting {
            guard (21...26).contains(data.count), data.starts(with: [0x61,0x80]),
                  let lamp = Self.field(data[8...]), lamp.count >= 5 else { return nil }
            part = lamp
            if data[2..<6].allSatisfy({ (48...57).contains($0) }) { software = Self.field(data[2..<6]) }
            return
        }
        guard data[0] == 0x5A else { return nil }
        if data[1] == 0x91 {
            let payload = data.dropFirst(2)
            guard let hw = Self.field(payload), hw.count >= 4, hw.uppercased() != "HARDWARE NO",
                  payload.allSatisfy({ $0 == 0 || $0 == 255 || (32...126).contains($0) }) else { return nil }
            part = hw
            component = "Номер оборудования"
            return
        }
        guard data[1] == 0x9B, data.count >= 18, let number = Self.field(data[2..<14]),
              number.count >= 4, number.uppercased() != "HARDWARE NO",
              data[2..<14].allSatisfy({ $0 == 0 || $0 == 255 || (32...126).contains($0) }) else { return nil }
        part = number
        let sw = data[14..<18].map { $0 & 127 }
        software = Self.field(sw[...])
        if data.count >= 28 {
            if data[18] == 3 {
                coding = (data[19] << 16) | (data[20] << 8) | data[21]
                if module != .engine && module != .engine2 {
                    let shop = ((data[25] & 1) << 16) | (data[26] << 8) | data[27]
                    workshop = String(format: "%05d", shop)
                }
            }
            if module == .engine && number == "8TE2ASN30000" { component = "Bosch ME7.1.1 · DME" }
            else { component = Self.field(data[28...], latin: true) }
        }
    }

    // Exact 19-byte prefixes from the Kai 955 profile. Keep the software flag bit.
    func supportsAdaptation(_ module: DtcModule) -> Bool {
        let prefix: String
        switch module {
        case .climate: prefix = "5A9B374C35393037303430414620B238313703"
        case .parkAssist: prefix = "5A9B374C303931393238334320203035303500"
        case .seatAdjustment: prefix = "5A9B374C30393539373630202020B037303300"
        case .engine: prefix = "5A9B3854453241534E33303030303030343503"
        default: return false
        }
        return bytes.count >= 28 && bytes.starts(with: hexBytes(prefix)!)
    }
}

enum ModuleFunction: String, CaseIterable, Identifiable {
    case faults = "02"
    case coding = "07"
    case groups = "08"
    case adaptation = "10"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .faults: return "Ошибки"
        case .coding: return "Кодировка"
        case .groups: return "Измерения"
        case .adaptation: return "Адаптация"
        }
    }
}

// These entries live in the selected controller's diagnostic session.
// A fresh connection never inherits the draft or authorisation of an old session.
struct KaiDraft {
    var original = ""
    var proposedCode: String?
    var group: String?
    var channel = "1"
    var edit: String?

    func source(id: KaiID?) -> Int? {
        if let code = id?.coding { return code }
        guard let n = Int(original), (0...0xFFFFFF).contains(n) else { return nil }
        return n
    }

    func code(id: KaiID?) -> String {
        proposedCode ?? source(id: id).map(KaiID.decimal) ?? ""
    }
}

struct KaiResults {
    var lastFunction: ModuleFunction?
    var backupFunction: ModuleFunction?
    var group: Int?
    var measurements: [String] = []
    var channel: Int?
    var value: Int?
    var fuel: KaiFuel?
    var status = ""
    var failed = false
    var backup: URL?
}

struct KaiFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

typealias KaiSend = ([Int]) throws -> [Int]

enum KaiGroup {
    static func allowed(_ group: Int, module: DtcModule) -> Bool {
        guard (1...255).contains(group) else { return false }
        return !module.lighting || group == 128 || (192...198).contains(group) || group == 200 || group == 201
    }

    static func decode(_ data: [Int], group: Int, module: DtcModule) throws -> [String] {
        guard allowed(group, module: module), data.count > 2, data.starts(with: [0x61,group]) else {
            throw KaiFailure("Неполный ответ или другой номер группы")
        }
        if module.lighting && group == 128 {
            guard let id = KaiID(data, module: module) else { throw KaiFailure("Неверный паспорт HBA") }
            return [id.title]
        }
        guard !module.lighting, data.count == 14 else {
            return ["Данные группы · " + data.dropFirst(2).map { hx($0) }.joined(separator: " ")]
        }
        return stride(from: 2, to: 14, by: 3).map { i in
            let a = data[i+1], b = data[i+2]
            let product = Double(a*b)
            let value: Double
            let unit: String
            switch data[i] {
            case 1: value = product / 5; unit = "об/мин"
            case 7: value = product / 100; unit = "км/ч"
            case 8,16:
                let bits = String(a*256+b, radix: 2)
                return String(repeating: "0", count: 16-bits.count) + bits
            case 18: value = product / 25; unit = "мбар"
            case 21: value = product / 1000; unit = "В"
            case 22: value = product / 1000; unit = "мс"
            case 23: value = product / 256; unit = "%"
            case 26: value = Double(b-a); unit = "°C"
            case 33: value = Double(100*b) / Double(max(a,1)); unit = "%"
            case 34: value = Double((b-128)*a) * 0.01; unit = "кВт"
            case 35: value = product / 100; unit = "л/ч"
            case 39: value = product / 256; unit = "мг/такт"
            case 49: value = product / 40; unit = "мг/такт"
            case 54: return String(256*a+b)
            case 55: value = product / 200; unit = "с"
            default: return "HEX " + data[i...i+2].map { hx($0) }.joined(separator: " ")
            }
            return value.formatted(.number.precision(.fractionLength(0...3))) + " " + unit
        }
    }
}

// The six lines describe one previously observed transition. No request from a
// file is sent directly. Commands are generated solely by the supported profiles.
struct KaiChange {
    let module: DtcModule
    let id: KaiID
    let channel: Int
    let old: Int
    let new: Int
    let request: [Int]
    let ack: [Int]
    let verified: [Int]

    init(module: DtcModule, id: KaiID, channel: Int, old: Int, new: Int, proof: String) throws {
        let invalid = KaiFailure("Эталон .kai955 не совпадает с паспортом, каналом или значениями")
        guard id.supportsAdaptation(module), new != old, proof.utf8.count <= 16384 else { throw invalid }
        let lines = proof.split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let address = module.physical, lines.count == 6,
              lines[0] == "KAI955 \(hx(address)) \(channel)",
              hexBytes(lines[1]) == id.bytes, lines[2] == String(old),
              let receipt = hexBytes(lines[4]), let after = hexBytes(lines[5]) else { throw invalid }
        let shop = Array(id.bytes[22..<28])
        let command: [Int]
        if module == .climate && channel == 0 {
            guard id.coding == old, (0...99999).contains(new), new.isMultiple(of: 10) else { throw invalid }
            let code = [new >> 16, (new >> 8) & 255, new & 255]
            command = [0x3B,0x9A] + shop + Array(id.bytes[14..<18]) + [3] + code
            var expected = id.bytes
            expected.replaceSubrange(19..<22, with: code)
            guard receipt == [0x7B,0x9A], after == expected else { throw invalid }
        } else {
            guard module == .parkAssist, (1...2).contains(channel),
                  (1...100).contains(old), (1...100).contains(new),
                  receipt == [0x71,0xBB,1,3,0], after == [0x71,0xBA,1,3,0,3,0,new] else { throw invalid }
            command = [0x31,0xBB,1,3,0,new] + shop
        }
        guard hexBytes(lines[3]) == command else { throw invalid }
        self.module = module
        self.id = id
        self.channel = channel
        self.old = old
        self.new = new
        request = command
        ack = receipt
        verified = after
    }
}

enum KaiChannel {
    static func allowed(_ module: DtcModule, _ id: KaiID, _ channel: Int) -> Bool {
        [.parkAssist,.climate,.seatAdjustment].contains(module) && id.supportsAdaptation(module)
            && (1...255).contains(channel) && channel != 50
    }

    static func run(module: DtcModule, id: KaiID, channel: Int, change: KaiChange? = nil,
                    backup: (() throws -> Void)? = nil, send: KaiSend) throws -> Int {
        guard allowed(module, id, channel) else { throw KaiFailure("Канал или номер блока не поддерживается") }
        if let change {
            guard change.id == id, change.module == module, change.channel == channel,
                  module == .parkAssist, backup != nil else { throw KaiFailure("Неверный профиль записи") }
        }
        let invalid = KaiFailure("Блок не подтвердил операцию с каналом")
        func routine(_ cmd: [Int]) throws {
            let expected = [cmd[0]+0x40] + Array(cmd[1..<4])
            let reply = try send(cmd)
            guard reply == expected || reply == expected + [0] else { throw invalid }
        }
        func read() throws -> Int {
            let b = try send([0x31,0xBA,1,3])
            guard b.count == 8, b.starts(with: [0x71,0xBA,1,3,0,3]) else { throw invalid }
            return b[6]*256 + b[7]
        }
        try routine([0x31,0xB8,0,0])
        let stop = [0x32,0xB8,1,3]
        let current: Int
        do {
            try routine([0x31,0xB8,1,3])
            try routine([0x31,0xB9,1,3,channel])
            current = try read()
            if let change, let backup {
                guard current == change.old else { throw KaiFailure("Значение изменилось. Перечитай канал") }
                try backup()
                try routine([0x31,0xB9,1,3,0,change.new])
                guard try read() == change.new, try send(change.request) == change.ack else { throw invalid }
            }
        } catch {
            if case ElmError.closed = error { throw ElmError.closed }
            try routine(stop)
            throw error
        }
        try routine(stop)
        return current
    }
}
