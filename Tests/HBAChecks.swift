import Foundation

enum HBAChecks {
    static func run() throws {
        let suite = "HBA-unit-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let plans = HBAChoices(defaults: defaults)
        precondition(plans[.aa].isEmpty && plans[.n].isEmpty)
        let aa = HBAProfile.aa
        let n = HBAProfile.n
        let first = KaiID(aa.passport, module: .leftHeadlight)!
        let second = KaiID(n.passport, module: .rightHeadlight)!
        precondition(first.software == "0101" && first.part == aa.rawValue && first.coding == nil)
        precondition(second.software == "0101" && second.part == n.rawValue && second.coding == nil)
        precondition(HBAProfile.candidates(module: .leftHeadlight, ids: []).first == aa)
        precondition(HBAProfile.candidates(module: .rightHeadlight, ids: []).first == n)
        precondition(HBAProfile.candidates(module: .rightHeadlight, ids: [first]) == [aa])
        precondition(HBAProfile.candidates(module: .leftHeadlight, ids: [second]) == [n])
        precondition(HBAProfile.candidates(module: .leftHeadlight, ids: [second, first]) == [aa,n])
        precondition(HBAProfile.candidates(module: .leftHeadlight, ids: [first, first]).isEmpty)
        precondition(HBAProfile.candidates(module: .engine, ids: []).isEmpty)
        var wrong = aa.passport
        wrong[5] = 50
        precondition(HBAProfile.match(wrong) == nil)
        precondition(HBAProfile.match(Array(aa.passport.dropLast())) == nil)

        var left = HBAChoice(profile: aa, side: .left)
        plans.save(left)
        precondition(HBAChoices(defaults: defaults)[aa] == left && left.variant == nil)
        left.equipment = .air
        plans.save(left)
        let right = HBAChoice(profile: n, side: .right, equipment: .steel)
        plans.save(right)
        let reopened = HBAChoices(defaults: defaults)
        precondition(reopened[aa].variant == "Левый блок с регулировкой уровня кузова")
        precondition(reopened[n].variant == "Правый блок без регулировки уровня кузова")
        precondition(HBAChoice(profile: n, side: .right, equipment: .air).variant == "Правый блок с регулировкой уровня кузова")
        precondition(HBAChoice(profile: aa, side: .left, equipment: .steel).variant == "Левый блок без регулировки уровня кузова")
        reopened.reset(aa)
        precondition(HBAChoices(defaults: defaults)[aa].isEmpty && HBAChoices(defaults: defaults)[n] == right)
        defaults.set(defaults.data(forKey: n.key), forKey: aa.key)
        let invalid = HBAChoices(defaults: defaults)
        precondition(invalid.unreadable == [aa] && invalid[aa].isEmpty && invalid[n] == right)

        func good(_ address: Int, _ group: HBACheck.Group) -> [Int] {
            switch group {
            case .passport: return address == 0x71 ? aa.passport : n.passport
            case .side: return [0x61,0xC8,6,address,0,0xE9,0x8F]
            case .suspension: return [0x61,0xC1,14,241,14]
            }
        }
        func frame(_ bytes: [Int]) -> Response { Response(bytes: bytes, errors: []) }
        var commands = [String]()
        let pair = try HBACheck.readPair { address, group in
            commands.append(hx(address) + group.command)
            return [frame([0x7F,0x21,0x78]), frame(good(address,group))]
        }
        precondition(commands == ["712180","712180","712180","722180","722180","722180",
            "712180","7121C8","7121C1","712180","722180","7221C8","7221C1","722180"])
        precondition(pair.map(\.addressSide) == [.left,.right])
        precondition(pair[0].comparison(left) == "Адрес соответствует выбору")
        precondition(pair[0].comparison(right) == "C8 совпадает с адресом")
        precondition(pair[0].c1 == pair[1].c1 && plans[n] == right && plans[aa] == left)
        let swapped = try HBACheck.readPair { address, group in
            if group == .passport { return [frame(address == 0x71 ? n.passport : aa.passport)] }
            return [frame(good(address,group))]
        }
        precondition(swapped[0].profile == n && swapped[0].comparison(right) == "Адрес отличается от выбора")
        let mismatch = try HBACheck.readPair { address, group in
            [frame(good(group == .side ? 0x72 : address,group))]
        }
        precondition(mismatch[0].addressSide == nil && mismatch[1].addressSide == .right)

        for sample in 0...6 {
            var reads = 0
            let result = try? HBACheck.readPair { address,group in
                reads += 1
                if sample == 0 && address == 0x71 { return [frame(aa.passport),frame(n.passport)] }
                if sample == 1 && group == .passport { return [frame(aa.passport)] }
                if sample == 2 && group == .side { return [frame([0x61,0xC8,6,address])] }
                if sample == 3 && reads == 10 { return [frame(n.passport)] }
                if sample == 4 && reads == 2 { return [frame(wrong)] }
                if sample == 5 && group == .suspension { return [frame([0x61,0xC0,14,241,14])] }
                if sample == 6 { return [Response(bytes: [],errors:["NO DATA"])] }
                return [frame(good(address,group))]
            }
            precondition(result == nil)
        }
        print("Verified HBA choices, separate storage, 71/72, C8/C1, swapped, shared and invalid responses")
    }
}
