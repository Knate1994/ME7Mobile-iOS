import Foundation

enum DtcModule: String, CaseIterable, Identifiable, Hashable {
    case engine
    case transmission
    case transferCase
    case absEsp
    case suspension
    case gateway
    case cluster
    case onboardSupply
    case climate
    case parkAssist
    case steeringColumn
    case seatAdjustment
    case wipers
    case airbag
    case leftHeadlight
    case rightHeadlight
    case comfort
    case seatPassenger
    case tirePressure
    case auxHeater
    case tailgate
    case headlightRange
    case towBar
    case navigation
    case radio
    case amplifier
    case digitalRadio
    case rearCamera
    case telematics
    case phone
    case stabilizers
    case laneAssist
    case immobilizer
    case kessy
    case roofConsole
    case diffLock
    case tvTuner
    case positionSensor
    case distanceControl
    case engine2
    case mediaPlayer

    var id: String { rawValue }

    // One continuous grid. Keep the two lamp entries together even after a connection.
    static func displayOrder(found: Set<DtcModule>) -> [DtcModule] {
        let known = allCases.filter { !$0.lighting && found.contains($0) }
        let base = allCases.filter { !$0.lighting && $0.isBase && !found.contains($0) }
        var rest = allCases.filter { !$0.lighting && !$0.isBase && !found.contains($0) }
        var first = known + base
        if !first.count.isMultiple(of: 2), !rest.isEmpty { first.append(rest.removeFirst()) }
        return first + [.leftHeadlight, .rightHeadlight] + rest
    }

    // VW75x_7L (3,5,6,7,8,9) cross-checked against Kai Diagnostic.
    // CAN-only Media 3 uses its TP2.0 node as catalog key. TP1.6 only on 0x200 setup.
    private struct Info {
        let title, symbol: String
        let key: Int
        let physical, slow, tp20, tp16: Int?
        let seenOn955: Bool
        init(_ title: String, _ symbol: String, _ key: Int, _ physical: Int?, _ slow: Int?,
             _ tp20: Int?, _ tp16: Int?, _ seenOn955: Bool) {
            self.title = title
            self.symbol = symbol
            self.key = key
            self.physical = physical
            self.slow = slow
            self.tp20 = tp20
            self.tp16 = tp16
            self.seenOn955 = seenOn955
        }
    }

