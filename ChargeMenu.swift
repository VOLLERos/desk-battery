import AppKit

/// Only explicit menu clicks open Settings or request automation permission.
final class ChargeMenu: NSObject {
    let item = NSMenuItem(title: "系统充电上限", action: nil, keyEquivalent: "")
    private let menu = NSMenu()
    private let status = NSMenuItem(title: "尚未读取", action: nil, keyEquivalent: "")
    private let read = NSMenuItem(title: "读取当前上限", action: #selector(readLimit), keyEquivalent: "")
    private var values: [NSMenuItem] = []
    private(set) var busy = false
    var assistantRequest: ((Int?) -> Result<Reply, Error>?)?
    var stateChanged: ((Int?, String, Bool) -> Void)?

    override init() {
        super.init()
        menu.autoenablesItems = false
        status.isEnabled = false
        menu.addItem(status)
        read.target = self
        menu.addItem(read)
        menu.addItem(.separator())
        for percent in stride(from: 80, through: 100, by: 5) {
            let option = NSMenuItem(title: "\(percent)%", action: #selector(setLimit(_:)), keyEquivalent: "")
            option.target = self
            option.tag = percent
            menu.addItem(option)
            values.append(option)
        }
        item.submenu = menu
    }

    @objc private func readLimit() { performRequest(nil) }
    @objc private func setLimit(_ sender: NSMenuItem) { performRequest(sender.tag) }

    func performRequest(_ target: Int?) {
        guard !busy else { return }
        guard let url = Bundle.main.url(forResource: "charge-limit", withExtension: nil) else {
            showError("应用包缺少充电设置工具。")
            return
        }
        busy = true
        read.isEnabled = false
        for option in values { option.isEnabled = false }
        status.title = target == nil ? "正在读取系统设置…" : "正在核对系统设置…"
        item.title = status.title
        stateChanged?(nil, status.title, true)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = self?.assistantRequest?(target) ?? Self.request(url, target: target)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.busy = false
                self.read.isEnabled = true
                for option in self.values { option.isEnabled = true }
                switch result {
                case let .success(reply):
                    for option in self.values {
                        option.state = option.tag == reply.limitPercent ? .on : .off
                    }
                    self.item.title = "系统充电上限　\(reply.limitPercent)%"
                    let verb: String
                    switch reply.changed {
                    case true: verb = "已保存并重新读取"
                    case false: verb = "原设置已是"
                    case nil: verb = reply.source == "assistant" ? "助手上限" : "系统滑块读数"
                    }
                    self.status.title = "\(verb)　\(reply.limitPercent)%"
                    self.status.toolTip = nil
                    self.stateChanged?(reply.limitPercent, self.status.title, false)
                case let .failure(error):
                    self.showError(error.localizedDescription)
                }
            }
        }
    }

    private func showError(_ text: String) {
        for option in values { option.state = .off }
        item.title = "系统充电上限 · 需要检查"
        status.title = String(text.prefix(88))
        status.toolTip = text
        stateChanged?(nil, text, false)
    }

    struct Reply: Decodable {
        let limitPercent: Int
        let changed: Bool?
        var source: String?
    }

    private static let helperLock = NSLock()

    static func request(_ helper: URL, target: Int?, scheduled: Bool = false) -> Result<Reply, Error> {
        Result {
            guard helperLock.try() else {
                throw NSError(domain: "ChargeMenu", code: -2,
                              userInfo: [NSLocalizedDescriptionKey: "另一项充电设置操作正在进行。"])
            }
            defer { helperLock.unlock() }
            let process = Process()
            let output = Pipe()
            process.executableURL = helper
            process.arguments = target.map { [scheduled ? "scheduled-set" : "set", String($0)] } ?? ["get"]
            process.environment = ProcessInfo.processInfo.environment.merging(["DESK_BATTERY_HELPER_LABEL": ControlSocket.helperLabel]) { _, new in new }
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let text = String(decoding: data, as: UTF8.self)
                let message: String
                if text.contains("-1743") || text.contains("-25211") || text.contains("assistive access") || text.contains("辅助功能权限") {
                    message = "请在系统设置的「隐私与安全性」里检查自动化及辅助功能权限。"
                } else if let reason = text.range(of: "Error: ", options: .backwards) {
                    message = String(text[reason.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    message = text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                throw NSError(domain: "ChargeMenu", code: Int(process.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: message.isEmpty ? "无法核对系统设置。" : message])
            }
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard [80, 85, 90, 95, 100].contains(reply.limitPercent), target == nil || target == reply.limitPercent else {
                throw NSError(domain: "ChargeMenu", code: -1,
                              userInfo: [NSLocalizedDescriptionKey: "系统返回的上限与选择值不同。"])
            }
            return reply
        }
    }
}
