import Foundation

struct Trouble: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func hex(_ n: Int) -> String { String(format: "%02X", n) }

enum Sensor: Int, CaseIterable, Identifiable {
    case rpm = 0x0C, speed = 0x0D, load = 0x04, throttle = 0x11, pedal = 0x49
    case map = 0x0B, baro = 0x33, maf = 0x10, timing = 0x0E
    case air = 0x0F, coolant = 0x05, oil = 0x5C, rail = 0x23
    case shortTrim = 0x06, longTrim = 0x07, lambda = 0x24, lambda2 = 0x34
    case target = 0x44, volts = 0x42
    var id: Int { rawValue }
    static let basic: Set<Sensor> = [.rpm,.speed,.map,.maf,.throttle,.air,.coolant,.timing]
    var meta: (name: String, unit: String, key: String, digits: Int) {
        switch self {
        case .rpm: return ("Обороты","об/мин","rpm",0)
        case .speed: return ("Скорость","км/ч","speed_kmh",0)
        case .load: return ("Нагрузка","%","load_pct",1)
        case .throttle: return ("Дроссель","%","throttle_pct",1)
        case .pedal: return ("Педаль D","%","pedal_d_pct",1)
        case .map: return ("Впуск, абс.","кПа","map_abs_kPa",0)
        case .baro: return ("Атмосфера","кПа","baro_kPa",0)
        case .maf: return ("Расход воздуха","г/с","maf_g_s",2)
        case .timing: return ("Угол зажигания","°","spark_deg",1)
        case .air: return ("Воздух на впуске","°C","iat_C",0)
        case .coolant: return ("Антифриз","°C","coolant_C",0)
        case .oil: return ("Масло","°C","oil_C",0)
        case .rail: return ("Топливная рампа","бар","rail_gauge_bar",1)
        case .shortTrim: return ("Коррекция STFT 1","%","stft1_pct",1)
        case .longTrim: return ("Коррекция LTFT 1","%","ltft1_pct",1)
        case .lambda: return ("λ зонда 1 · U","","lambda_b1s1_U",3)
        case .lambda2: return ("λ зонда 1 · I","","lambda_b1s1_I",3)
        case .target: return ("λ заданная","","lambda_cmd",3)
        case .volts: return ("Питание ЭБУ","В","ecu_V",2)
        }
    }

    func value(_ bytes: [UInt8]) -> Double? {
        guard let first = bytes.first else { return nil }
        let a = Double(first)
        switch self {
        case .speed, .map, .baro: return a
        case .air, .coolant, .oil: return a - 40
        case .timing: return a / 2 - 64
        case .shortTrim, .longTrim: return (a - 128) / 1.28
        case .load, .throttle, .pedal: return a * 100 / 255
        default:
            guard bytes.count >= 2 else { return nil }
            let word = a * 256 + Double(bytes[1])
            switch self {
            case .rpm: return word / 4
            case .maf: return word / 100
            case .rail: return word / 10
            case .volts: return word / 1000
            case .lambda, .lambda2: return bytes.count >= 4 ? word / 32768 : nil
            case .target: return word / 32768
            default: return nil
            }
        }
    }

    func formatted(_ n: Double) -> String {
        String(format: "%.*f", locale: Locale(identifier: "en_US_POSIX"), meta.digits, n)
    }
}

enum FaultMode: Int, CaseIterable, Identifiable {
    case stored = 3, pending = 7, permanent = 10
    var id: Int { rawValue }
    var name: String {
        switch self {
        case .stored: return "Сохранённые"
        case .pending: return "Ожидающие"
        case .permanent: return "Постоянные"
        }
    }
}

struct FaultReport: Identifiable {
    var id: Int { mode.id }
    let mode: FaultMode
    let codes: [String]
    let problem: String?
    init(_ mode: FaultMode, raw: String) {
        self.mode = mode
        do {
            let parsed = try OBD.faults(raw, mode: mode)
            codes = parsed
            problem = nil
        } catch {
            codes = []
            problem = error.localizedDescription
        }
    }
}

