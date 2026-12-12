import Foundation
@preconcurrency import Libbox

/// 场景在自己登记的 Wi-Fi 上怎么处理 VPN：自动（路由全部直连时断开）、断开或保持连接。
enum WiFiVPNMode: String, CaseIterable, Sendable {
    case auto
    case off
    case keep
}

/// 哪些 Wi-Fi 不需要 VPN。判断写在 Go（core/mobile.WiFiVPNPolicy），各端共用同一套规则：
/// 只有打开「自动」时才生效；一个 Wi-Fi 名称归第一个登记它的场景，与自动选场景一致。
struct WiFiVPNPolicy: Decodable, Equatable, Sendable {
    struct ScenarioDecision: Decodable, Equatable, Sendable {
        let id: String
        let mode: String
        /// 这个场景登记、且没有被前面场景占用的 Wi-Fi 名称。
        let wifi: [String]
        /// 场景用到的出口全部是直连。
        let directOnly: Bool
        /// 场景自身是否在这些 Wi-Fi 上待命，供扩展在地点匹配过期后判断。
        let standby: Bool
        /// 在这些 Wi-Fi 上系统让 VPN 保持断开。
        let vpnOff: Bool

        var vpnMode: WiFiVPNMode { WiFiVPNMode(rawValue: mode) ?? .auto }

        enum CodingKeys: String, CodingKey {
            case id, mode, wifi, standby
            case directOnly = "direct_only"
            case vpnOff = "vpn_off"
        }
    }

    var disconnectSSIDs: [String] = []
    var scenarios: [ScenarioDecision] = []

    static let empty = WiFiVPNPolicy()

    enum CodingKeys: String, CodingKey {
        case disconnectSSIDs = "disconnect_ssids"
        case scenarios
    }

    init(disconnectSSIDs: [String] = [], scenarios: [ScenarioDecision] = []) {
        self.disconnectSSIDs = disconnectSSIDs
        self.scenarios = scenarios
    }

    /// placeScenarioID：位置场景此刻选中的场景。自动选场景时它优先于 Wi-Fi，
    /// 这期间只有它自己的 Wi-Fi 会断开 VPN。
    static func make(
        profile: Profile,
        modes: [String: String],
        automatic: Bool,
        placeScenarioID: String? = nil
    ) -> WiFiVPNPolicy {
        guard let profileData = try? JSONEncoder().encode(profile),
              let modesData = try? JSONEncoder().encode(modes),
              let profileJSON = String(data: profileData, encoding: .utf8),
              let modesJSON = String(data: modesData, encoding: .utf8) else { return .empty }
        var error: NSError?
        let raw = LibboxWiFiVPNPolicy(profileJSON, modesJSON, automatic, placeScenarioID ?? "", &error)
        guard error == nil, let data = raw.data(using: .utf8),
              let policy = try? JSONDecoder().decode(WiFiVPNPolicy.self, from: data) else {
            appLog("WiFiVPNPolicy: evaluation failed \(error?.localizedDescription ?? "invalid result")")
            return .empty
        }
        return policy
    }

    func scenario(_ id: String) -> ScenarioDecision? {
        scenarios.first { $0.id == id }
    }

    /// 连着这个 Wi-Fi 时是哪个场景让 VPN 保持断开；不在名单上返回 nil。
    func vpnOffScenarioID(onWiFi ssid: String?) -> String? {
        guard let ssid, disconnectSSIDs.contains(ssid) else { return nil }
        return scenarios.first { $0.vpnOff && $0.wifi.contains(ssid) }?.id
    }
}

/// 各场景的 Wi-Fi VPN 设置。按场景 ID 存在本机，随 iCloud 偏好同步；只存不是「自动」的。
enum WiFiVPNModes {
    static let key = "xdial.wifi-vpn-modes"

    static func load(from defaults: UserDefaults = .standard) -> [String: String] {
        (defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
    }

    static func mode(for scenarioID: String, in defaults: UserDefaults = .standard) -> WiFiVPNMode {
        load(from: defaults)[scenarioID].flatMap(WiFiVPNMode.init(rawValue:)) ?? .auto
    }

    static func set(_ mode: WiFiVPNMode, for scenarioID: String, in defaults: UserDefaults = .standard) {
        var modes = load(from: defaults)
        modes[scenarioID] = mode == .auto ? nil : mode.rawValue
        defaults.set(modes, forKey: key)
    }

    /// 同步用的文本：键排序的 JSON，内容不变时文本也不变。
    static func cloudValue(from defaults: UserDefaults = .standard) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(load(from: defaults)),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    /// 应用同步来的设置。返回是否有变化。
    @discardableResult
    static func applyCloudValue(_ text: String, to defaults: UserDefaults = .standard) -> Bool {
        guard let data = text.data(using: .utf8),
              let modes = try? JSONDecoder().decode([String: String].self, from: data) else { return false }
        let stored = modes.filter { $0.value != WiFiVPNMode.auto.rawValue }
        guard stored != load(from: defaults) else { return false }
        defaults.set(stored, forKey: key)
        return true
    }
}