    private var info: Info {
        switch self {
        // Title, icon, catalog key, KWP target, 5-baud byte, TP2.0, TP1.6, prior KKL reply.
        case .engine: return Info("Двигатель", "fuelpump.fill", 0x01, 0x10, 0x01, 0x01, nil, true)
        case .transmission: return Info("АКПП · Tiptronic", "gearshape.fill", 0x02, 0x1A, 0x02, 0x02, nil, true)
        case .transferCase: return Info("Раздаточная коробка", "gear", 0x22, 0x1C, 0xA2, 0x0A, nil, true)
        case .absEsp: return Info("ABS / PSM", "car.fill", 0x03, 0x28, 0x83, 0x03, 0x03, true)
        case .suspension: return Info("Пневмоподвеска", "arrow.up.and.down", 0x34, 0x38, 0x34, 0x04, 0x04, true)
        case .gateway: return Info("Шлюз K ↔ CAN", "arrow.triangle.branch", 0x19, 0x40, 0x19, 0x1F, nil, true)
        case .cluster: return Info("Приборная панель", "speedometer", 0x17, 0x61, 0x97, 0x07, nil, true)
        case .onboardSupply: return Info("Бортовая сеть", "bolt.fill", 0x09, 0xA4, 0x89, 0x20, nil, true)
        case .climate: return Info("Климат-контроль", "fan.fill", 0x08, 0x98, 0x08, 0x2C, nil, true)
        case .parkAssist: return Info("Парктроник", "parkingsign.circle.fill", 0x76, 0x60, 0x76, 0x2D, nil, true)
        case .steeringColumn: return Info("Рулевая колонка", "steeringwheel", 0x16, 0x30, 0x16, 0x2A, nil, true)
        case .seatAdjustment: return Info("Сиденье водителя", "person.fill", 0x36, 0xA1, 0xB6, 0x26, nil, true)
        case .wipers: return Info("Передние дворники", "drop.fill", 0x68, 0xA6, 0x68, 0x32, nil, true)
        case .airbag: return Info("Подушки SRS", "shield.fill", 0x15, 0x58, 0x15, 0x05, 0x05, true)
        case .leftHeadlight: return Info("Фара HBA · 71", "lightbulb.fill", 0x29, 0x71, 0x29, 0x38, nil, true)
        case .rightHeadlight: return Info("Фара HBA · 72", "lightbulb.fill", 0x39, 0x72, 0xB9, 0x39, nil, false)
        case .comfort: return Info("Центральный блок комфорта", "house.fill", 0x46, 0xA2, 0x46, nil, nil, false)
        case .seatPassenger: return Info("Сиденье пассажира", "person.fill", 0x06, 0xA5, 0x86, 0x35, nil, true)
        case .tirePressure: return Info("Давление в шинах", "exclamationmark.circle", 0x65, 0x3A, 0xE5, 0x29, nil, false)
        case .auxHeater: return Info("Автономный отопитель", "flame.fill", 0x18, 0x99, 0x98, 0x2F, nil, false)
        case .tailgate: return Info("Дверь багажника", "rectangle.portrait.and.arrow.forward", 0x6D, 0xB2, 0x6D, 0x34, nil, false)
        case .headlightRange: return Info("Корректор света", "flashlight.on.fill", 0x55, 0x70, 0xD5, 0x06, 0x06, false)
        case .towBar: return Info("Электрика прицепа", "link", 0x69, 0x41, 0xE9, 0x43, nil, false)
        case .navigation: return Info("Навигация", "map.fill", 0x37, 0x62, 0x37, 0x5B, nil, false)
        case .radio: return Info("Радио", "antenna.radiowaves.left.and.right", 0x56, 0x80, 0xD6, 0x52, nil, false)
        case .amplifier: return Info("Аудиосистема", "speaker.wave.3.fill", 0x47, 0x81, 0xC7, 0x53, nil, false)
        case .digitalRadio: return Info("Цифровой тюнер", "radio.fill", 0x0F, 0x88, 0x8F, 0x4F, nil, false)
        case .rearCamera: return Info("Камера заднего вида", "camera.fill", 0x6C, 0x6A, 0xEC, 0x49, nil, false)
        case .telematics: return Info("Телематика", "network", 0x75, 0x90, 0x75, 0x55, nil, false)
        case .phone: return Info("Телефон", "phone.fill", 0x77, 0x91, 0xF7, 0x5A, nil, false)
        case .stabilizers: return Info("Стабилизаторы PDCC / ORS", "car.fill", 0x64, 0x20, 0x64, nil, 0x19, false)
        case .laneAssist: return Info("Ассистент перестроения", "road.lanes", 0x3C, 0x6B, 0xBC, 0x1C, 0x1C, false)
        case .immobilizer: return Info("Иммобилайзер", "lock.fill", 0x25, 0xC0, 0x25, 0x14, nil, true)
        case .kessy: return Info("Доступ и запуск KESSY", "key.fill", 0x05, 0xC4, 0x85, 0x31, nil, true)
        case .roofConsole: return Info("Потолочная консоль", "rectangle.topthird.inset.filled", 0x6E, 0x68, 0x6E, 0x3D, nil, false)
        case .diffLock: return Info("Блокировка дифференциала", "lock.rotation", 0x32, 0x18, 0x32, 0x18, nil, false)
        case .tvTuner: return Info("Телетюнер", "tv.fill", 0x57, 0x82, 0x57, 0x57, nil, false)
        case .positionSensor: return Info("Датчик положения", "location.fill", 0x1C, 0x69, 0x1C, 0x40, nil, false)
        case .distanceControl: return Info("Адаптивный круиз", "dot.radiowaves.left.and.right", 0x13, 0x29, 0x13, 0x0B, 0x0B, false)
        case .engine2: return Info("Второй ЭБУ двигателя", "cpu", 0x11, 0x11, 0x91, nil, nil, false)
        case .mediaPlayer: return Info("Медиапроигрыватель 3", "play.circle.fill", 0x54, nil, nil, 0x54, nil, false)
        }
    }

