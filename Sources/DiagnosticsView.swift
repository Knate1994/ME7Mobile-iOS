import SwiftUI
import UIKit

enum DiagnosticPage: Hashable {
    case module(DtcModule)
    case blockScan
}

struct ErrorsView: View {
    @ObservedObject var link: Me7Link
    let makeSettings: () -> Settings
    @State private var confirmClearAll = false
    @State private var query = ""
    private var filtered: [DtcModule] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return DtcModule.allCases.filter { m in
            q.isEmpty || m.title.localizedCaseInsensitiveContains(q) || m.subtitle.localizedCaseInsensitiveContains(q)
        }
    }
    private func tiles(_ modules: [DtcModule], title: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if !modules.isEmpty {
                Text(title).font(.headline)
                LazyVGrid(columns: columns, spacing: 11) {
                    ForEach(modules) { module in
                        NavigationLink(value: DiagnosticPage.module(module)) {
                            ModuleTile(module: module, diagnostic: link.moduleDiagnostics[module] ?? ModuleDiagnostic())
                        }
                        .buttonStyle(.plain)
                        .disabled(link.operationBusy)
                    }
                }
            }
        }
    }

    private let columns = [GridItem(.flexible(), spacing: 11), GridItem(.flexible(), spacing: 11)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Выбери блок управления, чтобы прочитать или удалить его ошибки.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    confirmClearAll = true
                } label: {
                    HStack(spacing: 11) {
                        if link.clearAllState == .busy {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "trash.fill").font(.system(size: 17, weight: .bold))
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(link.clearAllState == .busy ? "Удаляем ошибки…" : "Удалить ошибки в доступных блоках")
                                .font(.system(size: 15, weight: .bold))
                                .multilineTextAlignment(.leading)
                            if link.clearAllState != .busy {
                                Text(link.clearableModules.map(\.title).joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.82))
                                    .lineLimit(2)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                    .padding(.horizontal, 15)
                    .foregroundStyle(.white)
                    .background(Color.red, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(link.elmState != .ok || link.operationBusy || link.clearableModules.isEmpty)

                if link.clearAllState != .idle {
                    Label(link.clearAllText, systemImage: link.clearAllState == .ok ? "checkmark.circle.fill" : (link.clearAllState == .busy ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle.fill"))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(link.clearAllState == .ok ? Color.green : (link.clearAllState == .busy ? Color.orange : Color.red))
                        .fixedSize(horizontal: false, vertical: true)
                }

                NavigationLink(value: DiagnosticPage.blockScan) {
                    HStack(spacing: 12) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.cyan)
                            .frame(width: 42, height: 42)
                            .background(Color.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Тест блоков")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.primary)
                            Text("Опрос возможных адресов и вариантов подключения")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(link.clearAllState == .busy)

                TextField("Блок или адрес в HEX", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                tiles(filtered.filter { link.discovered.contains($0) }, title: "Найдены в этом сеансе")
                tiles(filtered.filter { $0.isBase && !link.discovered.contains($0) }, title: "Отвечали на тестовом 955")
                tiles(filtered.filter { !$0.isBase && !link.discovered.contains($0) }, title: "По комплектации · справочник 7L")
                if filtered.isEmpty { Text("Нет совпадений").foregroundStyle(.secondary) }
                Label("Справочник 7L содержит возможные адреса. Наличие блока и доступность диагностики зависят от автомобиля и адаптера.", systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
                DisclosureGroup("Другие системы 9PA") {
                    Text("Варианты для отдельных комплектаций без проверенного адреса в этом профиле — задние двери, люк, датчик веса пассажира, магнитный датчик и отдельные модули фар. Автоматический опрос по имени для них недоступен.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.top, 6)
                }
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Ошибки")
        .navigationDestination(for: DiagnosticPage.self) { page in
            switch page {
            case .module(let module): ModuleErrorsView(link: link, module: module, makeSettings: makeSettings)
            case .blockScan: BlockScanView(link: link, makeSettings: makeSettings)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .confirmationDialog("Очистить выбранные блоки?", isPresented: $confirmClearAll, titleVisibility: .visible) {
            Button("Очистить перечисленные блоки", role: .destructive) { link.clearAllDtc(makeSettings()) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Приложение по очереди подключится к блокам: \(link.clearableModules.map(\.title).joined(separator: ", ")). Очистка только после проверки номера блока и чтения ошибок. Возможна потеря стоп-кадров и сброс адаптаций двигателя.")
        }
    }
}

private struct ModuleTile: View {
    let module: DtcModule
    let diagnostic: ModuleDiagnostic

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Image(systemName: module.symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.cyan)
                    .frame(width: 42, height: 42)
                    .background(Color.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                Spacer(minLength: 0)
                Circle()
                    .fill(stateColor(diagnostic.connectionState))
                    .frame(width: 9, height: 9)
            }
            Text(module.title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(diagnostic.dtcState == .ok ? diagnostic.dtcText : module.subtitle)
                .font(.caption)
                .foregroundStyle(diagnostic.dtcState == .ok && !diagnostic.codes.isEmpty ? Color.orange : Color.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, minHeight: 128, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.primary.opacity(0.055), lineWidth: 1))
    }
}

struct ModuleErrorsView: View {
    @ObservedObject var link: Me7Link
    let module: DtcModule
    let makeSettings: () -> Settings
    @State private var confirmClear = false
    @State private var showingCodes = false

    private var diagnostic: ModuleDiagnostic {
        link.moduleDiagnostics[module] ?? ModuleDiagnostic()
    }

    private var busy: Bool {
        diagnostic.connectionState == .busy || diagnostic.dtcState == .busy || link.operationBusy
    }

    private var canConnect: Bool {
        link.elmState == .ok && !link.operationBusy
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                moduleHeader
                StatusBox(state: diagnostic.connectionState, text: diagnostic.connectionText)
                softwareCard
                connectionButton
                if !module.lighting {
                    errorActions
                    if !diagnostic.canClear {
                        Text("Доступно чтение. Очистка требует подтверждённого номера блока из профиля Кай Диагност.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    dtcResults
                } else {
                    Text("Только идентификация HBA. У двух фар может быть один адрес. Сторона по порядку ответа не определяется.").font(.footnote)
                }
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(module.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showingCodes = true } label: {
                    Label("Справочник ошибок", systemImage: "book.closed")
                }
            }
        }
        .sheet(isPresented: $showingCodes) { DtcLookup(module: module) }
        .toolbar(.visible, for: .navigationBar)
        .task(id: link.elmState) {
            guard module == .absEsp, canConnect, !busy, diagnostic.connectionState == .idle else { return }
            link.connectModule(module, makeSettings())
        }
        .confirmationDialog("Удалить ошибки из блока «\(module.title)»?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Удалить ошибки", role: .destructive) { link.clearDtc(module) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Будут удалены коды только из выбранного блока. Сохраните коды до очистки. Возможна потеря стоп-кадров и сброс адаптаций двигателя.")
        }
    }

    private var moduleHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: module.symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 50, height: 50)
                .background(LinearGradient(colors: [.cyan, .blue], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(module.title).font(.system(size: 19, weight: .bold))
                Text(module.subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 3)
    }

    private var softwareCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Номер ПО / идентификация блока", systemImage: "number.square")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(diagnostic.softwareNumber)
                .font(.system(size: 14, weight: .medium, design: .monospaced))
                .foregroundStyle(diagnostic.softwareNumber == "Не прочитан" ? .secondary : .primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var connectionButton: some View {
        Button {
            link.connectModule(module, makeSettings())
        } label: {
            Label(diagnostic.connectionState == .ok ? "Переподключиться" : "Подключиться к блоку", systemImage: "bolt.horizontal.circle.fill")
                .font(.system(size: 15, weight: .bold))
                .frame(maxWidth: .infinity)
                .frame(height: 50)
        }
        .buttonStyle(.borderedProminent)
        .tint(.cyan)
        .disabled(!canConnect || busy)
    }

    private var errorActions: some View {
        HStack(spacing: 10) {
            Button {
                link.readDtc(module)
            } label: {
                Label("Прочитать", systemImage: "arrow.clockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
            }
            .buttonStyle(.bordered)
            .tint(.cyan)
            .disabled(diagnostic.connectionState != .ok || !canConnect || busy)

            Button(role: .destructive) {
                confirmClear = true
            } label: {
                Label("Удалить", systemImage: "trash")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
            }
            .buttonStyle(.bordered)
            .disabled(diagnostic.connectionState != .ok || diagnostic.dtcState != .ok || diagnostic.codes.isEmpty || !diagnostic.canClear || busy)
        }
    }

    @ViewBuilder
    private var dtcResults: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("Коды неисправностей")
                    .font(.system(size: 17, weight: .bold))
                Spacer()
                if diagnostic.dtcState == .busy { ProgressView().controlSize(.small) }
            }

            if diagnostic.dtcState == .idle {
                emptyMessage("Подключись к блоку и нажми «Прочитать».", symbol: "doc.text.magnifyingglass", color: .secondary)
            } else if diagnostic.dtcState == .busy {
                emptyMessage(diagnostic.dtcText, symbol: "arrow.triangle.2.circlepath", color: .orange)
            } else if diagnostic.dtcState == .fail {
                emptyMessage(diagnostic.dtcText, symbol: "exclamationmark.triangle.fill", color: .red)
            } else if diagnostic.codes.isEmpty {
                emptyMessage(diagnostic.dtcText, symbol: "checkmark.circle.fill", color: .green)
            } else {
                Label(diagnostic.dtcText, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(diagnostic.codes.indices, id: \.self) { i in
                    DtcCard(code: diagnostic.codes[i])
                }
            }
        }
        .padding(15)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func emptyMessage(_ text: String, symbol: String, color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
    }
}

private struct DtcLookup: View {
    let module: DtcModule
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var reference = DtcReference.shared
    @State private var input = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("P0301, 01314, B1000-11 или 0x0522", text: $input)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                        .keyboardType(.asciiCapable)
                } header: {
                    Text(module.title)
                } footer: {
                    Text("Для исходных байтов с 0x используется профиль выбранного блока. Поиск работает без подключения к автомобилю.")
                }
                if let key = DtcReference.normalize(input, module: module) {
                    Section {
                        Text(key).font(.headline.monospaced()).foregroundStyle(.orange)
                        Text(reference.description(for: key)).textSelection(.enabled)
                        DtcAlternatives(key: key)
                    } footer: {
                        Text("Справочная информация. Значение зависит от модели и версии блока.")
                    }
                } else if !input.isEmpty {
                    Text("Введи полный номер ошибки с буквой или пятизначный номер VAG.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Справочник ошибок")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
    }
}

private struct DtcAlternatives: View {
    let key: String
    @ObservedObject private var reference = DtcReference.shared

    var body: some View {
        if let other = reference.alternative(key) {
            DisclosureGroup("Дополнительное описание") {
                Text(other)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .font(.footnote)
        }
        let variants = reference.subcodes(of: key)
        if !variants.isEmpty {
            DisclosureGroup("Подтипы в справочнике (\(variants.count))") {
                Text("Это варианты для уточнения кода, а не дополнительные ошибки автомобиля.")
                    .foregroundStyle(.secondary)
                ForEach(variants, id: \.self) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item).font(.footnote.monospaced().bold())
                        Text(reference.description(for: item))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .textSelection(.enabled)
                }
            }
            .font(.footnote)
        }
    }
}

private struct DtcCard: View {
    let code: DtcEntry
    @ObservedObject private var reference = DtcReference.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(code.code)
                .font(.system(.title3, design: .monospaced, weight: .bold))
                .foregroundStyle(.orange)
                .textSelection(.enabled)
            Text(reference.description(for: code.code))
                .font(.body.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let symptom = code.symptom {
                Text(symptom)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if reference.isSupplementary(code.code) {
                Text("Справочник VAG · значение зависит от версии блока")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DtcAlternatives(key: code.code)
            DisclosureGroup("Технические данные") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(code.source)
                    Text("Код блока: 0x\(code.rawWord)")
                    if code.status >= 0 { Text("Статус: 0x\(hx(code.status))") }
                }
                .font(.system(.footnote, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.075), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Color.orange.opacity(0.17), lineWidth: 1))
    }
}

struct BlockScanView: View {
    @ObservedObject var link: Me7Link
    let makeSettings: () -> Settings

    private var scanning: Bool { link.blockScanState == .busy }
    private var sweeping: Bool { link.addressSweep.phase == .running }
    private var answeredCount: Int { link.blockScanResults.filter(\.responded).count }
    private var unverifiedCount: Int { link.blockScanResults.filter { !$0.responded && $0.hasUnverifiedResponse }.count }
    private var negativeResponseCount: Int {
        link.blockScanResults.filter { !$0.responded && !$0.hasUnverifiedResponse && $0.receivedNegativeResponse }.count
    }
    private var channelOnlyCount: Int {
        link.blockScanResults.filter { !$0.responded && !$0.hasUnverifiedResponse && !$0.receivedNegativeResponse && $0.transportOpened }.count
    }
    private var checkedWithoutAnswerCount: Int {
        link.blockScanResults.filter {
            !$0.responded && !$0.receivedNegativeResponse && !$0.transportOpened && !$0.attempts.isEmpty
                && !$0.hasUnverifiedResponse
        }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                explanationCard
                scanButton
                sweepCard

                if link.blockScanTotal > 0 && !sweeping {
                    progressCard
                    summaryCounts
                }

                if !link.blockScanResults.isEmpty {
                    Text("Адреса блоков")
                        .font(.system(size: 18, weight: .bold))
                        .padding(.top, 3)
                    ForEach(link.blockScanResults) { result in
                        BlockScanResultCard(result: result)
                    }
                }
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Тест блоков")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    private var explanationCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Опрос 955 / 957 · профиль 7L", systemImage: "waveform.path.ecg")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.cyan)
            Text("Проверка 41 адреса по комплектации. Результаты видны до отключения адаптера.")
                .font(.subheadline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Зелёная отметка означает, что получен паспорт или подтверждённый ответ OBD-II.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
    }

    @ViewBuilder
    private var scanButton: some View {
        Button {
            if scanning && !sweeping {
                link.stopBlockScan()
            } else {
                link.scanAllBlocks(makeSettings())
            }
        } label: {
            HStack(spacing: 10) {
                if scanning && !sweeping {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 18, weight: .bold))
                }
                Text(scanning && !sweeping ? "Остановить после текущей проверки" : "Опросить блоки из профиля")
                    .font(.system(size: 16, weight: .bold))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .padding(.horizontal, 16)
            .foregroundStyle(.white)
            .background(scanning && !sweeping ? Color.orange : Color.cyan, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(sweeping || (!scanning && (link.elmState != .ok || link.operationBusy)))

        if link.elmState != .ok && !scanning {
            Label("Сначала подключи ELM327 на главном экране.", systemImage: "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(.orange)
        }
    }

    private var sweepCard: some View {
        let report = link.addressSweep
        return VStack(alignment: .leading, spacing: 8) {
            Label("Глубокий поиск адресов", systemImage: "scope")
                .font(.system(size: 14, weight: .semibold))
            Text("В базе все 256 значений от 0x00 до 0xFF. Сначала проверяются KESSY, BCM и блок комфорта, затем весь диапазон по K-line и CAN TP2.0/TP1.6. Поиск читает идентификаторы и может занять несколько часов. Его можно приостановить и продолжить в этом подключении.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                if sweeping { link.stopBlockScan() } else { link.findRespondingAddresses() }
            } label: {
                Text(sweeping ? "Приостановить поиск" : (report.phase == .paused ? "Продолжить поиск" : "Найти все отвечающие блоки"))
                    .font(.system(size: 14, weight: .bold))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .foregroundStyle(.white)
                    .background(sweeping ? Color.orange : Color.indigo, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!sweeping && (link.elmState != .ok || link.operationBusy))
            if report.phase != .idle {
                ProgressView(value: Double(report.position), total: Double(SweepRoute.plan.count))
                Text("Проверено адресов хотя бы одним способом: \(report.attemptedAddresses) / \(SweepRoute.addresses.count)")
                    .font(.footnote.monospacedDigit())
                Text("K-line \(report.kLineAddresses.count)/255 · TP2.0 \(report.tp20Addresses.count)/255 · TP1.6 \(report.tp16Addresses.count)/255")
                    .font(.caption.monospacedDigit())
                Text("Маршруты: \(report.position) / \(SweepRoute.plan.count) · недоступно: \(report.skipped)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Text("Адрес самого тестера на K-line — 0xF1, на CAN TP — 0x00. Каждый из них проверяется на другой шине.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(report.status)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(report.findings) { result in
                Label(result.route.label, systemImage: result.hasIdentity ? "checkmark.circle.fill" : "questionmark.circle")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(result.hasIdentity ? Color.green : Color.orange)
                Text(result.detail)
                    .font(.caption.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Ход опроса").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("\(link.blockScanProgress) / \(link.blockScanTotal)")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: Double(link.blockScanProgress), total: Double(max(link.blockScanTotal, 1)))
                .tint(scanning ? .cyan : (link.blockScanState == .fail ? .red : .green))
            Text(link.blockScanStatus)
                .font(.footnote)
                .foregroundStyle(link.blockScanState == .fail ? .red : (scanning ? .orange : .secondary))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var summaryCounts: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            ScanCount(title: "Ответили", count: answeredCount, color: .green)
            ScanCount(title: "Ответ есть · ID не подтверждён", count: unverifiedCount, color: .orange)
            ScanCount(title: "Ответили отказом", count: negativeResponseCount, color: .purple)
            ScanCount(title: "Канал открыт", count: channelOnlyCount, color: .orange)
            ScanCount(title: "Без ответа", count: checkedWithoutAnswerCount, color: .secondary)
        }
    }
}

private struct ScanCount: View {
    let title: String
    let count: Int
    let color: Color

    var body: some View {
        VStack(spacing: 4) {
            Text("\(count)").font(.system(size: 19, weight: .bold, design: .rounded)).foregroundStyle(color)
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 52)
        .padding(.horizontal, 5)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}

private struct BlockScanResultCard: View {
    let result: BlockScanResult
    @State private var expanded = false

    private var color: Color {
        if result.responded { return .green }
        if result.hasUnverifiedResponse { return .orange }
        if result.receivedNegativeResponse { return .purple }
        if result.transportOpened { return .orange }
        return result.attempts.isEmpty ? .secondary : .red
    }

    private var summary: String {
        if result.responded { return "Получен ответ блока" }
        if result.hasUnverifiedResponse { return "Есть отклик, номер блока не подтверждён" }
        if result.receivedNegativeResponse { return "ECU ответил, но отказал в проверочном сервисе" }
        if result.transportOpened { return "Транспортный канал есть · KWP молчит" }
        return result.attempts.isEmpty ? "Ожидает проверки" : "Ответа нет"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                Circle().fill(color).frame(width: 9, height: 9).padding(.top, 5)
                VStack(alignment: .leading, spacing: 3) {
                    Text("0x\(result.target.addressText) · \(result.target.title)")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.primary)
                    Text(summary).font(.caption.weight(.medium)).foregroundStyle(color)
                }
                Spacer(minLength: 0)
            }

            if !result.attempts.isEmpty {
                DisclosureGroup("Подробности · \(result.attempts.count) способов", isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(result.attempts) { attempt in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: attemptSymbol(attempt.state))
                                        .foregroundStyle(attemptColor(attempt.state))
                                    Text(attempt.mode).font(.caption.weight(.semibold)).foregroundStyle(.primary)
                                }
                                Text(attempt.detail)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.leading, 20)
                            }
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.caption.weight(.medium))
                .tint(.secondary)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(color.opacity(0.14), lineWidth: 1))
    }

    private func attemptSymbol(_ state: BlockScanAttemptState) -> String {
        switch state {
        case .responded: return "checkmark.circle.fill"
        case .unverifiedResponse: return "questionmark.circle.fill"
        case .negativeResponse: return "exclamationmark.circle.fill"
        case .channelOnly: return "circle.lefthalf.filled"
        case .noResponse: return "xmark.circle.fill"
        }
    }

    private func attemptColor(_ state: BlockScanAttemptState) -> Color {
        switch state {
        case .responded: return .green
        case .unverifiedResponse: return .orange
        case .negativeResponse: return .purple
        case .channelOnly: return .orange
        case .noResponse: return .red
        }
    }
}

private func stateColor(_ state: LinkState) -> Color {
    switch state {
    case .ok: return .green
    case .fail: return .red
    case .busy: return .orange
    case .idle: return .secondary
    }
}
