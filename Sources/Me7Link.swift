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

/// One entry per attempted controller. A missing reply never counts as a cleared memory.
struct ClearBatch {
    enum Access: Equatable {
        case unavailable
        case readOnly(String)
        case writable
    }

    enum Result: Equatable {
        case noConnection
        case identificationOnly
        case readOnly(String, Int)
        case clean
        case cleared(Int)
        case emptyWithoutAck
        case remaining([String])
        case failed(String)

        var wasCleared: Bool {
            if case .cleared = self { return true }
            return false
        }

        var text: String {
            switch self {
            case .noConnection: return "Нет связи или не получен паспорт"
            case .identificationOnly: return "Только идентификация HBA"
            case .readOnly(let reason, let count): return "\(reason) · найдено ошибок \(count)"
            case .clean: return "Ошибок не было"
            case .cleared(let count): return "Удалено \(count) · проверено"
            case .emptyWithoutAck: return "Теперь ошибок нет. Блок не подтвердил удаление"
            case .remaining(let codes): return "Остались или вернулись " + codes.joined(separator: ", ")
            case .failed(let reason): return reason
            }
        }
    }

    static let modules = DtcModule.allCases
    var rows: [(DtcModule, Result)] = []

    var successful: Bool {
        rows.contains { $0.1 == .clean || $0.1.wasCleared } &&
        rows.allSatisfy {
            switch $0.1 {
            case .noConnection, .clean, .cleared, .identificationOnly: return true
            default: return false
            }
        }
    }

    var summary: String {
        let cleared = rows.filter { $0.1.wasCleared }.count
        let clean = rows.filter { $0.1 == .clean }.count
        let unavailable = rows.filter { $0.1 == .noConnection }.count
        var lines = ["Обработано \(rows.count) из \(Self.modules.count) · очищено \(cleared) · без ошибок \(clean) · нет связи \(unavailable)"]
        for (module, result) in rows where result != .noConnection && result != .clean {
            lines.append("\(module.title) — \(result.text)")
        }
        return lines.joined(separator: "\n")
    }

    /// Synchronous callbacks keep the entire read/clear/verify sequence on the ELM queue.
    static func run(
        progress: (DtcModule, String) -> Void,
        connect: (DtcModule) throws -> Access,
        read: (DtcModule, Access) throws -> [DtcEntry]?,
        erase: (DtcModule) throws -> ClearReply,
        verify: (DtcModule, [DtcEntry], ClearReply) throws -> [DtcEntry]?,
        record: (DtcModule, Result) -> Void
    ) throws {
        func process(_ module: DtcModule) throws -> Result {
            progress(module, "Подключение")
            let access = try connect(module)
            guard access != .unavailable else { return .noConnection }
            guard !module.lighting else { return .identificationOnly }
            progress(module, "Чтение ошибок")
            guard let before = try read(module, access) else {
                return .failed("Не удалось проверить паспорт или прочитать ошибки")
            }
            if before.isEmpty { return .clean }
            if case .readOnly(let reason) = access { return .readOnly(reason, before.count) }
            guard module != .airbag, access == .writable else {
                return .readOnly("Только чтение", before.count)
            }
            progress(module, "Удаление")
            let reply = try erase(module)
            guard reply.acknowledged || reply.pending else { return .failed(reply.detail) }
            progress(module, "Проверка результата")
            guard let after = try verify(module, before, reply) else {
                return .failed("Команда отправлена. Результат не проверен")
            }
            if !after.isEmpty { return .remaining(after.map(\.code)) }
            return reply.acknowledged ? .cleared(before.count) : .emptyWithoutAck
        }

        for module in modules {
            let result: Result
            do {
                result = try process(module)
            } catch ElmError.closed {
                record(module, .failed("Потеряна связь с ELM327. Результат неизвестен"))
                throw ElmError.closed
            } catch {
                result = .failed("Ошибка обмена · \(error)")
            }
            record(module, result)
        }
    }
}

