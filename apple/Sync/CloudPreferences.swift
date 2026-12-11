import Foundation

extension AppState {
    func configureCloudSync(noticeAccepted: Bool) {
        cloudSync.observeLocalPreferences(cloudPreferences())
        cloudSync.configure(noticeAccepted: noticeAccepted, capture: { [weak self] in
            guard let self, self.dataUseNoticeAccepted else {
                throw CloudSyncIssue(.needsDataUseNotice)
            }
            return try self.cloudConfiguration()
        }, apply: { [weak self] archive in
            guard let self else { throw CancellationError() }
            try self.applyCloudConfiguration(archive)
        }, validate: { [weak self] archive in
            guard let self else { throw CancellationError() }
            try self.validateCloudConfiguration(archive)
        }, localIsDefaultOnly: { [weak self] in
            self?.isDefaultOnlyConfiguration ?? false
        }, localModifiedAt: { [weak self] in
            self?.localConfigurationModifiedAt
        }, prepareMergedUpload: { [weak self] archive in
            guard let self else { throw CancellationError() }
            return try self.prepareMergedCloudUpload(archive)
        })
    }

    func cloudPreferencesDidChange() {
        guard !isApplyingCloudConfiguration else { return }
        cloudSync.observeLocalPreferences(cloudPreferences())
        cloudSync.scheduleSync()
    }

    func cloudPreferences() -> [String: String] {
        var settings = ["language": language.rawValue]
        #if os(macOS)
        settings["connectOnOpen"] = String(autoConnect)
        settings[ConnectionNotice.networkPreferenceKey] = String(ConnectionNotice.preferences.bool(forKey: ConnectionNotice.networkPreferenceKey))
        settings["macLaunchAtLogin"] = String(launchAtLogin)
        settings["appearance"] = appearance.rawValue
        settings["macSOCKSPort"] = String(localSOCKSShare.port)
        settings["macSOCKSEnabled"] = String(localSOCKSShare.isEnabled)
        settings["macIngressMode"] = localSOCKSShare.ingressMode.rawValue
        settings["menuTraffic"] = String(showsMenuBarTraffic)
        settings["automaticScenario"] = String(automaticScenario)
        #else
        settings["connectOnOpen"] = String(connectOnOpenEnabled)
        settings["autoReconnect"] = String(autoReconnectEnabled)
        #if os(iOS)
        settings["automaticScenario"] = String(ScenarioAutoPilot.isAutoEnabled)
        settings["iosLiveActivity"] = String(ConnectionActivityController.isEnabledByUser)
        settings["iosSystemOnDemand"] = String(systemOnDemandEnabled)
        let onDemandEncoder = JSONEncoder()
        onDemandEncoder.outputFormatting = [.sortedKeys]
        if let data = try? onDemandEncoder.encode(onDemandConfiguration),
           let json = String(data: data, encoding: .utf8) {
            settings["iosOnDemandConfig"] = json
        }
        #endif
        #endif
        #if !os(tvOS)
        for key in [ConnectionNotice.disconnectPreferenceKey, ConnectionNotice.scenarioPreferenceKey] {
            settings[key] = String(ConnectionNotice.preferences.bool(forKey: key))
        }
        #endif
        return settings
    }

    func applyCloudPreferences(_ settings: [String: String]) {
        if let code = settings["language"], let lang = Lang(rawValue: code) { language = lang }
        #if os(macOS)
        if let value = settings[ConnectionNotice.networkPreferenceKey].flatMap(Bool.init) {
            ConnectionNotice.preferences.set(value, forKey: ConnectionNotice.networkPreferenceKey)
        }
        if let value = settings["macLaunchAtLogin"].flatMap(Bool.init), value != launchAtLogin { launchAtLogin = value }
        if let value = settings["appearance"].flatMap(AppAppearance.init(rawValue:)) { appearance = value }
        if let value = settings["macSOCKSPort"].flatMap(Int.init) { localSOCKSShare.setPort(value) }
        if let value = settings["macSOCKSEnabled"].flatMap(Bool.init) { localSOCKSShare.isEnabled = value }
        if let mode = settings["macIngressMode"].flatMap(ConnectionIngress.Mode.init(rawValue:)) { localSOCKSShare.ingressMode = mode }
        if let value = settings["menuTraffic"].flatMap(Bool.init) { showsMenuBarTraffic = value }
        if let value = settings["connectOnOpen"].flatMap(Bool.init) { autoConnect = value }
        if let value = settings["automaticScenario"].flatMap(Bool.init), value != automaticScenario { automaticScenario = value }
        #else
        if let value = settings["connectOnOpen"].flatMap(Bool.init) { connectOnOpenEnabled = value }
        if let value = settings["autoReconnect"].flatMap(Bool.init) { autoReconnectEnabled = value }
        #if os(iOS)
        if let value = settings["iosLiveActivity"].flatMap(Bool.init), value != ConnectionActivityController.isEnabledByUser {
            ConnectionActivityController.isEnabledByUser = value
            MobileAppRuntime.connectionActivity?.preferenceChanged()
        }
        if let rawConfig = settings["iosOnDemandConfig"],
           let data = rawConfig.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(OnDemandConfiguration.self, from: data) {
            if decoded != onDemandConfiguration { onDemandConfiguration = decoded }
        } else if let value = settings["iosSystemOnDemand"].flatMap(Bool.init), value != systemOnDemandEnabled {
            systemOnDemandEnabled = value
        }
        if let value = settings["automaticScenario"].flatMap(Bool.init) {
            UserDefaults.standard.set(value, forKey: ScenarioAutoPilot.autoEnabledKey)
        }
        #endif
        #endif
        #if !os(tvOS)
        if let value = settings[ConnectionNotice.disconnectPreferenceKey].flatMap(Bool.init) {
            ConnectionNotice.setDisconnectEnabled(value)
        }
        if let value = settings[ConnectionNotice.scenarioPreferenceKey].flatMap(Bool.init) {
            ConnectionNotice.preferences.set(value, forKey: ConnectionNotice.scenarioPreferenceKey)
        }
        #endif
    }
}
