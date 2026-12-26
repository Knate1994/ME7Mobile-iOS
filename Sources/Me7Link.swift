import Combine
import Foundation

struct Settings {
    var host = "192.168.0.10"
    var port = 35000
    var proto = "4"                 // ELM: 4 = ISO 14230-4 KWP slow (5 baud) init, 5 = fast init
    var initAddress = "01"
    var header = "8101F1"           // KWP format/target/source; ELM fills in the length
    var sessions = "1089,1086,-"    // tried in order; "-" = continue without a session request
}

enum LinkState: Equatable { case idle, busy, ok, fail }

struct AddressFinding: Identifiable {
    struct ID: Hashable {
        let address: Int
        let can: Bool
    }
    let id: ID
    let route: SweepRoute
    let detail: String
    let hasIdentity: Bool
    let module: DtcModule?
}

struct AddressSweepReport {
    enum Phase { case idle, running, paused, completed, failed }
    var phase = Phase.idle
    var status = "Поиск ещё не запускался"
    var position = 0
    var skipped = 0
    var kLineAddresses: Set<Int> = []
    var tp20Addresses: Set<Int> = []
    var tp16Addresses: Set<Int> = []
    var attemptedAddresses: Int { kLineAddresses.union(tp20Addresses).union(tp16Addresses).count }
    var findings: [AddressFinding] = []
}

private struct SweepCheckpoint {
    var report = AddressSweepReport()
    var unsupportedRates: Set<SweepRate> = []
    var unsupportedCAN: Set<SweepRoute.Mode> = []
}

/// ATAL: K-line messages longer than 7 data bytes (0x21 block, DTC list).
/// ATST FF: wait up to ~1 s for a reply (default 0x64 ≈ 400 ms cuts off slow KWP ECUs:
/// in the traces a silent address was declared NO DATA already after ~613 ms).
private let baseSetup = ["ATE0", "ATL0", "ATS0", "ATH0", "ATAL", "ATAT1", "ATSTFF", "ATKW0"]

final class Me7Link: ObservableObject {
    @Published var elmState = LinkState.idle
    @Published var elmText = "НЕ ПОДКЛЮЧЕНО"
    @Published var ecuState = LinkState.idle
    @Published var ecuText = "НЕ ПОДКЛЮЧЕНО"
    @Published var dtcState = LinkState.idle
    @Published var dtcText = "Не прочитаны"
    @Published var moduleDiagnostics: [DtcModule: ModuleDiagnostic] = Dictionary(
        uniqueKeysWithValues: DtcModule.allCases.map { ($0, ModuleDiagnostic()) }
    )
    @Published var clearAllState = LinkState.idle
    @Published var clearAllText = ""
    @Published var blockScanState = LinkState.idle
    @Published var blockScanStatus = "Полный опрос ещё не запускался"
    @Published var blockScanProgress = 0
    @Published var blockScanTotal = 0
    @Published var blockScanResults: [BlockScanResult] = []
    @Published private(set) var addressSweep = AddressSweepReport()
    // Only the ELM worker accesses the checkpoint, scoped to its current TCP connection.
    private var pausedSweep: SweepCheckpoint?
    /// Blocks that provably answered during this ELM connection (scan or direct connect).
    /// Shown on the errors screen alongside the permanent module tiles.
    @Published var discovered: Set<DtcModule> = []

    @Published private var busy = false
    var operationBusy: Bool { busy || blockScanState == .busy || clearAllState == .busy }
    var clearableModules: [DtcModule] {
        DtcModule.allCases.filter { $0.clearPart != nil }
    }
    private var activeID: [Int] = []
    private let worker = DispatchQueue(label: "cayenne.link")
    private var elm: Elm?
    private var activeModule: DtcModule?
    private var lastSettings: Settings?
    /// Link variant that worked for each module during this ELM connection; tried first next time.
    private var workingLinks: [DtcModule: Link] = [:]
    private let clearAllLock = NSLock()
    private let blockScanLock = NSLock()
    private var clearAllIsQueuedOrRunning = false
    private var blockScanIsQueuedOrRunning = false
    private var blockScanStopRequested = false
    // ---------- plumbing ----------

    private func ui(_ f: @escaping () -> Void) { DispatchQueue.main.async(execute: f) }
    private func setElm(_ s: LinkState, _ text: String) { ui { self.elmState = s; self.elmText = text } }
    private func setEcu(_ s: LinkState, _ text: String) { ui { self.ecuState = s; self.ecuText = text } }
    private func setDtc(_ s: LinkState, _ text: String) { ui { self.dtcState = s; self.dtcText = text } }
    private func setClearAll(_ state: LinkState, _ text: String) {
        ui { self.clearAllState = state; self.clearAllText = text }
    }
    private func beginClearAll() -> Bool {
        clearAllLock.lock()
        defer { clearAllLock.unlock() }
        guard !clearAllIsQueuedOrRunning else { return false }
        clearAllIsQueuedOrRunning = true
        return true
    }

    private func endClearAll() {
        clearAllLock.lock()
        clearAllIsQueuedOrRunning = false
        clearAllLock.unlock()
    }

    private func beginBlockScan() -> Bool {
        blockScanLock.lock()
        defer { blockScanLock.unlock() }
        guard !blockScanIsQueuedOrRunning else { return false }
        blockScanIsQueuedOrRunning = true
        blockScanStopRequested = false
        return true
    }

    private func endBlockScan() {
        blockScanLock.lock()
        blockScanIsQueuedOrRunning = false
        blockScanStopRequested = false
        blockScanLock.unlock()
    }

    private var shouldStopBlockScan: Bool {
        blockScanLock.lock()
        defer { blockScanLock.unlock() }
        return blockScanStopRequested
    }

    private func updateModule(_ module: DtcModule, _ change: @escaping (inout ModuleDiagnostic) -> Void) {
        ui {
            var value = self.moduleDiagnostics[module] ?? ModuleDiagnostic()
            change(&value)
            self.moduleDiagnostics[module] = value
        }
    }

