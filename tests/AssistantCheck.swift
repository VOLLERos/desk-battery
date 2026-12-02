import AppKit

@main
enum AssistantCheck {
    static func main() throws {
        guard getuid() != 0 else { exit(77) }
        var competitor = false
        let client = AssistantClient(socket:CommandLine.arguments[1], competing:{ competitor }, serverUID: getuid())
        if CommandLine.arguments.count > 2 {
            let args = Array(CommandLine.arguments.dropFirst(2))
            do {
                let payload = try client.send(args[0], args[1], args.count > 2 ? args[2] : nil)
                print(String(decoding: payload, as: UTF8.self))
            } catch {
                print(error.localizedDescription)
                exit(1)
            }
            return
        }
        let state = try client.state()
        precondition(state.0.chargeControlMode == "legacy" && state.1.limit == 80)
        for action: AssistantAction in [.limit(85),.full,.cancelFull,.discharge,.restoreAdapter,
            .calibrate,.cancelCalibration,.led(true),.led(false),.sleep(true),.sleep(false),.delta(5)] {
            _ = try client.apply(action)
        }
        competitor = true
        do { _ = try client.apply(.full); preconditionFailure() } catch { precondition(error.localizedDescription.contains("AlDente")) }
        competitor = false
        do { _ = try client.apply(.limit(1)); preconditionFailure() } catch { precondition(error.localizedDescription.contains("不支持")) }
        do { _ = try client.apply(.limit(90)); preconditionFailure() } catch { precondition(error.localizedDescription.contains("不一致")) }
        do { _ = try client.apply(.limit(95)); preconditionFailure() } catch { precondition(error.localizedDescription.contains("模拟拒绝")) }
        let native = AssistantCapabilities(chargingControl:true,adapterControl:false,magSafeLED:false,calibration:false,sleepHooks:false,
                                           chargeControlMode:"native",supportedLimits:[80,85,90,95])
        for action: AssistantAction in [.limit(75),.discharge,.calibrate,.sleep(true),.led(true),.delta(5)] {
            precondition(!action.supported(native, config:state.1))
        }
        precondition(AssistantAction.full.supported(native, config:state.1))
        precondition(DischargeDecision.next(automatic:true,percent:85,external:true,limit:80,owned:nil,current:nil,topping:false) == .start)
        precondition(DischargeDecision.next(automatic:false,percent:80,external:false,limit:80,owned:"mine",current:"mine",topping:false) == .restore)
        precondition(DischargeDecision.next(automatic:true,percent:80,external:false,limit:80,owned:"mine",current:"other",topping:false) == .wait)
        precondition(DischargeDecision.next(automatic:true,percent:85,external:true,limit:80,owned:nil,current:nil,topping:true) == .wait)
        print("通过：本地测试 socket 的动作与取消、配置读回、并行控制器/不支持/错误回读/拒绝时停止、放电恢复边界。")
    }
}