enum OBD {
    // ATH1, ISO 15765-4. Ignore other ECU IDs and require an entire ISO-TP message.
    static func payload(_ text: String, service: Int) throws -> [UInt8] {
        let upper = text.uppercased()
        var bytes = [UInt8]()
        var expected = 0
        var seq = 1
        var negative: UInt8?
        for line in upper.components(separatedBy: .newlines) {
            let s = line.filter { !$0.isWhitespace }
            guard s.hasPrefix("7E8") else { continue }
            let chars = Array(s.dropFirst(3))
            guard !chars.isEmpty, chars.count % 2 == 0, chars.count <= 16 else { throw Trouble("Неверная длина CAN-кадра") }
            var b = [UInt8]()
            for i in stride(from: 0, to: chars.count, by: 2) {
                guard let v = UInt8(String(chars[i...i+1]), radix:16) else { throw Trouble("Неверный формат CAN") }
                b.append(v)
            }
            switch b[0] >> 4 {
            case 0:
                expected = Int(b[0])
                guard (1...7).contains(expected), b.count > expected else { throw Trouble("Неполный ответ ЭБУ") }
                bytes = Array(b.dropFirst().prefix(expected))
            case 1:
                guard b.count == 8 else { throw Trouble("Неполный первый кадр") }
                expected = Int(b[0] & 15) * 256 + Int(b[1])
                guard expected > 7 else { throw Trouble("Некорректная длина ISO-TP") }
                bytes = Array(b.dropFirst(2))
                seq = 1
            case 2:
                guard expected > bytes.count, b.count > 1, Int(b[0] & 15) == seq else {
                    throw Trouble("Пропущен кадр ISO-TP")
                }
                seq = (seq + 1) & 15
                bytes += b.dropFirst()
            default: continue
            }
            if bytes.count >= expected {
                if bytes.first == UInt8(service + 0x40) { return Array(bytes.prefix(expected)) }
                if bytes.count >= 3, bytes[0] == 0x7F, bytes[1] == UInt8(service) { negative = bytes[2] }
                expected = 0
                bytes = []
            }
        }
        if expected > 0 { throw Trouble("Ответ ЭБУ оборвался") }
        if let n = negative { throw Trouble("Отрицательный ответ ЭБУ · \(hex(Int(n)))") }
        if let reason = ["NO DATA","CAN ERROR","UNABLE TO CONNECT","BUS ERROR","STOPPED","BUFFER FULL"].first(where: { upper.contains($0) }) {
            throw Trouble("Нет данных · \(reason)")
        }
        throw Trouble("Нет ответа двигателя 7E8")
    }

    static func data(_ raw: String, pid: Int) throws -> [UInt8] {
        let b = try payload(raw, service: 1)
        guard b.count > 2, b[1] == UInt8(pid) else { throw Trouble("Не совпадает PID \(hex(pid))") }
        return Array(b.dropFirst(2))
    }

    static func support(_ raw: String, base: Int) throws -> Set<Int> {
        let b = try data(raw, pid: base)
        guard b.count == 4 else { throw Trouble("Неполная маска доступных каналов") }
        return Set((0..<32).compactMap { i in
            b[i / 8] & UInt8(0x80 >> (i % 8)) != 0 ? base + 1 + i : nil
        })
    }

    static func faults(_ raw: String, mode: FaultMode) throws -> [String] {
        let b = try payload(raw, service: mode.rawValue)
        guard b.count >= 2 else { throw Trouble("Нет числа ошибок") }
        let count = Int(b[1])
        let end = 2 + count * 2
        guard b.count >= end, b.dropFirst(end).allSatisfy({ $0 == 0 }) else {
            throw Trouble("Число ошибок не совпало с длиной ответа")
        }
        return try (0..<count).map { i in
            let a = Int(b[2 + 2*i]), z = Int(b[3 + 2*i])
            guard a != 0 || z != 0 else { throw Trouble("Пустой код в ответе") }
            return ["P","C","B","U"][a >> 6] + hex(a & 63) + hex(z)
        }
    }
}
