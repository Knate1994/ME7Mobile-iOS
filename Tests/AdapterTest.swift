import Foundation

@main
struct AdapterTest {
    @MainActor static func wait(_ session: Session, until: () -> Bool) async throws {
        for _ in 0..<600 {
            if until() { return }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        throw Trouble("Timeout: " + session.state)
    }

    @MainActor static func main() async throws {
        let session = Session()
        session.connect(host:"127.0.0.1",port:CommandLine.arguments[1])
        try await wait(session) { session.online && session.latest[.rpm] == 1726 }
        precondition(session.address == "7DF")
        precondition(session.available == [.rpm,.speed,.coolant,.rail,.volts])
        precondition(session.latest[.speed] == nil && session.latest[.coolant] == 90)
        session.startLog()
        try await wait(session) { session.samples >= 3 }
        session.finish()
        let csv = try String(contentsOf:session.logs[0],encoding:.utf8)
        let rows = csv.split(separator:"\n")
        precondition(rows.count == session.samples + 1)
        precondition(rows[0] == "utc,elapsed_s,rpm,speed_kmh,coolant_C")
        precondition(rows[1].hasSuffix(",1726.000000,,90.000000"))
        session.scan()
        try await wait(session) { session.reportTime != nil }
        precondition(session.lamp == true && session.reports.count == 3)
        precondition(session.reports[0].codes == ["P0171","P0299","P0300","P0420"])
        precondition(session.reports[1].codes.isEmpty && session.reports[1].problem == nil)
        precondition(session.reports[2].problem != nil)
        session.choose(.speed)
        session.choose(.rail)
        session.startLog()
        try await wait(session) { !session.online }
        precondition(!session.recording && session.logs.count == 2)
        let last = try String(contentsOf:session.logs[0],encoding:.utf8)
        precondition(last.contains("rpm,coolant_C,rail_gauge_bar") && last.contains("100.000000"))
        print("PASS TCP loopback, split replies, sensor support, CSV, faults, socket loss")
    }
}