    var title: String { info.title }
    var symbol: String { info.symbol }
    var address: Int { info.key }
    var target: String { hx(address) }
    var physical: Int? { info.physical }
    var slow: Int? { info.slow }
    var tp20: Int? { info.tp20 }
    var tp16: Int? { info.tp16 }
    // Standard OBD-CAN request IDs seen in the 7L ISO layers.
    var obdID: Int? {
        switch self {
        case .engine: return 0x7E0
        case .transmission: return 0x7E1
        case .engine2: return 0x7E2
        default: return nil
        }
    }
    var fastInitTargets: [Int] { physical.map { [$0] } ?? [] }
    var isBase: Bool { info.seenOn955 }
    var lighting: Bool { self == .leftHeadlight || self == .rightHeadlight }
    var subtitle: String {
        if let physical { return "VAG \(target)  ·  KWP \(hx(physical))" }
        return "CAN TP2.0  ·  \(target)"
    }
    var sessions: [String] { ["1089", "1086", "1003", "-"] }
    var identificationNumber: String? {
        switch self {
        case .absEsp: return "7L0 907 379 C"
        case .climate: return "7L5 907 040 AF"
        case .onboardSupply: return "7L5 937 049 C"
        case .wipers: return "7L0 955 119 F"
        case .seatAdjustment, .seatPassenger: return "7L0 959 760"
        case .kessy, .immobilizer: return "3D0 909 135 K"
        default: return nil
        }
    }
    // Only controller families with a verified 54 FF 00 / 58 reply pair in Kai Diagnostic.
    var clearPart: String? {
        switch self {
        case .engine: return "8TE2ASN30000"
        case .transmission: return "09D927750AK"
        case .transferCase: return "0AD927755AA"
        case .absEsp: return "7L0907379C"
        case .suspension: return "7L0907553E"
        case .cluster: return "7L5920980C"
        case .onboardSupply: return "7L5937049C"
        case .parkAssist: return "7L0919283C"
        default: return nil
        }
    }
    func permitsClear(_ id: [Int]) -> Bool {
        guard let part = clearPart, id.count >= 18, id.starts(with: [0x5A,0x9B]) else { return false }
        let raw = id[2..<14]
        guard raw.allSatisfy({ (0x20...0x7E).contains($0) }) else { return false }
        return String(decoding: raw.map { UInt8($0) }, as: UTF8.self).trimmingCharacters(in: .whitespaces) == part
    }

