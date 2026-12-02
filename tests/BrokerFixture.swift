import Foundation

// Compiled only by check.sh. Both peers run as the current ordinary user.
@main enum BrokerFixture {
    static func main() throws {
        guard getuid() != 0 else { exit(77) }
        let base = CommandLine.arguments[1]
        try ControlBroker(base: base, conflictFree: { !FileManager.default.fileExists(atPath: base + "/conflict") }).serve(owner: getppid())
    }
}
