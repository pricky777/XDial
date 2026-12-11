import NetworkExtension
import XCTest
@testable import XDial

@MainActor
final class OnDemandReconnectTests: XCTestCase {
    func testStartEnvelopeIsVersionedAndRoundTripsStandaloneParameters() throws {
        let envelope = OnDemandStartEnvelope(
            transport: "standalone",
            parameters: ["acceptance_plan": "{\"kind\":\"standalone\"}"],
            configJSON: "{\"route\":{}}"
        )

        let decoded = try JSONDecoder().decode(
            OnDemandStartEnvelope.self,
            from: JSONEncoder().encode(envelope)
        )

        XCTAssertEqual(decoded, envelope)
        XCTAssertTrue(decoded.isValid)
        XCTAssertEqual(decoded.format, OnDemandStartEnvelope.currentFormat)
        XCTAssertEqual(decoded.schemaVersion, OnDemandStartEnvelope.currentSchemaVersion)
    }

    func testStartEnvelopeRejectsUnknownSchemaAndEmptyConfig() throws {
        let unknownSchema = Data("""
        {
          "format": "xdial-on-demand-start",
          "schema_version": 999,
          "transport": "anyconnect",
          "parameters": {},
          "config_json": "{}"
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(OnDemandStartEnvelope.self, from: unknownSchema)

        XCTAssertFalse(decoded.isValid)
        XCTAssertFalse(OnDemandStartEnvelope(
            transport: "anyconnect",
            parameters: [:],
            configJSON: ""
        ).isValid)
    }

    func testOnDemandArmsWhenTunnelIsReadyAndSecureEnvelopeIsAvailable() {
        XCTAssertTrue(SystemOnDemandReconnectPolicy.shouldArm(
            userEnabled: true,
            tunnelReady: true,
            hasStartEnvelope: true
        ))
        XCTAssertFalse(SystemOnDemandReconnectPolicy.shouldArm(
            userEnabled: false,
            tunnelReady: true,
            hasStartEnvelope: true
        ))
        XCTAssertFalse(SystemOnDemandReconnectPolicy.shouldArm(
            userEnabled: true,
            tunnelReady: false,
            hasStartEnvelope: true
        ))
        XCTAssertFalse(SystemOnDemandReconnectPolicy.shouldArm(
            userEnabled: true,
            tunnelReady: true,
            hasStartEnvelope: false
        ))
        XCTAssertTrue(SystemOnDemandReconnectPolicy.shouldSuspendActiveProfile(
            systemOnDemandActive: true,
            userEnabled: true,
            hasStartEnvelope: false
        ))
        XCTAssertFalse(SystemOnDemandReconnectPolicy.shouldSuspendActiveProfile(
            systemOnDemandActive: true,
            userEnabled: true,
            hasStartEnvelope: true
        ))
    }

    func testFreshTunnelManagerRestoresAcceptancePlanFromSystemProfileMetadata() throws {
        let expected = TunnelAcceptancePlan(
            requiresAnyConnect: false,
            currentRouteTag: "tailscale-home",
            targets: [
                TunnelAcceptanceTarget(tag: "tailscale-home", label: "Home"),
            ],
            generatedTailscaleTargets: [
                TunnelAcceptanceTarget(tag: "tailscale-home", label: "Home"),
            ]
        )
        let persistedConfiguration = TunnelManager.systemProviderConfiguration(
            acceptancePlan: expected
        )
        let restoredProtocol = NETunnelProviderProtocol()
        restoredProtocol.providerConfiguration = persistedConfiguration

        let freshManager = TunnelManager()
        XCTAssertNil(freshManager.activeAcceptancePlan)
        XCTAssertTrue(
            freshManager.restoreAcceptancePlanFromSystemProfileIfNeeded(restoredProtocol)
        )
        XCTAssertEqual(freshManager.activeAcceptancePlan, expected)
        XCTAssertNil(persistedConfiguration["configJSON"])
        XCTAssertNil(persistedConfiguration["password"])
    }

    func testPendingReconnectNoticeSurvivesStartupWithSystemOnDemandActive() throws {
        let suite = "xdial.tests.reconnect-notice." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        ConnectionNotice.setDisconnectEnabled(true, defaults: defaults)
        ConnectionNotice.markPendingReconnect(sessionID: "interrupted", defaults: defaults)

        let manager = TunnelManager(noticeDefaults: defaults)
        manager.setAppAutoReconnectEnabled(false)
        manager.cancelReconnectNoticeRecovery()
        XCTAssertEqual(ConnectionNotice.pendingReconnectSession(defaults: defaults), "interrupted")

        manager.applyLoadedSystemOnDemandState(true)
        manager.setAppAutoReconnectEnabled(false)
        XCTAssertTrue(ConnectionNotice.consumePendingReconnect(defaults: defaults))
        XCTAssertFalse(ConnectionNotice.consumePendingReconnect(defaults: defaults))
    }

    func testPendingReconnectNoticeClearsAfterLoadingInactiveOnDemandWithForegroundRetryOff() throws {
        let suite = "xdial.tests.reconnect-notice." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        ConnectionNotice.setDisconnectEnabled(true, defaults: defaults)
        ConnectionNotice.markPendingReconnect(sessionID: "interrupted", defaults: defaults)

        let manager = TunnelManager(noticeDefaults: defaults)
        manager.setAppAutoReconnectEnabled(false)
        XCTAssertEqual(ConnectionNotice.pendingReconnectSession(defaults: defaults), "interrupted")

        manager.applyLoadedSystemOnDemandState(false)
        XCTAssertFalse(ConnectionNotice.consumePendingReconnect(defaults: defaults))
    }

    func testSecureEnvelopeSurvivesTransientNetworkStartupFailures() {
        XCTAssertTrue(OnDemandStartEnvelopeFailurePolicy.shouldClear(
            startedFromSecureEnvelope: true,
            startupStage: "engine_failed"
        ))
        XCTAssertFalse(OnDemandStartEnvelopeFailurePolicy.shouldClear(
            startedFromSecureEnvelope: false,
            startupStage: "engine_failed"
        ))
        XCTAssertFalse(OnDemandStartEnvelopeFailurePolicy.shouldClear(
            startedFromSecureEnvelope: true,
            startupStage: "underlay_interface_failed"
        ))
        XCTAssertFalse(OnDemandStartEnvelopeFailurePolicy.shouldClear(
            startedFromSecureEnvelope: true,
            startupStage: "remote_address_lookup_unavailable"
        ))
        XCTAssertTrue(OnDemandStartEnvelopeFailurePolicy.shouldClear(
            startedFromSecureEnvelope: true,
            startupStage: "remote_address_resolution_failed"
        ))
        XCTAssertFalse(OnDemandStartEnvelopeFailurePolicy.shouldClear(
            startedFromSecureEnvelope: true, startupStage: "engine_network_unavailable"
        ))
        XCTAssertTrue(OnDemandStartEnvelopeFailurePolicy.shouldClear(
            startedFromSecureEnvelope: true, startupStage: "engine_failed"
        ))
    }

    func testPreparationNetworkFailureKeepsSecureIntentButTerminalFailureRevokesIt() throws {
        XCTAssertFalse(OnDemandStartEnvelopeFailurePolicy.shouldClear(
            startedFromSecureEnvelope: true, startupStage: "preparation_network_unavailable"
        ))
        XCTAssertTrue(OnDemandStartEnvelopeFailurePolicy.shouldClear(
            startedFromSecureEnvelope: true, startupStage: "preparation_failed"
        ))
        let envelope = OnDemandStartEnvelope(transport: "standalone",
            parameters: ["preparation_profile": "{\"lines\":[]}"], configJSON: "{}")
        let decoded = try JSONDecoder().decode(OnDemandStartEnvelope.self,
            from: JSONEncoder().encode(envelope))
        XCTAssertEqual(decoded.parameters["preparation_profile"], "{\"lines\":[]}")
        XCTAssertTrue(decoded.isValid)
    }

    func testNonemptySystemOptionsDoNotMasqueradeAsManualStart() {
        XCTAssertFalse(OnDemandManualStartContract.isComplete(
            configJSON: nil,
            usesAnyConnect: nil,
            server: nil,
            username: nil,
            password: nil
        ))
        XCTAssertFalse(OnDemandManualStartContract.isComplete(
            configJSON: "{}",
            usesAnyConnect: nil,
            server: "system-metadata",
            username: nil,
            password: nil
        ))
        XCTAssertTrue(OnDemandManualStartContract.isComplete(
            configJSON: "{}",
            usesAnyConnect: false,
            server: nil,
            username: nil,
            password: nil
        ))
        XCTAssertTrue(OnDemandManualStartContract.isComplete(
            configJSON: "{}",
            usesAnyConnect: true,
            server: "gateway.example.com",
            username: "user",
            password: "secret"
        ))
    }

    func testNetworkSettingsTimeoutRejectsLateCallbackAndNextJobCanFinish() {
        let first = OneShotNetworkSettingsResult()
        let timeout = NSError(
            domain: "XDialTests",
            code: 31,
            userInfo: [NSLocalizedDescriptionKey: "timeout"]
        )

        XCTAssertTrue(first.finish(timeout))
        XCTAssertFalse(first.finish(nil))
        XCTAssertEqual((first.snapshot().error as NSError?)?.code, 31)

        // stop barrier 之后的新启动使用全新的 gate，不受迟到的旧 callback 影响。
        let restarted = OneShotNetworkSettingsResult()
        XCTAssertTrue(restarted.finish(nil))
        XCTAssertTrue(restarted.snapshot().completed)
        XCTAssertNil(restarted.snapshot().error)
    }

    func testNetworkSettingsCallbackIsOneShotWhenSystemCallsTwice() {
        let result = OneShotNetworkSettingsResult()

        XCTAssertTrue(result.finish(nil))
        XCTAssertFalse(result.finish(NSError(domain: "late", code: 1)))
        XCTAssertTrue(result.snapshot().completed)
        XCTAssertNil(result.snapshot().error)
    }

    func testSystemOnDemandUsesOneConnectRuleForAnyInterface() throws {
        let rules = TunnelManager.makeSystemOnDemandRules()
        let connect = try XCTUnwrap(rules.first as? NEOnDemandRuleConnect)

        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(connect.interfaceTypeMatch, .any)
    }

    func testOnDemandKeepAliveOverridesNetworkRules() throws {
        let config = OnDemandConfiguration(
            keepAlive: true,
            onDemandEnabled: true,
            wifiEnabled: false,
            excludedSSIDs: ["Office-WiFi"],
            includedSSIDs: [],
            cellularEnabled: false
        )
        XCTAssertTrue(config.isEffectiveOnDemandEnabled)
        XCTAssertFalse(config.usesNetworkRules)
        let rules = TunnelManager.makeSystemOnDemandRules(for: config)
        XCTAssertEqual(rules.count, 1)
        let connect = try XCTUnwrap(rules.first as? NEOnDemandRuleConnect)
        XCTAssertEqual(connect.interfaceTypeMatch, .any)
    }

    func testOnDemandDisabledOrEmptyConditionsProduceNoRules() {
        let off = OnDemandConfiguration(
            keepAlive: false,
            onDemandEnabled: false,
            wifiEnabled: true,
            excludedSSIDs: ["Office-WiFi"],
            cellularEnabled: true
        )
        XCTAssertFalse(off.isEffectiveOnDemandEnabled)
        XCTAssertTrue(TunnelManager.makeSystemOnDemandRules(for: off).isEmpty)

        let noConditions = OnDemandConfiguration(
            keepAlive: false,
            onDemandEnabled: true,
            wifiEnabled: false,
            excludedSSIDs: [],
            includedSSIDs: [],
            cellularEnabled: false
        )
        XCTAssertFalse(noConditions.isEffectiveOnDemandEnabled)
        XCTAssertTrue(TunnelManager.makeSystemOnDemandRules(for: noConditions).isEmpty)
    }

    func testOnDemandWiFiWithExcludedSSIDsAndCellularGeneratesExpectedRules() throws {
        let config = OnDemandConfiguration(
            keepAlive: false,
            onDemandEnabled: true,
            wifiEnabled: true,
            excludedSSIDs: ["Office-WiFi", "Office-WiFi ", "Home-5G", "Office-WiFi", ""],
            cellularEnabled: true
        )
        XCTAssertTrue(config.usesNetworkRules)
        XCTAssertTrue(config.isEffectiveOnDemandEnabled)
        XCTAssertEqual(config.normalizedExcludedSSIDs, ["Office-WiFi", "Office-WiFi ", "Home-5G"])

        let rules = TunnelManager.makeSystemOnDemandRules(for: config)
        XCTAssertEqual(rules.count, 3)

        let disconnectExcluded = try XCTUnwrap(rules[0] as? NEOnDemandRuleDisconnect)
        XCTAssertEqual(disconnectExcluded.interfaceTypeMatch, .wiFi)
        XCTAssertEqual(disconnectExcluded.ssidMatch, ["Office-WiFi", "Office-WiFi ", "Home-5G"])

        let connectWiFi = try XCTUnwrap(rules[1] as? NEOnDemandRuleConnect)
        XCTAssertEqual(connectWiFi.interfaceTypeMatch, .wiFi)
        XCTAssertNil(connectWiFi.ssidMatch)

        let connectCellular = try XCTUnwrap(rules[2] as? NEOnDemandRuleConnect)
        XCTAssertEqual(connectCellular.interfaceTypeMatch, .cellular)
    }

    func testOnDemandWiFiDisabledAndCellularEnabledDisconnectsOnWiFi() throws {
        let config = OnDemandConfiguration(
            keepAlive: false,
            onDemandEnabled: true,
            wifiEnabled: false,
            excludedSSIDs: ["IgnoredWhenWiFiDisabled"],
            includedSSIDs: [],
            cellularEnabled: true
        )
        let rules = TunnelManager.makeSystemOnDemandRules(for: config)
        XCTAssertEqual(rules.count, 2)

        let disconnectWiFi = try XCTUnwrap(rules[0] as? NEOnDemandRuleDisconnect)
        XCTAssertEqual(disconnectWiFi.interfaceTypeMatch, .wiFi)
        XCTAssertNil(disconnectWiFi.ssidMatch)

        let connectCellular = try XCTUnwrap(rules[1] as? NEOnDemandRuleConnect)
        XCTAssertEqual(connectCellular.interfaceTypeMatch, .cellular)
    }

    func testOnDemandWiFiDisabledWithIncludedSSIDsAndCellularDisabled() throws {
        let config = OnDemandConfiguration(
            keepAlive: false,
            onDemandEnabled: true,
            wifiEnabled: false,
            includedSSIDs: ["CafeWiFi", "Hotel-5G"],
            cellularEnabled: false
        )
        XCTAssertTrue(config.isEffectiveOnDemandEnabled)
        let rules = TunnelManager.makeSystemOnDemandRules(for: config)
        XCTAssertEqual(rules.count, 3)

        let connectIncluded = try XCTUnwrap(rules[0] as? NEOnDemandRuleConnect)
        XCTAssertEqual(connectIncluded.interfaceTypeMatch, .wiFi)
        XCTAssertEqual(connectIncluded.ssidMatch, ["CafeWiFi", "Hotel-5G"])

        let disconnectWiFi = try XCTUnwrap(rules[1] as? NEOnDemandRuleDisconnect)
        XCTAssertEqual(disconnectWiFi.interfaceTypeMatch, .wiFi)
        XCTAssertNil(disconnectWiFi.ssidMatch)

        let disconnectCellular = try XCTUnwrap(rules[2] as? NEOnDemandRuleDisconnect)
        XCTAssertEqual(disconnectCellular.interfaceTypeMatch, .cellular)
    }

    func testOnDemandMatchesDisconnectRule() {
        let excludeConfig = OnDemandConfiguration(
            keepAlive: false,
            onDemandEnabled: true,
            wifiEnabled: true,
            excludedSSIDs: ["Office-WiFi ", "Home-5G"],
            cellularEnabled: false
        )
        XCTAssertTrue(excludeConfig.matchesDisconnectRule(interface: .wifi, ssid: "Office-WiFi "))
        XCTAssertFalse(excludeConfig.matchesDisconnectRule(interface: .wifi, ssid: "Office-WiFi"))
        XCTAssertFalse(excludeConfig.matchesDisconnectRule(interface: .wifi, ssid: "office-wifi "))
        XCTAssertFalse(excludeConfig.matchesDisconnectRule(interface: .wifi, ssid: "CoffeeShop"))
        XCTAssertTrue(excludeConfig.matchesDisconnectRule(interface: .cellular, ssid: nil))
        XCTAssertFalse(excludeConfig.matchesDisconnectRule(interface: .other, ssid: nil))

        let includeConfig = OnDemandConfiguration(
            keepAlive: false,
            onDemandEnabled: true,
            wifiEnabled: false,
            includedSSIDs: [" Cafe"],
            cellularEnabled: true
        )
        XCTAssertFalse(includeConfig.matchesDisconnectRule(interface: .wifi, ssid: " Cafe"))
        XCTAssertTrue(includeConfig.matchesDisconnectRule(interface: .wifi, ssid: "Cafe"))
        XCTAssertTrue(includeConfig.matchesDisconnectRule(interface: .wifi, ssid: "Home"))
        XCTAssertTrue(includeConfig.matchesDisconnectRule(interface: .wifi, ssid: nil))
        XCTAssertFalse(includeConfig.matchesDisconnectRule(interface: .cellular, ssid: nil))

        let keepAlive = OnDemandConfiguration.defaultKeepAlive
        XCTAssertFalse(keepAlive.matchesDisconnectRule(interface: .wifi, ssid: "Office-WiFi "))
        XCTAssertFalse(keepAlive.matchesDisconnectRule(interface: .cellular, ssid: nil))
    }

    func testResolveAllowSystemOnDemandCoversSharedConnectionPath() {
        let rulesConfig = OnDemandConfiguration(
            keepAlive: false,
            onDemandEnabled: true,
            wifiEnabled: true,
            excludedSSIDs: ["Office-WiFi"],
            cellularEnabled: false
        )
        XCTAssertFalse(TunnelManager.resolveAllowSystemOnDemand(
            requested: true,
            configuration: rulesConfig,
            interface: .wifi,
            ssid: "Office-WiFi"
        ))
        XCTAssertFalse(TunnelManager.resolveAllowSystemOnDemand(
            requested: true,
            configuration: rulesConfig,
            interface: .cellular,
            ssid: nil
        ))
        XCTAssertTrue(TunnelManager.resolveAllowSystemOnDemand(
            requested: true,
            configuration: rulesConfig,
            interface: .wifi,
            ssid: "CoffeeShop"
        ))
        XCTAssertFalse(TunnelManager.resolveAllowSystemOnDemand(
            requested: false,
            configuration: rulesConfig,
            interface: .wifi,
            ssid: "CoffeeShop"
        ))
    }

    func testOnDemandConfigurationRoundTripAndDisconnectedArmPolicy() throws {
        let original = OnDemandConfiguration(
            keepAlive: false,
            onDemandEnabled: true,
            wifiEnabled: true,
            excludedSSIDs: ["Office", "Home"],
            includedSSIDs: ["Cafe"],
            cellularEnabled: true
        )
        let decoded = try JSONDecoder().decode(
            OnDemandConfiguration.self,
            from: JSONEncoder().encode(original)
        )
        XCTAssertEqual(decoded, original)

        XCTAssertTrue(SystemOnDemandReconnectPolicy.shouldArm(
            userEnabled: true,
            tunnelReady: false,
            hasStartEnvelope: true,
            allowDisconnectedArm: true
        ))
        XCTAssertFalse(SystemOnDemandReconnectPolicy.shouldArm(
            userEnabled: true,
            tunnelReady: false,
            hasStartEnvelope: false,
            allowDisconnectedArm: true
        ))
    }

    func testPostUpdateTransitionFailuresKeepSecureEnvelopeIntact() {
        for stage in [
            "network_settings_failed",
            "dns_settings_failed",
            "tun_unavailable",
            "engine_create_failed",
            "engine_disconnected",
            "tunnel_dns_missing",
        ] {
            XCTAssertFalse(
                OnDemandStartEnvelopeFailurePolicy.shouldClear(
                    startedFromSecureEnvelope: true,
                    startupStage: stage
                ),
                "stage \(stage) must not wipe the On-Demand start envelope"
            )
        }
    }

    func testTransientKeychainUnavailabilityDoesNotSuspendOnDemand() {
        XCTAssertFalse(SystemOnDemandReconnectPolicy.shouldSuspendActiveProfile(
            systemOnDemandActive: true,
            userEnabled: true,
            hasStartEnvelope: false,
            envelopeUnavailable: true
        ))
        XCTAssertTrue(SystemOnDemandReconnectPolicy.shouldSuspendActiveProfile(
            systemOnDemandActive: true,
            userEnabled: false,
            hasStartEnvelope: false,
            envelopeUnavailable: true
        ))
    }

    func testAppUpdateRecoveryMarkerLifecycle() {
        let suiteName = "xdial.tests.app-update-marker.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(AppUpdateRecoveryMarker.isPending(defaults: defaults, now: now))

        AppUpdateRecoveryMarker.recordInterrupted(defaults: defaults, now: now)
        XCTAssertTrue(AppUpdateRecoveryMarker.isPending(defaults: defaults, now: now.addingTimeInterval(60)))
        XCTAssertFalse(AppUpdateRecoveryMarker.isPending(
            defaults: defaults,
            now: now.addingTimeInterval(AppUpdateRecoveryMarker.defaultMaxAge + 10)
        ))

        AppUpdateRecoveryMarker.clear(defaults: defaults)
        XCTAssertFalse(AppUpdateRecoveryMarker.isPending(defaults: defaults, now: now))
    }

    func testNeedsPreparationDetectsDeferredConfigAndPurgedLocalRuleSets() {
        let localA = "/private/var/mobile/Containers/Shared/AppGroup/TEST/Library/Caches/xdial-rule-sets/a.srs"
        let localB = "/private/var/mobile/Containers/Shared/AppGroup/TEST/Library/Caches/xdial-rule-sets/b.srs"
        let configWithLocalRules = """
        {
          "route": {
            "rule_set": [
              {"tag": "rs-a", "type": "local", "format": "binary", "path": "\(localA)"},
              {"tag": "rs-inline", "type": "inline", "rules": []},
              {"tag": "rs-b", "type": "local", "format": "binary", "path": "\(localB)"}
            ]
          }
        }
        """
        let configWithoutLocalRules = """
        {"route": {"final": "direct"}}
        """

        XCTAssertEqual(OnDemandStartEnvelope.localRuleSetPaths(in: configWithLocalRules), [localA, localB])
        XCTAssertEqual(OnDemandStartEnvelope.localRuleSetPaths(in: configWithoutLocalRules), [])

        XCTAssertFalse(OnDemandStartEnvelope.needsPreparation(
            configJSON: "{}",
            preparationProfile: "",
            fileExists: { _ in false }
        ))
        XCTAssertTrue(OnDemandStartEnvelope.needsPreparation(
            configJSON: "{}",
            preparationProfile: "{\"lines\":[]}",
            fileExists: { _ in true }
        ))
        XCTAssertFalse(OnDemandStartEnvelope.needsPreparation(
            configJSON: configWithLocalRules,
            preparationProfile: "{\"lines\":[]}",
            fileExists: { _ in true }
        ))
        XCTAssertTrue(OnDemandStartEnvelope.needsPreparation(
            configJSON: configWithLocalRules,
            preparationProfile: "{\"lines\":[]}",
            fileExists: { $0 == localA }
        ))
        XCTAssertFalse(OnDemandStartEnvelope.needsPreparation(
            configJSON: configWithoutLocalRules,
            preparationProfile: "{\"lines\":[]}",
            fileExists: { _ in false }
        ))
    }
}