    private func resetModules(_ text: String) {
        ui {
            self.moduleDiagnostics = Dictionary(uniqueKeysWithValues: DtcModule.allCases.map {
                var value = ModuleDiagnostic()
                value.connectionText = text
                return ($0, value)
            })
        }
    }

    /// Runs `block` on the worker; a dead adapter connection turns step 1 red, anything else is reported by `onError`.
    private func job(_ onError: @escaping (String) -> Void, _ block: @escaping () throws -> Void) {
        busy = true
        worker.async {
            defer { self.ui { self.busy = false } }
            do { try block() }
            catch ElmError.closed {
                self.blockScanLock.lock()
                let scanActive = self.blockScanIsQueuedOrRunning
                self.blockScanLock.unlock()
                if scanActive {
                    self.ui {
                        self.blockScanState = .fail
                        self.blockScanStatus = "Сканирование прервано: связь с адаптером потеряна"
                    }
                }
                self.elmFail("связь с адаптером потеряна")
            }
            catch { onError("\(error)") }
        }
    }

    // ---------- 1. adapter ----------

    func connectElm(_ s: Settings) {
        guard !operationBusy, elmState == .idle || elmState == .fail else { return }
        guard !s.host.isEmpty, (1...65535).contains(s.port) else {
            elmText = "Проверь IP-адрес и порт в настройках."
            elmState = .fail
            return
        }
        clearAllState = .idle
        clearAllText = ""
        elmState = .busy
        elmText = "Подключение к \(s.host):\(s.port)…"
        addressSweep = AddressSweepReport()
        ui {
            // New connection = fresh vehicle state: found blocks and scan results reset,
            // so the next full scan checks every address again.
            self.discovered.removeAll()
            self.blockScanResults = []
            self.blockScanState = .idle
            self.blockScanStatus = "Полный опрос ещё не запускался"
            self.blockScanProgress = 0
            self.blockScanTotal = 0
        }
        job({ self.elmFail($0) }) {
            self.lastSettings = s
            self.pausedSweep = nil
            self.workingLinks.removeAll()
            self.closeSocket()
            self.resetModules("Ожидание подключения")
            self.setEcu(.idle, "НЕ ПОДКЛЮЧЕНО")
            let e = Elm(onClosed: { [weak self] adapter in
                self?.worker.async { [weak self] in
                    guard let self, self.elm === adapter else { return }
                    self.elmFail("связь с адаптером потеряна")
                }
            })
            do {
                try e.open(host: s.host, port: s.port, timeout: 5)
            } catch {
                self.elmFail("нет соединения с \(s.host):\(s.port) — iPhone подключён к Wi-Fi адаптера? Разрешена «Локальная сеть» для Cayenne OBD? (\(error))")
                return
            }
            self.elm = e
            _ = try e.cmd("ATZ", timeout: 4)
            Thread.sleep(forTimeInterval: 0.8)
            let ver = try e.cmd("ATI")
            if !ver.uppercased().contains("ELM") {
                self.elmFail("адаптер не ответил на ATI (ответ: \(ver.isEmpty ? "пусто" : ver))")
                return
            }
            for c in baseSetup {
                let r = try e.cmd(c)
                if ["ATE0","ATH0","ATS0"].contains(c), !r.uppercased().contains("OK") {
                    throw ElmError.connect("Адаптер не подтвердил команду " + c)
                }
            }
            let volt = try e.cmd("ATRV")

            self.setElm(.ok, "ПОДКЛЮЧЕНО · \(ver) · \(volt)")
        }
    }

    private func elmFail(_ msg: String) {

        closeSocket()
        ui {
            self.discovered.removeAll()
            if self.blockScanState == .busy { self.blockScanState = .fail }
            if self.clearAllState == .busy { self.clearAllState = .fail }
        }
        setElm(.fail, "НЕ ПОДКЛЮЧЕНО\n\(msg)")
        setEcu(.idle, "НЕ ПОДКЛЮЧЕНО")
        activeModule = nil
        resetModules("Нет соединения с адаптером")
    }

    func disconnect() {
        guard elmState == .ok, !operationBusy else { return }
        elmState = .busy
        elmText = "Отключение от ELM327…"
        worker.async {
            self.closeSocket()
            self.ui {
                self.discovered.removeAll()
                self.addressSweep = AddressSweepReport()
                self.blockScanResults = []
                self.blockScanProgress = 0
                self.blockScanTotal = 0
                self.blockScanState = .idle
                self.clearAllState = .idle
            }
            self.setElm(.idle, "НЕ ПОДКЛЮЧЕНО")
            self.setEcu(.idle, "НЕ ПОДКЛЮЧЕНО")
            self.activeModule = nil
            self.resetModules("Не подключено")
        }
    }

    private func closeSocket() {
        activeModule = nil
        elm?.close()
        elm = nil
    }

    // ---------- 2. engine ECU ----------

    /// How the ELM wakes up the ECU: protocol 3/4 = 5-baud init to initAddress, 5 = fast init (target taken from header).
    private struct Link: Equatable {
        /// "5" = KWP fast init; "4" = 5-бод 10400, неявный init первым запросом;
        /// "4A" = 5-бод 10400 с явным ATSI; "4L" = 5-бод 9600 (ATIB96);
        /// "T20"/"T16" = VW TP2.0/TP1.6 по CAN (как Abrites/PoCOM для Cayenne 95x).
        let proto: String
        let initAddress: String
        let header: String
        var rate: SweepRate = .standard
        var label: String {
            switch proto {
            case "5": return "fast init \(header.dropFirst(2).prefix(2)) · \(rate.rawValue) бод"
            case "4A": return "5 бод 0x\(initAddress) · явный ATSI"
            case "4L": return "5 бод 0x\(initAddress) · 9600 бод"
            case "OBD": return "OBD-II CAN · \(initAddress)"
            case "T20": return "VW TP2.0 · CAN · 0x\(initAddress)"
            case "T16": return "VW TP1.6 · CAN · 0x\(initAddress)"
            default: return "5 бод 0x\(initAddress) · \(rate.rawValue) бод"
            }
        }
    }

