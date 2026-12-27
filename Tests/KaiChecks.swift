import Foundation

enum KaiChecks {
    static func run() throws {
        try HBAChecks.run()
        perControllerTools()
        for found: Set<DtcModule> in [[], [.engine,.kessy], Set(DtcModule.allCases)] {
            let cards = DtcModule.displayOrder(found: found)
            precondition(Set(cards) == Set(DtcModule.allCases) && cards.count == 41)
            precondition(cards.firstIndex(of: .leftHeadlight)! + 1 == cards.firstIndex(of: .rightHeadlight)!)
        }
        let profile: [(DtcModule,String,String,Int)] = [
            (.engine,"8TE2ASN30000","0045",3), (.transmission,"09D927750AK","0362",3),
            (.transferCase,"0AD927755AA","1090",0), (.absEsp,"7L0907379C","0107",3),
            (.suspension,"7L0907553E","3550",3), (.gateway,"6N0909901","0101",3),
            (.cluster,"7L5920980C","3010",3), (.onboardSupply,"7L5937049C","2703",3),
            (.climate,"7L5907040AF","2817",3), (.parkAssist,"7L0919283C","0505",0),
            (.steeringColumn,"7L5953549C","1701",3), (.seatAdjustment,"7L0959760","0703",0),
            (.wipers,"7L0955119F","2416",3), (.airbag,"3D0909601D","0953",3),
            (.seatPassenger,"7L0959760","0701",0), (.immobilizer,"3D0909135K","6400",3),
            (.kessy,"3D0909135K","6400",3)
        ]
        var ids: [DtcModule:KaiID] = [:]
        for (m,number,sw,length) in profile {
            var data = [0x5A,0x9B] + (number.padding(toLength: 12, withPad: " ", startingAt: 0) + sw).utf8.map(Int.init)
            if ![DtcModule.engine,.transmission,.transferCase,.cluster,.parkAssist].contains(m) { data[14] |= 128 }
            data += [length,0,0,30,0,0,0,0,0,42]
            if m == .steeringColumn { data += Array("Lenksäulenmodul".data(using: .windowsCP1252)!).map(Int.init) }
            let id = KaiID(data, module: m)!
            ids[m] = id
            precondition(id.part == number && id.software == sw)
            precondition(id.coding == (length == 3 ? 30 : nil))
            precondition(id.workshop == (length == 3 && m != .engine ? "00042" : nil))
            precondition(id.supportsAdaptation(m) == [.engine,.climate,.parkAssist,.seatAdjustment].contains(m))
        }
        precondition(ids[.steeringColumn]?.component == "Lenksäulenmodul")
        precondition(KaiID.decimal(30) == "0000030")
        precondition(KaiID([0x5A,0x9B,1,2,3,4],module: .climate) == nil)
        let hw = [0x5A,0x91] + "7L0 907 379 C".utf8.map(Int.init)
        precondition(KaiID(hw,module: .absEsp)?.part == "7L0 907 379 C")
        for lamp in [DtcModule.leftHeadlight,.rightHeadlight] {
            for number in ["7L5 941 005 N","7L5 941 005 AA"] {
                let b = [0x61,0x80,48,49,48,49,2,9] + number.padding(toLength:18,withPad:"\0",startingAt:0).utf8.map(Int.init)
                let id = KaiID(b,module:lamp)!
                precondition(id.part == number && id.coding == nil)
                let values = try KaiGroup.decode(b,group:128,module:lamp)
                precondition(values == [id.title])
            }
            precondition(!KaiGroup.allowed(199,module:lamp))
        }
        let values = try KaiGroup.decode([0x61,1,1,50,80,26,10,90,54,1,2,21,100,120],group:1,module:.engine)
        precondition(values == ["800 об/мин","80 °C","258","12 В"])
        precondition((try? KaiGroup.decode([0x61,1,2],group:2,module:.engine)) == nil)
        try channels(ids[.parkAssist]!,ids[.climate]!)
        try fuel(ids[.engine]!)
        print("Kai: verified 17 KWP profiles, both HBA routes, coding, channel and mixture checks")
    }