typealias ClearReply = (acknowledged: Bool, pending: Bool, detail: String)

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
    @Published private(set) var hbaCheck = HBACheck.idle
    let hbaChoices = HBAChoices()
    @Published var clearAllState = LinkState.idle
    @Published var clearAllText = ""
    @Published var discovered: Set<DtcModule> = []

    @Published private var busy = false
    var operationBusy: Bool { busy || clearAllState == .busy }
    private var activeID: [Int] = []
    private let worker = DispatchQueue(label: "cayenne.link")
    private var elm: Elm?
    private var activeModule: DtcModule?
    private var lastSettings: Settings?
    /// Link variant that worked for each module during this ELM connection; tried first next time.
    private var workingLinks: [DtcModule: Link] = [:]
    private let clearAllLock = NSLock()
    private var clearAllIsQueuedOrRunning = false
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

    private func updateModule(_ module: DtcModule, _ change: @escaping (inout ModuleDiagnostic) -> Void) {
        ui {
            var value = self.moduleDiagnostics[module] ?? ModuleDiagnostic()
            change(&value)
            self.moduleDiagnostics[module] = value
        }
    }

    private func resetModules(_ text: String) {
        ui {
            self.hbaCheck = .idle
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
        discovered.removeAll()
        job({ self.elmFail($0) }) {
            self.lastSettings = s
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

    private func routes(_ module: DtcModule, _ s: Settings) -> [Link] {
        var list: [Link] = []
        func add(_ link: Link) {
            if !list.contains(link) { list.append(link) }
        }
        if let known = workingLinks[module], known.proto != "OBD" { add(known) }
        if let address = module.physical {
            let header = "81\(hx(address))F1"
            add(Link(proto: "5", initAddress: "", header: header))
            if module == .engine {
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
                add(Link(proto: "4A", initAddress: hx(slow), header: header))
                add(Link(proto: "4L", initAddress: hx(slow), header: header))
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
        var ids: [KaiID] = []
    }

    private func identify(_ e: Elm, _ module: DtcModule, _ link: Link) throws -> Identification? {
        if module.lighting {
            let replies = try e.requestFramesForBlockScan("2180", timeout: 6)
            let frames = replies.filter { $0.bytes != [0x7F,0x21,0x78] }
            let ids = frames.compactMap { KaiID($0.bytes, module: module) }
            guard let first = ids.first, ids.count == frames.count, frames.allSatisfy({ $0.errors.isEmpty }) else { return nil }
            return Identification(bytes: first.bytes, label: ids.map(\.title).joined(separator: "\n"), ids: ids)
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
            guard let id = KaiID(response.bytes, module: module) else { continue }
            return Identification(bytes: response.bytes, label: id.title, ids: [id])
        }
        return nil
    }

    private func probe(_ e: Elm, _ module: DtcModule, _ link: Link, _ s: Settings) throws -> (Identification?, String) {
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
        if module.lighting {
            let id = try identify(e, module, link)
            return (id, id == nil ? "Нет ответа HBA" : "HBA")
        }
        let sessions = module == .engine ? s.sessions.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces).uppercased()
        } : module.sessions
        let firstSession = [DtcModule.engine, .transferCase, .absEsp, .climate].contains(module)
        if !firstSession, let id = try identify(e,module,link) { return (id, "Стандартный сеанс") }
        let (session, reason) = try startSession(e, sessions)
        if let id = try identify(e,module,link) {
            return (id, session.map { "Сеанс \($0)" } ?? "Стандартный сеанс")
        }
        return (nil, session == nil ? reason : "Есть сеанс без идентификатора")
    }

    /// One physical K-line address at a time. Never use a CAN node number as a side.
    func checkBothHeadlights() {
        guard elmState == .ok, !operationBusy else { return }
        hbaCheck = .reading
        job({ reason in
            self.ui {
                for module in [DtcModule.leftHeadlight, .rightHeadlight] {
                    self.moduleDiagnostics[module] = ModuleDiagnostic()
                    self.discovered.remove(module)
                }
                self.hbaCheck = .failed(reason)
            }
        }) {
            guard let e = self.elm else { throw ElmError.closed }
            self.invalidateSession()
            var currentAddress: Int?
            let pair = try HBACheck.readPair { address, group in
                if currentAddress != address {
                    currentAddress = nil
                    let route = Link(proto: "5", initAddress: "", header: "81\(hx(address))F1")
                    if let reason = try self.prepare(e, route) {
                        throw KaiFailure("HBA \(hx(address)) · \(reason)")
                    }
                    currentAddress = address
                }
                return try e.requestFramesForBlockScan(group.command, timeout: 6)
            }
            self.ui {
                for reading in pair {
                    let module: DtcModule = reading.address == 0x71 ? .leftHeadlight : .rightHeadlight
                    guard let info = KaiID(reading.profile.passport, module: module) else { continue }
                    var card = ModuleDiagnostic()
                    card.identifiers = [info]
                    card.softwareNumber = info.title
                    card.connectionText = "Паспорт проверен. Сеанс завершён"
                    self.moduleDiagnostics[module] = card
                    self.discovered.insert(module)
                }
                self.hbaCheck = .checked(pair)
            }
        }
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
        if module.lighting { ui { self.hbaCheck = .idle } }
        lastSettings = s
        updateModule(module) { $0 = ModuleDiagnostic(); $0.connectionState = .busy }
        var last = "Нет связи"
        for link in routes(module, s) {
            self.updateModule(module) { $0.connectionText = "Проверка · \(link.label)" }
            let (id, detail) = try probe(e, module, link, s)
            guard let id else { last = "\(link.label) · \(detail)"; continue }
            activeModule = module
            activeID = id.bytes
            workingLinks[module] = link
            ui { _ = self.discovered.insert(module) }
            updateModule(module) {
                $0.connectionState = .ok
                $0.connectionText = "Подключено · \(link.label) · \(detail)"
                $0.softwareNumber = id.label
                $0.identifiers = id.ids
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

    enum ToolAction {
        case group(Int)
        case channel(Int)
        case write(KaiChange)
        case fuel
        case reset(KaiFuel)

        var function: ModuleFunction {
            switch self {
            case .group: return .groups
            case .channel, .fuel, .reset: return .adaptation
            case .write(let change): return change.channel == 0 ? .coding : .adaptation
            }
        }
    }

    func runTool(_ action: ToolAction, module: DtcModule, session: UUID) {
        guard elmState == .ok, !operationBusy, let state = moduleDiagnostics[module],
              state.connectionState == .ok, state.sessionID == session,
              let id = state.identifiers.first else { return }
        moduleDiagnostics[module]?.tools.lastFunction = action.function
        moduleDiagnostics[module]?.tools.status = "Выполняется запрос…"
        moduleDiagnostics[module]?.tools.failed = false
        job({ message in
            self.updateModule(module) { $0.tools.status = message; $0.tools.failed = true }
        }) {
            guard let e = self.elm, self.activeModule == module, self.activeID == id.bytes,
                  let link = self.workingLinks[module], link.proto != "OBD" else {
                throw KaiFailure("Подключись к блоку заново")
            }
            var result = state.tools
            result.lastFunction = action.function
            result.failed = false
            var backupURL: URL?
            var sent = false
            func send(_ bytes: [Int]) throws -> [Int] {
                guard let service = bytes.first, self.activeModule == module,
                      self.workingLinks[module] == link else { throw KaiFailure("Сеанс изменился") }
                // Do not retry a write, adaptation routine or dynamic group definition.
                if service == 0x3B || service == 0x14 || bytes.starts(with: [0x31,0xBB]) { sent = true }
                let cmd = bytes.map { hx($0) }.joined()
                let reply = try self.requestFinal(e, cmd, service: service, timeout: 8, attempts: 1)
                guard reply.errors.isEmpty, reply.isPositive(service) else {
                    throw KaiFailure(reply.negative ? "Блок отклонил запрос · \(reply)" : "Нет полного ответа от блока")
                }
                return reply.bytes
            }
            func fresh() throws -> [Int] {
                if let reason = try self.prepare(e, link) { throw KaiFailure(reason) }
                guard try send([0x10,0x89]).starts(with: [0x50,0x89]) else {
                    throw KaiFailure("Диагностический сеанс не подтверждён")
                }
                return try send([0x1A,0x9B])
            }
            func check() throws {
                guard id.supportsAdaptation(module), self.batchAccess(module) == .writable,
                      try fresh() == id.bytes else { throw KaiFailure("Паспорт не совпал. Переподключись к блоку") }
            }
            func save(_ details: String) throws {
                let folder = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true)
                let url = folder.appendingPathComponent("Cayenne-\(module.target)-\(UUID().uuidString).txt")
                let text = "\(Date())\n\(module.title)\n\(module.subtitle)\n\(id.title)\n\(id.raw)\n\(details)"
                #if os(iOS)
                try Data(text.utf8).write(to: url, options: [.atomic, .completeFileProtection])
                #else
                try Data(text.utf8).write(to: url, options: .atomic)
                #endif
                backupURL = url
            }
            do {
                switch action {
                case .group(let group):
                    result.group = nil
                    result.measurements = []
                    guard KaiGroup.allowed(group, module: module) else { throw KaiFailure("Недопустимый номер группы") }
                    let frames = try e.requestFramesForBlockScan("21" + hx(group), timeout: 8)
                    let replies = frames.filter { $0.bytes != [0x7F,0x21,0x78] }
                    guard !replies.isEmpty, replies.allSatisfy({ $0.errors.isEmpty }),
                          module.lighting || replies.count == 1 else { throw KaiFailure("Нет однозначного ответа группы") }
                    result.measurements = try replies.flatMap { try KaiGroup.decode($0.bytes, group: group, module: module) }
                    result.group = group
                    result.status = ""
                case .channel(let channel):
                    result.channel = nil
                    result.value = nil
                    guard KaiChannel.allowed(module, id, channel) else { throw KaiFailure("Недоступный канал") }
                    try check()
                    result.value = try KaiChannel.run(module: module, id: id, channel: channel, send: send)
                    result.channel = channel
                    result.status = ""
                case .write(let change):
                    guard change.id == id, change.module == module else { throw KaiFailure("Другой блок") }
                    try check()
                    let details = "Канал \(change.channel) · \(change.old) → \(change.new)"
                    if change.channel == 0 {
                        try save(details)
                        guard try send(change.request) == change.ack else { throw KaiFailure("Нет подтверждения кодировки") }
                        let after = try fresh()
                        guard after == change.verified, let updated = KaiID(after, module: module) else {
                            throw KaiFailure("Контрольное чтение кодировки не совпало")
                        }
                        self.activeID = after
                        self.updateModule(module) {
                            $0.identifiers = [updated]
                            $0.softwareNumber = updated.title
                            $0.draft = KaiDraft()
                        }
                        result.channel = nil
                        result.value = nil
                        result.status = "Новая кодировка подтверждена повторным чтением"
                    } else {
                        guard result.channel == change.channel, result.value == change.old else {
                            throw KaiFailure("Снова прочитай канал")
                        }
                        _ = try KaiChannel.run(module: module, id: id, channel: change.channel, change: change,
                                               backup: { try save(details) }, send: send)
                        try check()
                        let back = try KaiChannel.run(module: module, id: id, channel: change.channel, send: send)
                        guard back == change.new else { throw KaiFailure("Контрольное чтение канала не совпало") }
                        result.value = back
                        result.status = "Значение подтверждено повторным чтением"
                    }
                case .fuel, .reset:
                    guard module == .engine, ["4","4A","4L","5"].contains(link.proto) else {
                        throw KaiFailure("Для коррекций 0045 требуется подключение по K-Line")
                    }
                    var previous: KaiFuel?
                    if case .reset(let preview) = action {
                        guard result.fuel == preview, !preview.zero else { throw KaiFailure("Снова прочитай коррекции") }
                        previous = preview
                    }
                    result.fuel = nil
                    try check()
                    let fuel = try KaiFuel.sample(id: id, previous: previous, backup: {
                        guard let original = previous else { throw KaiFailure("Нет исходных данных") }
                        let dtcs = original.faults.map { $0.rawWord + " " + hx($0.status) }.joined(separator: "\n")
                        try save(original.description + "\n" + dtcs)
                    }, send: send)
                    result.fuel = fuel
                    result.status = previous == nil ? "" : "Сброс подтверждён двумя замерами"
                    self.updateModule(module) {
                        $0.codes = fuel.faults
                        $0.dtcState = .ok
                        $0.dtcText = fuel.faults.isEmpty ? "Ошибок нет" : "Найдено ошибок \(fuel.faults.count)"
                    }
                }
            } catch ElmError.closed {
                throw ElmError.closed
            } catch {
                result.failed = true
                result.status = "\(error)"
                if sent {
                    result.status += ". Результат записи неизвестен. Перечитай блок."
                    result.fuel = nil
                    result.channel = nil
                    result.value = nil
                    self.invalidateSession()
                    self.updateModule(module) {
                        $0.dtcState = .idle
                        $0.codes = []
                    }
                }
            }
            if let backupURL {
                result.backup = backupURL
                result.backupFunction = action.function
            }
            let snapshot = result
            self.updateModule(module) {
                $0.tools = snapshot
                if action.function == .adaptation { $0.draft.edit = nil }
            }
        }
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

    private func batchAccess(_ module: DtcModule) -> ClearBatch.Access {
        guard activeModule == module, let link = workingLinks[module] else { return .unavailable }
        let directed: Bool
        switch link.proto {
        case "OBD": return .readOnly("OBD-II · только чтение")
        case "T20": directed = module.tp20.map { hx($0) == link.initAddress } ?? false
        case "T16": directed = module.tp16.map { hx($0) == link.initAddress } ?? false
        case "4", "4A", "4L", "5":
            let target = module.physical.map { "81\(hx($0))F1" }
            let correctHeader = link.header == target || (module == .engine && link.header == "8101F1")
            let correctInit = link.proto == "5" || module.slow.map { hx($0) == link.initAddress } == true
            directed = correctHeader && correctInit
        default: directed = false
        }
        return module.batchAccess(activeID, dedicatedRoute: directed)
    }

    func clearAllDtc(_ s: Settings) {
        guard elmState == .ok, !operationBusy, beginClearAll() else { return }
        setClearAll(.busy, "Подготовка к очистке…")
        job({ self.setClearAll(.fail, "Остановлено · \($0)") }) {
            defer { self.endClearAll() }
            guard let e = self.elm else { throw ElmError.closed }
            var report = ClearBatch()
            var passport: [Int] = []
            var route: Link?
            defer { self.invalidateSession() }
            do {
                try ClearBatch.run(
                    progress: { module, stage in
                        self.setClearAll(.busy, "\(report.rows.count + 1)/\(ClearBatch.modules.count) · \(module.title) · \(stage)…")
                    },
                    connect: { module in
                        guard try self.connectModuleOnWorker(module, e, s) else { return .unavailable }
                        passport = self.activeID
                        route = self.workingLinks[module]
                        return self.batchAccess(module)
                    },
                    read: { module, access in
                        if access != .writable {
                            return try self.readDtcOnWorker(e, module: module)
                        }
                        guard let codes = try self.readDtcSnapshotForClear(e, module: module, batch: true),
                              self.workingLinks[module] == route else { return nil }
                        self.updateModule(module) {
                            $0.dtcState = .ok
                            $0.codes = codes
                            $0.dtcText = codes.isEmpty ? "Ошибок нет" : "Найдено ошибок \(codes.count)"
                        }
                        return codes
                    },
                    erase: { module in
                        guard self.activeID == passport, self.workingLinks[module] == route,
                              self.batchAccess(module) == .writable else {
                            return (false, false, "Блок изменился. Удаление пропущено")
                        }
                        let response = try self.moduleRequestFinal(e, module, "14FF00", service: 0x14, timeout: 8)
                        return self.clearAckOutcome(response)
                    },
                    verify: { module, before, reply in
                        self.waitForPendingClearVerification(reply, module: module)
                        guard let after = try self.readDtcOnWorker(e, module: module),
                              self.activeModule == module, self.activeID == passport,
                              self.workingLinks[module] == route else { return nil }
                        self.applyClearVerification(module, before: before, remaining: after, outcome: reply)
                        return after
                    },
                    record: { module, result in
                        report.rows.append((module, result))
                        if case .failed(let reason) = result {
                            if self.activeModule == module { self.moduleDtcFail(module, reason) }
                            else { self.moduleConnectionFail(module, reason) }
                        }
                    }
                )
                self.setClearAll(report.successful ? .ok : .fail, report.summary)
            } catch ElmError.closed {
                self.setClearAll(.fail, "Остановлено · нет связи с ELM327\n\(report.summary)")
                throw ElmError.closed
            }
        }
    }

    private func readDtcSnapshotForClear(_ e: Elm, module: DtcModule, batch: Bool = false) throws -> [DtcEntry]? {
        let previous = activeID
        guard activeModule == module, workingLinks[module]?.proto != "OBD" else { return nil }
        guard (batch ? batchAccess(module) == .writable : module.permitsClear(previous)) else { return nil }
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
