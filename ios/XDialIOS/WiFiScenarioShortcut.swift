import SwiftUI

extension AppState {
    /// 使用场景选择器相同的归属和排序；不再保存一份按 Wi-Fi 的例外。
    func scenarioForWiFi(_ ssid: String) -> Scenario? {
        let rules = ScenarioAutoPolicy.wifiRules(for: profile.scenarios)
        guard let pick = ScenarioAutoDecision.wifiPick(ssid: ssid, rules: rules) else { return nil }
        return profile.scenarios.first { $0.id == pick.scenarioID }
    }

    func suggestedHomeName() -> String {
        let base = tr("在家", "At Home")
        let names = Set(profile.scenarios.map(\.name))
        var name = base
        var suffix = 2
        while names.contains(name) {
            name = "\(base) \(suffix)"
            suffix += 1
        }
        return name
    }

    /// 未匹配的 Wi-Fi 可以在连接中登记。只追加场景，正在运行的快照及离开后的默认选择不变。
    /// 系统接管已开启时，由同一套按需规则完成断开，不模拟用户手动停止。
    func addDirectWiFiScenario(name: String, ssid: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !profile.scenarios.contains(where: { $0.name == name }) else {
            return tr("请输入未使用的场景名称。", "Enter an unused scenario name.")
        }
        guard dataUseNoticeAccepted, !isBusy, !isSwitchingScenarioInTunnel, !isTailscaleSetupActive,
              canMutateConfiguration || (isConnected && !hasPendingRuntimeChanges) else {
            return tr("请等当前连接操作完成后再试。", "Wait for the connection change to finish and try again.")
        }
        guard !ssid.isEmpty, ssid == ssid.trimmingCharacters(in: .whitespacesAndNewlines),
              !ssid.contains(","), !ssid.contains("，") else {
            // 场景编辑器以逗号分隔名称并去除首尾空白，不能把不同的网络误存为同一个。
            return tr("当前 Wi-Fi 名称包含逗号或首尾空白，无法准确登记。",
                      "This Wi-Fi name contains a comma or surrounding whitespace and cannot be saved exactly.")
        }
        guard scenarioForWiFi(ssid) == nil else {
            return tr("这个 Wi-Fi 已登记，请直接编辑对应场景。", "This Wi-Fi already belongs to a scenario. Edit that scenario instead.")
        }
        guard let direct = profile.lines.first(where: { $0.type == "direct" && $0.enabled && isUsableDefaultRouteLine($0) }) else {
            return tr("请先添加可用的直连线路。", "Add a usable Direct line first.")
        }
        let scenario = Scenario(id: UUID().uuidString, name: name, matchSSIDs: [ssid], defaultLineID: direct.id)
        profile.scenarios.append(scenario)
        guard save() else {
            return tr("未能保存场景，请检查配置后重试。", "Could not save the scenario. Check your configuration and try again.")
        }
        updateWiFiVPNPolicy()
        return nil
    }
}

/// 首页的 Wi-Fi 行只负责进入场景。已登记时直接编辑，未登记时确认名称后快速建立直连场景。
struct WiFiScenarioShortcut: View {
    @EnvironmentObject private var app: AppState
    let ssid: String
    @State private var destination: Destination?

    private struct Destination: Identifiable {
        let id = UUID()
        let ssid: String
        let scenarioID: String?
    }

    var body: some View {
        let owner = app.scenarioForWiFi(ssid)
        Button {
            destination = Destination(ssid: ssid, scenarioID: owner?.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "wifi")
                Text(verbatim: ssid)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(owner == nil ? app.tr("新建场景", "New Scenario") : app.tr("编辑场景", "Edit Scenario"))
                    .font(.subheadline.weight(.medium))
                    .layoutPriority(1)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
            }
            .foregroundStyle(XDialTheme.accent)
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home-wifi-scenario")
        .sheet(item: $destination) { target in
            NavigationStack {
                if let id = target.scenarioID {
                    ScenarioDetailView(scenarioID: id)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(app.tr("完成", "Done")) { destination = nil }
                            }
                        }
                } else {
                    NewWiFiScenario(ssid: target.ssid, name: app.suggestedHomeName())
                }
            }
            .xdialPageSheet()
        }
    }
}

private struct NewWiFiScenario: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let ssid: String
    @State var name: String
    @State private var saving = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                TextField(app.tr("场景名称", "Scenario name"), text: $name)
                    .accessibilityIdentifier("wifi-scenario-name")
                LabeledContent(app.tr("当前 Wi-Fi", "Current Wi-Fi")) {
                    Text(verbatim: ssid)
                }
                LabeledContent(app.tr("VPN 连接方式", "VPN Connection"), value: app.tr("自动判断", "Automatic"))
            } footer: {
                Text(app.tr(
                    "新场景全部直连，连上这个 Wi-Fi 时不连接 VPN，离开后按新网络选场景。其他地方的同名 Wi-Fi 也会匹配。",
                    "This new scenario routes everything directly without a VPN. The next network selects its own scenario. Wi-Fi networks with this name also match elsewhere."
                ))
            }
            if !app.systemOnDemandEnabled {
                Section {
                    Text(app.tr("请在设置中开启「换网络后自动连回」，让系统自动开关 VPN。",
                                "Enable Reconnect when the network changes in Settings for automatic VPN control."))
                }
            }
            if let problem {
                Section { Text(problem).foregroundStyle(XDialTheme.danger) }
            }
        }
        .xdialGroupedBackground()
        .navigationTitle(app.tr("新建场景", "New Scenario"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(app.tr("取消", "Cancel")) { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(app.tr("创建", "Create")) { saving = true }
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("wifi-scenario-create")
            }
        }
        .disabled(saving)
        .task(id: saving) {
            guard saving else { return }
            let current = await app.currentWiFiSSID()
            guard !Task.isCancelled else { return }
            saving = false
            guard current == ssid, ScenarioAutoPilot.isAutoEnabled else {
                problem = app.tr("当前网络或自动选择已改变，请返回首页重试。",
                                 "The network or automatic selection changed. Return to Home and try again.")
                return
            }
            problem = app.addDirectWiFiScenario(name: name, ssid: ssid)
            if problem == nil { dismiss() }
        }
    }
}
