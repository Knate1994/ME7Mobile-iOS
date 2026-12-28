import Foundation
import Combine
#if os(iOS)
import UIKit
#endif

@MainActor
final class Session: ObservableObject {
    @Published var online = false
    @Published var connecting = false
    @Published var adapter = ""
    @Published var state = "Подключитесь к сети Wi-Fi адаптера"
    @Published var address = ""
    @Published var available: [Sensor] = []
    @Published var chosen = Sensor.basic
    @Published var latest: [Sensor:Double] = [:]
    @Published var history: [Double] = []
    @Published var reports: [FaultReport] = []
    @Published var reading = false
    @Published var requested = false
    @Published var recording = false
    @Published var samples = 0
    @Published var logs: [URL] = []
    @Published var period: Double = 0
    @Published var logText = ""
    @Published var missing = ""
    @Published var reportTime: Date?
    @Published var lamp: Bool?
    private var channel: WiFiELM?
    private var file: FileHandle?
    private var began = 0.0
    #if os(iOS)
    private let folder = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
    #else
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    #endif
    private let utc = ISO8601DateFormatter()
    private var known = Set<Int>()
    var active: [Sensor] { available.filter { chosen.contains($0) } }
    var busy: Bool { reading || requested }

    init() {
        #if os(macOS)
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        #endif
        utc.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        refresh()
    }

    private func refresh() {
        let saved = (try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? []
        logs = saved.filter { $0.lastPathComponent.hasPrefix("MED9_") && $0.pathExtension == "csv" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func choose(_ s: Sensor) {
        guard !recording else { return }
        if chosen.contains(s) { chosen.remove(s) } else { chosen.insert(s) }
        latest.removeAll()
        history.removeAll()
        missing = ""
        period = 0
        UserDefaults.standard.set(chosen.map(\.rawValue),forKey:"selectedPIDs")
    }

    func connect(host: String, port: String) {
        guard channel == nil else { return }
        let elm = WiFiELM()
        channel = elm
        connecting = true
        reports = []
        reportTime = nil
        lamp = nil
        state = "Соединение с адаптером…"
        elm.onLoss = { [weak self,weak elm] text in
            guard let self, self.channel === elm else { return }
            self.disconnect(text)
        }
        Task {
            do {
                try await elm.open(host:host.trimmingCharacters(in:.whitespacesAndNewlines),port:Int(port) ?? 0)
                guard channel === elm else { return }
                let identity = try await elm.prepare()
                guard channel === elm else { return }
                adapter = identity
                state = "Поиск двигателя · CAN 500 кбит/с…"
                let scan = try await elm.discover()
                guard channel === elm else { return }
                known = scan.ids
                available = Sensor.allCases.filter { known.contains($0.id) }
                if let saved = UserDefaults.standard.array(forKey:"selectedPIDs") as? [Int] {
                    chosen = Set(saved.compactMap(Sensor.init(rawValue:)))
                } else { chosen = Sensor.basic }
                if active.isEmpty { chosen = Set(available.prefix(5)) }
                address = scan.target
                connecting = false
                online = true
                state = scan.note.isEmpty ? "Двигатель на связи · доступно каналов \(available.count)" : scan.note
                #if os(iOS)
                UIApplication.shared.isIdleTimerDisabled = true
                #endif
                while channel === elm {
                    if requested {
                        try await readFaults(elm)
                        continue
                    }
                    let list = active
                    if list.isEmpty {
                        try await Task.sleep(nanoseconds:200_000_000)
                        continue
                    }
                    let start = ProcessInfo.processInfo.systemUptime
                    var frame = [Sensor:Double]()
                    for sensor in list {
                        if requested || active != list { break }
                        let raw = try await elm.command("01" + hex(sensor.id))
                        guard channel === elm else { return }
                        if let bytes = try? OBD.data(raw,pid:sensor.id), let value = sensor.value(bytes) {
                            frame[sensor] = value
                        }
                    }
                    guard channel === elm, !requested, active == list else { continue }
                    let end = ProcessInfo.processInfo.systemUptime
                    period = end - start
                    latest = frame
                    let absent = list.filter {frame[$0] == nil}
                    missing = absent.isEmpty ? "" : "Нет ответа · " + absent.map { $0.meta.name }.joined(separator:", ")
                    if let rpm = frame[.rpm] {
                        history = Array((history + [rpm]).suffix(60))
                    } else {history = []}
                    if recording && start >= began {
                        do { try append(frame, columns:list, time:end) }
                        catch { finish(); logText = "Ошибка записи · " + error.localizedDescription }
                    }
                    if frame.isEmpty { try await Task.sleep(nanoseconds:400_000_000) }
                }
            } catch {
                if channel === elm {
                    let prefix = !adapter.isEmpty && !online ? "ELM327 ответил. " : ""
                    disconnect(prefix + error.localizedDescription)
                }
            }
        }
    }

    func disconnect(_ reason: String = "Соединение закрыто") {
        if recording { finish() }
        let elm = channel
        channel = nil
        elm?.close()
        connecting = false
        online = false
        adapter = ""
        address = ""
        available = []
        latest = [:]
        history = []
        reading = false
        requested = false
        missing = ""
        period = 0
        state = reason
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = false
        #endif
    }

    func scan() {
        guard online && !recording && !busy else { return }
        reports = []
        lamp = nil
        reportTime = nil
        requested = true
    }

    private func readFaults(_ elm: WiFiELM) async throws {
        requested = false
        reading = true
        if known.contains(1) {
            let raw = try await elm.command("0101")
            guard channel === elm else {return}
            if let b = try? OBD.data(raw,pid:1), let a = b.first { lamp = (a & 0x80) != 0 }
        }
        for mode in FaultMode.allCases {
            let raw = try await elm.command(hex(mode.id),wait:6)
            guard channel === elm else {return}
            reports.append(FaultReport(mode,raw:raw))
        }
        reportTime = Date()
        reading = false
    }

    func startLog() {
        guard online, !recording, !busy, !active.isEmpty else {return}
        let stamp = utc.string(from:Date()).replacingOccurrences(of:":",with:"-")
        let path = folder.appendingPathComponent("MED9_\(stamp).csv")
        do {
            let header = "utc,elapsed_s," + active.map { $0.meta.key }.joined(separator:",") + "\n"
            try Data(header.utf8).write(to:path,options:.withoutOverwriting)
            let handle = try FileHandle(forWritingTo:path)
            try handle.seekToEnd()
            file = handle
            began = ProcessInfo.processInfo.systemUptime
            samples = 0
            logText = ""
            recording = true
        } catch { logText = "Не удалось создать CSV · " + error.localizedDescription }
    }

    private func append(_ values:[Sensor:Double], columns:[Sensor], time:Double) throws {
        guard let f = file else { throw Trouble("Файл журнала закрыт") }
        let cells = columns.map { s -> String in
            guard let value = values[s] else { return "" }
            return String(format:"%.6f",locale:Locale(identifier:"en_US_POSIX"),value)
        }
        let elapsed = String(format:"%.3f",locale:Locale(identifier:"en_US_POSIX"),time-began)
        let line = utc.string(from:Date()) + "," + elapsed + "," + cells.joined(separator:",") + "\n"
        try f.write(contentsOf:Data(line.utf8))
        samples += 1
    }

    func finish() {
        guard let f = file else {return}
        file = nil
        recording = false
        do {
            try f.synchronize()
            try f.close()
            logText = samples == 0 ? "CSV закрыт без измерений" : "CSV сохранён · строк \(samples)"
        } catch {
            try? f.close()
            logText = "Проверьте файл · " + error.localizedDescription
        }
        refresh()
    }
}
