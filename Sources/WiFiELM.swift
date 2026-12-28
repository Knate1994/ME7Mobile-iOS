import Foundation
import Network

// A single request owns the socket until ELM's '>' prompt. A timeout ends
// the connection, so a late reply can never be taken for the next sensor.
@MainActor
final class WiFiELM {
    private var connection: NWConnection?
    private var pending: CheckedContinuation<String,Error>?
    private var deadline: Task<Void,Never>?
    private var input = Data()
    var onLoss: ((String) -> Void)?

    private func expire(seconds: UInt64, reason: String) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            if !Task.isCancelled { self?.fail(reason) }
        }
    }

    private func complete(_ result: Result<String,Error>) {
        deadline?.cancel()
        deadline = nil
        let old = pending
        pending = nil
        old?.resume(with: result)
    }

    private func fail(_ reason: String) {
        guard connection != nil else { return }
        let handler = onLoss
        close(reason)
        handler?(reason)
    }

    func close(_ reason: String = "Соединение закрыто") {
        onLoss = nil
        let previous = connection
        connection = nil
        previous?.stateUpdateHandler = nil
        previous?.cancel()
        input.removeAll()
        complete(.failure(Trouble(reason)))
    }

    func open(host: String, port: Int) async throws {
        guard let ip = IPv4Address(host), (1...65535).contains(port),
              let p = NWEndpoint.Port(rawValue: UInt16(port)) else { throw Trouble("Проверьте IPv4 и порт") }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls:nil, tcp:tcp)
        #if os(iOS)
        params.requiredInterfaceType = .wifi
        #else
        params.requiredInterfaceType = .loopback
        #endif
        let c = NWConnection(host: .ipv4(ip), port: p, using: params)
        connection = c
        let _: String = try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            expire(seconds: 12, reason: "ELM327 недоступен. Проверьте Wi-Fi, разрешение «Локальная сеть», IP и порт.")
            c.stateUpdateHandler = { [weak self, weak c] state in
                Task { @MainActor in
                    guard let self, let c, self.connection === c else { return }
                    switch state {
                    case .ready:
                        self.receive(c)
                        self.complete(.success(""))
                    case .failed(let e): self.fail("Сбой Wi-Fi · \(e.localizedDescription)")
                    case .cancelled: self.fail("Связь с адаптером прервана")
                    default: break
                    }
                }
            }
            c.start(queue:.main)
        }
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength:1, maximumLength:4096) { [weak self, weak c] data, _, finished, error in
            Task { @MainActor in
                guard let self, let c, self.connection === c else { return }
                if let data, self.pending != nil {
                    self.input.append(data)
                    if let end = self.input.firstIndex(of: 62) {
                        let text = String(decoding:self.input[..<end],as:UTF8.self)
                        self.input.removeAll()
                        self.complete(.success(text.trimmingCharacters(in:.whitespacesAndNewlines)))
                    } else if self.input.count > 32768 {
                        self.fail("Некорректный ответ ELM327")
                        return
                    }
                }
                if finished || error != nil { self.fail("Адаптер закрыл соединение") }
                else { self.receive(c) }
            }
        }
    }

    func command(_ text: String, wait: UInt64 = 4) async throws -> String {
        guard let c = connection, pending == nil else { throw Trouble("ELM327 недоступен") }
        input.removeAll()
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            expire(seconds:wait, reason:"ELM327 не завершил ответ на \(text). Подключитесь заново.")
            c.send(content:Data((text + "\r").utf8),completion:.contentProcessed { [weak self] err in
                if let err { Task { @MainActor in self?.fail(err.localizedDescription) } }
            })
        }
    }

    func prepare() async throws -> String {
        _ = try await command("ATZ",wait:6)
        let identity = try await command("ATI").components(separatedBy:.newlines)
            .first { !$0.isEmpty && $0.uppercased() != "ATI" && $0 != "?" } ?? "ELM327"
        for option in ["ATE0","ATL0","ATS1","ATH1","ATSP6","ATCAF1","ATCFC1","ATAT1","ATSH7E0"] {
            let raw = try await command(option)
            if !raw.uppercased().contains("OK") && ["ATH1","ATSP6","ATSH7E0"].contains(option) {
                throw Trouble("ELM327 не принял \(option). Проверьте поддержку CAN.")
            }
        }
        return String(identity.prefix(40))
    }

    func discover() async throws -> (ids: Set<Int>, target: String, note: String) {
        var address = "7E0"
        var raw = try await command("0100",wait:7)
        if (try? OBD.support(raw,base:0)) == nil {
            guard try await command("ATSH7DF").uppercased().contains("OK") else { throw Trouble("ЭБУ не ответил на 7E0") }
            address = "7DF"
            raw = try await command("0100",wait:7)
        }
        var ids = try OBD.support(raw,base:0)
        var note = ""
        for base in [0x20,0x40] {
            guard ids.contains(base) else { break }
            let answer = try await command("01"+hex(base))
            if let more = try? OBD.support(answer,base:base) { ids.formUnion(more) }
            else { note = "Не получена маска PID \(hex(base)). Список неполный."; break }
        }
        return (ids,address,note)
    }
}
