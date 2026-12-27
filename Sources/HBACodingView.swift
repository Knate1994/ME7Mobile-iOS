import SwiftUI

struct HBACodingView: View {
    @ObservedObject var link: Me7Link
    @ObservedObject var choices: HBAChoices
    let module: DtcModule
    let ids: [KaiID]
    @State private var selected: HBAProfile?

    private var profiles: [HBAProfile] { HBAProfile.candidates(module: module, ids: ids) }
    private var profile: HBAProfile? {
        if profiles.count == 1 { return profiles.first }
        if let selected, profiles.contains(selected) { return selected }
        if case .failed = link.hbaCheck { return nil }
        return ids.isEmpty ? profiles.first : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Кодировка фары").font(.headline)
                Spacer()
                Text("HBA · \(module.physical.map { hx($0) } ?? "")")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            if profiles.isEmpty {
                Text("Для этого паспорта профиль не подтверждён. Поддерживаются блоки 005 AA и 005 N с ПО 0101.")
                    .foregroundStyle(.secondary)
            } else {
                if profiles.count > 1 {
                    Text(ids.isEmpty ? "Профиль на iPhone · без опроса" : "Общий адрес. Выбери номер на корпусе фары.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Menu {
                        ForEach(profiles) { part in
                            Button(part.rawValue) { selected = part }
                        }
                    } label: {
                        HStack {
                            Text(profile?.rawValue ?? "Выбрать номер").monospaced()
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                        }
                    }
                    .accessibilityIdentifier("hba.profile")
                } else if let profile {
                    Text("\(profile.rawValue) · ПО 0101").font(.subheadline.monospaced())
                }
                if let profile { editor(profile).id(profile) }
            }
            Divider()
            check
        }
        .disabled(link.operationBusy)
    }

    @ViewBuilder
    private func editor(_ profile: HBAProfile) -> some View {
        let choice = choices[profile]
        if choices.unreadable.contains(profile) {
            Text("Сохранённый выбор не соответствует номеру фары. Сбрось его для этого номера.")
                .foregroundStyle(.orange)
        } else {
            VStack(alignment: .leading, spacing: 7) {
                Text("Сторона по ходу движения").font(.subheadline.weight(.semibold))
                HStack(spacing: 8) {
                    ForEach(HBAChoice.Side.allCases, id: \.self) { side in
                        option(side.rawValue, selected: choice.side == side) {
                            var updated = choices[profile]
                            updated.side = side
                            choices.save(updated)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("Комплектация").font(.subheadline.weight(.semibold))
                HStack(spacing: 8) {
                    ForEach(HBAChoice.Equipment.allCases, id: \.self) { kind in
                        option(kind.rawValue, selected: choice.equipment == kind) {
                            var updated = choices[profile]
                            updated.equipment = kind
                            choices.save(updated)
                        }
                    }
                }
            }
            if let variant = choice.variant {
                Text(variant).font(.subheadline.weight(.medium))
                    .accessibilityIdentifier("hba.variant")
            }
            Text("Выбор сохраняется на iPhone. Запись в фару выполняется через Launch или PIWIS.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        Button("Сбросить выбор", role: .destructive) { choices.reset(profile) }
            .disabled(choice.isEmpty && !choices.unreadable.contains(profile))
            .accessibilityIdentifier("hba.reset")
        DisclosureGroup("Launch / PIWIS") {
            VStack(alignment: .leading, spacing: 7) {
                Text(profile.rawValue).monospaced().bold()
                LabeledContent("Сторона", value: choice.side?.rawValue ?? "Не выбрана")
                LabeledContent("Подвеска", value: choice.equipment?.rawValue ?? "Не выбрана")
                Text("Сверь номер и физическую сторону фары. Заверши сеанс ELM327 и сохрани исходную кодировку в тестере.")
                Text("Launch → Cayenne 9PA → нужная фара → Кодирование")
                Text("PIWIS → Special functions → HBA Left / Right → Coding")
                Text("После записи перечитай оба параметра в тестере.")
            }
            .font(.footnote)
            .padding(.top, 8)
        }
    }

    private func option(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if selected { Image(systemName: "checkmark").font(.caption.weight(.bold)) }
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? Color.blue : Color(uiColor: .tertiarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var check: some View {
        Button {
            link.checkBothHeadlights()
        } label: {
            Label("Проверить обе фары", systemImage: "arrow.triangle.2.circlepath")
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.bordered)
        .disabled(link.elmState != .ok || link.operationBusy)
        switch link.hbaCheck {
        case .idle:
            Text("Для проверки адресов 71 и 72 подключи ELM327. Опрос только читает данные.")
                .font(.footnote).foregroundStyle(.secondary)
        case .reading:
            ProgressView("Проверка паспортов и групп C8, C1…").font(.footnote)
        case .failed(let reason):
            Text(reason).foregroundStyle(.orange).font(.footnote)
        case .checked(let pair):
            ForEach(pair) { reading in
                let choice = choices[reading.profile]
                let mismatch = reading.addressSide == nil || (choice.side != nil && choice.side != reading.addressSide)
                VStack(alignment: .leading, spacing: 5) {
                    Text("0x\(hx(reading.address)) · \(reading.profile.rawValue)").font(.subheadline.monospaced().bold())
                    Text(reading.comparison(choice)).foregroundStyle(mismatch ? Color.orange : Color.secondary)
                    if let side = reading.addressSide { LabeledContent("Сторона по адресу", value: side.rawValue) }
                    LabeledContent("Выбор на iPhone", value: choice.side?.rawValue ?? "Не выбрана")
                    LabeledContent("Комплектация на iPhone", value: choice.equipment?.rawValue ?? "Не выбрана")
                    DisclosureGroup("Данные") {
                        Text("C8  " + hex(reading.c8) + "\nC1  " + hex(reading.c1))
                            .font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .font(.footnote)
            }
            Text("C8 сверяет адрес связи. Физическую сторону проверь на машине. Тип подвески по C1 пока не расшифрован. Сверь его в тестере.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func hex(_ data: [Int]) -> String { data.dropFirst(2).map { hx($0) }.joined(separator: " ") }
}
