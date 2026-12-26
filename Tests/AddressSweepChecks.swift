import Foundation

@main
enum AddressSweepChecks {
    static func main() {
        try! KaiChecks.run()
        checkSequentialClear()
        let plan = SweepRoute.plan
        let routes = Set(plan)
        let bytes = Set(0...255)
        precondition(routes.count == plan.count, "duplicate routes")
        precondition(Set(plan.map(\.address)) == bytes, "missing diagnostic address")

        let kLine = bytes.subtracting([0xF1])
        let can = bytes.subtracting([0x00])
        for mode in [SweepRoute.Mode.tp16, .tp20] {
            precondition(Set(plan.filter { $0.mode == mode }.map(\.address)) == can)
        }
        for rate in SweepRate.allCases {
            precondition(Set(plan.filter { $0.mode == .fast(rate) }.map(\.address)) == kLine)
            for address in kLine {
                precondition(routes.contains(SweepRoute(address: address, mode: .slow(rate, initByte: address))))
            }
            precondition(routes.contains(SweepRoute(address: 0x28, mode: .slow(rate, initByte: 0x83))))
        }
        precondition(!plan.contains { $0.rate != nil && $0.address == 0xF1 })
        let firstFastPass = plan.prefix { $0 != SweepRoute(address: 0x00, mode: .fast(.standard)) }
        precondition([0xC4, 0xA4, 0xA2].allSatisfy { address in firstFastPass.contains { $0.address == address } })

        func framed(_ bytes: [Int]) -> [Int] { bytes + [bytes.reduce(0, +) & 0xFF] }
        let data = [0x5A, 0x9B] + "7L6 937 049 N".utf8.map(Int.init)
        let frame = framed([0x80 + data.count, 0xF1, 0xFE] + data)
        precondition(SweepReply.kwpData(frame, from: 0xFE) == data)
        precondition(SweepReply.kwpData(framed([0x80, 0xF1, 0xFE, data.count] + data), from: 0xFE) == data)
        precondition(SweepReply.kwpData(frame, from: 0xFD) == nil)
        precondition(SweepReply.kwpData(Array(frame.dropLast()), from: 0xFE) == nil)
        precondition(SweepReply.kwpData(framed([0x82, 0xFE, 0xF1, 0x1A, 0x9B]), from: 0xFE) == nil)
        var reply = SweepReply()
        reply.inspect([Response(bytes: [0x7F, 0x1A, 0x78], errors: [])], option: 0x9B)
        precondition(reply.evidence != nil && reply.payload == nil)
        reply.inspect([Response(bytes: data, errors: [])], option: 0x9B)
        precondition(reply.module == .onboardSupply)
        precondition(Dtc.identifyModule("3D0-909-135 N".utf8.map(Int.init)) == .kessy)
        precondition(Dtc.identifyModule("unknown ECU".utf8.map(Int.init)) == nil)
        let traced: [(DtcModule, Int, String)] = [
            (.climate, 0x98, "7L5907040AF "),
            (.seatAdjustment, 0xA1, "7L0959760   "),
            (.onboardSupply, 0xA4, "7L5937049C  "),
            (.wipers, 0xA6, "7L0955119F  "),
            (.kessy, 0xC4, "3D0909135K  "),
        ]
        for (module, address, number) in traced {
            let payload = number.utf8.map { Int($0) }
            precondition(module.isBase && module.fastInitTargets.first == address)
            precondition(module.matchesIdentification(payload))
            var found = SweepReply(kLineAddress: address)
            found.inspect([Response(bytes: [0x5A, 0x9B] + payload, errors: [])], option: 0x9B)
            precondition(found.module == module, "Unexpected module for \(number) at \(hx(address))")
        }
        // The seat component's part number alone cannot distinguish the two sides.
        let seat = "7L0959760   Sitzverstellung".utf8.map { Int($0) }
        precondition(Dtc.identifyModule(seat, kLineAddress: 0xA1) == .seatAdjustment)
        precondition(Dtc.identifyModule(seat, kLineAddress: 0x36) == nil)
        precondition(Dtc.identifyModule(seat, kLineAddress: 0xA2) == nil)
        precondition(Dtc.identifyModule(seat) == nil)
        precondition(DtcModule.seatAdjustment.isBase && DtcModule.seatPassenger.isBase)
        precondition(DtcModule.wipers.fastInitTargets == [0xA6])
        precondition(!DtcModule.onboardSupply.matchesIdentification("7L5937049CA".utf8.map(Int.init)))
        let catalog = DtcModule.allCases
        precondition(catalog.count == 41 && Set(catalog.map(\.address)).count == 41)
        precondition(catalog.filter(\.isBase).count == 18)
        precondition(Set(catalog.compactMap(\.physical)).count == 40)
        precondition(Set(catalog.compactMap(\.tp20)).count == 38)
        precondition(catalog.filter { $0.clearPart != nil }.count == 8)
        precondition(DtcModule.transferCase.address == 0x22 && DtcModule.transferCase.physical == 0x1C)
        precondition(DtcModule.positionSensor.physical == 0x69 && DtcModule.positionSensor.address == 0x1C)
        precondition(DtcModule.absEsp.slow == 0x83 && DtcModule.absEsp.tp20 == 3)
        precondition(DtcModule.suspension.tp20 == 4 && DtcModule.suspension.physical == 0x38)
        precondition(DtcModule.immobilizer.physical == 0xC0 && DtcModule.kessy.physical == 0xC4)
        precondition(DtcModule.mediaPlayer.physical == nil && DtcModule.mediaPlayer.tp20 == 0x54)
        precondition(DtcModule.seatPassenger.physical == 0xA5)
        precondition(Dtc.identifyModule(seat, kLineAddress: 0xA5) == .seatPassenger)
        precondition(DtcModule.engine.dtcCommand == "1800FF00")
        precondition(DtcModule.transmission.dtcCommand == "1802FF00")
        precondition(Dtc.entries(from: [0x58,0], module: .engine)?.isEmpty == true)
        precondition(Dtc.entries(from: [0x58,1,0x05,0x61,0x22], module: .engine)?.first?.code == "P0561")
        precondition(Dtc.entries(from: [0x58,1,0x04,0xC1,0xE1], module: .airbag)?.first?.code == "01217")
        precondition(Dtc.entries(from: [0x58,1,0x05], module: .absEsp) == nil)
        precondition(Dtc.entries(from: [0x58,0,0x58,0], module: .absEsp) == nil)
        precondition(Dtc.entries(from: [0x58,1,0x37,0x4C,0x35], module: .climate) == nil)
        precondition(Dtc.entries(from: [0x7F,0x18,0x78], module: .engine) == nil)
        let single = "7E9 02 43 00\n7E8 04 43 01 01 33 00 00 00"
        precondition(Dtc.canPayload(single, from: 0x7E8) == [0x43,1,1,0x33])
        precondition(Dtc.canPayload(single, from: 0x7EA) == nil)
        let multi = "7E8 10 0A 43 04 05 61 04 41\n7E8 21 01 33 C1 23 00 00 00"
        let joined = Dtc.canPayload(multi, from: 0x7E8) ?? []
        precondition(Dtc.obdEntries(joined)?.map(\.code) == ["P0561","P0441","P0133","U0123"])
        precondition(Dtc.canPayload(multi.replacingOccurrences(of:" 21 ",with:" 22 "), from: 0x7E8) == nil)
        precondition(Dtc.canPayload("7E8 10 0A 43 04 05 61 04 41", from: 0x7E8) == nil)
        precondition(Dtc.obdEntries([0x43,0])?.isEmpty == true)
        precondition(Dtc.obdEntries([0x43,1]) == nil)
        // A 0x58 KWP answer and a 0x43 OBD answer can carry the same
        // bytes with different meanings. Validate both paths with real words.
        let reference = DtcReference.shared
        precondition(reference.count >= 29435, "Incomplete bundled DTC reference")
        precondition(reference.description(for: "B100011").contains("массу"))
        precondition(reference.subcodes(of: "B1000").contains("B100011"))
        func kwp(_ module: DtcModule, _ word: Int, _ status: Int = 0x24) -> DtcEntry {
            Dtc.entries(from: [0x58, 1, word >> 8, word & 255, status], module: module)!.first!
        }
        let examples: [(DtcModule, Int, Int, String, String)] = [
            (.engine, 0x0561, 0x22, "P0561", "напряжение"),
            (.engine2, 0x0307, 0x20, "P0307", "цилиндре 7"),
            (.engine, 0x412C, 0x20, "P0300", "Пропуски"),
            (.engine, 0x40E6, 0x20, "P0230", "насоса"),
            (.engine, 0x41B9, 0x20, "P0441", "адсорбера"),
            (.engine, 0x4919, 0x20, "P2281", "Утечка"),
            (.transmission, 0x0522, 0xA4, "01314", "двигателем"),
            (.transferCase, 0x0522, 0x64, "01314", "двигателем"),
            (.absEsp, 0x0522, 0x2D, "01314", "двигателем"),
            (.suspension, 0x06EC, 0x28, "01772", "G291"),
            (.gateway, 0x01CB, 0x64, "00459", "J523"),
            (.cluster, 0x01CB, 0x64, "00459", "дисплей"),
            (.onboardSupply, 0x038B, 0x60, "00907", "нагрузки"),
            (.parkAssist, 0x01B5, 0x26, "00437", "G335"),
            (.parkAssist, 0x053D, 0x28, "01341", "J285"),
            (.parkAssist, 0x060A, 0x28, "01546", "G204"),
            (.airbag, 0x04C1, 0xE1, "01217", "N199"),
            (.climate, 0x0561, 0x64, "01377", "охраны"),
            (.transmission, 0x707B, 0x20, "U0123", "связи")
        ]
        for (module, word, status, code, part) in examples {
            let item = kwp(module, word, status)
            precondition(item.code == code && item.description.contains(part), "\(module) \(item)")
            precondition(item.rawWord == hx(word,4) && item.status == status)
        }
        for module in catalog {
            let engine = module == .engine || module == .engine2
            let e = kwp(module, 0x0522)
            precondition(e.code == (engine ? "P0522" : "01314"))
            precondition(!e.description.contains("Точного описания нет"))
        }
        let pair = Dtc.entries(from: [0x58,2,5,0x22,0xA4,5,0x22,0xAD], module: .transmission)!
        precondition(pair[0].code == pair[1].code && pair[0].id != pair[1].id)
        precondition(pair[0].symptom == "Нет сигнала или связи")
        precondition(pair[1].symptom?.contains("Прочитай") == true)
        precondition(kwp(.suspension, 0x06EC, 0x28).symptom == "Недостоверный сигнал")
        precondition(kwp(.engine, 0x0561, 0x22).symptom == nil)
        let mixed = Dtc.obdEntries([0x43,5,0x41,0x2C,0x90,0,0xC1,0x21,0x01,0x33,0x50,0x1A])!
        precondition(mixed.map(\.code) == ["C012C","B1000","U0121","P0133","C101A"])
        precondition(mixed.allSatisfy { $0.symptom == nil })
        precondition(mixed[3].description.contains("медленная"))
        precondition(Dtc.entries(from: [0x58,1,0,0,0], module: .engine) == nil)
        precondition(Dtc.entries(from: [0x58,1,-1,0,0], module: .engine) == nil)
        precondition(Dtc.obdEntries([0x43,1,0,256]) == nil)
        precondition(kwp(.gateway, 0x6789).code == "26505")
        precondition(kwp(.gateway, 0x6789).description.contains("Точного описания нет"))
        print("DTC checks passed for \(catalog.count) profiles, \(reference.count) offline definitions.")
        for module in catalog {
            precondition(DtcReference.normalize("01772", module: module) == "01772")
            precondition(DtcReference.normalize("16684", module: module) == "P0300")
            precondition(DtcReference.normalize("b1000-11", module: module) == "B100011")
            precondition(DtcReference.normalize("P056100", module: module) == "P0561")
            precondition(DtcReference.normalize("0x0522", module: module) == kwp(module, 0x0522).code)
        }
        precondition(DtcReference.normalize("VAG 01314", module: .gateway) == "01314")
        precondition(DtcReference.normalize("P0561XX", module: .engine) == nil)
        precondition(DtcReference.normalize("0x0000", module: .engine) == nil)
        precondition(DtcReference.normalize("65536", module: .engine) == nil)
        let testFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: testFile) }
        let base = DtcReference.Table(version: 1, labels: ["01314": "Основной текст"], legacy: [], original: nil)
        let table = DtcReference.Table(version: 1, labels: ["01314": "Второй текст", "B100011": "Вариант 11",
            "B100012": "Вариант 12", "P0300": "Проверка"], legacy: ["P0300"], original: ["P0300": "Дополнение"])
        try! JSONEncoder().encode(table).write(to: testFile)
        let parsed = try! DtcReference.Table.read(testFile)
        let merged = DtcReference(base: base, local: parsed)
        precondition(merged.count == 4 && merged.description(for: "01314") == "Основной текст")
        precondition(merged.alternative("01314") == "Второй текст")
        precondition(merged.subcodes(of: "B1000") == ["B100011", "B100012"])
        precondition(merged.description(for: "B100011") == "Вариант 11")
        precondition(merged.description(for: "B1000").contains("подтип"))
        precondition(merged.alternative("P0300") == "Дополнение")
        let invalid = DtcReference.Table(version: 1, labels: ["X1234": "Ошибка"], legacy: [], original: nil)
        try! JSONEncoder().encode(invalid).write(to: testFile)
        precondition((try? DtcReference.Table.read(testFile)) == nil)
        print("Checked per-module search, subtype separation, reference priority and input validation.")
        let identity = [0x5A,0x9B] + "8TE2ASN300000045".utf8.map { Int($0) }
        precondition(DtcModule.engine.permitsClear(identity))
        precondition(!DtcModule.engine.permitsClear(Array(identity.dropLast())))
        precondition(!DtcModule.airbag.permitsClear(identity))
        precondition(!DtcModule.transmission.permitsClear(identity))
        precondition(!DtcModule.engine.permitsClear([0x5A,0x91] + Array(identity.dropFirst(2))))
        print("Verified \(plan.count) unique routes, 256 diagnostic address values, KWP reply validation and ECU identification.")
    }

    private static func checkSequentialClear() {
        let lamps = DtcModule.allCases.filter(\.lighting)
        precondition(lamps == [.leftHeadlight, .rightHeadlight])
        precondition(lamps.compactMap(\.physical) == [0x71, 0x72])
        precondition(lamps.map(\.title) == ["Фара HBA · 71", "Фара HBA · 72"])
        precondition(lamps.compactMap(\.tp20) == [0x38, 0x39])
        var states: [DtcModule: ModuleDiagnostic] = [:]
        states[.leftHeadlight] = ModuleDiagnostic()
        states[.rightHeadlight] = ModuleDiagnostic()
        states[.leftHeadlight]?.softwareNumber = "71"
        precondition(states[.rightHeadlight]?.softwareNumber != "71")

        func passport(_ part: String) -> [Int] {
            [0x5A,0x9B] + (part.padding(toLength: 12, withPad: " ", startingAt: 0) + "0101").utf8.map(Int.init)
        }
        let gateway = passport("6N0909901")
        precondition(DtcModule.gateway.batchAccess(gateway, dedicatedRoute: true) == .writable)
        precondition(DtcModule.gateway.batchAccess(gateway, dedicatedRoute: false) != .writable)
        precondition(DtcModule.radio.batchAccess(gateway, dedicatedRoute: true) != .writable)
        precondition(DtcModule.engine.batchAccess(passport("09D927750AK"), dedicatedRoute: true) != .writable)
        precondition(DtcModule.cluster.batchAccess([0x41,0,1,2,3,4], dedicatedRoute: true) != .writable)
        precondition(DtcModule.climate.batchAccess(passport("7L5907040AF"), dedicatedRoute: true) == .writable)
        precondition(DtcModule.airbag.batchAccess(passport("3D0909601D"), dedicatedRoute: true) != .writable)
        precondition(DtcModule.seatPassenger.batchAccess(passport("7L0959760"), dedicatedRoute: true) == .writable)
        precondition(DtcModule.seatAdjustment.batchAccess(passport("7L0959760"), dedicatedRoute: true) == .writable)
        for module in DtcModule.allCases {
            precondition(module.batchAccess([], dedicatedRoute: true) != .writable)
            precondition(module.batchAccess(passport("UNKNOWN"), dedicatedRoute: true) != .writable)
            precondition(module.batchAccess(passport("3D0909601D"), dedicatedRoute: true) != .writable)
        }

        let faults = Dtc.entries(from: [0x58,1,0x05,0x61,0x22], module: .engine)!
        var report = ClearBatch()
        var writes: [DtcModule] = []
        var verified: [DtcModule] = []
        var current: DtcModule?
        try! ClearBatch.run(
            progress: { _, _ in },
            connect: { m in
                precondition(current == nil && m == DtcModule.allCases[report.rows.count])
                current = m
                switch m {
                case .transmission: return .unavailable
                case .suspension: throw ElmError.connect("test")
                case .cluster: return .readOnly("test")
                default: return .writable
                }
            },
            read: { m, _ in
                precondition(current == m && !m.lighting)
                if m == .transferCase { return [] }
                if m == .absEsp { return nil }
                return faults
            },
            erase: { m in
                precondition(current == m && !writes.contains(m))
                writes.append(m)
                if m == .climate { return (false, true, "pending") }
                if m == .parkAssist { return (false, false, "refused") }
                return (true, false, "ok")
            },
            verify: { m, before, _ in
                precondition(current == m && writes.last == m && before == faults)
                verified.append(m)
                if m == .gateway { return faults }
                if m == .wipers { return nil }
                return []
            },
            record: { m, result in
                precondition(current == m)
                report.rows.append((m, result))
                current = nil
            }
        )
        precondition(report.rows.map { $0.0 } == DtcModule.allCases)
        let skipped: Set<DtcModule> = [.transmission, .transferCase, .absEsp, .suspension, .cluster,
                                       .airbag, .leftHeadlight, .rightHeadlight]
        precondition(writes == DtcModule.allCases.filter { !skipped.contains($0) })
        precondition(verified == writes.filter { $0 != .parkAssist })
        let outcomes = Dictionary(uniqueKeysWithValues: report.rows)
        precondition(outcomes[.engine] == .cleared(1))
        precondition(outcomes[.transferCase] == .clean)
        precondition(outcomes[.gateway] == .remaining(["P0561"]))
        precondition(outcomes[.climate] == .emptyWithoutAck)
        precondition(outcomes[.parkAssist] == .failed("refused"))
        precondition(outcomes[.wipers]?.wasCleared == false)
        precondition(outcomes[.mediaPlayer] == .cleared(1) && !report.successful)
        precondition(outcomes[.leftHeadlight] == .identificationOnly &&
                     outcomes[.rightHeadlight] == .identificationOnly)

        var connected: [DtcModule] = []
        do {
            try ClearBatch.run(
                progress: { _, _ in },
                connect: { connected.append($0); return .writable },
                read: { _, _ in faults },
                erase: { _ in throw ElmError.closed },
                verify: { _, _, _ in fatalError("unexpected verification") },
                record: { _, result in precondition(!result.wasCleared) }
            )
            fatalError("lost adapter must terminate batch")
        } catch ElmError.closed {
            precondition(connected == [.engine])
        } catch { fatalError("unexpected error \(error)") }
        print("Verified separate 71/72 lamps, all 41 controllers in order, single erase, re-read and adapter loss.")
    }
}
