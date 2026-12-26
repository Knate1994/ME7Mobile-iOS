import Foundation

@main
enum AddressSweepChecks {
    static func main() {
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
        let identity = [0x5A,0x9B] + "8TE2ASN300000045".utf8.map { Int($0) }
        precondition(DtcModule.engine.permitsClear(identity))
        precondition(!DtcModule.engine.permitsClear(Array(identity.dropLast())))
        precondition(!DtcModule.airbag.permitsClear(identity))
        precondition(!DtcModule.transmission.permitsClear(identity))
        precondition(!DtcModule.engine.permitsClear([0x5A,0x91] + Array(identity.dropFirst(2))))
        print("Verified \(plan.count) unique routes, 256 diagnostic address values, KWP reply validation and ECU identification.")
    }
}