    private static func perControllerTools() {
        precondition(ModuleFunction.allCases.map(\.rawValue) == ["02", "07", "08", "10"])
        var cards: [DtcModule: ModuleDiagnostic] = [:]
        for (index, module) in DtcModule.allCases.enumerated() {
            var state = ModuleDiagnostic()
            precondition(state.identifiers.isEmpty && state.draft.source(id: nil) == nil)
            state.draft.original = String(index)
            state.draft.proposedCode = String(index + 1)
            state.draft.channel = String(index + 2)
            state.draft.group = String(index + 3)
            state.tools.measurements = [module.title]
            cards[module] = state
        }
        precondition(Set(cards.values.map(\.sessionID)).count == DtcModule.allCases.count)
        for (index, module) in DtcModule.allCases.enumerated() {
            let item = cards[module]!
            precondition(item.draft.source(id: nil) == index && item.draft.code(id: nil) == String(index + 1))
            precondition(item.draft.channel == String(index + 2) && item.draft.group == String(index + 3))
            precondition(item.tools.measurements == [module.title])
        }
        let session = cards[.engine]!.sessionID
        cards[.engine] = ModuleDiagnostic()
        precondition(cards[.engine]!.sessionID != session && cards[.engine]!.draft.code(id: nil).isEmpty)
        precondition(cards[.transmission]!.draft.code(id: nil) == "2")
        precondition(cards[.engine]!.tools.measurements.isEmpty)
        print("Verified isolated controller inputs and results in all 41 cards")
    }

    private static func channels(_ park: KaiID, _ climate: KaiID) throws {
        func hex(_ b: [Int]) -> String { b.map { hx($0) }.joined() }
        var after = climate.bytes
        after[21] = 10
        let request = [0x3B,0x9A] + Array(after[22..<28]) + Array(after[14..<22])
        let coding = ["KAI955 98 0",climate.raw,"30",hex(request),"7B9A",hex(after)].joined(separator:"\n")
        let good = try KaiChange(module:.climate,id:climate,channel:0,old:30,new:10,proof:coding)
        precondition(good.request == request && good.verified == after)
        precondition((try? KaiChange(module:.climate,id:climate,channel:0,old:30,new:20,proof:coding)) == nil)
        let cmd = [0x31,0xBB,1,3,0,55] + Array(park.bytes[22..<28])
        let proof = ["KAI955 60 1",park.raw,"45",hex(cmd),"71BB010300","71BA010300030037"].joined(separator:"\n")
        let change = try KaiChange(module:.parkAssist,id:park,channel:1,old:45,new:55,proof:proof)
        precondition((try? KaiChange(module:.parkAssist,id:park,channel:2,old:45,new:55,proof:proof)) == nil)
        precondition((try? KaiChange(module:.parkAssist,id:park,channel:1,old:45,new:55,proof:proof+"\n14FF00")) == nil)
        for channel in [0,50,256] { precondition(!KaiChannel.allowed(.parkAssist,park,channel)) }
        var tape = [
            ("31B80000","71B80000"), ("31B80103","71B8010300"), ("31B9010301","71B9010300"),
            ("31BA0103","71BA01030003002D"), ("31B901030037","71B9010300"),
            ("31BA0103","71BA010300030037"), (hex(cmd),"71BB010300"), ("32B80103","72B80103")
        ]
        var saved = false
        let old = try KaiChannel.run(module:.parkAssist,id:park,channel:1,change:change,backup:{saved = true}) { b in
            let (req,res) = tape.removeFirst()
            precondition(req == hex(b))
            if b == cmd { precondition(saved) }
            return hexBytes(res)!
        }
        precondition(tape.isEmpty && saved && old == 45)
        var stop = false
        let rejected = try? KaiChannel.run(module:.parkAssist,id:park,channel:1,change:change,backup:{fatalError()}) { b in
            if b == [0x31,0xBA,1,3] { return [0x71,0xBA,1,3,0,3,0,44] }
            if b[0] == 0x32 { stop = true }
            return [b[0]+64] + Array(b[1..<4])
        }
        precondition(rejected == nil && stop)
    }

    private static func fuel(_ id: KaiID) throws {
        var clears = 0, speed = 0, saved = false
        func send(_ b: [Int]) throws -> [Int] {
            switch b[0] {
            case 0x2C: return [0x6C,b[1]]
            case 0x21:
                if b[1] == 0xF0 { return [0x61,b[1],0,0,speed,180] }
                if b[1] <= 0xF2 { return [0x61,b[1],0,128,0,128] }
                return [0x61,b[1],clears == 0 ? 1 : 0,0,0,0]
            case 0x18: return [0x58,0]
            case 0x14:
                precondition(saved && b == [0x14,0xFF,0])
                clears += 1
                return [0x54,0xFF,0]
            default: fatalError()
            }
        }
        let preview = try KaiFuel.sample(id:id,send:send)
        precondition(!preview.zero && preview.trims.count == 8 && clears == 0)
        speed = 1
        precondition((try? KaiFuel.sample(id:id,previous:preview,backup:{fatalError()},send:send)) == nil)
        speed = 0
        let result = try KaiFuel.sample(id:id,previous:preview,backup:{saved = true},send:send)
        precondition(result.zero && clears == 1)
    }
}
