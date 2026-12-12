import Foundation

/// 主 App 发布给控制中心和快捷指令参数查询的只读快照。
///
/// Profile 仍只由主 App 持有；扩展进程只读这里的场景名和展示用连接状态，
/// 实际连接、断开和场景切换都回到主 App 的 AppState 事务里执行。
struct XDialWidgetSnapshot: Codable, Equatable, Sendable {
    struct ScenarioItem: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let name: String
    }

    static let appGroupIdentifier = XDialIdentity.appGroup
    static let tunnelBundleIdentifier = XDialIdentity.tunnelBundleIdentifier
    static let connectionControlKind = "com.xd.xdial.ios.connection-toggle"
    private static let defaultsKey = "xdial.widget-snapshot.v1"

    var scenarios: [ScenarioItem]
    var activeScenarioID: String
    /// 与 TunnelEngine.status 相同的取值（connected / connecting / disconnected …）。
    var status: String
    /// 系统接管开着、隧道没在运行（在不需要 VPN 的 Wi-Fi 上待命，或等网络恢复）：
    /// 连接意图还在，开关显示为开。旧版快照没有这一项。
    var autoConnectArmed: Bool? = nil

    var isConnectionActive: Bool {
        ["connected", "connecting", "checking", "action-required", "reconnecting"].contains(status)
            || autoConnectArmed == true
    }

    var activeScenarioName: String? {
        scenarios.first { $0.id == activeScenarioID }?.name
    }

    static func load() -> XDialWidgetSnapshot? {
        guard let data = UserDefaults(suiteName: appGroupIdentifier)?.data(forKey: defaultsKey) else {
            return nil
        }
        return try? JSONDecoder().decode(XDialWidgetSnapshot.self, from: data)
    }

    func save() {
        guard let defaults = UserDefaults(suiteName: Self.appGroupIdentifier),
              let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