    // The full pass uses a catalogued physical target, never a functional address.
    // In addition to the eight captured clears, accept a complete KWP part/software
    // identification. Reject conflicting identities even on a plausible route.
    func batchAccess(_ id: [Int], dedicatedRoute: Bool) -> ClearBatch.Access {
        if self == .airbag { return .readOnly("SRS · только чтение") }
        if lighting { return .readOnly("Только идентификация HBA") }
        let unverified = ClearBatch.Access.readOnly("Не подтверждён номер блока")
        guard dedicatedRoute, id.count >= 18, id.starts(with: [0x5A,0x9B]),
              id[2..<14].allSatisfy({ (0x20...0x7E).contains($0) }),
              id[14..<18].allSatisfy({ (0x20...0x7E).contains($0 & 0x7F) }) else { return unverified }
        let payload = Array(id.dropFirst(2))
        if let actual = Dtc.identifyModule(payload, kLineAddress: physical), actual != self {
            return unverified
        }
        let part = String(decoding: id[2..<14].map { UInt8($0) }, as: UTF8.self)
            .trimmingCharacters(in: .whitespaces)
        if part.hasPrefix("3D0909601") { return unverified } // SRS
        if let owner = Self.allCases.first(where: { $0.clearPart == part }) {
            return owner == self ? .writable : unverified
        }
        let matches = Self.allCases.filter { $0.matchesIdentification(payload) }
        if !matches.isEmpty { return matches.contains(self) ? .writable : unverified }
        if part == "6N0909901" { return self == .gateway ? .writable : unverified }
        if part == "7L5953549C" { return self == .steeringColumn ? .writable : unverified }

        // Other equipment variants must return a full, structured 1A9B passport.
        // The same bytes must be read back before the DTC request on this route.
        guard id.count >= 28,
              part.range(of: #"^[A-Z0-9]{3}[0-9]{6}[A-Z0-9]{0,3}$"#, options: .regularExpression) != nil,
              !part.hasPrefix("000"), !part.hasPrefix("FFF"),
              id[14..<18].allSatisfy({ (0x30...0x39).contains($0 & 0x7F) }) else { return unverified }
        return .writable
    }

    var dtcCommand: String { self == .engine ? "1800FF00" : "1802FF00" }
    func matchesIdentification(_ payload: [Int]) -> Bool {
        guard let number = identificationNumber else { return false }
        let pattern = "^" + number.split(separator: " ").joined(separator: "[ -]*") + "(?![A-Z0-9])"
        let text = String(decoding: payload.map { UInt8(clamping: $0) }, as: UTF8.self)
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

struct DtcEntry: Identifiable, Hashable {
    enum Format: Hashable { case obd, engine, vag, legacy }

    let code: String
    let format: Format
    let rawWord: String
    let status: Int
    var id: String { "\(rawWord)-\(status)" }
    var description: String { DtcReference.shared.description(for: code) }

    var source: String {
        switch format {
        case .obd: return "OBD-II · 03"
        case .engine: return "KWP · двигатель"
        case .vag: return "KWP · VAG"
        case .legacy: return "KWP · VAG \(Int(rawWord, radix: 16) ?? 0)"
        }
    }

    // Only the VAG KWP2000 profile defines this symptom field. Do not use
    // it for an SAE code or read the status byte as a third DTC byte.
    var symptom: String? {
        guard format == .vag, status >= 0 else { return nil }
        switch status & 0x1F {
        case 1: return "Значение выше допустимого"
        case 2: return "Значение ниже допустимого"
        case 3: return "Механическая неисправность"
        case 4: return "Нет сигнала или связи"
        case 5: return "Базовая установка или адаптация не выполнена либо неверна"
        case 6: return "Короткое замыкание на плюс"
        case 7: return "Короткое замыкание на массу"
        case 8: return "Недостоверный сигнал"
        case 9: return "Обрыв цепи или замыкание на массу"
        case 10: return "Обрыв цепи или замыкание на плюс"
        case 11: return "Обрыв цепи"
        case 12: return "Неисправность электрической цепи"
        case 13: return "Прочитай ошибки указанного блока"
        case 14: return "Зафиксирована неисправность"
        case 15: return "Проверка сейчас недоступна"
        default: return nil
        }
    }
}

struct ModuleDiagnostic {
    var connectionState: LinkState = .idle
    var connectionText = "Не подключено"
    var softwareNumber = "Не прочитан"
    var dtcState: LinkState = .idle
    var dtcText = "Ошибки не прочитаны"
    var codes: [DtcEntry] = []
    var canClear = false
    let sessionID = UUID()
    var identifiers: [KaiID] = []
    var rawIdentification: String { identifiers.map(\.raw).joined(separator: "\n") }
    var tools = KaiResults()
    var draft = KaiDraft()
}

/// The same two bytes can represent different faults on different protocols.
enum Dtc {
    // ATH1, ATD0 and CAF1. Discard frames from other responders and reject
    // incomplete, duplicated or out-of-sequence ISO-TP data on the selected ID.
    static func canPayload(_ input: String, from id: Int) -> [Int]? {
        var size = 0, seq = 1
        var data = [Int]()
        for line in input.uppercased().split(separator: "\n") {
            let frame = String(line.filter { !$0.isWhitespace })
            guard frame.count >= 5, Int(frame.prefix(3), radix: 16) == id else { continue }
            guard let bytes = hexBytes(String(frame.dropFirst(3))), bytes.count <= 8,
                  let pci = bytes.first, size == 0 || data.count < size else { return nil }
            switch pci >> 4 {
            case 0:
                guard size == 0, pci > 0, bytes.count >= 1+pci else { return nil }
                size = pci
                data = Array(bytes.dropFirst().prefix(size))
            case 1:
                guard size == 0, bytes.count == 8 else { return nil }
                size = ((pci & 15) << 8) | bytes[1]
                guard size > 7 && size <= 512 else { return nil }
                data = Array(bytes.dropFirst(2))
            case 2:
                guard size > 7, (pci & 15) == seq, bytes.count >= 1+min(7,size-data.count) else { return nil }
                data += bytes.dropFirst().prefix(size-data.count)
                seq = (seq+1) & 15
            default: return nil
            }
        }
        return size > 0 && data.count == size ? data : nil
    }

    private static func saeCode(_ word: Int) -> String {
        ["P", "C", "B", "U"][word >> 14] + hx(word & 0x3FFF, 4)
    }

    // VAG's older KWP P/U words encode the last three decimal digits as
    // a binary integer. Example: 0x412C = VAG 16684 = P0300. Never run
    // this conversion on OBD service 03, where 41 2C means C012C.
    static func legacyCode(_ word: Int) -> String? {
        let group = word >> 12
        guard group == 4 || group == 7, word & 0x3FF < 1000 else { return nil }
        let digits = ((word >> 10) & 3) * 1000 + (word & 0x3FF)
        let candidate = (group == 4 ? "P" : "U") + String(format: "%04d", digits)
        return DtcReference.isLegacyCode(candidate) ? candidate : nil
    }

    private static func kwpEntry(_ word: Int, status: Int, module: DtcModule) -> DtcEntry {
        let raw = hx(word, 4)
        if let code = legacyCode(word) {
            return DtcEntry(code: code, format: .legacy, rawWord: raw, status: status)
        }
        if module == .engine || module == .engine2 {
            return DtcEntry(code: saeCode(word), format: .engine, rawWord: raw, status: status)
        }
        return DtcEntry(code: String(format: "%05d", word), format: .vag, rawWord: raw, status: status)
    }

    static func obdEntries(_ data: [Int]) -> [DtcEntry]? {
        guard data.count >= 2, data[0] == 0x43, data.allSatisfy({ (0...255).contains($0) }),
              data.count == 2 + data[1] * 2 else { return nil }
        var result: [DtcEntry] = []
        for n in 0..<data[1] {
            let word = data[2 + 2*n] * 256 + data[3 + 2*n]
            guard word != 0 else { return nil }
            result.append(DtcEntry(code: saeCode(word), format: .obd, rawWord: hx(word, 4), status: -1))
        }
        return result
    }

    static func entries(from bytes: [Int], module: DtcModule) -> [DtcEntry]? {
        guard bytes.count >= 2, bytes[0] == 0x58, bytes.allSatisfy({ (0...255).contains($0) }),
              bytes.count == 2 + bytes[1] * 3,
              !(module == .climate && bytes.dropFirst(2).starts(with: [0x37,0x4C,0x35])) else { return nil }
        var result: [DtcEntry] = []
        for index in 0..<bytes[1] {
            let i = 2 + index * 3
            let word = bytes[i] * 256 + bytes[i + 1]
            guard word != 0 else { return nil }
            result.append(kwpEntry(word, status: bytes[i + 2], module: module))
        }
        return result
    }

    static func identificationText(_ bytes: [Int]) -> String {
        let payload = bytes.filter { $0 != 0x00 && $0 != 0xFF }
        guard !payload.isEmpty else { return "Ответ пустой" }
        let printable = payload.filter { (0x20...0x7E).contains($0) }.count
        if printable * 4 >= payload.count * 3 {
            let text = String(bytes: payload.map { UInt8($0) }, encoding: .ascii)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty { return text }
        }
        return payload.map { hx($0) }.joined(separator: " ")
    }

    /// Recognizes the answering block by its 1A9B identification payload. On this Cayenne
    /// the blocks sit on Porsche-specific physical addresses (АКПП 0x1A, пневма 0x38/0x39…),
    /// so the address alone cannot say which module answered — the ID bytes can.
    static func identifyModule(_ payload: [Int], kLineAddress: Int? = nil) -> DtcModule? {
        let text = String(bytes: payload.filter { (0x20...0x7E).contains($0) }.map { UInt8($0) },
                          encoding: .ascii)?.lowercased() ?? ""
        let rawText = String(decoding: payload.map { UInt8(clamping: $0) }, as: UTF8.self)
        let partNumber = text.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        if partNumber.contains("3d0909135") { return kLineAddress == 0xC0 ? .immobilizer : .kessy }
        if kLineAddress == 0xA5, DtcModule.seatPassenger.matchesIdentification(payload) { return .seatPassenger }
        if partNumber.contains("7l6937049") { return .onboardSupply }
        if rawText.range(of: #"7L0[ -]*907[ -]*379[ -]*C(?![A-Z])"#,
                         options: [.regularExpression, .caseInsensitive]) != nil { return .absEsp }
        for module in [DtcModule.climate, .onboardSupply, .wipers, .seatAdjustment] {
            if module == .seatAdjustment && kLineAddress != module.physical { continue }
            if module.matchesIdentification(payload) { return module }
        }
        let markers: [(String, DtcModule)] = [
            ("kessy", .kessy),
            ("bordnetz", .onboardSupply),
            ("zentralelektrik", .onboardSupply),
            ("central electrics", .onboardSupply),
            ("komfortsystem", .comfort),
            ("transfercase", .transferCase),
            ("einparkhilfe", .parkAssist),
            ("luftfdr", .suspension),
            ("gateway", .gateway),
            ("airbag", .airbag),
            ("kombiinstrument", .cluster),
            ("09d9277", .transmission),
            ("8te2", .engine),
        ]
        for (marker, module) in markers where text.contains(marker) {
            return module
        }
        // "Lenksäulenmodul": the ä (0xE4) is dropped by the printable filter.
        if text.contains("lenks"), text.contains("ulenmodul") { return .steeringColumn }
        return nil
    }
}