    private func routes(_ module: DtcModule, _ s: Settings, scan: Bool) -> [Link] {
        var list: [Link] = []
        func add(_ link: Link) {
            if !list.contains(link) { list.append(link) }
        }
        if let known = workingLinks[module], known.proto != "OBD" { add(known) }
        if let address = module.physical {
            let header = "81\(hx(address))F1"
            add(Link(proto: "5", initAddress: "", header: header))
            if module == .engine && !scan {
                let mode = s.proto, initByte = s.initAddress.uppercased(), engineHeader = s.header.uppercased()
                if ["4","5"].contains(mode), ["01","11"].contains(initByte),
                   ["8101F1","8110F1","8111F1"].contains(engineHeader) {
                    let custom = Link(proto: mode, initAddress: mode == "5" ? "" : initByte, header: engineHeader)
                    if workingLinks[module] == nil {
                        list.removeAll { $0 == custom }
                        list.insert(custom, at: 0)
                    } else { add(custom) }
                }
                add(Link(proto: "5", initAddress: "", header: "8101F1"))
            }
            if let slow = module.slow, !module.lighting {
                add(Link(proto: "4", initAddress: hx(slow), header: header))
                if !scan {
                    add(Link(proto: "4A", initAddress: hx(slow), header: header))
                    add(Link(proto: "4L", initAddress: hx(slow), header: header))
                }
            }
        }
        if let address = module.tp20 { add(Link(proto: "T20", initAddress: hx(address), header: "")) }
        if let address = module.tp16 { add(Link(proto: "T16", initAddress: hx(address), header: "")) }
        if let address = module.obdID { add(Link(proto: "OBD", initAddress: hx(address,3), header: "")) }
        return list
    }

    private func prepare(_ e: Elm, _ link: Link) throws -> String? {
        if link.proto == "T20" || link.proto == "T16" {
            guard let node = Int(link.initAddress, radix: 16) else { return "Нет адреса CAN" }
            let opened = link.proto == "T20" ? try e.connectTP20(target: node) : try e.connectTP16(target: node)
            return opened.connected ? nil : opened.reason
        }
        try e.prepareBlockScanKwpMode()
        let speed: SweepRate = link.proto == "4L" ? .low : link.rate
        var setup = ["ATSP\(link.proto.prefix(1))"]
        if link.proto.hasPrefix("4") { setup.append("ATIIA\(link.initAddress)") }
        if speed != .standard { setup.append(speed.command) }
        setup.append("ATSH\(link.header)")
        for command in setup {
            guard try e.cmd(command).uppercased() == "OK" else { return "ELM не подтвердил \(command)" }
        }
        _ = try e.cmd("ATWM\(link.header)3E")
        if link.proto == "4A" {
            let result = try e.cmd("ATSI", timeout: 10).uppercased()
            guard result.contains("OK"), !result.contains("ERROR") else { return "Инициализация не удалась" }
        }
        return nil
    }

    private func invalidateSession() {
        if let old = activeModule {
            updateModule(old) {
                $0.connectionState = .idle
                $0.connectionText = "Сеанс завершён"
                $0.canClear = false
            }
        }
        activeModule = nil
        activeID = []
    }

    private struct Identification {
        let bytes: [Int]
        let label: String
    }

    private func identify(_ e: Elm, _ module: DtcModule, _ link: Link) throws -> Identification? {
        if module.lighting {
            let replies = try e.requestFramesForBlockScan("2180", timeout: 6)
            let ids = replies.filter { $0.errors.isEmpty && $0.bytes.count == 26 && $0.bytes.starts(with: [0x61,0x80]) }
            if let first = ids.first {
                let parts = ids.map { Dtc.identificationText(Array($0.bytes.dropFirst(8))) }
                guard parts.allSatisfy({ $0.count >= 5 && $0 != "Ответ пустой" }) else { return nil }
                return Identification(bytes: first.bytes, label: parts.joined(separator: "\n"))
            }
        }
        for option in [0x9B,0x91] {
            let response = try requestFinal(e, "1A\(hx(option))", service: 0x1A, timeout: 8, attempts: 2)
            guard response.errors.isEmpty, response.bytes.count >= 6,
                  response.bytes.starts(with: [0x5A,option]) else {
                if response.errors.contains(where: {
                    $0.uppercased().contains("BUS INIT") || $0.uppercased().contains("UNABLE")
                }) { return nil }
                continue
            }
            let payload = Array(response.bytes.dropFirst(2))
            let physical = link.header.isEmpty ? nil : Int(link.header.dropFirst(2).prefix(2), radix: 16)
            if let actual = Dtc.identifyModule(payload, kLineAddress: physical),
               actual != module && !(actual == .kessy && module == .immobilizer && physical == nil) {
                return nil
            }
            let label: String
            if option == 0x9B, payload.count >= 16,
               payload.prefix(12).allSatisfy({ (0x20...0x7E).contains($0) }),
               payload[12..<16].allSatisfy({ (0x20...0x7E).contains($0 & 0x7F) }) {
                let part = Dtc.identificationText(Array(payload.prefix(12)))
                let software = Dtc.identificationText(payload[12..<16].map { $0 & 0x7F })
                label = "\(part) / \(software)"
            } else {
                label = Dtc.identificationText(payload)
            }
            guard label != "Ответ пустой", label.uppercased() != "HARDWARE NO", label.count >= 4 else { continue }
            return Identification(bytes: response.bytes, label: label)
        }
        return nil
    }

