import AppIntents
@preconcurrency import NetworkExtension
import SwiftUI
import WidgetKit

/// 控制中心 / 锁屏 / 操作按钮上的连接开关。
///
/// 本扩展只负责展示：状态读系统 VPN 连接，读不到时退回主 App 发布的快照；
/// 开关动作 SetXDialConnectionIntent 在主 App 进程执行。
struct ConnectionControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(
            kind: XDialWidgetSnapshot.connectionControlKind,
            provider: Provider()
        ) { value in
            ControlWidgetToggle(
                "XDial",
                isOn: value.isOn,
                action: SetXDialConnectionIntent()
            ) { isOn in
                Label(isOn ? (value.autoConnectArmed ? "自动连接" : "已连接") : "未连接", systemImage: "power")
            }
            .tint(.green)
        }
        .displayName("XDial 连接")
        .description("连接或断开 XDial。")
    }
}

extension ConnectionControl {
    /// 开关的状态。系统接管开着、隧道没在运行（在不需要 VPN 的 Wi-Fi 上待命，或等网络恢复）时
    /// 连接意图还在：显示为开，再点一下就是取消接管。
    struct ToggleState: Sendable {
        var isOn: Bool
        var autoConnectArmed = false
    }

    struct Provider: ControlValueProvider {
        var previewValue: ToggleState { ToggleState(isOn: false) }

        func currentValue() async throws -> ToggleState {
            if let systemValue = await Self.systemTunnelValue() {
                return systemValue
            }
            let snapshot = XDialWidgetSnapshot.load()
            return ToggleState(
                isOn: snapshot?.isConnectionActive ?? false,
                autoConnectArmed: snapshot?.autoConnectArmed == true
            )
        }

        private static func systemTunnelValue() async -> ToggleState? {
            guard let managers = try? await NETunnelProviderManager.loadAllFromPreferences() else {
                return nil
            }
            guard let manager = managers.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?
                    .providerBundleIdentifier == XDialWidgetSnapshot.tunnelBundleIdentifier
            }) else {
                return ToggleState(isOn: false)
            }
            switch manager.connection.status {
            case .connected, .connecting, .reasserting:
                return ToggleState(isOn: true)
            default:
                // 用户断开时先停掉系统接管再断开，所以这里开着就是还要自动连接。
                return ToggleState(isOn: manager.isOnDemandEnabled, autoConnectArmed: manager.isOnDemandEnabled)
            }
        }
    }
}
