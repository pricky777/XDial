import SwiftUI

/// 主视图：连接状态 + 当前场景 + 连接/断开按钮 + 进入场景选择/凭据/设置的导航入口。
///
/// 完全数据驱动：只读 AppState 暴露的派生属性（statusText / isConnected / isBusy /
/// canConnect / activeScenario），不硬编码任何具体连接结果。
struct ConnectionView: View {
    @EnvironmentObject private var app: AppState

    /// 焦点锚点：已配置可连接时默认落在主操作按钮；尚未配置时落在「凭据」避免把初始焦点放到禁用按钮上。
    private enum Field: Hashable {
        case primaryAction
        case scenarios
        case credentials
        case settings
    }
    @FocusState private var focus: Field?

    var body: some View {
        VStack(spacing: 48) {
            statusHero

            primaryButton

            navRow
        }
        .padding(80)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("XDial")
        .onAppear { focus = primaryDisabled ? .credentials : .primaryAction }
        .onChange(of: app.canConnect) { _, canConnect in
            if canConnect, focus == nil || focus == .credentials {
                focus = .primaryAction
            }
        }
    }

    // MARK: - 状态展示

    private var statusHero: some View {
        VStack(spacing: 20) {
            Image(systemName: statusIcon)
                .font(.system(size: 96, weight: .medium))
                .foregroundStyle(statusColor)
                .symbolEffect(.pulse, isActive: app.isBusy)

            Text(app.statusText)
                .font(.title)
                .foregroundStyle(.primary)

            if let loginFailure {
                Text(loginFailure.advice(tr: app.tr))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 960)
            }

            Text(scenarioSubtitle)
                .font(.title3)
                .foregroundStyle(.secondary)

            TVCloudSyncBanner(sync: app.cloudSync)
        }
    }

    private var loginFailure: AnyConnectLoginFailure? {
        guard !app.isConnected, !app.isBusy, !app.waitingForNetwork,
              let error = app.engine.lastError else { return nil }
        return AnyConnectLoginFailure(message: error)
    }

    private var statusIcon: String {
        if app.isConnected { return "checkmark.shield.fill" }
        if app.isBusy { return "arrow.triangle.2.circlepath" }
        return "shield.slash"
    }

    private var statusColor: Color {
        if app.isConnected { return .green }
        if app.isBusy { return .yellow }
        return .secondary
    }

    private var scenarioSubtitle: String {
        if let c = app.activeScenario {
            return app.tr("当前场景：", "Scenario: ") + c.name
        }
        return app.tr("未选择场景", "No scenario selected")
    }

    // MARK: - 主操作按钮（连接 / 断开）

    private var primaryButton: some View {
        Button(action: primaryAction) {
            HStack(spacing: 16) {
                Image(systemName: (app.isConnected || app.waitingForNetwork) ? "stop.fill" : "play.fill")
                Text(primaryLabel)
                    .fontWeight(.semibold)
            }
            .frame(minWidth: 360)
            .padding(.vertical, 8)
        }
        .focused($focus, equals: .primaryAction)
        .disabled(primaryDisabled)
    }

    private var primaryLabel: String {
        if app.waitingForNetwork { return app.tr("取消连接", "Cancel Connection") }
        if app.isConnected { return app.tr("断开", "Disconnect") }
        if app.isBusy { return app.tr("请稍候…", "Please wait…") }
        return app.tr("连接", "Connect")
    }

    private var primaryDisabled: Bool {
        if app.waitingForNetwork { return false }
        if app.isBusy { return true }
        // 已连接时始终允许断开；未连接时按 canConnect 判定
        return app.isConnected ? false : !app.canConnect
    }

    private func primaryAction() {
        if app.isConnected || app.waitingForNetwork || app.onDemandStandby {
            app.disconnect()
        } else {
            app.connect()
        }
    }

    // MARK: - 导航入口

    private var navRow: some View {
        HStack(spacing: 32) {
            NavigationLink(value: Route.scenarios) {
                navTile(
                    icon: "square.grid.2x2.fill",
                    title: app.tr("选择场景", "Scenarios")
                )
            }
            .focused($focus, equals: .scenarios)
            NavigationLink(value: Route.credentials) {
                navTile(icon: "key.fill", title: app.tr("凭据", "Credentials"))
            }
            .focused($focus, equals: .credentials)
            NavigationLink(value: Route.settings) {
                navTile(icon: "gearshape.fill", title: app.tr("设置", "Settings"))
            }
            .focused($focus, equals: .settings)
        }
    }

    private func navTile(icon: String, title: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 40))
            Text(title)
                .font(.headline)
        }
        .frame(width: 220, height: 140)
    }
}

/// 未完成配置时在主屏提示 iCloud 同步进度或阻塞原因，避免新装 Apple TV 用户在首页不知所措。
private struct TVCloudSyncBanner: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var sync: ConfigurationSync

    var body: some View {
        if !app.isConnected && !app.isBusy && !app.isConnectionConfigured && app.engine.lastError == nil {
            if sync.busy {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(app.tr("正在从 iCloud 同步配置…", "Syncing configuration from iCloud…"))
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            } else if sync.enabled {
                let hint = syncHintText
                if !hint.isEmpty {
                    Text(hint)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 960)
                }
            }
        }
    }

    private var syncHintText: String {
        switch sync.status {
        case .waitingForCloud:
            return app.tr(
                "iCloud 暂无配置，可在其他设备开启同步或进入「凭据」填写",
                "No configuration in iCloud yet — sync from another device or enter credentials below"
            )
        case .upToDate, .idle:
            return ""
        default:
            return sync.status.localizedText(chinese: app.language == .zh)
        }
    }
}
