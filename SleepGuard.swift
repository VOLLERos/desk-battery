import Foundation
import IOKit.pwr_mgt

final class SleepGuard {
    private var assertion: IOPMAssertionID?
    func reconcile(enabled: Bool, sleeping: Bool, plugged: Bool?, percent: Int?, target: Int) {
        update(enabled && !sleeping && plugged == true && (percent.map { $0 < target } ?? false))
    }
    var active: Bool { assertion != nil }
    func update(_ needed: Bool) {
        if needed && assertion == nil {
            var id: IOPMAssertionID = 0
            let error = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn), "电池管家：接电且电量低于目标" as CFString, &id)
            if error == kIOReturnSuccess { assertion = id }
        } else if !needed, let id = assertion {
            IOPMAssertionRelease(id)
            assertion = nil
        }
    }
    deinit { update(false) }
}
