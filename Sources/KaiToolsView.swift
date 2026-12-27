import SwiftUI
import UniformTypeIdentifiers

struct KaiToolsView: View {
    @ObservedObject var link: Me7Link
    let module: DtcModule
    let diagnostic: ModuleDiagnostic

    let function: ModuleFunction
    @Binding var draft: KaiDraft

    private var id: KaiID? { diagnostic.identifiers.first }
    private var code: String { draft.code(id: id) }
    private var group: String { draft.group ?? (module.lighting ? "128" : "1") }
    private var channel: String { draft.channel }
    private var edit: String { draft.edit ?? result.value.map { String($0) } ?? "" }
    private var connected: Bool { diagnostic.connectionState == .ok && link.elmState == .ok }
    private var matched: Bool { id?.supportsAdaptation(module) == true }
    @State private var importing = false
    @State private var importChannel = 0
    @State private var issue = ""
    @State private var proposed: KaiChange?
    @State private var confirmWrite = false
    @State private var confirmReset = false

    private var result: KaiResults { diagnostic.tools }
    private var offline: Bool {
        link.operationBusy || !connected || id == nil
    }

    private func run(_ action: Me7Link.ToolAction) {
        issue = ""
        link.runTool(action, module: module, session: diagnostic.sessionID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            switch function {
            case .faults: EmptyView()
            case .coding: codePanel
            case .groups:
                Text("Измеряемые группы").font(.headline)
                measurements
            case .adaptation: adaptationPanel
            }
            if connected && id == nil {
                Text("Блок ответил по OBD-II. Для этой функции нужен паспорт KWP.")
                    .foregroundStyle(.secondary).font(.footnote)
            }
            if result.lastFunction == function && !result.status.isEmpty {
                Text(result.status).font(.footnote)
                    .foregroundStyle(result.failed ? Color.red : Color.secondary)
            }
            if !issue.isEmpty { Text(issue).font(.footnote).foregroundStyle(.red) }
            if result.backupFunction == function, let file = result.backup {
                ShareLink(item: file) { Label("Копия до записи", systemImage: "square.and.arrow.up") }
            }
        }
        .font(.subheadline)
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .onChange(of: function) { _ in
            issue = ""
            proposed = nil
            confirmWrite = false
            confirmReset = false
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { selection in
            do {
                guard !offline, let id = diagnostic.identifiers.first else { throw KaiFailure("Сеанс завершён") }
                let url = try selection.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let meta = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard url.pathExtension.lowercased() == "kai955", meta.isRegularFile == true,
                      let size = meta.fileSize, (1...16384).contains(size) else {
                    throw KaiFailure("Выбери файл эталона .kai955")
                }
                let text = try String(contentsOf: url, encoding: .utf8)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
                let coding = importChannel == 0
                guard let old = coding ? id.coding : result.value, let new = Int(coding ? code : edit),
                      coding || (result.channel == importChannel && Int(channel) == importChannel) else {
                    throw KaiFailure("Снова прочитай исходное значение")
                }
                proposed = try KaiChange(module: module, id: id, channel: importChannel, old: old, new: new, proof: text)
                confirmWrite = true
            } catch { issue = "\(error)" }
        }
        .confirmationDialog("Записать в блок «\(module.title)»?", isPresented: $confirmWrite,
                            titleVisibility: .visible, presenting: proposed) { change in
            Button("Записать", role: .destructive) { run(.write(change)) }
            Button("Отмена", role: .cancel) {}
        } message: { change in
            let field = change.channel == 0 ? "Кодировка" : "Канал \(change.channel)"
            Text("\(change.id.title)\n\(field) · \(change.old) → \(change.new)\nДо записи сохранится копия. Не выключай зажигание и не отключай адаптер.")
        }
        .confirmationDialog("Сбросить коррекции и удалить ошибки двигателя?", isPresented: $confirmReset,
                            titleVisibility: .visible, presenting: result.fuel) { preview in
            Button("Сбросить и очистить DME", role: .destructive) { run(.reset(preview)) }
            Button("Отмена", role: .cancel) {}
        } message: { preview in
            Text("\(preview.description)\nБудут удалены ошибки DME. Возможна потеря стоп-кадров и данных готовности.")
        }
    }

    private func number(_ title: String, _ value: Binding<String>, digits: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, text: value)
                .keyboardType(.numberPad).monospacedDigit().multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder).frame(maxWidth: 130)
                .onChange(of: value.wrappedValue) { input in
                    let clean = String(input.filter { $0.isASCII && $0.isNumber }.prefix(digits))
                    if clean != input { value.wrappedValue = clean }
                }
        }
    }

    private func proofButton(_ ch: Int) -> some View {
        Button(ch == 0 ? "Записать кодировку…" : "Записать адаптацию…") {
            issue = ""
            importChannel = ch
            importing = true
        }
        .buttonStyle(.bordered).disabled(offline)
    }

    @ViewBuilder
    private var codePanel: some View {
        if module.lighting {
            HBACodingView(link: link, choices: link.hbaChoices, module: module, ids: diagnostic.identifiers)
        } else {
            Text("Короткая кодировка").font(.headline)
            if let current = id?.coding {
                LabeledContent(connected ? "Прочитана из блока" : "Последнее чтение", value: KaiID.decimal(current))
            } else {
                if let id {
                    Text(id.bytes.starts(with: [0x5A,0x91])
                         ? "Получен номер оборудования без кодировки."
                         : "В паспорте блока нет трёхбайтовой кодировки.").foregroundStyle(.secondary)
                }
                Text("Для сравнения без записи введи исходное значение вручную.")
                    .font(.footnote).foregroundStyle(.secondary)
                number("Исходная", $draft.original, digits: 8)
            }
            if let original = draft.source(id: id) { coding(original) }
            else if !draft.original.isEmpty { Text("Введи число от 0 до 16777215").foregroundStyle(.orange) }
        }
    }

    private func coding(_ original: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            number("Новая", Binding(get: { code }, set: { draft.proposedCode = $0 }), digits: 8)
            if let next = Int(code), (0...0xFFFFFF).contains(next) {
                let changes = (0..<24).filter { (original ^ next) & (1 << $0) != 0 }
                Text(changes.isEmpty ? "Без изменений" : "Изменены биты " + changes.map { String($0) }.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 8), spacing: 5) {
                    ForEach((0..<24).reversed(), id: \.self) { bit in
                        Button {
                            draft.proposedCode = KaiID.decimal(next ^ (1 << bit))
                        } label: {
                            VStack(spacing: 2) {
                                Text(String(bit)).font(.caption2)
                                Text(next & (1 << bit) == 0 ? "0" : "1").font(.body.bold())
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background((changes.contains(bit) ? Color.orange : Color.cyan).opacity(0.13),
                                        in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                }
                if next != original { Button("Вернуть исходную") { draft.proposedCode = nil } }
                if module == .climate && matched && id?.coding != nil {
                    Text("Для записи выбери эталон .kai955. Диапазон 0–99990, шаг 10.")
                        .font(.caption).foregroundStyle(.secondary)
                    proofButton(0).disabled(next == original || next > 99990 || !next.isMultiple(of: 10))
                } else if id?.coding != nil {
                    Text("Для этого блока доступны просмотр и сравнение.").font(.caption).foregroundStyle(.secondary)
                }
            } else { Text("Введи число от 0 до 16777215").foregroundStyle(.orange) }
            if let id, id.coding != nil {
                let backup = "\(module.title)\n\(module.subtitle)\n\(id.title)\n\(KaiID.decimal(original))\n\(id.raw)"
                ShareLink(item: backup) { Label("Сохранить исходную", systemImage: "square.and.arrow.up") }
            }
        }
        .padding(.top, 12)
    }

    private var measurements: some View {
        VStack(alignment: .leading, spacing: 10) {
            number("Группа", Binding(get: { group }, set: { draft.group = $0 }), digits: 3)
            if module.lighting { Text("128, 192–198, 200, 201").font(.caption) }
            Button("Прочитать группу") { if let g = Int(group) { run(.group(g)) } }
                .buttonStyle(.bordered)
                .disabled(offline || !KaiGroup.allowed(Int(group) ?? 0, module: module))
            if let g = result.group, Int(group) == g {
                ForEach(result.measurements.indices, id: \.self) { index in
                    LabeledContent("№ \(index + 1)", value: result.measurements[index])
                }
            }
        }
        .padding(.top, 12)
    }

    @ViewBuilder
    private var adaptationPanel: some View {
        Text("Адаптация · \(module.title)").font(.headline)
        switch module {
        case .engine, .parkAssist, .climate, .seatAdjustment:
            if let id, !matched {
                Text("Для \(id.title) нет подтверждённого профиля адаптации.")
                    .foregroundStyle(.secondary)
            }
            if module == .engine { fuel }
            else { adaptation }
        default:
            Text("Для этого блока в «Кай Диагност» нет профиля чтения и записи каналов.")
                .foregroundStyle(.secondary)
        }
    }

    private var adaptation: some View {
        VStack(alignment: .leading, spacing: 10) {
            number("Канал", $draft.channel, digits: 3)
            Text("Проверка чтения · 1–255, кроме служебного канала 50").font(.caption).foregroundStyle(.secondary)
            let ch = Int(channel) ?? 0
            Button("Прочитать канал") { run(.channel(ch)) }
                .buttonStyle(.bordered).disabled(offline || !matched || !(1...255).contains(ch) || ch == 50)
            if ch == result.channel, let old = result.value {
                LabeledContent("Значение", value: String(old))
                if module == .parkAssist && (1...2).contains(ch) && (1...100).contains(old) {
                    number("Новое · 1–100", Binding(get: { edit }, set: { draft.edit = $0 }), digits: 3)
                    Text("Для записи выбери эталон .kai955.").font(.caption).foregroundStyle(.secondary)
                    proofButton(ch).disabled(!(1...100).contains(Int(edit) ?? 0) || Int(edit) == old)
                }
            }
        }
        .padding(.top, 12)
    }

    private var fuel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Коррекции смеси · ME7.1.1 0045").font(.headline)
            Text("Автомобиль стоит, селектор в P. Зажигание включено, двигатель заглушён.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Прочитать коррекции") { run(.fuel) }.buttonStyle(.bordered).disabled(offline || !matched)
            if let preview = result.fuel {
                Text(preview.description).font(.caption.monospaced())
                if !preview.zero {
                    Button("Сбросить коррекции…", role: .destructive) { confirmReset = true }
                        .buttonStyle(.bordered).disabled(offline)
                }
            }
        }
        .padding(.top, 12)
    }
}