    private func probe(_ e: Elm, _ module: DtcModule, _ link: Link, _ s: Settings,
                       scanning: Bool) throws -> (Identification?, String) {
        if link.proto == "OBD", let id = module.obdID {
            try e.prepareBlockScanKwpMode()
            for setup in ["ATSP6","ATH1","ATD0","ATCAF1","ATCFC1","ATSH\(hx(id,3))"] {
                guard try e.cmd(setup).uppercased() == "OK" else { return (nil, "ELM не подтвердил \(setup)") }
            }
            // Use an explicit physical response ID even if the ELM lacks ATCRA.
            _ = try e.cmd("ATCRA\(hx(id+8,3))")
            let text = try e.cmd("0100", timeout: 7)
            guard let reply = Dtc.canPayload(text, from: id+8), reply.count == 6,
                  reply.starts(with: [0x41,0x00]) else { return (nil, "Нет ответа OBD-II") }
            let display = "OBD-II · ответ \(hx(id+8,3))\nБазовая диагностика без номера ПО"
            return (Identification(bytes: reply, label: display), "Только сохранённые коды OBD-II")
        }
        if let reason = try prepare(e, link) { return (nil, reason) }
        let sessions = module == .engine ? s.sessions.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces).uppercased()
        } : module.sessions
        let firstSession = [DtcModule.engine, .transferCase, .absEsp, .climate].contains(module)
        if !firstSession, let id = try identify(e,module,link) { return (id, "Стандартный сеанс") }
        if scanning && shouldStopBlockScan { return (nil, "Остановлено") }
        let (session, reason) = try startSession(e, scanning ? Array(sessions.prefix(1)) : sessions)
        if let id = try identify(e,module,link) {
            return (id, session.map { "Сеанс \($0)" } ?? "Стандартный сеанс")
        }
        return (nil, session == nil ? reason : "Есть сеанс без идентификатора")
    }

    func connectModule(_ module: DtcModule, _ s: Settings) {
        guard elmState == .ok, !operationBusy else { return }
        job({ self.moduleConnectionFail(module, $0) }) {
            guard let e = self.elm else { throw ElmError.closed }
            _ = try self.connectModuleOnWorker(module, e, s)
        }
    }

    private func connectModuleOnWorker(_ module: DtcModule, _ e: Elm, _ s: Settings) throws -> Bool {
        invalidateSession()
        lastSettings = s
        updateModule(module) { $0 = ModuleDiagnostic(); $0.connectionState = .busy }
        var last = "Нет связи"
        for link in routes(module, s, scan: false) {
            self.updateModule(module) { $0.connectionText = "Проверка · \(link.label)" }
            let (id, detail) = try probe(e, module, link, s, scanning: false)
            guard let id else { last = "\(link.label) · \(detail)"; continue }
            activeModule = module
            activeID = id.bytes
            workingLinks[module] = link
            ui { _ = self.discovered.insert(module) }
            updateModule(module) {
                $0.connectionState = .ok
                $0.connectionText = "Подключено · \(link.label) · \(detail)"
                $0.softwareNumber = id.label
                $0.canClear = module.permitsClear(id.bytes)
            }
            return true
        }
        moduleConnectionFail(module, "Паспорт не получен. \(last). Проверь зажигание, комплектацию и поддержку протокола адаптером.")
        return false
    }

    private func moduleConnectionFail(_ module: DtcModule, _ message: String) {
        invalidateSession()
        updateModule(module) {
            $0 = ModuleDiagnostic()
            $0.connectionState = .fail
            $0.connectionText = message
        }
    }

    func scanAllBlocks(_ s: Settings) {
        guard elmState == .ok, !operationBusy, beginBlockScan() else { return }
        let targets = BlockScanTarget.cayenne
        let previous = Dictionary(uniqueKeysWithValues: blockScanResults.map { ($0.id, $0) })
        blockScanState = .busy
        blockScanProgress = 0
        blockScanTotal = targets.count
        blockScanStatus = "Опрос блоков 955 / 957…"
        job({ message in
            self.ui { self.blockScanState = .fail; self.blockScanStatus = message }
        }) {
            defer { self.endBlockScan() }
            guard let e = self.elm else { throw ElmError.closed }
            self.invalidateSession()
            var results = targets.map { prior -> BlockScanResult in
                if let old = previous[prior.id], old.responded { return old }
                return BlockScanResult(target: prior)
            }
            for i in targets.indices {
                if self.shouldStopBlockScan { break }
                let m = targets[i].module
                if !results[i].responded {
                    for link in self.routes(m, s, scan: true) {
                        if self.shouldStopBlockScan { break }
                        self.ui { self.blockScanStatus = "\(i+1)/\(targets.count) · \(m.title) · \(link.label)" }
                        let (id, detail) = try self.probe(e, m, link, s, scanning: true)
                        let state: BlockScanAttemptState
                        if id != nil { state = .responded }
                        else if detail.hasPrefix("Есть сеанс") { state = .unverifiedResponse }
                        else if detail.contains("отказ 7F") { state = .negativeResponse }
                        else { state = .noResponse }
                        results[i].attempts.append(BlockScanAttempt(mode: link.label,
                            state: state, detail: id?.label ?? detail))
                        if let id {
                            self.workingLinks[m] = link
                            self.ui { _ = self.discovered.insert(m) }
                            self.updateModule(m) {
                                $0 = ModuleDiagnostic()
                                $0.connectionText = "Найден при опросе · \(link.label)"
                                $0.softwareNumber = id.label
                            }
                            break
                        }
                    }
                }
                let snapshot = results
                self.ui { self.blockScanResults = snapshot; self.blockScanProgress = i+1 }
            }
            let count = results.filter(\.responded).count
            let stopped = self.shouldStopBlockScan
            self.ui {
                self.blockScanState = stopped ? .idle : .ok
                self.blockScanStatus = (stopped ? "Остановлено" : "Опрос завершён") + " · получено ответов \(count) из \(targets.count)"
            }
        }
    }

    func stopBlockScan() {
        blockScanLock.lock()
        blockScanStopRequested = true
        blockScanLock.unlock()

        ui { self.blockScanStatus = "Останавливаю после текущей пробы…" }
    }

    func findRespondingAddresses() {
        guard elmState == .ok, !operationBusy,
              blockScanState != .busy, beginBlockScan() else { return }
        let resume = addressSweep.phase == .paused
        if !resume { addressSweep = AddressSweepReport() }
        addressSweep.phase = .running
        addressSweep.status = "Подготовка адаптера…"
        blockScanState = .busy
        worker.async {
            var scan = resume ? self.pausedSweep ?? SweepCheckpoint() : SweepCheckpoint()
            self.pausedSweep = nil
            let adapter = self.elm
            defer {
                adapter?.finishIdentitySweep()

                self.endBlockScan()
                let finalReport = scan.report
                self.ui {
                    self.addressSweep = finalReport
                    self.blockScanState = finalReport.phase == .failed ? .fail : .idle
                }
            }
            guard let adapter else {
                scan.report.phase = .failed
                scan.report.status = "Соединение с ELM327 потеряно"
                return
            }
            if let previous = self.activeModule {
                self.updateModule(previous) { $0.connectionState = .idle; $0.connectionText = "Сеанс закрыт для поиска адресов" }
            }
            self.activeModule = nil

            self.setEcu(.idle, "Выполняется поиск адресов")

            do {
                try self.runAddressSweep(adapter, scan: &scan)
                let complete = scan.report.position == SweepRoute.plan.count
                scan.report.phase = complete ? .completed : .paused
                let identified = scan.report.findings.filter(\.hasIdentity).count
                scan.report.status = "\(complete ? "Завершено" : "Приостановлено") · откликов по адресам и шинам: \(scan.report.findings.count), из них с ID: \(identified)."
                if !complete { self.pausedSweep = scan }
            } catch {
                scan.report.phase = .failed
                scan.report.status = "Поиск прерван: \(error). "
                if case ElmError.closed = error { self.elmFail("связь с адаптером потеряна") }
            }

        }
    }

    private func runAddressSweep(_ adapter: Elm, scan: inout SweepCheckpoint) throws {
        let plan = SweepRoute.plan
        while scan.report.position < plan.count && !shouldStopBlockScan {
            let route = plan[scan.report.position]
            let unsupported = route.rate.map { scan.unsupportedRates.contains($0) } ?? scan.unsupportedCAN.contains(route.mode)
            if unsupported {
                scan.report.skipped += 1
                scan.report.position += 1
                continue
            }
            scan.report.phase = .running
            scan.report.status = route.label
            let progress = scan.report
            ui { self.addressSweep = progress }

            let reply = try adapter.probeIdentity(on: route, stopped: { self.shouldStopBlockScan })
            if let rate = reply.unsupportedRate { scan.unsupportedRates.insert(rate) }
            if reply.unsupportedCAN { scan.unsupportedCAN.insert(route.mode) }

            if reply.attempted {
                switch route.mode {
                case .fast, .slow: scan.report.kLineAddresses.insert(route.address)
                case .tp20: scan.report.tp20Addresses.insert(route.address)
                case .tp16: scan.report.tp16Addresses.insert(route.address)
                }
            }
            recordAddressReply(reply, on: route, report: &scan.report)
            // A stop between two identification requests leaves this route first on resume.
            if shouldStopBlockScan { break }
            if !reply.attempted || reply.setupIssue != nil {
                scan.report.skipped += 1
            }
            scan.report.position += 1
        }
    }

    private func recordAddressReply(_ reply: SweepReply, on route: SweepRoute, report: inout AddressSweepReport) {
        guard let detail = reply.identifier ?? reply.evidence else { return }
        let module = reply.module
        let description = module.map { "\($0.title) · \(detail)" } ?? detail
        let id = AddressFinding.ID(address: route.address, can: route.rate == nil)
        let finding = AddressFinding(id: id, route: route, detail: description, hasIdentity: reply.payload != nil, module: module)

        if let index = report.findings.firstIndex(where: { $0.id == id }) {
            let previous = report.findings[index]
            if (finding.hasIdentity && !previous.hasIdentity) || (module != nil && previous.module == nil) {
                report.findings[index] = finding
            }
        } else {
            report.findings.append(finding)
        }
        guard let module, workingLinks[module] == nil else { return }
        guard (route.rate != nil && module.fastInitTargets.contains(route.address)) || (route.mode == .tp20 && module.tp20 == route.address) || (route.mode == .tp16 && module.tp16 == route.address) else { return }
        let link: Link
        switch route.mode {
        case .fast(let rate): link = Link(proto: "5", initAddress: "", header: route.header, rate: rate)
        case .slow(let rate, let initByte): link = Link(proto: "4", initAddress: hx(initByte), header: route.header, rate: rate)
        case .tp20: link = Link(proto: "T20", initAddress: hx(route.address), header: "")
        case .tp16: link = Link(proto: "T16", initAddress: hx(route.address), header: "")
        }
        workingLinks[module] = link
        ui { _ = self.discovered.insert(module) }
        updateModule(module) {
            $0.softwareNumber = detail
            $0.connectionText = "Найден при поиске · \(route.label)"
        }
    }

    /// Session open goes through requestFinal: blocks like the suspension, gateway and
    /// airbag often answer 7F 10 78 ("response pending") first and send the real
    /// 50 xx confirmation in the next frame — taking the first frame would lose them.
    private func startSession(_ e: Elm, _ list: [String]) throws -> (String?, String) {
        var reason = "нет ответа"
        for sess in list where ["1089","1086","1003","-"].contains(sess) {
            let r = try requestFinal(e, sess == "-" ? "3E" : sess, service: sess == "-" ? 0x3E : 0x10, timeout: 8)

            if sess == "-" && r.isPositive(0x3E) && r.errors.isEmpty { return ("без запроса сессии", "") }
            if let requested = hexBytes(sess), requested.count == 2, r.bytes.starts(with: [0x50, requested[1]]), r.errors.isEmpty { return (sess, "") }
            if r.negative, r.bytes.count > 2 { reason = "отказ 7F \(hx(r.bytes[1])) \(hx(r.bytes[2])) на \(sess)" }
            else if let first = r.errors.first { reason = first }
            else { reason = "нет ответа" }
            let busError = r.errors.contains { err in
                let u = err.uppercased()
                return u.contains("UNABLE") || u.contains("BUS INIT") || u.contains("BUS ERROR")
            }
            if busError {
                _ = try e.cmd("ATPC")     // close protocol, next attempt re-inits
                break                     // the init itself failed: remaining sessions would repeat the same failing init
            }
        }
        return (nil, reason)
    }

    /// KWP blocks often answer 7F xx 78 ("response pending") first and send the final response
    /// later; cheap ELM clones return to the prompt after that first frame and never deliver the
    /// final one. Resend the request until the final answer or a real refusal arrives.
    private func requestFinal(_ e: Elm, _ hex: String, service: Int, timeout: Double, attempts: Int = 4) throws -> Response {
        var last = Response(bytes: [], errors: [])
        for attempt in 0..<attempts {
            let r = try e.request(hex, timeout: timeout)
            last = r
            if r.isPositive(service) { return r }
            // Pending and final frames merged into one buffer: cut everything up to the positive frame.
            if r.negative {
                var data = r.bytes[...]
                while data.starts(with: [0x7F,service,0x78]) { data = data.dropFirst(3) }
                if data.first == service + 0x40 { return Response(bytes: Array(data), errors: r.errors) }
            }
            let pendingOnly = r.negative && r.bytes.count > 2 && r.bytes[1] == service && r.bytes[2] == 0x78
            if pendingOnly && attempt + 1 < attempts {

                Thread.sleep(forTimeInterval: 0.8)
                continue
            }
            return r
        }
        return last
    }

    /// Module request with recovery: if the block stays silent (the KWP session expired while
    /// the app was idle), reconnects to the module once and retries the request.
    private func moduleRequestFinal(_ e: Elm, _ module: DtcModule, _ hex: String, service: Int, timeout: Double) throws -> Response {
        guard activeModule == module else { return Response(bytes: [], errors: ["Нет соединения с выбранным блоком"]) }
        // Never repeat a clear on silence or a response-pending indication.
        let clearing = service == 0x14
        func send() throws -> Response {
            try requestFinal(e, hex, service: service, timeout: timeout, attempts: clearing ? 1 : 4)
        }
        var reply = try send()
        let silent = reply.bytes.isEmpty && (reply.errors.isEmpty || reply.errors == ["NO DATA"])
        if silent, !clearing, let s = lastSettings {

            guard try connectModuleOnWorker(module, e, s), workingLinks[module]?.proto != "OBD" else { return reply }
            reply = try send()
        }
        // Blocks identified in the default session may require another session for a DTC service.
        if !clearing, module.identificationNumber != nil, reply.negative, reply.bytes[1] == service, [0x7E, 0x7F, 0x80].contains(reply.bytes[2]) {
            let (session, _) = try startSession(e, module.sessions.filter { $0 != "-" })
            if session != nil { reply = try send() }
        }
        return reply
    }

    func readDtc(_ module: DtcModule) {
        guard elmState == .ok, !operationBusy, !module.lighting else { return }
        job({ self.moduleDtcFail(module, $0) }) {
            guard let e = self.elm else { self.moduleDtcFail(module, "сначала подключи ELM"); return }
            guard self.activeModule == module else {
                self.moduleDtcFail(module, "сначала подключись к этому блоку")
                return
            }
            self.updateModule(module) { $0.dtcState = .busy; $0.dtcText = "Чтение ошибок…" }
            if module == .engine { self.setDtc(.busy, "Чтение ошибок…") }

            _ = try self.readDtcOnWorker(e, module: module)
        }
    }

    /// Clear only the selected controller's fault memory, then confirm by reading it again.
    func clearDtc(_ module: DtcModule) {
        guard elmState == .ok, !operationBusy, let current = moduleDiagnostics[module],
              current.canClear, current.dtcState == .ok, !current.codes.isEmpty else { return }
        job({ self.moduleDtcFail(module, $0) }) {
            guard let e = self.elm else { self.moduleDtcFail(module, "сначала подключи ELM"); return }
            guard self.activeModule == module else {
                self.moduleDtcFail(module, "сначала подключись к этому блоку")
                return
            }
            self.updateModule(module) { $0.dtcState = .busy; $0.dtcText = "Стирание ошибок…" }
            if module == .engine { self.setDtc(.busy, "Стирание ошибок…") }

            guard let before = try self.readDtcSnapshotForClear(e, module: module), before == current.codes else {
                self.moduleDtcFail(module, "Паспорт или ошибки изменились. Прочитай блок ещё раз.")
                return
            }
            let response = try self.moduleRequestFinal(e, module, "14FF00", service: 0x14, timeout: 8)

            let outcome = self.clearAckOutcome(response)

            guard outcome.acknowledged || outcome.pending else {
                self.moduleDtcFail(module, outcome.detail)

                return
            }
            self.waitForPendingClearVerification(outcome, module: module)
            guard let remaining = try self.readDtcOnWorker(e, module: module) else { return }
            self.applyClearVerification(module, before: before, remaining: remaining, outcome: outcome)
        }
    }

    /// Clear each supported ECU one at a time. A module is only counted as cleared when
    /// it acknowledged the clear request and a follow-up read reports an empty list.
    func clearAllDtc(_ s: Settings) {
        guard elmState == .ok, !operationBusy, beginClearAll() else { return }
        let requestedModules = clearableModules
        setClearAll(.busy, "Подготовка к очистке…")
        job({ self.setClearAll(.fail, "Остановлено: \($0)") }) {
            defer { self.endClearAll() }
            do {
                guard let e = self.elm else {
                    self.setClearAll(.fail, "Сначала подключи ELM")
                    return
                }
                var cleared: [String] = []
                var acceptedWithRemaining: [String] = []
                var pendingVerified: [String] = []
                var pendingRemaining: [String] = []
                var acceptedCount = 0
                var failed: [String] = []
                for module in requestedModules {
                    self.setClearAll(.busy, "\(module.title): подключение…")
                    do {
                        guard try self.connectModuleOnWorker(module, e, s) else {
                            failed.append("\(module.title): нет связи")
                            continue
                        }
                        self.setClearAll(.busy, "\(module.title): стирание ошибок…")
                        self.updateModule(module) { $0.dtcState = .busy; $0.dtcText = "Стирание ошибок…" }
                        if module == .engine { self.setDtc(.busy, "Стирание ошибок…") }

                        guard let before = try self.readDtcSnapshotForClear(e, module: module) else {
                            self.moduleDtcFail(module, "Паспорт или память ошибок не подтверждены. Очистка пропущена.")
                            failed.append("\(module.title) · нет подтверждения")
                            continue
                        }
                        if before.isEmpty {
                            self.updateModule(module) { $0.dtcState = .ok; $0.dtcText = "Ошибок нет"; $0.codes = [] }
                            cleared.append(module.title)
                            continue
                        }
                        let clearResponse = try self.moduleRequestFinal(e, module, "14FF00", service: 0x14, timeout: 8)

                        let outcome = self.clearAckOutcome(clearResponse)

                        guard outcome.acknowledged || outcome.pending else {
                            self.moduleDtcFail(module, outcome.detail)
                            failed.append("\(module.title): \(outcome.detail)")
                            continue
                        }
                        if outcome.acknowledged { acceptedCount += 1 }
                        self.waitForPendingClearVerification(outcome, module: module)
                        self.setClearAll(.busy, "\(module.title): проверка результата…")
                        guard let remaining = try self.readDtcOnWorker(e, module: module) else {
                            failed.append("\(module.title): команда принята, но результат не удалось проверить")
                            continue
                        }
                        let verification = self.applyClearVerification(module, before: before, remaining: remaining, outcome: outcome)
                        if remaining.isEmpty {
                            cleared.append(module.title)
                            if outcome.pending { pendingVerified.append(module.title) }
                        } else if outcome.pending {
                            pendingRemaining.append("\(module.title): \(verification)")
                        } else {
                            acceptedWithRemaining.append("\(module.title): \(verification)")
                        }
                    } catch ElmError.closed {
                        throw ElmError.closed
                    } catch {
                        self.moduleDtcFail(module, "ошибка обмена: \(error)")
                        failed.append("\(module.title): ошибка обмена (\(error))")
                    }
                }

                var summary = "Положительный ответ на очистку получен для \(acceptedCount) блоков; без ошибок после проверки: \(cleared.count)."
                if !cleared.isEmpty { summary += "\nОшибок нет: \(cleared.joined(separator: ", "))." }
                if !pendingVerified.isEmpty {
                    summary += "\nБлоки ответили только «обработка», но повторное чтение подтвердило пустой список: \(pendingVerified.joined(separator: ", "))."
                }
                if !pendingRemaining.isEmpty {
                    summary += "\nНет итогового подтверждения, ошибки остались после повторного чтения: \(pendingRemaining.joined(separator: "; "))."
                }
                if !acceptedWithRemaining.isEmpty {
                    summary += "\nКоманда принята, но коды остались или сразу появились снова: \(acceptedWithRemaining.joined(separator: "; "))."
                }
                if !failed.isEmpty { summary += "\nНе удалось выполнить или проверить: \(failed.joined(separator: "; "))." }

                self.setClearAll(failed.isEmpty && pendingRemaining.isEmpty && acceptedWithRemaining.isEmpty ? .ok : .fail, summary)
            } catch ElmError.closed {
                self.setClearAll(.fail, "Остановлено: соединение с адаптером потеряно")
                throw ElmError.closed
            }
        }
    }

    private func readDtcSnapshotForClear(_ e: Elm, module: DtcModule) throws -> [DtcEntry]? {
        let previous = activeID
        guard activeModule == module, workingLinks[module]?.proto != "OBD", module.permitsClear(previous) else { return nil }
        let id = try requestFinal(e, "1A9B", service: 0x1A, timeout: 5)
        guard id.errors.isEmpty, id.bytes == previous else { return nil }
        if module == .absEsp { Thread.sleep(forTimeInterval: 0.22) }
        let response = try faultResponse(e, module)
        guard activeID == previous, activeModule == module, response.errors.isEmpty else { return nil }
        return Dtc.entries(from: response.bytes, module: module)
    }

    private func faultResponse(_ e: Elm, _ module: DtcModule) throws -> Response {
        var response = try moduleRequestFinal(e, module, module.dtcCommand, service: 0x18, timeout: 8)
        if module == .engine, response.negative, [0x11,0x12,0x31].contains(response.bytes[2]) {
            response = try moduleRequestFinal(e, module, "1802FF00", service: 0x18, timeout: 8)
        }
        if module == .climate {
            for _ in 0..<2 where response.bytes == [0x7F,0x18,0x23] {
                Thread.sleep(forTimeInterval: 0.18)
                response = try moduleRequestFinal(e, module, module.dtcCommand, service: 0x18, timeout: 8)
            }
        }
        return response
    }

    /// A KWP clear command may return 7F 14 78 without the final acknowledgement;
    /// callers then verify the actual DTC list before reporting the outcome.
    private func clearAckOutcome(_ response: Response) -> (acknowledged: Bool, pending: Bool, detail: String) {
        guard response.errors.isEmpty else { return (false,false,"Неполный ответ на очистку") }
        let bytes = response.bytes
        var pendingCount = 0
        var finalNegative: Int?
        var acknowledged = false
        if bytes.count >= 3 && bytes.count.isMultiple(of: 3) {
            for index in stride(from: 0, to: bytes.count, by: 3) {
                let a = bytes[index], b = bytes[index + 1], c = bytes[index + 2]
                if a == 0x7F && b == 0x14 && c == 0x78 { pendingCount += 1 }
                else if a == 0x7F && b == 0x14 { finalNegative = c }
                else if a == 0x54 && b == 0xFF && c == 0x00 && index == bytes.count - 3 && finalNegative == nil { acknowledged = true }
                else { return (false,false,"Нестандартный ответ на очистку") }
            }
        }
        if acknowledged {
            let pending = pendingCount > 0 ? "; перед ним блок отложил ответ (7F 14 78 ×\(pendingCount))" : ""
            return (true, false, "подтверждено положительным ответом 54 FF 00\(pending)")
        }
        if let code = finalNegative {
            return (false, false, "блок отказал: 7F 14 \(hx(code))")
        }
        if pendingCount > 0 {
            return (false, true, "блок сообщил только 7F 14 78 (обработка ещё не подтверждена); итогового ответа нет")
        }
        return (false, false, "нет положительного подтверждения от блока (\(response))")
    }

    private func waitForPendingClearVerification(
        _ outcome: (acknowledged: Bool, pending: Bool, detail: String),
        module: DtcModule
    ) {
        guard outcome.pending else { return }

        Thread.sleep(forTimeInterval: 3)
    }

    @discardableResult
    private func applyClearVerification(
        _ module: DtcModule,
        before: [DtcEntry]?,
        remaining: [DtcEntry],
        outcome: (acknowledged: Bool, pending: Bool, detail: String)
    ) -> String {
        let summary: String
        let beforeWords = Set(before?.map(\.rawWord) ?? [])
        let remainingWords = Set(remaining.map(\.rawWord))
        if outcome.pending && remaining.isEmpty {
            summary = "\(outcome.detail); повторное чтение подтвердило, что ошибок нет."
        } else if outcome.pending && before != nil && beforeWords != remainingWords {
            let codes = remaining.map(\.code).joined(separator: ", ")
            let removed = (before ?? []).filter { !remainingWords.contains($0.rawWord) }.map(\.code)
            let added = remaining.filter { !beforeWords.contains($0.rawWord) }.map(\.code)
            var changes: [String] = []
            if !removed.isEmpty { changes.append("исчезли: \(removed.joined(separator: ", "))") }
            if !added.isEmpty { changes.append("появились новые: \(added.joined(separator: ", "))") }
            let changesText = changes.isEmpty ? "список изменился" : changes.joined(separator: "; ")
            summary = "\(outcome.detail); после ожидания список изменился (\(changesText)), остались: \(codes)."
        } else if outcome.pending {
            let codes = remaining.map(\.code).joined(separator: ", ")
            summary = "\(outcome.detail); после повторного чтения ошибки остаются: \(codes)."
        } else if remaining.isEmpty {
            summary = "Команда очистки подтверждена; после проверки ошибок нет."
        } else {
            let codes = remaining.map(\.code).joined(separator: ", ")
            let alreadyPresent = remaining.filter { beforeWords.contains($0.rawWord) }.map(\.code)
            let firstObserved = remaining.filter { !beforeWords.contains($0.rawWord) }.map(\.code)
            var comparison = ""
            if before == nil {
                comparison = "; сравнение с исходным списком невозможно"
            } else {
                if !alreadyPresent.isEmpty {
                    comparison += "; совпадают с исходным списком: \(alreadyPresent.joined(separator: ", "))"
                }
                if !firstObserved.isEmpty {
                    comparison += "; в исходном списке не были получены: \(firstObserved.joined(separator: ", "))"
                }
                if comparison.isEmpty { comparison = "; коды отличаются от исходного списка" }
            }
            summary = "Очистка подтверждена, но после проверки обнаружены: \(codes)\(comparison)."
        }

        updateModule(module) { $0.dtcState = .ok; $0.dtcText = summary; $0.codes = remaining }
        if module == .engine { setDtc(.ok, summary) }

        return summary
    }

    private func readDtcOnWorker(_ e: Elm, module: DtcModule) throws -> [DtcEntry]? {
        if workingLinks[module]?.proto == "OBD", let id = module.obdID {
            let text = try e.cmd("03", timeout: 8)
            guard let reply = Dtc.canPayload(text, from: id+8), let codes = Dtc.obdEntries(reply) else {
                moduleDtcFail(module, "Нет полного ответа на чтение OBD-II")
                return nil
            }
            updateModule(module) {
                $0.dtcState = .ok
                $0.dtcText = "Сохранённые OBD-II · \(codes.count)"
                $0.codes = codes
                $0.canClear = false
            }
            return codes
        }
        let response = try faultResponse(e, module)
        if response.negative {
            let reason: String
            switch response.bytes.dropFirst(2).first {
            case 0x11, 0x12: reason = "Блок не поддерживает этот запрос"
            case 0x21: reason = "Блок занят. Повтори чтение позже"
            case 0x22: reason = "Условия для чтения не выполнены"
            case 0x31: reason = "Блок не принимает параметры запроса"
            case 0x33: reason = "Блок ограничил доступ к памяти ошибок"
            case 0x78: reason = "Блок не завершил чтение за отведённое время"
            default: reason = "Блок отклонил запрос чтения ошибок"
            }
            let reply = response.bytes.prefix(3).map { hx($0) }.joined(separator: " ")
            moduleDtcFail(module, "\(reason) (\(reply))")
            return nil
        }
        guard response.errors.isEmpty, let codes = Dtc.entries(from: response.bytes, module: module) else {
            moduleDtcFail(module, response.bytes.isEmpty
                ? "нет ответа от блока"
                : "блок прислал неполный или нестандартный ответ. Повтори чтение")
            return nil
        }
        let message = codes.isEmpty ? "Ошибок нет" : "Найдено ошибок: \(codes.count)"
        updateModule(module) { $0.dtcState = .ok; $0.dtcText = message; $0.codes = codes }
        if module == .engine { setDtc(.ok, message) }

        return codes
    }

    private func moduleDtcFail(_ module: DtcModule, _ message: String) {

        updateModule(module) { $0.dtcState = .fail; $0.dtcText = "Не удалось: \(message)" }
        if module == .engine { setDtc(.fail, "Не удалось: \(message)") }
    }
}
