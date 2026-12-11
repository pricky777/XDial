import SwiftUI

struct OnDemandSettingsView: View {
    @EnvironmentObject private var app: AppState

    private var config: OnDemandConfiguration { app.onDemandConfiguration }
    private var rulesSectionDisabled: Bool { config.keepAlive }
    private var ruleControlsDisabled: Bool { config.keepAlive || !config.onDemandEnabled }

    var body: some View {
        Form {
            Section {
                Toggle(
                    app.tr("保持运行", "Keep Alive"),
                    isOn: binding(\.keepAlive)
                )
                .accessibilityIdentifier("on-demand-keep-alive")
            } footer: {
                Text(app.tr(
                    "使 XDial 持续运行，并在设备重启或换网络后恢复。启用后，基于网络条件的按需连接选项将不可用。",
                    "Keep XDial running continuously and restore it after a reboot or network change. When enabled, network-based on-demand rules are unavailable."
                ))
            }

            Section {
                Toggle(
                    app.tr("按需连接", "Connect On Demand"),
                    isOn: binding(\.onDemandEnabled)
                )
                .accessibilityIdentifier("on-demand-rules-enabled")

                Toggle(
                    app.tr("在 Wi-Fi 下启用", "Enable on Wi-Fi"),
                    isOn: binding(\.wifiEnabled)
                )
                .disabled(ruleControlsDisabled)
                .accessibilityIdentifier("on-demand-wifi-enabled")

                if config.wifiEnabled {
                    NavigationLink {
                        OnDemandSSIDListView(mode: .excluded)
                    } label: {
                        ssidRowLabel(
                            title: app.tr("排除的 SSID", "Excluded SSIDs"),
                            ssids: config.normalizedExcludedSSIDs
                        )
                    }
                    .disabled(ruleControlsDisabled)
                    .accessibilityIdentifier("on-demand-excluded-ssids")
                } else {
                    NavigationLink {
                        OnDemandSSIDListView(mode: .included)
                    } label: {
                        ssidRowLabel(
                            title: app.tr("仅在以下 SSID 下启用", "Included SSIDs"),
                            ssids: config.normalizedIncludedSSIDs
                        )
                    }
                    .disabled(ruleControlsDisabled)
                    .accessibilityIdentifier("on-demand-included-ssids")
                }

                Toggle(
                    app.tr("在蜂窝网络下启用", "Enable on Cellular"),
                    isOn: binding(\.cellularEnabled)
                )
                .disabled(ruleControlsDisabled)
                .accessibilityIdentifier("on-demand-cellular-enabled")
            } footer: {
                Text(rulesFooterText)
            }
            .disabled(rulesSectionDisabled)

            Section(app.tr("状态", "Status")) {
                LabeledContent(app.tr("系统接管", "System Status")) {
                    Text(statusText)
                        .foregroundStyle(statusColor)
                        .accessibilityIdentifier("on-demand-detail-status")
                }

                if config.usesNetworkRules
                    && config.isEffectiveOnDemandEnabled
                    && app.systemOnDemandState == .pending
                    && !app.hasActiveTunnel
                    && !app.isBusy
                    && app.canConnect {
                    Button {
                        app.armSystemOnDemandForStandbyIfPossible()
                    } label: {
                        Label(
                            app.tr("立即激活按需规则", "Activate On-Demand Rules Now"),
                            systemImage: "bolt.shield"
                        )
                    }
                    .accessibilityIdentifier("on-demand-activate-now")
                }
            }
        }
        .xdialGroupedBackground()
        .navigationTitle(app.tr("按需连接", "On-Demand"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func binding<T>(_ keyPath: WritableKeyPath<OnDemandConfiguration, T>) -> Binding<T> {
        Binding(
            get: { app.onDemandConfiguration[keyPath: keyPath] },
            set: { value in
                var updated = app.onDemandConfiguration
                updated[keyPath: keyPath] = value
                app.onDemandConfiguration = updated
            }
        )
    }

    private func ssidRowLabel(title: String, ssids: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .foregroundStyle(ruleControlsDisabled ? XDialTheme.inkTertiary : XDialTheme.ink)
            Text(ssids.isEmpty ? app.tr("无", "None") : ssids.joined(separator: ", "))
                .font(.subheadline)
                .foregroundStyle(XDialTheme.inkSecondary)
                .lineLimit(2)
        }
        .padding(.vertical, 2)
    }

    private var rulesFooterText: String {
        if config.usesNetworkRules && !config.isEffectiveOnDemandEnabled {
            return app.tr(
                "当前未开启 Wi-Fi、指定 SSID 或蜂窝网络中的任一项，系统按需连接不会生效。",
                "Enable Wi-Fi, specific SSIDs, or Cellular to activate system on-demand rules."
            )
        }
        if config.wifiEnabled {
            return app.tr(
                """
                当上述任一网络条件匹配时，允许 XDial 自动开启；切到不匹配的网络时自动关闭。

                设备使用 Wi-Fi 时启用 XDial。

                避免 XDial 在「排除的 SSID」列出的 Wi-Fi 网络下开启。请将每个网络名称 (SSID) 分别添加为一项。

                设备使用蜂窝数据时启用 XDial。
                """,
                """
                Automatically turns XDial on when any enabled network condition matches, and turns it off when switching to a non-matching network.

                Enables XDial on Wi-Fi networks.

                Prevents XDial from connecting on Wi-Fi networks listed in Excluded SSIDs. Add each network name (SSID) as a separate item.

                Enables XDial on cellular data.
                """
            )
        }
        return app.tr(
            """
            当上述任一网络条件匹配时，允许 XDial 自动开启；切到不匹配的网络时自动关闭。

            关闭「在 Wi-Fi 下启用」后，连上 Wi-Fi 时将自动关闭 XDial；如需在特定 Wi-Fi 下例外开启，可将其添加到「仅在以下 SSID 下启用」。

            设备使用蜂窝数据时按上述开关自动开启或关闭 XDial。
            """,
            """
            Automatically turns XDial on when any enabled network condition matches, and turns it off when switching to a non-matching network.

            With Wi-Fi disabled, XDial turns off on Wi-Fi networks unless the network is listed under Included SSIDs.

            Turns XDial on or off automatically on cellular data according to the Cellular toggle.
            """
        )
    }

    private var statusText: String {
        switch app.systemOnDemandState {
        case .disabled:
            return app.tr("未启用", "Disabled")
        case .pending:
            return app.tr("等待系统接管", "Waiting for system takeover")
        case .active:
            return app.tr("系统已启用", "Enabled by system")
        case .failed(let message):
            return systemOnDemandFailureText(message, isChinese: app.language == .zh)
        }
    }

    private var statusColor: Color {
        switch app.systemOnDemandState {
        case .active: return XDialTheme.success
        case .failed: return XDialTheme.danger
        case .pending, .disabled: return XDialTheme.inkSecondary
        }
    }

    static func summary(for config: OnDemandConfiguration, isChinese: Bool) -> String {
        if config.keepAlive {
            return isChinese ? "保持运行" : "Keep Alive"
        }
        guard config.onDemandEnabled else {
            return isChinese ? "关闭" : "Off"
        }
        guard config.isEffectiveOnDemandEnabled else {
            return isChinese ? "未选条件" : "No rules"
        }
        var parts: [String] = []
        if config.wifiEnabled {
            let excludedCount = config.normalizedExcludedSSIDs.count
            if excludedCount > 0 {
                parts.append(isChinese ? "Wi-Fi（排除 \(excludedCount) 个）" : "Wi-Fi (-\(excludedCount))")
            } else {
                parts.append("Wi-Fi")
            }
        } else {
            let includedCount = config.normalizedIncludedSSIDs.count
            if includedCount > 0 {
                parts.append(isChinese ? "指定 Wi-Fi（\(includedCount) 个）" : "Wi-Fi (\(includedCount))")
            }
        }
        if config.cellularEnabled {
            parts.append(isChinese ? "蜂窝" : "Cellular")
        }
        return parts.joined(separator: " · ")
    }
}

struct OnDemandSSIDListView: View {
    enum Mode {
        case excluded
        case included
    }

    @EnvironmentObject private var app: AppState
    let mode: Mode

    @State private var input = ""
    @State private var currentSSID: String?

    private var ssids: [String] {
        switch mode {
        case .excluded: app.onDemandConfiguration.normalizedExcludedSSIDs
        case .included: app.onDemandConfiguration.normalizedIncludedSSIDs
        }
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    TextField(
                        app.tr("输入 Wi-Fi 名称 (SSID)", "Enter Wi-Fi name (SSID)"),
                        text: $input
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(addInput)
                    .accessibilityIdentifier("on-demand-ssid-input")

                    Button(app.tr("添加", "Add")) {
                        addInput()
                    }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("on-demand-ssid-add")
                }

                if let ssid = currentSSID, !ssid.isEmpty, !ssids.contains(ssid) {
                    Button {
                        addSSID(ssid)
                    } label: {
                        Label(
                            app.tr("添加当前 Wi-Fi：\(ssid)", "Add current Wi-Fi: \(ssid)"),
                            systemImage: "wifi.circle"
                        )
                    }
                    .accessibilityIdentifier("on-demand-ssid-add-current")
                }
            } footer: {
                Text(footerText)
            }

            Section(app.tr("已添加的 Wi-Fi", "Saved SSIDs")) {
                if ssids.isEmpty {
                    Text(app.tr("暂无", "None"))
                        .foregroundStyle(XDialTheme.inkSecondary)
                } else {
                    ForEach(ssids, id: \.self) { ssid in
                        Text(ssid)
                            .foregroundStyle(XDialTheme.ink)
                    }
                    .onDelete(perform: removeSSIDs)
                }
            }
        }
        .xdialGroupedBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            currentSSID = await NetworkProbe.currentSSID()?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private var title: String {
        switch mode {
        case .excluded: app.tr("排除的 SSID", "Excluded SSIDs")
        case .included: app.tr("仅在以下 SSID 下启用", "Included SSIDs")
        }
    }

    private var footerText: String {
        switch mode {
        case .excluded:
            return app.tr(
                "连上这些 Wi-Fi 时自动关闭 XDial，离开后自动恢复。请将每个 SSID 分别添加为一项，区分大小写。",
                "XDial automatically disconnects on these Wi-Fi networks and reconnects when you leave. Add each SSID separately; matching is case-sensitive."
            )
        case .included:
            return app.tr(
                "仅在连上这些 Wi-Fi 时自动开启 XDial，其他 Wi-Fi 下自动关闭。请将每个 SSID 分别添加为一项，区分大小写。",
                "XDial automatically connects only on these Wi-Fi networks and disconnects on all other Wi-Fi networks. Add each SSID separately; matching is case-sensitive."
            )
        }
    }

    private func addInput() {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        addSSID(trimmed)
        input = ""
    }

    private func addSSID(_ ssid: String) {
        var updated = app.onDemandConfiguration
        switch mode {
        case .excluded:
            updated.excludedSSIDs = OnDemandConfiguration.normalizeSSIDs(updated.excludedSSIDs + [ssid])
        case .included:
            updated.includedSSIDs = OnDemandConfiguration.normalizeSSIDs(updated.includedSSIDs + [ssid])
        }
        app.onDemandConfiguration = updated
    }

    private func removeSSIDs(at offsets: IndexSet) {
        var list = ssids
        list.remove(atOffsets: offsets)
        var updated = app.onDemandConfiguration
        switch mode {
        case .excluded:
            updated.excludedSSIDs = list
        case .included:
            updated.includedSSIDs = list
        }
        app.onDemandConfiguration = updated
    }
}
