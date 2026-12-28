import Foundation

func check<T: Equatable>(_ got: T, _ expected: T, line: Int = #line) {
    precondition(got == expected, "Line \(line): \(got) != \(expected)")
}
let rpm = try OBD.data("010C\r7E9 04 41 0C FF FF 00 00 00\r7E8 04 41 0C 1A F8 00 00 00", pid: 12)
check(Sensor.rpm.value(rpm), 1726)
check(Sensor.map.value([198]), 198)
check(Sensor.rail.value([3,232]),100)
check(Sensor.timing.value([100]),-14)
check(Sensor.lambda.value([0x80,0,0,0]),1)
check(Sensor.target.value([0x80]),nil)
check(Sensor.air.value([0]),-40)
check(Sensor.maf.formatted(21.3),"21.30")
check(Sensor.longTrim.value([112]),-12.5)
check(Sensor.volts.value([0x36,0xB0]),14)
check(try OBD.support("7E806410080100001", base:0),Set([1,12,32]))
check(try OBD.support("7E8 06 41 20 20 00 20 00", base:32),Set([35,51]))
check(try OBD.faults("7E8 02 43 00 00 00 00 00 00", mode:.stored),[])
check(try OBD.faults("7E8 06 47 02 03 01 C1 23", mode:.pending),["P0301","U0123"])
check(try OBD.faults("7E8 10 0A 43 04 01 71 02 99\r7E8 21 03 00 04 20 00 00 00", mode:.stored),
      ["P0171","P0299","P0300","P0420"])
check(try OBD.faults("7E8 03 7F 0A 78\n7E8 04 4A 01 03 04", mode:.permanent),["P0304"])
for text in ["NO DATA","CAN ERROR","7E8 02 47 00","7E9 02 43 00","7E8 03 7F 03 11",
             "7E8 10 0A 43 04 01 71 02 99","7E8 04 43 02 03 00","7E8 06 43 00 02 99 00 00",
             "7E8 10 0A 43 04 01 71 02 99\n7E8 22 00 00 00 00"] {
    precondition(FaultReport(.stored,raw:text).problem != nil, text)
}
print("OBD: sensor units, masks, ECU filtering, DTC counts, errors and ISO-TP passed")
