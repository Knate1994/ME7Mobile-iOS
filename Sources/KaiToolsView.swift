import SwiftUI
import UniformTypeIdentifiers

struct KaiToolsView: View {
    @ObservedObject var link: Me7Link
    let module: DtcModule
    let diagnostic: ModuleDiagnostic

    @State private var code = ""
    @State private var group = "1"
    @State private var channel = "1"
    @State private var edit = ""
    @State private var importing = false
    @State private var importChannel = 0
    @State private var issue = ""
    @State private var proposed: KaiChange?
    @State private var confirmWrite = false
    @State private var confirmReset = false

    private var result: KaiResults { diagnostic.tools }
    private var offline: Bool {
        link.operationBusy || link.elmState != .ok || diagnostic.connectionState != .ok
    }

    private func run(_ action: Me7Link.ToolAction) {
        issue = ""
        link.runTool(action, module: module, session: diagnostic.sessionID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if let id = diagnostic.identifiers.first {
                if let original = id.coding {
                    DisclosureGroup("07 · Кодировка") { coding(id, original) }
                    Divider()
                }
                DisclosureGroup("08 · Измеряемые группы") { measurements }
                if id.supportsAdaptation(module) {
                    Divider()
                    DisclosureGroup("10 · Адаптация") {
                        if module == .engine { fuel }
                        else { adaptation }
                    }
                }
                if !result.status.isEmpty {
                    Text(result.status).font(.footnote)
                        .foregroundStyle(result.failed ? Color.red : Color.secondary)
                }
                if !issue.isEmpty { Text(issue).font(.footnote).foregroundStyle(.red) }
                if let file = result.backup {
                    ShareLink(item: file) { Label("Копия до записи", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .font(.subheadline)
        .padding(15)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .onAppear {
            if module.lighting { group = "128" }
            if let current = diagnostic.identifiers.first?.coding { code = KaiID.decimal(current) }
        }
        .onChange(of: diagnostic.identifiers) { ids in
            if let current = ids.first?.coding { code = KaiID.decimal(current) }
        }
        .onChange(of: result.value) { value in edit = value.map { String($0) } ?? "" }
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
        Button("Проверить эталон .kai955") {
            issue = ""
            importChannel = ch
            importing = true
        }
        .buttonStyle(.bordered).disabled(offline)
    }

    private func coding(_ id: KaiID, _ original: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("Исходная", value: KaiID.decimal(original))
            number("Новая", $code, digits: 8)
            if let next = Int(code), (0...0xFFFFFF).contains(next) {
                let changes = (0..<24).filter { (original ^ next) & (1 << $0) != 0 }
                Text(changes.isEmpty ? "Без изменений" : "Изменены биты " + changes.map { String($0) }.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 8), spacing: 5) {
                    ForEach((0..<24).reversed(), id: \.self) { bit in
                        Button {
                            code = KaiID.decimal(next ^ (1 << bit))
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
                if next != original { Button("Вернуть исходную") { code = KaiID.decimal(original) } }
                if module == .climate && id.supportsAdaptation(module) {
                    Text("Для записи нужна подтверждённая кодировка климата от 0 до 99990 с шагом 10 и эталон перехода.")
                        .font(.caption).foregroundStyle(.secondary)
                    proofButton(0).disabled(next == original || next > 99990 || !next.isMultiple(of: 10))
                } else {
                    Text("Доступны просмотр и сравнение.").font(.caption).foregroundStyle(.secondary)
                }
            } else { Text("Введи число от 0 до 16777215").foregroundStyle(.orange) }
            let backup = "\(module.title)\n\(module.subtitle)\n\(id.title)\n\(KaiID.decimal(original))\n\(id.raw)"
            ShareLink(item: backup) { Label("Сохранить исходную", systemImage: "square.and.arrow.up") }
        }
        .padding(.top, 12)
    }

    private var measurements: some View {
        VStack(alignment: .leading, spacing: 10) {
            number("Группа", $group, digits: 3)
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

    private var adaptation: some View {
        VStack(alignment: .leading, spacing: 10) {
            number("Канал", $channel, digits: 3)
            Text("Проверка чтения · 1–255, кроме служебного канала 50").font(.caption).foregroundStyle(.secondary)
            let ch = Int(channel) ?? 0
            Button("Прочитать канал") { run(.channel(ch)) }
                .buttonStyle(.bordered).disabled(offline || !(1...255).contains(ch) || ch == 50)
            if ch == result.channel, let old = result.value {
                LabeledContent("Значение", value: String(old))
                if module == .parkAssist && (1...2).contains(ch) && (1...100).contains(old) {
                    number("Новое · 1–100", $edit, digits: 3)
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
            Button("Прочитать коррекции") { run(.fuel) }.buttonStyle(.bordered).disabled(offline)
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
