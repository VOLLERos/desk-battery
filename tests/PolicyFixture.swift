import Foundation

private final class RecordingLease: RenewableHeatLease {
    let unavailableReason: String? = nil
    var active = false
    func hold() throws { active = true; emit(["event": "owned"]) }
    func renewIfDue() throws { emit(["event": "renew"]) }
    func releaseOwnedHold() throws {
        if active { emit(["event": "released"]); active = false }
    }
}
@main enum PolicyFixture {
    static func main() {
        guard getuid() != 0 else { exit(77) }
        exit(policyLoop(parent: getppid(), path: CommandLine.arguments[1], exclusive: { true },
                        sample: { (40, true, true) }, thermal: RecordingLease(), exitLease: RecordingLease(),
                        interval: .milliseconds(50)))
    }
}
