import Foundation

/// One snapshot of the eight 0045 mixture adaptations. The groups exist only for this operation.
struct KaiFuel: Equatable {
    let trims: [Double]
    let volts: Double
    let faults: [DtcEntry]
    var zero: Bool {
        trims.prefix(4).allSatisfy { abs($0) <= 100.0/32768 } && trims.dropFirst(4).allSatisfy { $0 == 0 }
    }
    var description: String {
        var lines = ["Ряд 1 / ряд 2"]
        for (i, label) in ["FRAU","FRAO","RKAT","RKAZ"].enumerated() {
            lines.append(label + String(format: "   %+.3f %% / %+.3f %%", trims[2*i], trims[2*i+1]))
        }
        lines.append(String(format: "%.2f В", volts))
        lines.append(faults.isEmpty ? "Ошибок нет" : faults.map { $0.code }.joined(separator: ", "))
        return lines.joined(separator: "\n")
    }

    private static let groups: [[(Int,Int)]] = [
        [(0xF88A,2),(0x385185,1),(0x38053B,1)],
        [(0x385538,2),(0x385532,2)],
        [(0x38552A,2),(0x385524,2)],
        [(0x385542,2),(0x38553C,2)],
        [(0x38554A,2),(0x385544,2)]
    ]

    static func sample(id: KaiID, previous: KaiFuel? = nil, backup: (() throws -> Void)? = nil,
                       send: KaiSend) throws -> KaiFuel {
        guard id.supportsAdaptation(.engine) else { throw KaiFailure("Только ME7.1.1 с ПО 0045") }
        var assigned: [Int] = []
        let incomplete = KaiFailure("Неполный ответ ME7.1.1")
        func define(_ data: [Int]) throws {
            let r = try send(data)
            guard r.starts(with: [0x6C,data[1]]) else { throw incomplete }
        }
        func read(_ slot: Int) throws -> [Int] {
            let b = try send([0x21,slot])
            guard b.count == 6, b.starts(with: [0x61,slot]) else { throw incomplete }
            return Array(b.dropFirst(2))
        }
        func stoppedVoltage() throws -> Double {
            let data = try read(0xF0)
            let voltage = Double(data[3]) * 0.0704
            guard data.prefix(3).allSatisfy({ $0 == 0 }), (11.5...15.5).contains(voltage) else {
                throw KaiFailure("Нужны заглушённый двигатель, неподвижный автомобиль и питание 11,5–15,5 В")
            }
            return voltage
        }
        func snapshot() throws -> KaiFuel {
            var values: [Double] = []
            for slot in 0xF1...0xF4 {
                let b = try read(slot)
                for i in [0,2] {
                    let word = b[i] + 256*b[i+1]
                    let value = slot <= 0xF2 ? Double(word-32768) * 100 / 32768
                        : Double(Int16(truncatingIfNeeded: word)) * 0.046875
                    guard abs(value) <= 60 else { throw KaiFailure("Коррекция вне диапазона проверки") }
                    values.append(value)
                }
            }
            let codes = try send([0x18,0,0xFF,0])
            guard let faults = Dtc.entries(from: codes, module: .engine), faults.count <= 20 else { throw incomplete }
            return KaiFuel(trims: values, volts: try stoppedVoltage(), faults: faults)
        }
        func run() throws -> KaiFuel {
            for (index, group) in groups.enumerated() {
                let slot = 0xF0 + index
                try define([0x2C,slot,4])
                assigned.append(slot)
                var position = 1
                for (address,size) in group {
                    try define([0x2C,slot,3,position,size,address >> 16,(address >> 8) & 255,address & 255])
                    position += size
                }
            }
            _ = try stoppedVoltage()
            let current = try snapshot()
            guard let previous else { return current }
            guard !current.zero, current.trims == previous.trims, current.faults == previous.faults,
                  let backup else { throw KaiFailure("Данные изменились. Прочитай коррекции ещё раз") }
            try backup()
            for _ in 0..<3 {
                let start = ProcessInfo.processInfo.systemUptime
                _ = try stoppedVoltage()
                guard ProcessInfo.processInfo.systemUptime - start < 1.1 else { throw KaiFailure("Медленный ответ ЭБУ") }
            }
            guard try send([0x14,0xFF,0]) == [0x54,0xFF,0] else { throw KaiFailure("Нет подтверждения очистки DME") }
            var stable = false
            for _ in 0..<5 {
                let after = try snapshot()
                if stable && after.zero { return after }
                stable = after.zero
            }
            throw KaiFailure("Команда принята, но сброс восьми коррекций не подтверждён")
        }
        func release() throws {
            for slot in assigned.reversed() { try define([0x2C,slot,4]) }
        }
        let result: KaiFuel
        do { result = try run() }
        catch ElmError.closed { throw ElmError.closed }
        catch { try release(); throw error }
        try release()
        return result
    }
}
