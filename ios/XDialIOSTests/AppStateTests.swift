import CloudKit
import Combine
import CoreLocation
import Security
import UIKit
import XCTest
@testable import XDial

@MainActor
private final class NoopTunnelEngine: TunnelEngine, ObservableObject {
    @Published private(set) var status = "disconnected"
    @Published var lastError: String?
    @Published var dataPathSummary: String?
    var statusPublisher: AnyPublisher<String, Never> { $status.eraseToAnyPublisher() }
    var isConnected: Bool { false }
    var isBusy: Bool { false }
    func start(profileJSON: String) {}
    func stop() {}
    func syncStatus() {}
}

private final class StartCompletionRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Result<Void, Error>] = []

    func record(_ result: Result<Void, Error>) {
        lock.lock()
        results.append(result)
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return results.count
    }

    var cancellationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return results.filter { result in
            guard case .failure(let error) = result else { return false }
            return error is CancellationError
        }.count
    }

    var successCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return results.filter {
            if case .success = $0 { return true }
            return false
        }.count
    }
}

private final class GenerationQueueProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let group = DispatchGroup()
    private let blockedWorkStarted = DispatchSemaphore(value: 0)
    private let blockedWorkRelease = DispatchSemaphore(value: 0)
    private var inFlight = 0
    private var maxInFlight = 0
    private var completionOrder: [Int] = []

    func prepare() {
        group.enter()
    }

    func execute(index: Int, waitForRelease: Bool = false) {
        lock.lock()
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        lock.unlock()

        if waitForRelease {
            blockedWorkStarted.signal()
            _ = blockedWorkRelease.wait(timeout: .now() + 3)
        }
        Thread.sleep(forTimeInterval: 0.01)

        lock.lock()
        completionOrder.append(index)
        inFlight -= 1
        lock.unlock()
        group.leave()
    }

    func wait() -> DispatchTimeoutResult {
        group.wait(timeout: .now() + 3)
    }

    func waitUntilBlockedWorkStarts() -> DispatchTimeoutResult {
        blockedWorkStarted.wait(timeout: .now() + 3)
    }

    func releaseBlockedWork() {
        blockedWorkRelease.signal()
    }

    var snapshot: (maxInFlight: Int, completionOrder: [Int]) {
        lock.lock()
        defer { lock.unlock() }
        return (maxInFlight, completionOrder)
    }
}

@MainActor
private final class CancellingTunnelManager: TunnelManaging {
    let isProfileInstalled = true
    private(set) var stopCallCount = 0

    func refreshProfileStatus(completion: @escaping @Sendable (Bool) -> Void) {
        completion(true)
    }

    func startTunnel(
        profile: Profile,
        anyConnect: AnyConnectCredentials?,
        allowSystemOnDemand: Bool,
        origin: ConnectionTimeline.StartOrigin,
        completion: @escaping @Sendable (Result<Void, Error>) -> Void
    ) {
        completion(.failure(CancellationError()))
    }

    func stopTunnel() {
        stopCallCount += 1
    }
}

@MainActor
private final class DisconnectSpyEngine: TunnelEngine {
    let objectWillChange = ObservableObjectPublisher()
    let status = "disconnected"
    var lastError: String?
    var dataPathSummary: String?
    var isConnected: Bool { false }
    var isBusy: Bool { false }
    private(set) var stopCallCount = 0

    func start(profileJSON: String) {}

    func stop() {
        stopCallCount += 1
        lastError = "extension did not respond"
    }

    func syncStatus() {}
}

@MainActor
private final class RuntimeSpyEngine: TunnelEngine, ObservableObject {
    @Published private(set) var status = "disconnected"
    var lastError: String?
    var dataPathSummary: String?
    var statusPublisher: AnyPublisher<String, Never> { $status.eraseToAnyPublisher() }
    var isConnected: Bool { status == "connected" }
    var isBusy: Bool { status == "connecting" || status == "disconnecting" }
    private(set) var selections: [(String, String, String)] = []
    private(set) var tailscaleEndpointTags: [String] = []
    private(set) var tailscaleLoginEndpointTags: [String] = []
    private var automaticReconnectSuppressed = false
    var tailscaleResultsByEndpointTag: [
        String: Result<TailscaleRuntimeStatus, Error>
    ] = [:]
    var tailscaleResult: Result<TailscaleRuntimeStatus, Error> = .success(TailscaleRuntimeStatus(
        backendState: "Running",
        authURL: "",
        exitNodes: []
    ))

    func start(profileJSON: String) { status = "connected" }
    func stop() { status = "disconnected" }
    func syncStatus() {}
    func setStatus(_ value: String) { status = value }
    func suppressNextAutomaticReconnect() { automaticReconnectSuppressed = true }
    func consumeAutomaticReconnectPermission() -> Bool {
        let allowed = !automaticReconnectSuppressed
        automaticReconnectSuppressed = false
        return allowed
    }

    func selectSubscriptionMember(
        profileJSON: String,
        subscriptionID: String,
        groupName: String,
        memberName: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        selections.append((subscriptionID, groupName, memberName))
        completion(.success(()))
    }

    func tailscaleStatus(
        endpointTag: String,
        completion: @escaping (Result<TailscaleRuntimeStatus, Error>) -> Void
    ) {
        tailscaleEndpointTags.append(endpointTag)
        completion(tailscaleResultsByEndpointTag[endpointTag] ?? tailscaleResult)
    }

    func beginTailscaleLogin(
        endpointTag: String,
        completion: @escaping (Result<TailscaleRuntimeStatus, Error>) -> Void
    ) {
        tailscaleLoginEndpointTags.append(endpointTag)
        completion(tailscaleResult)
    }
}

@MainActor
private final class TailscaleSetupRuntimeSpy: TailscaleSetupRuntime {
    private(set) var isActive = false
    private(set) var startCalls: [(profileJSON: String, lineID: String)] = []
    private(set) var statusLineIDs: [String] = []
    private(set) var beginLoginLineIDs: [String] = []
    private(set) var logoutLineIDs: [String] = []
    private(set) var stopCallCount = 0
    var deferStopCompletion = false
    private var stopCompletions: [() -> Void] = []

    var startResult: Result<TailscaleRuntimeStatus, Error> = .success(
        TailscaleRuntimeStatus(
            backendState: "NeedsLogin",
            authURL: "https://login.tailscale.com/a/unit-test",
            exitNodes: []
        )
    )
    var statusResult: Result<TailscaleRuntimeStatus, Error> = .success(
        TailscaleRuntimeStatus(
            backendState: "Running",
            authURL: "",
            exitNodes: [
                TailscaleRuntimeExitNode(
                    id: "mbp64k",
                    name: "mbp64k",
                    ip: "100.64.0.8",
                    online: true,
                    os: "macOS"
                ),
            ]
        )
    )
    var beginLoginResult: Result<TailscaleRuntimeStatus, Error> = .success(
        TailscaleRuntimeStatus(
            backendState: "NeedsLogin",
            authURL: "https://login.tailscale.com/a/unit-test",
            exitNodes: []
        )
    )
    var logoutResult: Result<Void, Error> = .success(())

    func start(
        profileJSON: String,
        lineID: String,
        completion: @escaping (Result<TailscaleRuntimeStatus, Error>) -> Void
    ) {
        startCalls.append((profileJSON, lineID))
        if case .success = startResult {
            isActive = true
        }
        completion(startResult)
    }

    func status(
        lineID: String,
        completion: @escaping (Result<TailscaleRuntimeStatus, Error>) -> Void
    ) {
        statusLineIDs.append(lineID)
        completion(statusResult)
    }

    func beginLogin(
        lineID: String,
        completion: @escaping (Result<TailscaleRuntimeStatus, Error>) -> Void
    ) {
        beginLoginLineIDs.append(lineID)
        completion(beginLoginResult)
    }

    func logout(
        lineID: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        logoutLineIDs.append(lineID)
        completion(logoutResult)
    }

    func stop(completion: @escaping () -> Void) {
        stopCallCount += 1
        if deferStopCompletion {
            stopCompletions.append(completion)
        } else {
            isActive = false
            completion()
        }
    }

    func completeStop() {
        isActive = false
        let completions = stopCompletions
        stopCompletions.removeAll()
        completions.forEach { $0() }
    }
}

@MainActor
private final class TailscaleStatusSession: TunnelSession {
    private(set) var request: [String: String] = [:]

    func sendProviderMessage(_ messageData: Data, responseHandler: ((Data?) -> Void)?) throws {
        request = try XCTUnwrap(
            JSONSerialization.jsonObject(with: messageData) as? [String: String]
        )
        let statusData = try JSONSerialization.data(withJSONObject: [
            "backend_state": "Running",
            "auth_url": "",
            "exit_nodes": [[
                "id": "exit-a",
                "name": "Home",
                "ip": "100.64.0.8",
                "online": true,
                "os": "macOS",
            ]],
        ])
        let status = try XCTUnwrap(String(data: statusData, encoding: .utf8))
        responseHandler?(try JSONSerialization.data(withJSONObject: ["ok": true, "data": status]))
    }
}

@MainActor
private final class RuntimeSpyManager: TunnelManaging {
    private(set) var isProfileInstalled = true
    private(set) var systemOnDemandActive = false
    @Published private(set) var systemOnDemandState: SystemOnDemandState = .disabled
    var systemOnDemandStatePublisher: AnyPublisher<SystemOnDemandState, Never> {
        $systemOnDemandState.eraseToAnyPublisher()
    }
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0
    private(set) var removeCallCount = 0
    private(set) var lastAnyConnect: AnyConnectCredentials?
    private(set) var lastProfile: Profile?
    private(set) var lastOrigin: ConnectionTimeline.StartOrigin?
    private(set) var lastAllowSystemOnDemand: Bool?
    private(set) var systemOnDemandRequests: [Bool] = []
    private(set) var systemOnDemandSetupSuspensions: [Bool] = []
    private(set) var disconnectSSIDs: [String] = []
    private(set) var heldCatalogIDs: [[String]] = []
    private(set) var heldPreparationModes: [Bool] = []
    private(set) var heldDeferralModes: [Bool] = []
    var needsUncachedResources = false
    var repeatConnectedWhileStopping = false
    var hasPendingAppUpdateRecovery = false
    var onRefreshProfileStatus: (() -> Void)?
    private(set) var clearPendingAppUpdateRecoveryCount = 0
    private weak var engine: RuntimeSpyEngine?

    func clearPendingAppUpdateRecovery() {
        hasPendingAppUpdateRecovery = false
        clearPendingAppUpdateRecoveryCount += 1
    }

    init(engine: RuntimeSpyEngine) {
        self.engine = engine
    }

    func refreshProfileStatus(completion: @escaping @Sendable (Bool) -> Void) {
        onRefreshProfileStatus?()
        completion(isProfileInstalled)
    }

    func setSystemOnDemandEnabled(_ enabled: Bool) {
        systemOnDemandRequests.append(enabled)
        if !enabled {
            systemOnDemandActive = false
            systemOnDemandState = .disabled
        } else if !systemOnDemandActive {
            systemOnDemandState = .pending
        }
    }

    func setSystemOnDemandSuspendedForSetup(
        _ suspended: Bool,
        completion: @escaping () -> Void
    ) {
        systemOnDemandSetupSuspensions.append(suspended)
        if suspended {
            systemOnDemandActive = false
            systemOnDemandState = .pending
        }
        completion()
    }

    func simulateSystemOnDemandActive() {
        systemOnDemandActive = true
        systemOnDemandState = .active
    }

    func setSystemOnDemandDisconnectSSIDs(_ ssids: [String]) {
        disconnectSSIDs = ssids
    }

    func refreshHeldStartPackages(
        inputs: [ScenarioCatalogInput],
        activeScenarioID: String,
        policy: ScenarioAutoPolicy,
        preparingUncached: Bool,
        deferCacheMiss: Bool
    ) async -> Bool {
        heldCatalogIDs.append(inputs.map(\.scenarioID))
        heldPreparationModes.append(preparingUncached)
        heldDeferralModes.append(deferCacheMiss)
        return !needsUncachedResources || preparingUncached
    }

    func simulateSystemOnDemandFailure() {
        systemOnDemandActive = false
        systemOnDemandState = .failed("simulated failure")
    }

    func startTunnel(
        profile: Profile,
        anyConnect: AnyConnectCredentials?,
        allowSystemOnDemand: Bool,
        origin: ConnectionTimeline.StartOrigin,
        completion: @escaping @Sendable (Result<Void, Error>) -> Void
    ) {
        startCallCount += 1
        lastProfile = profile
        lastAnyConnect = anyConnect
        lastOrigin = origin
        lastAllowSystemOnDemand = allowSystemOnDemand
        engine?.setStatus("connected")
        completion(.success(()))
    }

    func stopTunnel() {
        stopCallCount += 1
        if repeatConnectedWhileStopping {
            engine?.setStatus("disconnecting")
            engine?.setStatus("connected")
        }
        engine?.setStatus("disconnected")
    }

    func removeProfile(completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        removeCallCount += 1
        isProfileInstalled = false
        completion(.success(()))
    }
}

@MainActor
final class AppStateTests: XCTestCase {
    private func makePersistence() -> AppPersistenceContext {
        let context = AppPersistenceContext.testing(identifier: "unit-" + UUID().uuidString)
        XCTAssertTrue(context.clearForTesting())
        addTeardownBlock {
            XCTAssertTrue(context.clearForTesting())
        }
        // 数据使用说明的确认是用户操作；这些测试从已确认之后开始。
        context.defaults.set(AppState.dataUseNoticeVersion, forKey: context.dataUseNoticeKey)
        return context
    }

    private func configuredProfile() -> Profile {
        var profile = Profile.bootstrap()
        profile.lines[1].vpnServer = "gateway.example.com"
        profile.lines[1].vpnUsername = "tester"
        profile.lines[1].vpnPassword = "secret"
        profile.scenarios = [Scenario(id: "test-scenario", name: "Test", defaultLineID: "vpn")]
        profile.activeScenarioID = "test-scenario"
        profile.ensureConnectivityTestConfiguration()
        return profile
    }

    func testSystemConnectionIsVisibleBeforeLinesAreVerified() {
        let engine = GoEngine()
        let app = AppState(engine: engine, persistence: makePersistence())
        app.profile = configuredProfile()
        app.profile.lines[1].verified = false
        let started = Date()
        engine.applySystemStatus("connected", connectedAt: started)

        XCTAssertTrue(app.isConnected)
        XCTAssertEqual(engine.connectedAt, started)
        XCTAssertFalse(app.profile.lines[1].verified)
        engine.dataPathDidPass.send()
        XCTAssertTrue(app.profile.lines[1].verified)
        XCTAssertEqual(engine.connectedAt, started)
    }

    func testConnectivityAcceptanceRulesAreVisibleAndExplicitlyBound() {
        var profile = Profile.bootstrap()
        profile.ruleSets.removeAll { $0.isConnectivityTestRule }
        profile.scenarios = [Scenario(
            id: "legacy-scenario",
            name: "Legacy",
            bindings: [RuleBinding(ruleSetID: "internal", lineID: "vpn")],
            defaultLineID: "direct"
        )]

        XCTAssertTrue(profile.ensureConnectivityTestConfiguration())
        XCTAssertEqual(
            profile.ruleSets.first(where: { $0.id == RuleSet.connectivityDirectID })?.cidrs,
            ["1.0.0.1/32"]
        )
        XCTAssertEqual(
            profile.ruleSets.first(where: { $0.id == RuleSet.connectivityAnyConnectID })?.cidrs,
            ["1.1.1.1/32"]
        )
        XCTAssertEqual(
            Array(profile.scenarios[0].bindings.prefix(2)),
            [
                RuleBinding(ruleSetID: RuleSet.connectivityDirectID, lineID: "direct"),
                RuleBinding(ruleSetID: RuleSet.connectivityOutboundID, lineID: "vpn"),
            ]
        )
        XCTAssertTrue(profile.scenarios[0].bindings.contains {
            $0.ruleSetID == "internal" && $0.lineID == "vpn"
        })
        XCTAssertFalse(profile.ensureConnectivityTestConfiguration())
    }

    func testConnectivityAcceptanceMarksPureDirectAsSingleRoute() {
        var profile = Profile.bootstrap()
        profile.lines.append(Line(id: "vpn-two", name: "Second", type: "vpn"))
        profile.scenarios = [Scenario(id: "blank", name: "Blank", defaultLineID: "direct")]

        profile.ensureConnectivityTestConfiguration()

        XCTAssertFalse(profile.scenarios[0].bindings.contains {
            $0.ruleSetID == RuleSet.connectivityOutboundID
        })
    }

    func testConnectivityAcceptanceDoesNotInjectUnreferencedSingleAnyConnectLine() {
        var profile = Profile.bootstrap()
        profile.scenarios = [Scenario(id: "blank", name: "Blank", defaultLineID: "direct")]

        profile.ensureConnectivityTestConfiguration()

        XCTAssertFalse(profile.scenarios[0].bindings.contains {
            $0.ruleSetID == RuleSet.connectivityOutboundID
        })
    }

    func testConnectivityAcceptanceUsesFirstOrdinaryNonDirectBindingWhenDefaultIsDirect() {
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "proxy-one",
            name: "Proxy",
            type: "trojan",
            trojanServer: "proxy.example.com",
            trojanPassword: "secret"
        ))
        profile.ruleSets.append(RuleSet(
            id: "proxy-rule",
            name: "Proxy",
            type: "manual",
            domains: ["proxy.example"]
        ))
        profile.scenarios = [Scenario(
            id: "mixed",
            name: "Mixed",
            bindings: [
                RuleBinding(ruleSetID: "proxy-rule", lineID: "proxy-one"),
                RuleBinding(ruleSetID: "internal", lineID: "vpn"),
            ],
            defaultLineID: "direct"
        )]

        profile.ensureConnectivityTestConfiguration()

        XCTAssertEqual(
            profile.scenarios[0].bindings.first(where: {
                $0.ruleSetID == RuleSet.connectivityOutboundID
            }),
            RuleBinding(ruleSetID: RuleSet.connectivityOutboundID, lineID: "proxy-one")
        )
    }

    func testConnectivityAcceptanceUsesEnabledDirectLine() {
        var profile = Profile.bootstrap()
        profile.lines[0].enabled = false
        profile.lines.append(Line(id: "direct-enabled", name: "Direct Enabled", type: "direct"))
        profile.scenarios = [Scenario(id: "test", name: "Test", defaultLineID: "vpn")]

        profile.ensureConnectivityTestConfiguration()

        XCTAssertTrue(profile.scenarios[0].bindings.contains {
            $0.ruleSetID == RuleSet.connectivityDirectID && $0.lineID == "direct-enabled"
        })
        XCTAssertFalse(profile.scenarios[0].bindings.contains {
            $0.ruleSetID == RuleSet.connectivityDirectID && $0.lineID == "direct"
        })
    }

    func testConnectionRebindsAcceptanceToCurrentDirectRouteAfterSaveNormalization() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let persistence = makePersistence()
        let app = AppState(engine: engine, tunnelManager: manager, persistence: persistence)
        var profile = configuredProfile()
        profile.scenarios[0].defaultLineID = "direct"
        profile.scenarios[0].bindings.removeAll { !$0.isConnectivityAcceptanceBindingForTest }
        app.profile = profile

        XCTAssertTrue(app.save())
        XCTAssertTrue(app.canConnect)
        app.connect()
        await Task.yield()

        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertNil(manager.lastAnyConnect)
        XCTAssertFalse(app.profile.scenarios[0].bindings.contains {
            $0.ruleSetID == RuleSet.connectivityOutboundID
        })
    }

    func testPureProxyScenarioStartsWithoutAnyConnectCredentials() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "proxy-one",
            name: "Proxy One",
            type: "shadowsocks",
            ssServer: "proxy.example.com",
            ssPort: 443,
            ssMethod: "aes-128-gcm",
            ssPassword: "secret"
        ))
        profile.scenarios = [Scenario(id: "proxy-scenario", name: "Proxy", defaultLineID: "proxy-one")]
        profile.activeScenarioID = "proxy-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertTrue(app.canConnect, app.activeConfigurationIssues.joined(separator: "\n"))
        app.connect()
        await Task.yield()

        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertNil(manager.lastAnyConnect)
    }

    func testPureTailscaleScenarioStartsWithoutAnyConnectCredentials() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tail",
            name: "Tail",
            type: "tailscale",
            tailscaleExitNode: "100.64.0.8",
            tailscaleAuthenticated: true
        ))
        profile.scenarios = [Scenario(id: "tail-scenario", name: "Tail", defaultLineID: "tail")]
        profile.activeScenarioID = "tail-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertTrue(app.canConnect, app.activeConfigurationIssues.joined(separator: "\n"))
        app.connect()
        await Task.yield()

        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertNil(manager.lastAnyConnect)
    }

    func testTailscaleSetupUsesLocalRuntimeWithoutStartingSystemTunnel() throws {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let setupRuntime = TailscaleSetupRuntimeSpy()
        let persistence = makePersistence()
        persistence.defaults.set(true, forKey: persistence.systemOnDemandKey)
        let app = AppState(
            engine: engine,
            tunnelManager: manager,
            tailscaleSetupRuntime: setupRuntime,
            persistence: persistence
        )
        var profile = configuredProfile()
        profile.lines.append(Line(
            id: "tail",
            name: "Home Tailnet",
            type: "tailscale",
            enabled: false,
            tailscaleExitNode: "100.64.0.99"
        ))
        app.profile = profile
        XCTAssertTrue(app.canConnect, app.activeConfigurationIssues.joined(separator: "\n"))

        let recorder = StartCompletionRecorder()
        app.prepareTailscaleLogin(lineID: "tail") { recorder.record($0) }

        XCTAssertEqual(recorder.successCount, 1)
        XCTAssertEqual(manager.startCallCount, 0)
        XCTAssertEqual(manager.stopCallCount, 0)
        XCTAssertEqual(engine.status, "disconnected")
        XCTAssertEqual(app.tailscaleSetupLineID, "tail")
        XCTAssertTrue(app.isTailscaleSetupActive)
        XCTAssertFalse(app.canConnect)
        XCTAssertEqual(setupRuntime.startCalls.map(\.lineID), ["tail"])
        XCTAssertEqual(
            app.profile.lines.first(where: { $0.id == "tail" })?.tailscaleExitNode,
            "100.64.0.99"
        )
        let setupProfileData = try XCTUnwrap(
            setupRuntime.startCalls.first?.profileJSON.data(using: .utf8)
        )
        let setupProfile = try JSONDecoder().decode(Profile.self, from: setupProfileData)
        XCTAssertEqual(
            setupProfile.lines.first(where: { $0.id == "tail" })?.enabled,
            false
        )
        XCTAssertEqual(manager.systemOnDemandSetupSuspensions, [true])

        app.finishTailscaleSetup()
        XCTAssertEqual(setupRuntime.stopCallCount, 1)
        XCTAssertEqual(manager.startCallCount, 0)
        XCTAssertEqual(manager.stopCallCount, 0)
        XCTAssertEqual(engine.status, "disconnected")
        XCTAssertEqual(manager.systemOnDemandSetupSuspensions, [true, false])
        XCTAssertNil(app.tailscaleSetupLineID)
        XCTAssertNil(persistence.defaults.string(forKey: persistence.tailscaleSetupLineKey))
        XCTAssertTrue(app.canConnect, app.activeConfigurationIssues.joined(separator: "\n"))
    }

    func testTailscaleSetupCompletesBeforeFormalConnectionWithoutInterimSystemTunnel() {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let setupRuntime = TailscaleSetupRuntimeSpy()
        setupRuntime.beginLoginResult = .success(TailscaleRuntimeStatus(
            backendState: "Running",
            authURL: "",
            exitNodes: [
                TailscaleRuntimeExitNode(
                    id: "mbp64k",
                    name: "mbp64k",
                    ip: "100.64.0.8",
                    online: true,
                    os: "macOS"
                ),
            ]
        ))
        let app = AppState(
            engine: engine,
            tunnelManager: manager,
            tailscaleSetupRuntime: setupRuntime,
            persistence: makePersistence()
        )
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tail",
            name: "Tail",
            type: "tailscale",
            enabled: true
        ))
        profile.scenarios = [Scenario(id: "tail-scenario", name: "Tail", defaultLineID: "tail")]
        profile.activeScenarioID = "tail-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertFalse(app.canConnect)
        XCTAssertTrue(app.activeConfigurationIssues.contains {
            $0.contains("登录") || $0.lowercased().contains("sign")
        })

        let setupRecorder = StartCompletionRecorder()
        app.prepareTailscaleLogin(lineID: "tail") { setupRecorder.record($0) }
        XCTAssertEqual(setupRecorder.successCount, 1, "离线 Tailscale 设置未成功启动")
        XCTAssertEqual(engine.status, "disconnected")
        XCTAssertEqual(manager.startCallCount, 0)
        XCTAssertEqual(manager.stopCallCount, 0)
        XCTAssertEqual(manager.systemOnDemandSetupSuspensions, [true])

        var loginStatus: TailscaleRuntimeStatus?
        app.beginTailscaleLogin(lineID: "tail") { loginStatus = try? $0.get() }
        XCTAssertEqual(loginStatus?.backendState, "Running")
        XCTAssertTrue(app.applyTailscaleRuntimeStatus(
            lineID: "tail",
            status: loginStatus ?? TailscaleRuntimeStatus(
                backendState: "",
                authURL: "",
                exitNodes: []
            )
        ))
        XCTAssertTrue(app.updateTailscaleExitSelection(
            lineID: "tail",
            selected: "100.64.0.8"
        ))

        app.finishTailscaleSetup()
        XCTAssertEqual(setupRuntime.stopCallCount, 1)
        XCTAssertEqual(manager.startCallCount, 0)
        XCTAssertEqual(manager.stopCallCount, 0)
        XCTAssertEqual(engine.status, "disconnected")
        XCTAssertNil(app.tailscaleSetupLineID)
        XCTAssertEqual(manager.systemOnDemandSetupSuspensions, [true, false])
        XCTAssertTrue(app.canConnect, app.activeConfigurationIssues.joined(separator: "\n"))

        app.connect()
        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertEqual(engine.status, "connected")
    }

    func testFinishingTailscaleSetupIsExactOnceAndKeepsConnectLockedUntilStopCompletes() {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let setupRuntime = TailscaleSetupRuntimeSpy()
        let app = AppState(
            engine: engine,
            tunnelManager: manager,
            tailscaleSetupRuntime: setupRuntime,
            persistence: makePersistence()
        )
        var profile = configuredProfile()
        profile.lines.append(Line(
            id: "tail",
            name: "Tail",
            type: "tailscale",
            enabled: false
        ))
        app.profile = profile
        app.prepareTailscaleLogin(lineID: "tail") { _ in }
        setupRuntime.deferStopCompletion = true

        var finishCount = 0
        app.finishTailscaleSetup { finishCount += 1 }
        app.finishTailscaleSetup { finishCount += 1 }

        XCTAssertEqual(setupRuntime.stopCallCount, 1)
        XCTAssertEqual(finishCount, 0)
        XCTAssertTrue(app.isStoppingTailscaleSetup)
        XCTAssertEqual(app.tailscaleSetupLineID, "tail")
        XCTAssertFalse(app.canConnect)

        setupRuntime.completeStop()

        XCTAssertEqual(finishCount, 2)
        XCTAssertFalse(app.isStoppingTailscaleSetup)
        XCTAssertNil(app.tailscaleSetupLineID)
        XCTAssertTrue(app.canConnect)
    }

    func testConnectedTunnelCanConfigureDifferentInactiveTailscaleLine() {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let setupRuntime = TailscaleSetupRuntimeSpy()
        let app = AppState(
            engine: engine,
            tunnelManager: manager,
            tailscaleSetupRuntime: setupRuntime,
            persistence: makePersistence()
        )
        var profile = configuredProfile()
        profile.lines.append(Line(
            id: "tail-inactive",
            name: "Inactive Tail",
            type: "tailscale",
            enabled: false
        ))
        app.profile = profile
        app.connect()

        XCTAssertEqual(engine.status, "connected")
        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertFalse(app.isTailscaleLineGeneratedByFormalTunnel("tail-inactive"))
        XCTAssertTrue(app.canStartTailscaleSetup(lineID: "tail-inactive"))

        let setupRecorder = StartCompletionRecorder()
        app.prepareTailscaleLogin(lineID: "tail-inactive") {
            setupRecorder.record($0)
        }
        XCTAssertEqual(
            setupRecorder.successCount,
            1,
            "稳定正式连接中未能启动另一条 disabled Tailscale 的独立设置"
        )

        XCTAssertTrue(app.isConnected)
        XCTAssertTrue(app.isTailscaleSetupActive)
        XCTAssertTrue(
            app.statusText.contains("已连接") || app.statusText.contains("Connected")
        )
        XCTAssertTrue(
            app.statusText.contains("正在设置") || app.statusText.contains("Setting Up")
        )
        XCTAssertTrue(app.canQueryTailscaleRuntime(lineID: "tail-inactive"))
        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertEqual(manager.stopCallCount, 0)
        XCTAssertTrue(manager.systemOnDemandSetupSuspensions.isEmpty)

        app.finishTailscaleSetup()

        XCTAssertTrue(app.isConnected)
        XCTAssertNil(app.tailscaleSetupLineID)
        XCTAssertEqual(manager.stopCallCount, 0)
    }

    func testTailscaleSetupStatusAndLoginUseLocalRuntime() {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let setupRuntime = TailscaleSetupRuntimeSpy()
        let persistence = makePersistence()
        let app = AppState(
            engine: engine,
            tunnelManager: manager,
            tailscaleSetupRuntime: setupRuntime,
            persistence: persistence
        )
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tail",
            name: "Tail",
            type: "tailscale"
        ))
        app.profile = profile

        let recorder = StartCompletionRecorder()
        app.prepareTailscaleLogin(lineID: "tail") { recorder.record($0) }
        XCTAssertEqual(recorder.successCount, 1)
        XCTAssertEqual(app.tailscaleSetupLineID, "tail")

        var refreshedStatus: TailscaleRuntimeStatus?
        app.refreshTailscaleStatus(lineID: "tail") { result in
            refreshedStatus = try? result.get()
        }
        var loginStatus: TailscaleRuntimeStatus?
        app.beginTailscaleLogin(lineID: "tail") { result in
            loginStatus = try? result.get()
        }

        XCTAssertEqual(setupRuntime.statusLineIDs, ["tail"])
        XCTAssertEqual(setupRuntime.beginLoginLineIDs, ["tail"])
        XCTAssertEqual(refreshedStatus?.backendState, "Running")
        XCTAssertEqual(refreshedStatus?.exitNodes.map(\.name), ["mbp64k"])
        XCTAssertEqual(loginStatus?.authURL, "https://login.tailscale.com/a/unit-test")
        XCTAssertTrue(engine.tailscaleEndpointTags.isEmpty)
        XCTAssertTrue(engine.tailscaleLoginEndpointTags.isEmpty)
        XCTAssertEqual(manager.startCallCount, 0)
        XCTAssertEqual(manager.stopCallCount, 0)
        XCTAssertEqual(engine.status, "disconnected")
    }

    func testTailscaleLogoutClearsPersistedLineStateAfterRuntimeSuccess() {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let setupRuntime = TailscaleSetupRuntimeSpy()
        setupRuntime.startResult = .success(TailscaleRuntimeStatus(
            backendState: "Running",
            authURL: "",
            exitNodes: []
        ))
        let app = AppState(
            engine: engine,
            tunnelManager: manager,
            tailscaleSetupRuntime: setupRuntime,
            persistence: makePersistence()
        )
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tail",
            name: "Tail",
            type: "tailscale",
            verified: true,
            tailscaleExitNode: "100.64.0.8",
            tailscaleAuthenticated: true
        ))
        app.profile = profile
        app.prepareTailscaleLogin(lineID: "tail") { _ in }

        var logoutSucceeded = false
        app.logoutTailscale(lineID: "tail") { result in
            if case .success = result {
                logoutSucceeded = true
            }
        }

        XCTAssertTrue(logoutSucceeded)
        XCTAssertEqual(setupRuntime.logoutLineIDs, ["tail"])
        let line = app.profile.lines.first(where: { $0.id == "tail" })
        XCTAssertEqual(line?.tailscaleAuthenticated, false)
        XCTAssertEqual(line?.tailscaleExitNode, "")
        XCTAssertEqual(line?.verified, false)
    }

    func testTailscaleLogoutFailureKeepsPersistedLineState() {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let setupRuntime = TailscaleSetupRuntimeSpy()
        setupRuntime.startResult = .success(TailscaleRuntimeStatus(
            backendState: "Running",
            authURL: "",
            exitNodes: []
        ))
        setupRuntime.logoutResult = .failure(NSError(
            domain: "TailscaleSetupRuntimeSpy",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "logout failed"]
        ))
        let app = AppState(
            engine: engine,
            tunnelManager: manager,
            tailscaleSetupRuntime: setupRuntime,
            persistence: makePersistence()
        )
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tail",
            name: "Tail",
            type: "tailscale",
            verified: true,
            tailscaleExitNode: "100.64.0.8",
            tailscaleAuthenticated: true
        ))
        app.profile = profile
        app.prepareTailscaleLogin(lineID: "tail") { _ in }

        var logoutFailed = false
        app.logoutTailscale(lineID: "tail") { result in
            if case .failure = result {
                logoutFailed = true
            }
        }

        XCTAssertTrue(logoutFailed)
        XCTAssertEqual(setupRuntime.logoutLineIDs, ["tail"])
        let line = app.profile.lines.first(where: { $0.id == "tail" })
        XCTAssertEqual(line?.tailscaleAuthenticated, true)
        XCTAssertEqual(line?.tailscaleExitNode, "100.64.0.8")
        XCTAssertEqual(line?.verified, true)
    }

    func testTailscaleDefaultRouteRequiresExitNodeBeforeConnection() {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tail",
            name: "Home Tailnet",
            type: "tailscale",
            tailscaleAuthenticated: true
        ))
        profile.scenarios = [Scenario(id: "tail-scenario", name: "Tail", defaultLineID: "tail")]
        profile.activeScenarioID = "tail-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertFalse(app.canConnect)
        XCTAssertTrue(app.activeConfigurationIssues.contains {
            $0.contains("出口节点") || $0.contains("exit node")
        })

        guard let tailIndex = app.profile.lines.firstIndex(where: { $0.id == "tail" }) else {
            return XCTFail("Tailscale line missing")
        }
        app.profile.lines[tailIndex].tailscaleExitNode = "100.64.0.8"
        app.profile.ensureConnectivityTestConfiguration()
        XCTAssertTrue(app.canConnect, app.activeConfigurationIssues.joined(separator: "\n"))
    }

    func testInterruptedTailscaleSetupMarkerIsClearedBeforeRestoringOnDemandPreference() async {
        let persistence = makePersistence()
        persistence.defaults.set(true, forKey: persistence.systemOnDemandKey)
        persistence.defaults.set("tail", forKey: persistence.tailscaleSetupLineKey)
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)

        let app = AppState(
            engine: engine,
            tunnelManager: manager,
            persistence: persistence
        )
        await Task.yield()

        XCTAssertEqual(manager.stopCallCount, 0)
        XCTAssertEqual(manager.systemOnDemandRequests, [true])
        XCTAssertTrue(app.systemOnDemandEnabled)
        XCTAssertNil(persistence.defaults.string(forKey: persistence.tailscaleSetupLineKey))
        XCTAssertTrue(
            app.engine.lastError?.contains("Tailscale") == true,
            app.engine.lastError ?? "missing recovery message"
        )
    }

    func testLineConfigurationIssuesNameEveryMissingField() {
        let app = AppState(engine: NoopTunnelEngine(), persistence: makePersistence())
        let line = Line(id: "vpn", name: "Test Line", type: "vpn")

        let issues = app.routeLineConfigurationIssues(line)

        XCTAssertTrue(issues.contains { $0.contains("服务器") || $0.contains("server") })
        XCTAssertTrue(issues.contains { $0.contains("用户名") || $0.contains("username") })
        XCTAssertTrue(issues.contains { $0.contains("密码") || $0.contains("password") })
    }

    func testEveryConfigurableLineTypeReportsItsRequiredSetupBeforeConnection() {
        let app = AppState(engine: NoopTunnelEngine(), persistence: makePersistence())
        app.language = .en
        let incompleteLines: [(Line, [String])] = [
            (
                Line(id: "vpn", name: "AnyConnect", type: "vpn"),
                ["server", "username", "password"]
            ),
            (
                Line(
                    id: "trojan",
                    name: "Trojan",
                    type: "trojan",
                    trojanPort: 0
                ),
                ["server", "port", "password"]
            ),
            (
                Line(
                    id: "ss",
                    name: "Shadowsocks",
                    type: "shadowsocks",
                    ssPort: 0,
                    ssMethod: ""
                ),
                ["server", "port", "method", "password"]
            ),
            (
                Line(
                    id: "vmess",
                    name: "VMess",
                    type: "vmess",
                    vmessPort: 0
                ),
                ["server", "port", "UUID"]
            ),
            (
                Line(id: "tailscale", name: "Tailscale", type: "tailscale"),
                ["sign-in"]
            ),
        ]

        for (line, expectedTokens) in incompleteLines {
            let issues = app.routeLineConfigurationIssues(line)
                .map { $0.lowercased() }
                .joined(separator: "\n")
            for token in expectedTokens {
                XCTAssertTrue(
                    issues.contains(token.lowercased()),
                    "\(line.type) should report missing \(token), got: \(issues)"
                )
            }
        }
        XCTAssertTrue(
            app.routeLineConfigurationIssues(
                Line(id: "direct", name: "Direct", type: "direct")
            ).isEmpty
        )
    }

    func testEveryIncompleteDefaultLineTypeBlocksManagerStart() async {
        let incompleteLines = [
            Line(id: "vpn", name: "AnyConnect", type: "vpn"),
            Line(id: "trojan", name: "Trojan", type: "trojan"),
            Line(id: "ss-incomplete", name: "Shadowsocks", type: "shadowsocks"),
            Line(id: "vmess", name: "VMess", type: "vmess"),
            Line(id: "tailscale", name: "Tailscale", type: "tailscale"),
        ]

        for line in incompleteLines {
            let engine = RuntimeSpyEngine()
            let manager = RuntimeSpyManager(engine: engine)
            let app = AppState(
                engine: engine,
                tunnelManager: manager,
                persistence: makePersistence()
            )
            var profile = Profile.bootstrap()
            profile.lines.append(line)
            profile.scenarios = [Scenario(
                id: "scenario-\(line.id)",
                name: "Scenario \(line.name)",
                defaultLineID: line.id
            )]
            profile.activeScenarioID = profile.scenarios[0].id
            profile.ensureConnectivityTestConfiguration()
            app.profile = profile

            XCTAssertFalse(app.canConnect, "\(line.type) must require setup")
            XCTAssertTrue(
                app.activeConfigurationIssues.contains { $0.contains(line.name) },
                "\(line.type) issue must name the line"
            )
            app.connect()
            await Task.yield()
            XCTAssertEqual(
                manager.startCallCount,
                0,
                "\(line.type) must not reach the tunnel manager before setup"
            )
        }
    }

    func testReferencedTailscaleLineRequiresCompletedSetupLogin() {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = Profile.bootstrap()
        profile.lines.append(Line(id: "tail", name: "Tailnet", type: "tailscale"))
        profile.ruleSets.append(RuleSet(
            id: "tailnet",
            name: "Tailnet",
            type: "manual",
            domains: ["internal.example"]
        ))
        profile.scenarios = [Scenario(
            id: "scenario",
            name: "Scenario",
            bindings: [RuleBinding(ruleSetID: "tailnet", lineID: "tail")],
            defaultLineID: "direct"
        )]
        profile.activeScenarioID = "scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertFalse(app.canConnect)
        XCTAssertTrue(app.activeConfigurationIssues.contains {
            $0.contains("登录") || $0.contains("sign-in")
        })
        XCTAssertTrue(app.updateTailscaleAuthentication(lineID: "tail", authenticated: true))
        XCTAssertTrue(app.canConnect, app.activeConfigurationIssues.joined(separator: "\n"))
    }

    func testUnreferencedEnabledTailscaleRequiresLoginBecauseItIsGloballyGenerated() {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(
            engine: engine,
            tunnelManager: manager,
            persistence: makePersistence()
        )
        var profile = configuredProfile()
        profile.lines.append(Line(
            id: "global-tail",
            name: "Global Tailnet",
            type: "tailscale"
        ))
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertFalse(app.canConnect)
        XCTAssertTrue(app.activeConfigurationIssues.contains {
            $0.contains("Global Tailnet")
                && ($0.contains("登录") || $0.contains("sign-in"))
        })

        guard let index = app.profile.lines.firstIndex(where: {
            $0.id == "global-tail"
        }) else {
            return XCTFail("Tailscale line missing")
        }
        app.profile.lines[index].enabled = false
        app.profile.ensureConnectivityTestConfiguration()
        XCTAssertTrue(app.canConnect, app.activeConfigurationIssues.joined(separator: "\n"))
    }

    func testIncompleteLineUsedByEnabledRuleBlocksConnectionBeforeManagerStart() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = configuredProfile()
        profile.lines.append(Line(
            id: "incomplete-proxy",
            name: "Incomplete Proxy",
            type: "shadowsocks"
        ))
        profile.ruleSets.append(RuleSet(
            id: "incomplete-rule",
            name: "Incomplete Rule",
            type: "manual",
            domains: ["example.invalid"]
        ))
        profile.scenarios[0].bindings.append(RuleBinding(
            ruleSetID: "incomplete-rule",
            lineID: "incomplete-proxy"
        ))
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertFalse(app.canConnect)
        XCTAssertTrue(app.activeConfigurationIssues.contains {
            $0.contains("Incomplete Proxy") && ($0.contains("服务器") || $0.contains("server"))
        })
        app.connect()
        await Task.yield()
        XCTAssertEqual(manager.startCallCount, 0)
    }

    func testSelectedIncompleteSubscriptionNodeBlocksInsteadOfSilentlyFallingBack() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(
            engine: engine,
            tunnelManager: manager,
            persistence: makePersistence()
        )
        var profile = Profile.bootstrap()
        profile.subscriptions = [Subscription(
            id: "subscription",
            name: "Subscription",
            url: "https://example.com/subscription",
            strategy: "selector",
            lines: [
                Line(
                    id: "broken",
                    name: "Broken Node",
                    type: "shadowsocks"
                ),
                Line(
                    id: "working",
                    name: "Working Node",
                    type: "trojan",
                    trojanServer: "working.example.com",
                    trojanPassword: "secret"
                ),
            ],
            selected: "Broken Node"
        )]
        profile.scenarios = [Scenario(
            id: "subscription-scenario",
            name: "Subscription",
            defaultSubscriptionID: "subscription"
        )]
        profile.activeScenarioID = "subscription-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertFalse(app.canConnect)
        XCTAssertTrue(app.activeConfigurationIssues.contains {
            $0.contains("Broken Node")
                && ($0.contains("服务器") || $0.contains("server"))
                && ($0.contains("密码") || $0.contains("password"))
        })
        app.connect()
        await Task.yield()
        XCTAssertEqual(manager.startCallCount, 0)
    }

    func testSelectedIncompleteSubscriptionGroupMemberBlocksSilentFallback() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(
            engine: engine,
            tunnelManager: manager,
            persistence: makePersistence()
        )
        var profile = Profile.bootstrap()
        profile.subscriptions = [Subscription(
            id: "subscription",
            name: "Subscription",
            url: "https://example.com/subscription",
            strategy: "selector",
            lines: [
                Line(
                    id: "broken",
                    name: "Broken Node",
                    type: "vmess"
                ),
                Line(
                    id: "working",
                    name: "Working Node",
                    type: "trojan",
                    trojanServer: "working.example.com",
                    trojanPassword: "secret"
                ),
            ],
            proxyGroups: [SubProxyGroup(
                name: "Primary",
                type: "select",
                proxies: ["Broken Node", "Working Node"],
                selected: "Broken Node"
            )]
        )]
        profile.scenarios = [Scenario(
            id: "subscription-scenario",
            name: "Subscription",
            defaultSubscriptionID: "subscription"
        )]
        profile.activeScenarioID = "subscription-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertFalse(app.canConnect)
        XCTAssertTrue(app.activeConfigurationIssues.contains {
            $0.contains("Primary")
                && $0.contains("Broken Node")
                && ($0.contains("UUID") || $0.contains("uuid"))
        })
        app.connect()
        await Task.yield()
        XCTAssertEqual(manager.startCallCount, 0)
    }

    func testDisabledRuleIsIgnoredButEnabledRuleCannotUseDisabledLine() {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(
            engine: engine,
            tunnelManager: manager,
            persistence: makePersistence()
        )
        var profile = configuredProfile()
        profile.lines.append(Line(
            id: "disabled-line",
            name: "Disabled Line",
            type: "trojan",
            enabled: false,
            trojanServer: "disabled.example.com",
            trojanPassword: "secret"
        ))
        profile.ruleSets.append(RuleSet(
            id: "optional-rule",
            name: "Optional Rule",
            type: "manual",
            enabled: false,
            domains: ["optional.example"]
        ))
        profile.scenarios[0].bindings.append(RuleBinding(
            ruleSetID: "optional-rule",
            lineID: "disabled-line"
        ))
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertTrue(app.canConnect, app.activeConfigurationIssues.joined(separator: "\n"))

        guard let ruleIndex = app.profile.ruleSets.firstIndex(where: {
            $0.id == "optional-rule"
        }) else {
            return XCTFail("rule missing")
        }
        app.profile.ruleSets[ruleIndex].enabled = true
        app.profile.ensureConnectivityTestConfiguration()
        XCTAssertFalse(app.canConnect)
        XCTAssertTrue(app.activeConfigurationIssues.contains {
            $0.contains("Disabled Line")
                && ($0.contains("停用") || $0.contains("disabled"))
        })
    }

    func testOverlayOnlyTailscaleNeedsNoExitUntilUsedAsDefault() {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(
            engine: engine,
            tunnelManager: manager,
            persistence: makePersistence()
        )
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tail-overlay",
            name: "Tailnet",
            type: "tailscale",
            tailscaleExitNode: " \n ",
            tailscaleAuthenticated: true
        ))
        profile.ruleSets.append(RuleSet(
            id: "tailnet-only",
            name: "Tailnet Only",
            type: "manual",
            domains: ["internal.example"]
        ))
        profile.scenarios = [Scenario(
            id: "overlay",
            name: "Overlay",
            bindings: [RuleBinding(ruleSetID: "tailnet-only", lineID: "tail-overlay")],
            defaultLineID: "direct"
        )]
        profile.activeScenarioID = "overlay"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertTrue(app.canConnect, app.activeConfigurationIssues.joined(separator: "\n"))
        XCTAssertNil(app.profile.connectivityOutboundBinding(for: app.profile.scenarios[0]))

        app.profile.scenarios[0].defaultLineID = "tail-overlay"
        app.profile.ensureConnectivityTestConfiguration()
        XCTAssertFalse(app.canConnect)
        XCTAssertTrue(app.activeConfigurationIssues.contains {
            $0.contains("出口节点") || $0.contains("exit node")
        })
    }

    func testMissingDirectAcceptanceBindingFailsBeforeConnectionStart() {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = configuredProfile()
        profile.lines.removeAll { $0.type == "direct" }
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertFalse(app.canConnect)
        XCTAssertTrue(app.activeConfigurationIssues.contains {
            $0.contains("连接验收") || $0.contains("acceptance")
        })
    }

    func testConnectedEditsBecomePendingButVerificationMetadataDoesNot() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        app.profile = configuredProfile()

        app.connect()
        await Task.yield()
        XCTAssertTrue(app.isConnected)
        XCTAssertFalse(app.hasPendingRuntimeChanges)

        guard app.profile.lines.indices.contains(1), !app.profile.scenarios.isEmpty else {
            XCTFail("configured profile disappeared while testing connected edits")
            return
        }
        app.profile.lines[1].verified.toggle()
        XCTAssertTrue(app.save())
        XCTAssertFalse(app.hasPendingRuntimeChanges)

        app.profile.scenarios[0].name = "Changed"
        XCTAssertTrue(app.save())
        XCTAssertTrue(app.hasPendingRuntimeChanges)
    }

    func testLiveSubscriptionSelectionClearsPendingReconnectFlag() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = configuredProfile()
        profile.subscriptions = [Subscription(
            id: "sub-one",
            name: "Subscription",
            url: "https://example.com/sub",
            strategy: "selector",
            lines: [Line(
                id: "node-one",
                name: "Node One",
                type: "shadowsocks",
                ssServer: "node.example.com",
                ssPassword: "node-secret"
            )],
            proxyGroups: [SubProxyGroup(
                name: "Proxy",
                type: "select",
                proxies: ["Node One"]
            )]
        )]
        app.profile = profile
        app.connect()
        await Task.yield()

        let result: Result<Void, Error> = await withCheckedContinuation { continuation in
            app.selectSubscriptionMember(
                subscriptionID: "sub-one",
                groupName: "Proxy",
                selected: "Node One"
            ) { continuation.resume(returning: $0) }
        }

        if case .failure(let error) = result {
            XCTFail("selection failed: \(error)")
        }
        XCTAssertEqual(engine.selections.count, 1)
        XCTAssertEqual(engine.selections.first?.0, "sub-one")
        XCTAssertEqual(engine.selections.first?.1, "Proxy")
        XCTAssertEqual(engine.selections.first?.2, "Node One")
        XCTAssertFalse(app.hasPendingRuntimeChanges)
    }

    func testUnexpectedDisconnectRetriesButManualDisconnectDoesNot() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        app.profile = configuredProfile()
        app.autoReconnectEnabled = true
        app.connect()
        await Task.yield()
        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertEqual(manager.lastOrigin, .user)

        engine.setStatus("disconnected")
        XCTAssertTrue(app.canConnect, app.activeConfigurationIssues.joined(separator: "\n"))
        try? await Task.sleep(for: .milliseconds(2_300))
        XCTAssertEqual(manager.startCallCount, 2)
        XCTAssertEqual(manager.lastOrigin, .autoRetry)
        XCTAssertTrue(app.isConnected)

        // A preference reload may publish the old system status before stop finishes.
        manager.repeatConnectedWhileStopping = true
        engine.lastError = "Previous session warning"
        app.disconnect()
        XCTAssertNil(engine.lastError)
        try? await Task.sleep(for: .milliseconds(2_300))
        XCTAssertEqual(manager.stopCallCount, 1)
        XCTAssertEqual(manager.startCallCount, 2)
    }

    func testAcceptanceFailureSuppressesAutomaticReconnect() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        app.profile = configuredProfile()
        app.autoReconnectEnabled = true
        app.connect()
        await Task.yield()
        XCTAssertEqual(manager.startCallCount, 1)

        engine.suppressNextAutomaticReconnect()
        engine.setStatus("disconnected")
        try? await Task.sleep(for: .milliseconds(2_300))

        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertFalse(app.isConnected)
    }

    func testForegroundRetryDoesNotCompeteWithActiveSystemOnDemand() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        app.profile = configuredProfile()
        app.autoReconnectEnabled = true
        app.connect()
        await Task.yield()
        XCTAssertEqual(manager.startCallCount, 1)

        manager.simulateSystemOnDemandActive()
        engine.setStatus("disconnected")
        try? await Task.sleep(for: .milliseconds(2_300))

        XCTAssertEqual(manager.startCallCount, 1)
    }

    func testOnDemandStatusReportsPendingActiveAndFailure() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())

        app.systemOnDemandEnabled = true
        XCTAssertEqual(app.systemOnDemandState, .pending)
        manager.simulateSystemOnDemandActive()
        await Task.yield()
        XCTAssertEqual(app.systemOnDemandState, .active)
        manager.simulateSystemOnDemandFailure()
        await Task.yield()
        XCTAssertEqual(app.systemOnDemandState, .failed("simulated failure"))
    }

    func testQuickHomeScenarioUsesNormalSelectionAndPreservesRunningRoute() async throws {
        let persistence = makePersistence()
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: persistence)
        app.profile = configuredProfile()
        app.language = .zh
        app.currentWiFiSSID = { "Home" }
        app.wifiVPNPolicyProvider = { WiFiVPNPolicy.make(profile: $0, modes: [:], automatic: true) }
        app.updateWiFiVPNPolicy()
        await waitUntil { app.currentWiFi == "Home" }
        XCTAssertEqual(app.currentWiFi, "Home") // 首个 Wi-Fi 也能添加。
        XCTAssertTrue(manager.disconnectSSIDs.isEmpty)
        app.connect()
        manager.simulateSystemOnDemandActive()
        XCTAssertTrue(app.isConnected)
        XCTAssertNil(app.addDirectWiFiScenario(name: app.suggestedHomeName(), ssid: "Home"))
        let home = try XCTUnwrap(app.scenarioForWiFi("Home"))
        XCTAssertEqual(home.name, "在家")
        XCTAssertEqual(home.defaultLineID, "direct")
        XCTAssertEqual(app.suggestedHomeName(), "在家 2")
        XCTAssertEqual(app.profile.activeScenarioID, "test-scenario")
        XCTAssertEqual(manager.stopCallCount, 0)
        XCTAssertEqual(manager.disconnectSSIDs, ["Home"])
        let reloaded = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        XCTAssertEqual(reloaded.scenarioForWiFi("Home")?.id, home.id)
        XCTAssertNil(reloaded.scenarioForWiFi("Cafe"))
        XCTAssertEqual(WiFiVPNPolicy.make(profile: app.profile, modes: [home.id: "keep"],
                                           automatic: true).disconnectSSIDs, [])
    }

    func testStandbyNeverReplacesAwaySelectionAndStartsTheMatchedPlace() async throws {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        app.profile = configuredProfile()
        app.systemOnDemandEnabled = true
        app.currentWiFiSSID = { "Home" }
        app.scenarioAutoPolicyProvider = { ScenarioAutoPolicy.make(profile: $0, enabled: true, regionScenarios: [:]) }
        app.wifiVPNPolicyProvider = { WiFiVPNPolicy.make(profile: $0, modes: [:], automatic: true) }
        XCTAssertNil(app.addDirectWiFiScenario(name: "Home", ssid: "Home"))
        let home = try XCTUnwrap(app.scenarioForWiFi("Home"))
        let pick = ScenarioAutoPick(scenarioID: home.id, reason: .wifi("Home"))
        XCTAssertNil(app.connectionScenario(for: pick))
        manager.simulateSystemOnDemandActive()
        await waitUntil { app.onDemandStandby }
        XCTAssertTrue(app.onDemandStandby)
        XCTAssertNil(app.connectionScenario(for: pick))
        XCTAssertEqual(app.profile.activeScenarioID, "test-scenario")
        XCTAssertNil(app.connectionScenario(for: nil))

        // 模拟升级前已保存了直连场景；仅靠地点匹配的目标不在旧目录中。
        XCTAssertTrue(app.selectScenario(home.id))
        app.scenarioAutoPolicyProvider = { profile in
            var policy = ScenarioAutoPolicy.make(profile: profile, enabled: true, regionScenarios: [:])
            policy.placeMatch = .init(scenarioID: "test-scenario", expires: Date().addingTimeInterval(600))
            return policy
        }
        app.wifiVPNPolicyProvider = {
            WiFiVPNPolicy.make(profile: $0, modes: [:], automatic: true, placeScenarioID: "test-scenario")
        }
        app.updateScenarioAutoPolicy()
        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertEqual(manager.lastProfile?.activeScenarioID, "test-scenario")
        XCTAssertNotNil(manager.lastAnyConnect)
        XCTAssertTrue(manager.disconnectSSIDs.isEmpty)

        // 系统规则仍保留地点优先时的结果。地点已过期时，原本待命的 Wi-Fi
        // 也不能把下一次离开后的默认场景改成全直连。
        XCTAssertEqual(app.connectionScenario(for: pick)?.scenarioID, "test-scenario")
        app.scenarioAutoPolicyProvider = { profile in
            var policy = ScenarioAutoPolicy.make(profile: profile, enabled: true, regionScenarios: [:])
            policy.placeMatch = .init(scenarioID: "test-scenario", expires: .distantPast)
            return policy
        }
        XCTAssertNil(app.connectionScenario(for: pick))
        XCTAssertEqual(app.profile.activeScenarioID, "test-scenario")
    }

    func testQuickHomeRejectsDuplicatesAndLossyWiFiNames() {
        let app = AppState(engine: NoopTunnelEngine(), persistence: makePersistence())
        app.profile = configuredProfile()
        app.profile.scenarios[0].matchSSIDs = ["Office"]
        let before = app.profile
        for ssid in ["Office", " Home", "Home ", "A,B", "A，B", ""] {
            XCTAssertNotNil(app.addDirectWiFiScenario(name: "Home", ssid: ssid))
        }
        XCTAssertNotNil(app.addDirectWiFiScenario(name: " Test ", ssid: "Home"))
        XCTAssertNotNil(app.addDirectWiFiScenario(name: " ", ssid: "Home"))
        XCTAssertEqual(app.profile, before)
    }

    func testOnDemandStandbyOnlyOnWiFiWhereAScenarioTurnsTheVPNOff() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        app.profile = configuredProfile()
        app.language = .en
        let policy = Self.officeTurnsVPNOff
        app.currentWiFiSSID = { "Office" }
        app.wifiVPNPolicyProvider = { _ in policy }
        app.updateWiFiVPNPolicy()
        XCTAssertEqual(manager.disconnectSSIDs, ["Office"])

        manager.simulateSystemOnDemandActive()
        await waitUntil { app.onDemandStandby }
        XCTAssertTrue(app.waitingForNetwork)
        XCTAssertEqual(app.vpnOffScenarioID, "test-scenario")
        XCTAssertEqual(app.statusText, "VPN Not Needed")

        // 换到没登记的 Wi-Fi：系统接管但不是待命，显示等网络。
        app.currentWiFiSSID = { "Cafe" }
        app.refreshOnDemandStandby()
        await waitUntil { !app.onDemandStandby }
        XCTAssertFalse(app.onDemandStandby)
        XCTAssertTrue(app.waitingForNetwork)
        XCTAssertEqual(app.statusText, "Waiting for Network…")
    }

    func testControlCenterOffWhileSystemIsDisconnectingStopsOnDemand() async throws {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        manager.simulateSystemOnDemandActive()
        engine.setStatus("disconnecting")
        XCTAssertFalse(app.waitingForNetwork)
        try await MobileIntentHost(app: app).disconnect()
        XCTAssertEqual(manager.stopCallCount, 1)
    }

    func testDelayedWiFiLookupRetriesCacheOnlyPreparationWithoutHomeView() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        manager.needsUncachedResources = true
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        app.profile = configuredProfile()
        app.profile.scenarios[0].matchSSIDs = ["Office"]
        let policy = Self.officeTurnsVPNOff
        app.wifiVPNPolicyProvider = { _ in policy }
        app.scenarioAutoPolicyProvider = { ScenarioAutoPolicy.make(profile: $0, enabled: true, regionScenarios: [:]) }
        app.currentWiFiSSID = { nil }
        app.updateWiFiVPNPolicy()
        let (probe, response) = AsyncStream<String>.makeStream()
        defer { response.finish() }
        app.currentWiFiSSID = {
            var iterator = probe.makeAsyncIterator()
            return await iterator.next()
        }
        manager.simulateSystemOnDemandActive()
        await waitUntil { manager.heldPreparationModes == [false] }
        XCTAssertFalse(app.onDemandStandby)
        response.yield("Office")
        await waitUntil { manager.heldPreparationModes.count >= 2 }
        XCTAssertTrue(app.onDemandStandby)
        XCTAssertEqual(manager.heldPreparationModes, [false, true])
        XCTAssertEqual(manager.heldDeferralModes, [true, false])
    }

    func testWaitingForNetworkPreparesNewPlaceWithoutProfileEdits() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        app.profile = configuredProfile()
        app.profile.scenarios.append(Scenario(id: "place", name: "Place", defaultLineID: "direct"))
        let unchanged = app.profile
        app.currentWiFiSSID = { nil }
        app.scenarioAutoPolicyProvider = { ScenarioAutoPolicy.make(profile: $0, enabled: true, regionScenarios: [:]) }
        manager.simulateSystemOnDemandActive()
        await waitUntil { !manager.heldCatalogIDs.isEmpty }
        XCTAssertEqual(manager.heldCatalogIDs, [["test-scenario"]])

        app.scenarioAutoPolicyProvider = { profile in
            var policy = ScenarioAutoPolicy.make(profile: profile, enabled: true, regionScenarios: [:])
            policy.placeMatch = .init(scenarioID: "place", expires: Date().addingTimeInterval(600))
            return policy
        }
        app.updateScenarioAutoPolicy()
        await waitUntil { manager.heldCatalogIDs.count >= 2 }
        XCTAssertEqual(manager.heldCatalogIDs, [["test-scenario"], ["test-scenario", "place"]])
        XCTAssertEqual(manager.heldDeferralModes, [true, true])
        XCTAssertEqual(app.profile, unchanged)
        XCTAssertEqual(manager.startCallCount, 0)
    }

    func testStandbyConnectsWhenItsWiFiNoLongerTurnsTheVPNOff() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        app.profile = configuredProfile()
        let policy = Self.officeTurnsVPNOff
        app.currentWiFiSSID = { "Office" }
        app.wifiVPNPolicyProvider = { _ in policy }
        app.updateWiFiVPNPolicy()
        manager.simulateSystemOnDemandActive()
        await waitUntil { app.onDemandStandby }
        XCTAssertTrue(app.onDemandStandby)

        // 例如关掉了「自动」：这个 Wi-Fi 不再断开 VPN，马上按现在的配置连接。
        app.wifiVPNPolicyProvider = { _ in .empty }
        app.updateWiFiVPNPolicy()

        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertEqual(manager.lastOrigin, .configurationChange)
        XCTAssertEqual(manager.stopCallCount, 0)
        XCTAssertEqual(manager.disconnectSSIDs, [])
        XCTAssertFalse(app.onDemandStandby)
    }

    private static let officeTurnsVPNOff = WiFiVPNPolicy(
        disconnectSSIDs: ["Office"],
        scenarios: [.init(id: "test-scenario", mode: "auto", wifi: ["Office"], directOnly: true, standby: true, vpnOff: true)]
    )

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func testAppStateStronglyRetainsTunnelManager() {
        let engine = RuntimeSpyEngine()
        var manager: RuntimeSpyManager? = RuntimeSpyManager(engine: engine)
        weak var weakManager = manager
        let app = AppState(
            engine: engine,
            tunnelManager: manager,
            persistence: makePersistence()
        )

        manager = nil

        XCTAssertNotNil(weakManager)
        app.profile = configuredProfile()
        app.connect()
        XCTAssertEqual(weakManager?.startCallCount, 1)
        withExtendedLifetime(app) {}
    }

    func testAutoReconnectPreferenceAndProfileRemoval() async {
        let persistence = makePersistence()
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: persistence)
        app.autoReconnectEnabled = false
        app.systemOnDemandEnabled = true
        let reloaded = AppState(engine: RuntimeSpyEngine(), persistence: persistence)
        XCTAssertFalse(reloaded.autoReconnectEnabled)
        XCTAssertTrue(reloaded.systemOnDemandEnabled)

        let result: Result<Void, Error> = await withCheckedContinuation { continuation in
            app.removeTunnelProfile { continuation.resume(returning: $0) }
        }
        if case .failure(let error) = result {
            XCTFail("profile removal failed: \(error)")
        }
        XCTAssertEqual(manager.removeCallCount, 1)
        XCTAssertFalse(app.helperInstalled)
    }

    #if targetEnvironment(simulator)
    func testConnectingDoesNotLookLikeIncompleteConfiguration() {
        let engine = FakeTunnelEngine()
        let manager = FakeTunnelManager(engine: engine)
        engine.retain(manager: manager)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())

        var profile = Profile.bootstrap()
        profile.lines[1].vpnServer = "gateway.example.com"
        profile.lines[1].vpnUsername = "tester"
        profile.lines[1].vpnPassword = "secret"
        profile.scenarios = [
            Scenario(
                id: "test-scenario",
                name: "Test",
                bindings: [RuleBinding(ruleSetID: "internal", lineID: "vpn")],
                defaultLineID: "direct"
            ),
        ]
        profile.activeScenarioID = "test-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertTrue(app.isConnectionConfigured)
        XCTAssertTrue(app.canConnect)

        engine.simulateConnect()

        XCTAssertTrue(app.isBusy)
        XCTAssertFalse(app.canConnect)
        XCTAssertTrue(app.isConnectionConfigured)
    }

    func testMissingCredentialsRemainIncomplete() {
        let engine = FakeTunnelEngine()
        let manager = FakeTunnelManager(engine: engine)
        engine.retain(manager: manager)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())

        var profile = Profile.bootstrap()
        profile.scenarios = [
            Scenario(
                id: "test-scenario",
                name: "Test",
                bindings: [RuleBinding(ruleSetID: "internal", lineID: "vpn")],
                defaultLineID: "direct"
            ),
        ]
        profile.activeScenarioID = "test-scenario"
        app.profile = profile

        XCTAssertFalse(app.isConnectionConfigured)
        XCTAssertFalse(app.canConnect)
    }
    #endif

    func testStatusTextUsesProductConnectionWordingForSystemErrors() {
        let engine = NoopTunnelEngine()
        let app = AppState(engine: engine, persistence: makePersistence())
        engine.lastError = "NEVPNErrorDomain: VPN configuration failed"

        XCTAssertFalse(app.statusText.lowercased().contains("vpn"))
        XCTAssertTrue(app.statusText.contains("AnyConnect"))
    }

    func testStatusTextSummarizesAnyConnectRejectedSession() {
        let engine = NoopTunnelEngine()
        let app = AppState(engine: engine, persistence: makePersistence())
        engine.lastError = "连接启动失败\n诊断：stage=engine_failed, code=2, error=anyconnect dial: AnyConnect connect: tunnel negotiation failed 401 Cookie is not acceptable"

        app.language = .zh
        XCTAssertEqual(app.statusText, "VPN 网关拒绝了本次连接")
        app.language = .en
        XCTAssertEqual(app.statusText, "VPN gateway rejected this connection")
    }

    func testCancelledConnectDoesNotOverwriteVisibleError() {
        let engine = NoopTunnelEngine()
        let manager = CancellingTunnelManager()
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = Profile.bootstrap()
        profile.lines[1].vpnServer = "gateway.example.com"
        profile.lines[1].vpnUsername = "tester"
        profile.lines[1].vpnPassword = "secret"
        profile.scenarios = [Scenario(id: "test-scenario", name: "Test", defaultLineID: "vpn")]
        profile.activeScenarioID = "test-scenario"
        app.profile = profile
        engine.lastError = "keep this message"

        app.connect()

        XCTAssertEqual(engine.lastError, "keep this message")
    }

    func testDisconnectWithManagerUsesOnlySystemStop() {
        let engine = DisconnectSpyEngine()
        let manager = CancellingTunnelManager()
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())

        app.disconnect()

        XCTAssertEqual(manager.stopCallCount, 1)
        XCTAssertEqual(engine.stopCallCount, 0)
        XCTAssertNil(engine.lastError)
    }

    func testDisconnectWithoutManagerFallsBackToEngineStop() {
        let engine = DisconnectSpyEngine()
        let app = AppState(engine: engine, persistence: makePersistence())

        app.disconnect()

        XCTAssertEqual(engine.stopCallCount, 1)
        XCTAssertEqual(engine.lastError, "extension did not respond")
    }

    func testTunnelStartOperationStateReplacesAndCancelsExactlyOnce() throws {
        var state = TunnelStartOperationState()
        let first = StartCompletionRecorder()
        let second = StartCompletionRecorder()

        let firstRegistration = state.begin { first.record($0) }
        XCTAssertNil(firstRegistration.cancelled)
        let secondRegistration = state.begin { second.record($0) }
        secondRegistration.cancelled?(.failure(CancellationError()))

        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first.cancellationCount, 1)
        XCTAssertNil(state.finish(firstRegistration.id))
        let secondCompletion = try XCTUnwrap(state.finish(secondRegistration.id))
        secondCompletion(.success(()))
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(second.successCount, 1)
        XCTAssertNil(state.finish(secondRegistration.id))
        XCTAssertNil(state.cancel())
    }

    func testTunnelStartOperationStateCancelsPreparationExactlyOnce() throws {
        var state = TunnelStartOperationState()
        let recorder = StartCompletionRecorder()
        let registration = state.begin { recorder.record($0) }

        let cancelled = try XCTUnwrap(state.cancel())
        cancelled(.failure(CancellationError()))

        XCTAssertEqual(recorder.count, 1)
        XCTAssertEqual(recorder.cancellationCount, 1)
        XCTAssertFalse(state.isCurrent(registration.id))
        XCTAssertNil(state.finish(registration.id))
        XCTAssertEqual(recorder.count, 1)
    }

    func testConfigGenerationQueueIsFIFOAndNeverRunsConcurrentWork() {
        let queue = TunnelConfigGenerationQueue(label: "test.config-generation." + UUID().uuidString)
        let probe = GenerationQueueProbe()

        for index in 0..<8 {
            probe.prepare()
            queue.submit {
                probe.execute(index: index)
            }
        }

        XCTAssertEqual(probe.wait(), .success)
        let snapshot = probe.snapshot
        XCTAssertEqual(snapshot.maxInFlight, 1)
        XCTAssertEqual(snapshot.completionOrder, Array(0..<8))
    }

    func testCancelledQueuedGenerationResultDoesNotAdvanceReplacement() {
        var state = TunnelStartOperationState()
        let oldCompletion = StartCompletionRecorder()
        let replacementCompletion = StartCompletionRecorder()
        let queue = TunnelConfigGenerationQueue(label: "test.config-generation.cancel." + UUID().uuidString)
        let probe = GenerationQueueProbe()

        let old = state.begin { oldCompletion.record($0) }
        probe.prepare()
        queue.submit {
            probe.execute(index: 0, waitForRelease: true)
        }
        XCTAssertEqual(probe.waitUntilBlockedWorkStarts(), .success)

        let replacement = state.begin { replacementCompletion.record($0) }
        replacement.cancelled?(.failure(CancellationError()))
        probe.prepare()
        queue.submit {
            probe.execute(index: 1)
        }

        probe.releaseBlockedWork()
        XCTAssertEqual(probe.wait(), .success)
        let operations = [old.id, replacement.id]
        let advancingResults = probe.snapshot.completionOrder.compactMap { index in
            state.isCurrent(operations[index]) ? operations[index] : nil
        }
        XCTAssertEqual(advancingResults, [replacement.id])
        XCTAssertEqual(oldCompletion.cancellationCount, 1)
        XCTAssertNil(state.finish(old.id))
        state.finish(replacement.id)?(.success(()))
        XCTAssertEqual(replacementCompletion.successCount, 1)
    }

    #if targetEnvironment(simulator)
    func testActiveScenarioRejectsMultipleAnyConnectLines() {
        let engine = FakeTunnelEngine()
        let manager = FakeTunnelManager(engine: engine)
        engine.retain(manager: manager)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())

        var profile = Profile.bootstrap()
        profile.lines[1].vpnServer = "a.example.com"
        profile.lines[1].vpnUsername = "tester-a"
        profile.lines[1].vpnPassword = "secret-a"
        profile.lines.append(Line(
            id: "vpn-b",
            name: "AnyConnect B",
            type: "vpn",
            vpnServer: "b.example.com",
            vpnUsername: "tester-b",
            vpnPassword: "secret-b"
        ))
        profile.scenarios = [
            Scenario(
                id: "test-scenario",
                name: "Test",
                bindings: [RuleBinding(ruleSetID: "internal", lineID: "vpn-b")],
                defaultLineID: "vpn"
            ),
        ]
        profile.activeScenarioID = "test-scenario"
        app.profile = profile

        XCTAssertEqual(app.activeAnyConnectLineIDs, Set(["vpn", "vpn-b"]))
        XCTAssertFalse(app.canConnect)
        XCTAssertTrue(app.activeConfigurationIssues.contains { $0.contains("只能使用一条") || $0.contains("only one") })

        app.profile.scenarios[0].bindings[0].lineID = "vpn"
        app.profile.ensureConnectivityTestConfiguration()
        XCTAssertEqual(app.activeAnyConnectLineIDs, Set(["vpn"]))
        XCTAssertTrue(app.canConnect)

        guard let internalBindingIndex = app.profile.scenarios[0].bindings.firstIndex(where: {
            $0.ruleSetID == "internal"
        }) else {
            return XCTFail("internal binding missing")
        }
        app.profile.scenarios[0].bindings[internalBindingIndex].lineID = "vpn-b"
        if let index = app.profile.ruleSets.firstIndex(where: { $0.id == "internal" }) {
            app.profile.ruleSets[index].enabled = false
        }
        XCTAssertEqual(app.activeAnyConnectLineIDs, Set(["vpn"]))
        XCTAssertTrue(app.canConnect)
    }
    #endif

    func testTailscaleOnlyAndMixedScenariosCanConnect() {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())

        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tailscale-home",
            name: "Tailscale Home",
            type: "tailscale",
            enabled: true,
            tailscaleExitNode: "100.64.0.8",
            tailscaleAuthenticated: true
        ))
        profile.tailscale.hostname = "xdial-mobile"
        profile.ruleSets = [RuleSet(
            id: "internal",
            name: "Internal",
            type: "manual",
            domains: ["internal.example"]
        )]
        profile.scenarios = [Scenario(
            id: "tailscale-scenario",
            name: "Tailscale",
            defaultLineID: "tailscale-home"
        )]
        profile.activeScenarioID = "tailscale-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertEqual(app.activeTailscaleLineIDs, Set(["tailscale-home"]))
        XCTAssertTrue(app.canConnect, app.activeConfigurationIssues.joined(separator: "\n"))

        guard let anyConnectIndex = app.profile.lines.firstIndex(where: { $0.id == "vpn" }) else {
            return XCTFail("bootstrap AnyConnect line missing")
        }
        app.profile.lines[anyConnectIndex].vpnServer = "gateway.example.com"
        app.profile.lines[anyConnectIndex].vpnUsername = "tester"
        app.profile.lines[anyConnectIndex].vpnPassword = "secret"
        app.profile.scenarios[0].bindings = [RuleBinding(ruleSetID: "internal", lineID: "vpn")]
        app.profile.ensureConnectivityTestConfiguration()

        XCTAssertEqual(app.activeAnyConnectLineIDs, Set(["vpn"]))
        XCTAssertTrue(app.canConnect)
    }

    func testConnectedTailscaleStatusUsesGeneratedEndpointTag() async {
        let engine = RuntimeSpyEngine()
        engine.tailscaleResult = .success(TailscaleRuntimeStatus(
            backendState: "NeedsLogin",
            authURL: "https://login.tailscale.com/a/test",
            exitNodes: [TailscaleRuntimeExitNode(
                id: "exit-a",
                name: "Home",
                ip: "100.64.0.8",
                online: true,
                os: "macOS"
            )]
        ))
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = configuredProfile()
        profile.lines.append(Line(
            id: "tailscale-home",
            name: "Tailscale Home",
            type: "tailscale",
            enabled: true,
            tailscaleExitNode: "100.64.0.8",
            tailscaleAuthenticated: true
        ))
        profile.scenarios = [Scenario(
            id: "tailscale-scenario",
            name: "Tailscale",
            defaultLineID: "tailscale-home"
        )]
        profile.activeScenarioID = "tailscale-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile
        app.connect()
        await Task.yield()

        let result: Result<TailscaleRuntimeStatus, Error> = await withCheckedContinuation { continuation in
            app.refreshTailscaleStatus(lineID: "tailscale-home") {
                continuation.resume(returning: $0)
            }
        }

        guard case .success(let status) = result else {
            return XCTFail("Tailscale status request failed")
        }
        XCTAssertEqual(engine.tailscaleEndpointTags, ["tailscale-tailscale-home"])
        XCTAssertEqual(status.backendState, "NeedsLogin")
        XCTAssertEqual(status.exitNodes.first?.ip, "100.64.0.8")
    }

    func testTailscaleActionRequiredKeepsRuntimeQueryableLocksConfigurationAndCanDisconnect() async {
        let engine = RuntimeSpyEngine()
        engine.tailscaleResult = .success(TailscaleRuntimeStatus(
            backendState: "NeedsLogin",
            authURL: "https://login.tailscale.com/a/test",
            exitNodes: []
        ))
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tail",
            name: "Tail",
            type: "tailscale",
            tailscaleExitNode: "100.64.0.8",
            tailscaleAuthenticated: true
        ))
        profile.scenarios = [Scenario(id: "tail-scenario", name: "Tail", defaultLineID: "tail")]
        profile.activeScenarioID = "tail-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        app.connect()
        await Task.yield()
        XCTAssertEqual(manager.startCallCount, 1)
        engine.setStatus("action-required")
        await Task.yield()

        XCTAssertTrue(app.requiresUserAction)
        XCTAssertTrue(app.hasActiveTunnel)
        XCTAssertFalse(app.isConnected)
        XCTAssertFalse(app.canConnect)
        XCTAssertFalse(app.canMutateConfiguration)
        XCTAssertTrue(app.statusText.contains("Tailscale"))
        XCTAssertTrue(app.statusText.contains("登录") || app.statusText.contains("Sign-in"))

        let originalScenarioCount = app.profile.scenarios.count
        app.createScenario(from: .blank, named: "Must Not Be Added")
        XCTAssertEqual(app.profile.scenarios.count, originalScenarioCount)

        let result: Result<TailscaleRuntimeStatus, Error> = await withCheckedContinuation {
            continuation in
            app.refreshTailscaleStatus(lineID: "tail") {
                continuation.resume(returning: $0)
            }
        }
        guard case .success(let status) = result else {
            return XCTFail("active Tailscale endpoint must remain queryable while sign-in is required")
        }
        XCTAssertEqual(status.backendState, "NeedsLogin")

        app.disconnect()
        XCTAssertEqual(manager.stopCallCount, 1)
        XCTAssertFalse(app.hasActiveTunnel)
    }

    func testTailscaleActionRequiredPublishesRuntimeAuthRequestAndClearsAfterLogin() async {
        let engine = RuntimeSpyEngine()
        engine.tailscaleResult = .success(TailscaleRuntimeStatus(
            backendState: "NeedsLogin",
            authURL: "https://login.tailscale.com/a/runtime-token",
            exitNodes: []
        ))
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tail",
            name: "Home Tailnet",
            type: "tailscale",
            tailscaleExitNode: "100.64.0.8",
            tailscaleAuthenticated: true
        ))
        profile.lines.append(Line(
            id: "tail-running",
            name: "Running Tailnet",
            type: "tailscale",
            tailscaleAuthenticated: true
        ))
        profile.scenarios = [Scenario(id: "tail-scenario", name: "Tail", defaultLineID: "tail")]
        profile.activeScenarioID = "tail-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile
        engine.tailscaleResultsByEndpointTag = [
            "tailscale-tail": .success(TailscaleRuntimeStatus(
                backendState: "NeedsLogin",
                authURL: "https://login.tailscale.com/a/runtime-token",
                exitNodes: []
            )),
            "tailscale-tail-running": .success(TailscaleRuntimeStatus(
                backendState: "Running",
                authURL: "",
                exitNodes: []
            )),
        ]

        app.connect()
        await Task.yield()
        XCTAssertEqual(manager.startCallCount, 1)
        engine.setStatus("action-required")

        for _ in 0..<20 where app.tailscaleAuthRequests.count != 1
            || app.tailscaleAuthRequests.first?.lineID != "tail" {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(app.tailscaleAuthRequests, [
            TailscaleAuthRequest(
                lineID: "tail",
                lineName: "Home Tailnet"
            ),
        ])
        XCTAssertEqual(
            Set(engine.tailscaleEndpointTags),
            Set(["tailscale-tail", "tailscale-tail-running"])
        )

        XCTAssertTrue(app.applyTailscaleRuntimeStatus(
            lineID: "tail",
            status: TailscaleRuntimeStatus(
                backendState: "NeedsLogin",
                authURL: "https://login.tailscale.com/a/runtime-token",
                exitNodes: []
            )
        ))
        XCTAssertFalse(
            app.profile.lines.first(where: { $0.id == "tail" })?.tailscaleAuthenticated ?? true
        )
        engine.setStatus("connected")
        await Task.yield()
        XCTAssertTrue(app.tailscaleAuthRequests.isEmpty)
        XCTAssertTrue(
            app.profile.lines.first(where: { $0.id == "tail" })?.tailscaleAuthenticated == true
        )
        XCTAssertFalse(app.hasPendingRuntimeChanges)

        app.disconnect()
        XCTAssertEqual(engine.status, "disconnected")
        app.connect()
        XCTAssertEqual(manager.startCallCount, 2)
    }

    func testTailscaleAuthRequestQueriesOnlyEnabledGeneratedLines() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tail",
            name: "Tail",
            type: "tailscale",
            tailscaleExitNode: "100.64.0.8",
            tailscaleAuthenticated: true
        ))
        profile.lines.append(Line(
            id: "tail-disabled",
            name: "Disabled Tail",
            type: "tailscale",
            enabled: false
        ))
        profile.scenarios = [Scenario(id: "tail-scenario", name: "Tail", defaultLineID: "tail")]
        profile.activeScenarioID = "tail-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        app.connect()
        await Task.yield()
        XCTAssertEqual(manager.startCallCount, 1)
        engine.tailscaleResult = .success(TailscaleRuntimeStatus(
            backendState: "NeedsLogin",
            authURL: "",
            exitNodes: []
        ))
        engine.setStatus("action-required")
        for _ in 0..<20 where app.tailscaleAuthRequests.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(app.tailscaleAuthRequests, [
            TailscaleAuthRequest(lineID: "tail", lineName: "Tail"),
        ])
        XCTAssertEqual(engine.tailscaleEndpointTags, ["tailscale-tail"])
    }

    func testBeginTailscaleLoginUsesGeneratedRuntimeEndpoint() async {
        let engine = RuntimeSpyEngine()
        engine.tailscaleResult = .success(TailscaleRuntimeStatus(
            backendState: "NeedsLogin",
            authURL: "https://login.tailscale.com/a/fresh-token",
            exitNodes: []
        ))
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tail",
            name: "Tail",
            type: "tailscale",
            tailscaleExitNode: "100.64.0.8",
            tailscaleAuthenticated: true
        ))
        profile.scenarios = [Scenario(id: "tail-scenario", name: "Tail", defaultLineID: "tail")]
        profile.activeScenarioID = "tail-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        app.connect()
        await Task.yield()
        XCTAssertEqual(manager.startCallCount, 1)
        engine.setStatus("action-required")
        try? await Task.sleep(for: .milliseconds(10))

        let result: Result<TailscaleRuntimeStatus, Error> = await withCheckedContinuation {
            continuation in
            app.beginTailscaleLogin(lineID: "tail") {
                continuation.resume(returning: $0)
            }
        }
        guard case .success(let status) = result else {
            return XCTFail("explicit Tailscale sign-in did not return runtime state")
        }
        XCTAssertEqual(status.authURL, "https://login.tailscale.com/a/fresh-token")
        XCTAssertEqual(engine.tailscaleLoginEndpointTags, ["tailscale-tail"])
    }

    func testRestoredTailscaleActionRequiredRebuildsRuntimeSnapshotBeforeLogin() async {
        let engine = RuntimeSpyEngine()
        engine.tailscaleResult = .success(TailscaleRuntimeStatus(
            backendState: "NeedsLogin",
            authURL: "https://login.tailscale.com/a/restored-token",
            exitNodes: []
        ))
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = Profile.bootstrap()
        profile.lines.append(Line(id: "tail", name: "Tail", type: "tailscale"))
        profile.scenarios = [Scenario(id: "tail-scenario", name: "Tail", defaultLineID: "tail")]
        profile.activeScenarioID = "tail-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        engine.setStatus("action-required")
        await Task.yield()

        XCTAssertEqual(app.tailscaleAuthRequests, [
            TailscaleAuthRequest(lineID: "tail", lineName: "Tail"),
        ])
        let result: Result<TailscaleRuntimeStatus, Error> = await withCheckedContinuation {
            continuation in
            app.beginTailscaleLogin(lineID: "tail") {
                continuation.resume(returning: $0)
            }
        }
        guard case .success(let status) = result else {
            return XCTFail("restored Tailscale sign-in did not reach the runtime endpoint")
        }
        XCTAssertEqual(status.authURL, "https://login.tailscale.com/a/restored-token")
        XCTAssertEqual(engine.tailscaleLoginEndpointTags, ["tailscale-tail"])
    }

    func testTailscaleExitSelectionPersistsOfflineAndMarksConnectedReconnect() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let persistence = makePersistence()
        let app = AppState(engine: engine, tunnelManager: manager, persistence: persistence)
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tail",
            name: "Tail",
            type: "tailscale",
            tailscaleAuthenticated: true
        ))
        profile.scenarios = [Scenario(id: "tail-scenario", name: "Tail", defaultLineID: "tail")]
        profile.activeScenarioID = "tail-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile

        XCTAssertTrue(app.updateTailscaleExitSelection(
            lineID: "tail",
            selected: "100.64.0.8"
        ))
        XCTAssertEqual(
            app.profile.lines.first(where: { $0.id == "tail" })?.tailscaleExitNode,
            "100.64.0.8"
        )

        let restoredEngine = RuntimeSpyEngine()
        let restoredManager = RuntimeSpyManager(engine: restoredEngine)
        let restored = AppState(
            engine: restoredEngine,
            tunnelManager: restoredManager,
            persistence: persistence
        )
        XCTAssertEqual(
            restored.profile.lines.first(where: { $0.id == "tail" })?.tailscaleExitNode,
            "100.64.0.8"
        )

        app.connect()
        await Task.yield()
        XCTAssertTrue(app.updateTailscaleExitSelection(
            lineID: "tail",
            selected: "100.64.0.9"
        ))
        XCTAssertTrue(app.hasPendingRuntimeChanges)

        engine.setStatus("action-required")
        await Task.yield()
        XCTAssertFalse(app.updateTailscaleExitSelection(
            lineID: "tail",
            selected: "100.64.0.10"
        ))
        XCTAssertEqual(
            app.profile.lines.first(where: { $0.id == "tail" })?.tailscaleExitNode,
            "100.64.0.9"
        )
    }

    func testLegacyVerifiedTailscalePreservesLoginWhenExitNodeChanges() {
        let app = AppState(engine: NoopTunnelEngine(), persistence: makePersistence())
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tail",
            name: "Tail",
            type: "tailscale",
            verified: true,
            tailscaleExitNode: "100.64.0.8"
        ))
        app.profile = profile

        XCTAssertTrue(app.updateTailscaleExitSelection(
            lineID: "tail",
            selected: "100.64.0.9"
        ))
        let updated = app.profile.lines.first(where: { $0.id == "tail" })
        XCTAssertEqual(updated?.tailscaleExitNode, "100.64.0.9")
        XCTAssertEqual(updated?.verified, false)
        XCTAssertEqual(updated?.tailscaleAuthenticated, true)
    }

    func testLegacyVerifiedTailscaleMigratesToDedicatedLoginStateOnReload() {
        let persistence = makePersistence()
        let original = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "tail",
            name: "Tail",
            type: "tailscale",
            verified: true,
            tailscaleExitNode: "100.64.0.8"
        ))
        original.profile = profile
        XCTAssertTrue(original.save())

        let restored = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        let line = restored.profile.lines.first(where: { $0.id == "tail" })
        XCTAssertEqual(line?.tailscaleAuthenticated, true)
        XCTAssertFalse(
            restored.routeLineConfigurationIssues(line ?? Line(
                id: "missing",
                name: "Missing",
                type: "tailscale"
            )).contains { $0.contains("登录") || $0.contains("sign-in") }
        )
    }

    func testEveryGeneratedTailscaleEndpointIsQueryableWhileActionIsRequired() async {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: makePersistence())
        var profile = Profile.bootstrap()
        profile.lines.append(Line(id: "tail-active", name: "Active", type: "tailscale"))
        profile.lines.append(Line(id: "tail-unused", name: "Unused", type: "tailscale"))
        profile.scenarios = [Scenario(id: "tail-scenario", name: "Tail", defaultLineID: "tail-active")]
        profile.activeScenarioID = "tail-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile
        app.connect()
        await Task.yield()
        engine.setStatus("action-required")
        await Task.yield()
        let expectedEndpointTags = [
            "tailscale-tail-active",
            "tailscale-tail-unused",
        ]
        XCTAssertEqual(engine.tailscaleEndpointTags, expectedEndpointTags)

        for lineID in ["tail-active", "tail-unused"] {
            let result: Result<TailscaleRuntimeStatus, Error> = await withCheckedContinuation {
                continuation in
                app.refreshTailscaleStatus(lineID: lineID) {
                    continuation.resume(returning: $0)
                }
            }
            guard case .success(let status) = result else {
                return XCTFail("globally generated endpoint must remain queryable")
            }
            XCTAssertEqual(status.backendState, "Running")
        }
        XCTAssertEqual(
            Array(engine.tailscaleEndpointTags.suffix(expectedEndpointTags.count)),
            expectedEndpointTags
        )
    }

    func testActiveRouteSummaryIncludesSubscriptionAndIgnoresDisabledRuleBinding() {
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "proxy-disabled-rule",
            name: "Should Not Appear",
            type: "trojan",
            trojanServer: "proxy.example.com",
            trojanPassword: "secret"
        ))
        profile.ruleSets.append(RuleSet(
            id: "disabled-rule",
            name: "Disabled",
            type: "manual",
            enabled: false,
            domains: ["disabled.example"]
        ))
        profile.subscriptions = [Subscription(
            id: "sub-main",
            name: "Main Subscription",
            url: "https://example.com/sub",
            lines: [Line(
                id: "sub-node",
                name: "Node",
                type: "trojan",
                trojanServer: "node.example.com",
                trojanPassword: "secret"
            )]
        )]
        profile.scenarios = [Scenario(
            id: "sub-scenario",
            name: "Subscription",
            bindings: [
                RuleBinding(ruleSetID: "disabled-rule", lineID: "proxy-disabled-rule"),
            ],
            defaultSubscriptionID: "sub-main"
        )]
        profile.ensureConnectivityTestConfiguration()

        let targets = profile.activeRouteTargetSummaries(for: profile.scenarios[0])

        XCTAssertTrue(targets.contains {
            $0.id == "sub:sub-main" && $0.name == "Main Subscription"
                && $0.isSubscription
        })
        XCTAssertTrue(targets.contains { $0.id == "port:direct" })
        XCTAssertFalse(targets.contains { $0.name == "Should Not Appear" })
    }

    func testGoEngineRequestsAndDecodesTailscaleStatus() async {
        let engine = GoEngine()
        let session = TailscaleStatusSession()
        engine.session = session

        let result: Result<TailscaleRuntimeStatus, Error> = await withCheckedContinuation { continuation in
            engine.tailscaleStatus(endpointTag: "tailscale-home") {
                continuation.resume(returning: $0)
            }
        }

        guard case .success(let status) = result else {
            return XCTFail("GoEngine did not decode Tailscale status")
        }
        XCTAssertEqual(session.request["cmd"], "tailscale-status")
        XCTAssertEqual(session.request["endpoint_tag"], "tailscale-home")
        XCTAssertEqual(status.backendState, "Running")
        XCTAssertEqual(status.exitNodes.first?.name, "Home")
    }

    func testGoEngineBeginsInteractiveTailscaleLogin() async {
        let engine = GoEngine()
        let session = TailscaleStatusSession()
        engine.session = session

        let result: Result<TailscaleRuntimeStatus, Error> = await withCheckedContinuation {
            continuation in
            engine.beginTailscaleLogin(endpointTag: "tailscale-home") {
                continuation.resume(returning: $0)
            }
        }

        guard case .success(let status) = result else {
            return XCTFail("GoEngine did not decode refreshed Tailscale login status")
        }
        XCTAssertEqual(session.request["cmd"], "tailscale-begin-login")
        XCTAssertEqual(session.request["endpoint_tag"], "tailscale-home")
        XCTAssertEqual(status.backendState, "Running")
    }

    func testDeletingReferencedSubscriptionFailsClosed() {
        let app = AppState(engine: NoopTunnelEngine(), persistence: makePersistence())
        var profile = Profile.bootstrap()
        profile.subscriptions = [
            Subscription(id: "sub-1", name: "Example", url: "https://example.com/sub")
        ]
        profile.scenarios = [
            Scenario(id: "scenario-1", name: "Example", defaultSubscriptionID: "sub-1")
        ]
        profile.activeScenarioID = "scenario-1"
        app.profile = profile

        app.deleteSubscription("sub-1")

        XCTAssertTrue(app.profile.subscriptions.isEmpty)
        guard let scenario = app.profile.scenarios.first else {
            XCTFail("Deleting a subscription must not remove its referencing scenario")
            return
        }
        XCTAssertEqual(scenario.defaultSubscriptionID, "sub-1")
        XCTAssertEqual(scenario.defaultLineID, "")
        XCTAssertTrue(app.activeConfigurationIssues.contains { $0.contains("订阅已删除") || $0.contains("deleted subscription") })
    }

    func testSaveKeepsRemoteAddressesOutOfUserDefaults() throws {
        let persistence = makePersistence()
        let app = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        app.profile.lines[1].vpnServer = "https://gateway.example.com/private-path?token=server-secret"
        app.profile.lines[1].vpnUsername = "private-account-name"
        app.profile.lines[1].vpnPassword = "private-account-password"
        app.profile.ruleSets = [
            RuleSet(
                id: "remote-secret",
                name: "Remote",
                type: "url",
                url: "https://example.com/rules/path-secret?token=rule-secret"
            ),
        ]
        var subscription = Subscription(
                id: "sub-secret",
                name: "Secret",
                url: "https://example.com/list?token=must-not-be-in-defaults"
        )
        subscription.testURL = "https://example.com/check?token=test-secret"
        subscription.geoIPRuleSetURLTemplate =
            "https://example.com/geo/{code}.srs?token=geo-secret"
        app.profile.subscriptions = [subscription]

        XCTAssertTrue(app.save())

        let savedData = try XCTUnwrap(persistence.defaults.data(forKey: persistence.profileKey))
        let savedEnvelope = try JSONDecoder().decode(ProfilePersistenceEnvelope.self, from: savedData)
        let savedProfile = savedEnvelope.profile
        XCTAssertEqual(savedProfile.ruleSets[0].url, "")
        XCTAssertEqual(savedProfile.subscriptions[0].url, "")
        XCTAssertEqual(savedProfile.subscriptions[0].testURL, "")
        XCTAssertEqual(
            savedProfile.subscriptions[0].geoIPRuleSetURLTemplate,
            ""
        )
        XCTAssertEqual(savedProfile.lines[1].vpnServer, "")
        let savedJSON = try XCTUnwrap(String(data: savedData, encoding: .utf8))
        XCTAssertFalse(savedJSON.contains("path-secret"))
        XCTAssertFalse(savedJSON.contains("rule-secret"))
        XCTAssertFalse(savedJSON.contains("must-not-be-in-defaults"))
        XCTAssertFalse(savedJSON.contains("test-secret"))
        XCTAssertFalse(savedJSON.contains("geo-secret"))
        XCTAssertFalse(savedJSON.contains("private-account-name"))
        XCTAssertFalse(savedJSON.contains("private-account-password"))
        XCTAssertFalse(savedJSON.contains("gateway.example.com"))
        XCTAssertFalse(savedJSON.contains("private-path"))
        XCTAssertFalse(savedJSON.contains("server-secret"))
        XCTAssertEqual(app.profile.ruleSets[0].url, "https://example.com/rules/path-secret?token=rule-secret")
        XCTAssertEqual(app.profile.subscriptions[0].url, "https://example.com/list?token=must-not-be-in-defaults")
        XCTAssertEqual(app.profile.subscriptions[0].testURL, "https://example.com/check?token=test-secret")
        XCTAssertEqual(
            app.profile.subscriptions[0].geoIPRuleSetURLTemplate,
            "https://example.com/geo/{code}.srs?token=geo-secret"
        )

        let reloaded = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        XCTAssertEqual(
            reloaded.profile.lines[1].vpnServer,
            "https://gateway.example.com/private-path?token=server-secret"
        )
        XCTAssertEqual(reloaded.profile.lines[1].vpnUsername, "private-account-name")
        XCTAssertEqual(reloaded.profile.lines[1].vpnPassword, "private-account-password")
        XCTAssertEqual(
            reloaded.profile.subscriptions[0].geoIPRuleSetURLTemplate,
            "https://example.com/geo/{code}.srs?token=geo-secret"
        )
    }

    func testCloudSyncDefaultsOnAndWaitsForTheCurrentNotice() async {
        let prefs = makePersistence().defaults
        let sync = ConfigurationSync(defaults: prefs)
        let started = expectation(description: "First sync after confirming the notice")
        var captures = 0
        sync.configure(noticeAccepted: false, capture: {
            captures += 1
            started.fulfill()
            throw CancellationError() // Exercise scheduling without contacting iCloud.
        }, apply: { _ in XCTFail("No cloud data expected") })

        XCTAssertTrue(sync.enabled)
        await sync.sync()
        XCTAssertEqual(captures, 0)
        sync.acceptNotice()
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(captures, 1)
        sync.setEnabled(false)
    }

    func testCloudSyncRemembersOptOutAcrossLaunchesAndNoticeUpdates() async {
        let prefs = makePersistence().defaults
        let first = ConfigurationSync(defaults: prefs)
        first.setEnabled(false)
        for accepted in [false, true] {
            let next = ConfigurationSync(defaults: prefs)
            next.configure(noticeAccepted: accepted, capture: {
                XCTFail("A persisted opt-out must prevent any upload or download")
                throw CancellationError()
            }, apply: { _ in XCTFail("No cloud data expected") })
            next.acceptNotice()
            XCTAssertFalse(next.enabled)
            await next.sync()
            await Task.yield()
        }
        first.setEnabled(true)
        XCTAssertTrue(ConfigurationSync(defaults: prefs).enabled)
        first.setEnabled(false)
    }

    func testCloudProfileSurvivesMobileSaveReloadAndTunnelPreparation() throws {
        let persistence = makePersistence()
        let app = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        var incoming = Profile()
        var proxy = Line(id: "tls", name: "TLS", type: "anytls")
        proxy.anytlsServer = "proxy.example.test"
        proxy.anytlsPassword = "fixture-private-password"
        proxy.nativeOptions = .object(["tls": .object(["enabled": .bool(true)])])
        var pool = Line(id: "pool", name: "Pool", type: "selector")
        pool.groupMembers = ["tls"]
        pool.groupDefault = "tls"
        incoming.lines = [Line(id: "direct", name: "直连", type: "direct", verified: true), proxy, pool]
        let signedURL = "https://example.test/fixture-private-url"
        var domain = RuleSet(id: "domain", name: "Domain", type: "native")
        domain.nativeRule = .object(["domain_suffix": .array([.string("example.test")])])
        incoming.ruleSets = [RuleSet(id: "rules", name: "Rules", type: "group", conditions: [
            domain, RuleSet(id: "remote", name: "Remote", type: "url", url: signedURL, format: "binary", fetchLineID: "tls")
        ])]
        incoming.scenarios = [Scenario(id: "work", name: "Work", matchSSIDs: ["Work Wi-Fi"],
            bindings: [RuleBinding(ruleSetID: "rules", lineID: "pool", conditionIDs: ["domain"])],
            defaultLineID: "pool", matchOrder: ["domain"])]
        incoming.activeScenarioID = "work"
        try app.applyCloudConfiguration(CloudConfiguration(profile: incoming, settings: [:]))
        let stored = try XCTUnwrap(persistence.defaults.data(forKey: persistence.profileKey))
        let plaintext = String(decoding: stored, as: UTF8.self)
        XCTAssertFalse(plaintext.contains("fixture-private"))
        let reloaded = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        XCTAssertEqual(try reloaded.cloudConfiguration().profile, incoming)
        XCTAssertEqual(reloaded.activeConfigurationIssues, [])
        let profile = reloaded.profile
        XCTAssertEqual(profile.scenarios.first?.matchOrder, [RuleSet.connectivityDirectID, RuleSet.connectivityOutboundID, "domain"])
        let json = String(decoding: try CloudConfiguration.encode(profile), as: UTF8.self)
        let plan = try TunnelAcceptancePlan.make(profile: profile, profileJSON: json, anyConnect: nil)
        XCTAssertEqual(plan.currentRouteTag, "proxy-pool")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = try TunnelManager.generateStartSession(profileJSON: json, server: "", basePath: dir.path,
            scenarioID: "work", scenarioName: "Work", cachedOnly: true).get()
        XCTAssertTrue(session.configJSON.contains("example.test"))
        XCTAssertTrue(session.configJSON.contains("proxy-pool"))
        XCTAssertFalse(session.configJSON.contains("fixture-private-url"))
    }

    func testPlaintextEnvelopeIsRewrittenIntoSecureVault() throws {
        let persistence = makePersistence()
        let legacyRevision = "plaintext-envelope-revision"
        var stored = Profile.bootstrap()
        stored.lines[1].vpnServer = "gateway.example.com"
        stored.lines[1].vpnUsername = "plaintext-user"
        stored.lines[1].vpnPassword = "plaintext-password"
        stored.ruleSets = [
            RuleSet(
                id: "remote-rule",
                name: "Remote",
                type: "url",
                url: "https://example.com/private-rules"
            ),
        ]
        persistence.defaults.set(
            try JSONEncoder().encode(
                ProfilePersistenceEnvelope(revision: legacyRevision, profile: stored)
            ),
            forKey: persistence.profileKey
        )
        XCTAssertEqual(
            KeychainStore.saveVault(
                values: [:],
                revision: legacyRevision,
                context: persistence.keychain
            ),
            .success
        )

        let app = AppState(engine: NoopTunnelEngine(), persistence: persistence)

        XCTAssertFalse(app.persistenceRequiresRecovery)
        XCTAssertEqual(app.profile.lines[1].vpnUsername, "plaintext-user")
        XCTAssertEqual(app.profile.lines[1].vpnPassword, "plaintext-password")
        XCTAssertEqual(app.profile.ruleSets[0].url, "https://example.com/private-rules")

        let savedData = try XCTUnwrap(persistence.defaults.data(forKey: persistence.profileKey))
        let savedEnvelope = try JSONDecoder().decode(ProfilePersistenceEnvelope.self, from: savedData)
        XCTAssertNotEqual(savedEnvelope.revision, legacyRevision)
        XCTAssertEqual(savedEnvelope.profile.lines[1].vpnServer, "")
        XCTAssertEqual(savedEnvelope.profile.lines[1].vpnUsername, "")
        XCTAssertEqual(savedEnvelope.profile.lines[1].vpnPassword, "")
        XCTAssertEqual(savedEnvelope.profile.ruleSets[0].url, "")

        guard case .available(let vaultEnvelope, _) = KeychainStore.loadVaultState(
            context: persistence.keychain
        ) else {
            return XCTFail("rewritten secure vault missing")
        }
        XCTAssertEqual(vaultEnvelope.revision, savedEnvelope.revision)
        XCTAssertTrue(vaultEnvelope.values.values.contains("gateway.example.com"))
        XCTAssertTrue(vaultEnvelope.values.values.contains("plaintext-user"))
        XCTAssertTrue(vaultEnvelope.values.values.contains("plaintext-password"))
        XCTAssertTrue(vaultEnvelope.values.values.contains("https://example.com/private-rules"))
    }

    func testSubscriptionParsingRunsWithoutTunnelSession() async {
        let engine = GoEngine()
        let content = """
        proxies:
          - name: Test-SS
            type: ss
            server: node.example.com
            port: 8388
            cipher: aes-256-gcm
            password: test-password
        proxy-groups:
          - name: Proxy
            type: select
            proxies: [Test-SS]
        rules:
          - DOMAIN-SUFFIX,example.com,Proxy
        """

        let result: Result<ParseResult, Error> = await withCheckedContinuation { continuation in
            engine.parseSubscription(url: "", content: content, format: "clash") {
                continuation.resume(returning: $0)
            }
        }

        switch result {
        case .success(let parsed):
            XCTAssertEqual(parsed.lines.count, 1)
            XCTAssertEqual(parsed.lines.first?.type, "shadowsocks")
            XCTAssertEqual(parsed.proxyGroups?.first?.name, "Proxy")
            XCTAssertEqual(parsed.rules?.first?.type, "DOMAIN-SUFFIX")
        case .failure(let error):
            XCTFail("subscription parsing failed: \(error)")
        }
    }

    func testSecureVaultRoundTrip() {
        let persistence = makePersistence()
        let marker = "vault-test-" + UUID().uuidString

        XCTAssertEqual(
            KeychainStore.saveVault(
                values: ["test-marker": marker],
                revision: "revision-a",
                context: persistence.keychain
            ),
            .success
        )
        guard case .available(let envelope, let cleanupRequired) = KeychainStore.loadVaultState(
            context: persistence.keychain
        ) else {
            return XCTFail("secure vault was not readable")
        }
        XCTAssertEqual(envelope.revision, "revision-a")
        XCTAssertEqual(envelope.values["test-marker"], marker)
        XCTAssertFalse(cleanupRequired)
    }

    func testRevisionedVaultWinsOverStaleLegacyFile() throws {
        let persistence = makePersistence()
        XCTAssertEqual(
            KeychainStore.saveVault(
                values: ["credential": "current-keychain-value"],
                revision: "revision-current",
                context: persistence.keychain
            ),
            .success
        )

        let legacyURL = persistence.keychain.legacyVaultFileURL
        try FileManager.default.createDirectory(
            at: legacyURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try JSONEncoder().encode(["credential": "stale-file-value"])
            .write(to: legacyURL, options: [.atomic])

        guard case .available(let envelope, let cleanupRequired) = KeychainStore.loadVaultState(
            context: persistence.keychain
        ) else {
            return XCTFail("revisioned vault did not remain authoritative")
        }
        XCTAssertEqual(envelope.values["credential"], "current-keychain-value")
        XCTAssertFalse(cleanupRequired)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
    }

    func testExplicitlyEmptyVaultDoesNotRestoreLegacyCredential() throws {
        let persistence = makePersistence()
        let legacyAccount = "xdial-line-vpn-vpn"
        let revision = "empty-vault-revision"
        var stored = Profile.bootstrap()
        stored.lines[1].vpnServer = "gateway.example.com"
        stored.lines[1].vpnUsername = ""
        stored.lines[1].vpnPassword = ""
        persistence.defaults.set(
            try JSONEncoder().encode(ProfilePersistenceEnvelope(revision: revision, profile: stored)),
            forKey: persistence.profileKey
        )
        XCTAssertEqual(
            KeychainStore.saveVault(values: [:], revision: revision, context: persistence.keychain),
            .success
        )
        KeychainStore.save(
            password: "must-not-return",
            account: legacyAccount,
            context: persistence.keychain
        )

        let reloaded = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        XCTAssertEqual(reloaded.profile.lines.first(where: { $0.id == "vpn" })?.vpnPassword, "")
        XCTAssertFalse(reloaded.persistenceRequiresRecovery)
    }

    func testStructuredVaultKeysKeepCollidingLegacyIDsSeparate() throws {
        let persistence = makePersistence()
        let app = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "foo-bar",
            name: "Top level",
            type: "shadowsocks",
            ssServer: "top.example.com",
            ssPassword: "top-secret"
        ))
        profile.subscriptions = [
            Subscription(
                id: "foo",
                name: "Subscription",
                url: "https://example.com/subscription",
                lines: [
                    Line(
                        id: "bar",
                        name: "Subscription node",
                        type: "shadowsocks",
                        ssServer: "sub.example.com",
                        ssPassword: "subscription-secret"
                    ),
                ]
            ),
        ]
        app.profile = profile
        XCTAssertTrue(app.save())

        let reloaded = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        XCTAssertEqual(
            reloaded.profile.lines.first(where: { $0.id == "foo-bar" })?.ssPassword,
            "top-secret"
        )
        XCTAssertEqual(
            reloaded.profile.lines.first(where: { $0.id == "foo-bar" })?.ssServer,
            "top.example.com"
        )
        XCTAssertEqual(
            reloaded.profile.subscriptions.first(where: { $0.id == "foo" })?.lines
                .first(where: { $0.id == "bar" })?.ssPassword,
            "subscription-secret"
        )
        XCTAssertEqual(
            reloaded.profile.subscriptions.first(where: { $0.id == "foo" })?.lines
                .first(where: { $0.id == "bar" })?.ssServer,
            "sub.example.com"
        )
    }

    func testProfileAndVaultRevisionMismatchFailsClosed() throws {
        let persistence = makePersistence()
        var stored = Profile.bootstrap()
        stored.lines[1].vpnServer = "gateway.example.com"
        persistence.defaults.set(
            try JSONEncoder().encode(ProfilePersistenceEnvelope(revision: "profile-revision", profile: stored)),
            forKey: persistence.profileKey
        )
        XCTAssertEqual(
            KeychainStore.saveVault(
                values: ["unrelated": "secret"],
                revision: "vault-revision",
                context: persistence.keychain
            ),
            .success
        )

        let app = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        XCTAssertTrue(app.persistenceRequiresRecovery)
        XCTAssertNotNil(app.addDirectWiFiScenario(name: "Home", ssid: "Home"))
        XCTAssertNil(app.scenarioForWiFi("Home"))
        XCTAssertTrue(app.persistenceRequiresRecovery)
        XCTAssertFalse(app.canConnect)
        XCTAssertNotNil(app.engine.lastError)
    }

    func testExplicitProfileReplacementRecoversRevisionMismatch() throws {
        let persistence = makePersistence()
        persistence.defaults.set(
            try JSONEncoder().encode(
                ProfilePersistenceEnvelope(
                    revision: "profile-revision",
                    profile: Profile.bootstrap()
                )
            ),
            forKey: persistence.profileKey
        )
        XCTAssertEqual(
            KeychainStore.saveVault(
                values: ["unrelated": "secret"],
                revision: "vault-revision",
                context: persistence.keychain
            ),
            .success
        )
        let app = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        XCTAssertTrue(app.persistenceRequiresRecovery)

        var replacement = Profile.bootstrap()
        replacement.scenarios = [
            Scenario(id: "recovered-scenario", name: "Recovered", defaultLineID: "direct"),
        ]
        replacement.activeScenarioID = "recovered-scenario"
        XCTAssertTrue(app.replaceProfileAndSave(replacement))
        XCTAssertFalse(app.persistenceRequiresRecovery)

        let reloaded = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        XCTAssertFalse(reloaded.persistenceRequiresRecovery)
        guard let reloadedScenario = reloaded.profile.scenarios.first else {
            XCTFail("The explicitly replaced profile must survive reload")
            return
        }
        XCTAssertEqual(reloadedScenario.name, "Recovered")
    }

    func testCorruptStoredProfileFailsClosed() {
        let persistence = makePersistence()
        persistence.defaults.set(Data("{}".utf8), forKey: persistence.profileKey)

        let app = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        XCTAssertTrue(app.persistenceRequiresRecovery)
        XCTAssertFalse(app.canConnect)
    }

    func testCorruptSecureVaultFailsClosed() throws {
        let persistence = makePersistence()
        let revision = "corrupt-vault-revision"
        persistence.defaults.set(
            try JSONEncoder().encode(
                ProfilePersistenceEnvelope(revision: revision, profile: Profile.bootstrap())
            ),
            forKey: persistence.profileKey
        )
        XCTAssertEqual(
            KeychainStore.writeRawVaultDataForTesting(
                Data("not-json".utf8),
                context: persistence.keychain
            ),
            errSecSuccess
        )

        let app = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        XCTAssertTrue(app.persistenceRequiresRecovery)
        XCTAssertFalse(app.canConnect)
    }

    func testAmbiguousLegacyFlatKeyIsQuarantinedInsteadOfDuplicated() throws {
        let persistence = makePersistence()
        var profile = Profile.bootstrap()
        profile.lines.append(Line(
            id: "foo-bar",
            name: "Top level",
            type: "shadowsocks",
            ssServer: "top.example.com",
            ssPort: 8388,
            ssMethod: "aes-256-gcm"
        ))
        profile.subscriptions = [
            Subscription(
                id: "foo",
                name: "Subscription",
                url: "",
                lines: [
                    Line(
                        id: "bar",
                        name: "Nested",
                        type: "shadowsocks",
                        ssServer: "nested.example.com",
                        ssPort: 8388,
                        ssMethod: "aes-256-gcm"
                    ),
                ]
            ),
        ]
        persistence.defaults.set(try JSONEncoder().encode(profile), forKey: persistence.profileKey)
        XCTAssertEqual(
            KeychainStore.writeRawVaultDataForTesting(
                try JSONEncoder().encode(["foo-bar-ss": "ambiguous-secret"]),
                context: persistence.keychain
            ),
            errSecSuccess
        )

        let app = AppState(engine: NoopTunnelEngine(), persistence: persistence)
        XCTAssertEqual(app.profile.lines.first(where: { $0.id == "foo-bar" })?.ssPassword, "")
        XCTAssertEqual(app.profile.subscriptions[0].lines[0].ssPassword, "")
        XCTAssertFalse(app.persistenceRequiresRecovery)
        XCTAssertNotNil(app.engine.lastError)

        guard case .available(let envelope, _) = KeychainStore.loadVaultState(
            context: persistence.keychain
        ) else {
            return XCTFail("migrated vault missing")
        }
        XCTAssertEqual(envelope.quarantinedLegacyValues["foo-bar-ss"], "ambiguous-secret")
        XCTAssertFalse(envelope.values.values.contains("ambiguous-secret"))
    }

    func testPersistenceNamespacesAreIsolated() {
        let first = makePersistence()
        let second = makePersistence()
        XCTAssertEqual(
            KeychainStore.saveVault(
                values: ["marker": "first"], revision: "one", context: first.keychain
            ),
            .success
        )
        XCTAssertEqual(KeychainStore.loadVaultState(context: second.keychain), .missing)
        first.defaults.set(Data("first".utf8), forKey: first.profileKey)
        XCTAssertNil(second.defaults.data(forKey: second.profileKey))
    }

    func testRuleFieldsPersistAcrossColdRestart() {
        let persistence = makePersistence()
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: persistence)
        let ruleID = "cold-restart-rule"
        app.profile.ruleSets.append(RuleSet(
            id: ruleID,
            name: "Cold Restart",
            type: "manual",
            domains: ["example.com"],
            cidrs: ["203.0.113.0/24"]
        ))
        XCTAssertTrue(app.save())

        let restoredEngine = RuntimeSpyEngine()
        let restoredManager = RuntimeSpyManager(engine: restoredEngine)
        let restored = AppState(
            engine: restoredEngine,
            tunnelManager: restoredManager,
            persistence: persistence
        )
        let rule = restored.profile.ruleSets.first(where: { $0.id == ruleID })
        XCTAssertEqual(rule?.name, "Cold Restart")
        XCTAssertEqual(rule?.domains, ["example.com"])
        XCTAssertEqual(rule?.cidrs, ["203.0.113.0/24"])
    }

    func testTunnelDiagnosticSummaryKeepsProviderError() {
        let summary = TunnelDiagnosticFormatter.summary([
            "stage": "engine_failed",
            "last_error": "authentication rejected",
        ])

        XCTAssertEqual(summary, "error=authentication rejected · stage=engine_failed")
    }

    func testTunnelDiagnosticSummaryKeepsNestedEngineError() {
        let summary = TunnelDiagnosticFormatter.summary([
            "stage": "engine_started",
            "engine": [
                "last_error": "route setup failed",
                "gvisor_compiled": true,
                "selected_stack": "gvisor",
            ],
        ])

        XCTAssertNotNil(summary)
        XCTAssertTrue(summary?.contains("engine_error=route setup failed") == true)
        XCTAssertTrue(summary?.contains("stage=engine_started") == true)
    }

    func testTunnelDiagnosticSummaryRejectsAnotherAttempt() {
        let snapshot: [String: Any] = [
            "attempt_id": "attempt-a",
            "stage": "tun_unavailable",
        ]

        XCTAssertNotNil(TunnelDiagnosticFormatter.summary(
            snapshot,
            matchingAttemptID: "attempt-a"
        ))
        XCTAssertNil(TunnelDiagnosticFormatter.summary(
            snapshot,
            matchingAttemptID: "attempt-b"
        ))
    }

    func testSystemProfileServerAddressDropsURLSecrets() {
        XCTAssertEqual(
            TunnelManager.systemProfileServerAddress(
                "https://private-user:private-password@gateway.example.com:8443/group?token=secret"
            ),
            "gateway.example.com:8443"
        )
        XCTAssertEqual(
            TunnelManager.systemProfileServerAddress("gateway.example.com/group?token=secret"),
            "gateway.example.com"
        )
        XCTAssertEqual(TunnelManager.systemProfileServerAddress(""), "XDial")
    }
}

private extension RuleBinding {
    var isConnectivityAcceptanceBindingForTest: Bool {
        ruleSetID == RuleSet.connectivityDirectID || ruleSetID == RuleSet.connectivityAnyConnectID
    }
}

/// 独立 Tailscale 设置在 App 进后台时释放共享状态锁，回到前台接着做。
@MainActor
final class TailscaleSetupBackgroundTests: XCTestCase {
    private func makePersistence() -> AppPersistenceContext {
        let context = AppPersistenceContext.testing(identifier: "tsbg-" + UUID().uuidString)
        XCTAssertTrue(context.clearForTesting())
        addTeardownBlock { XCTAssertTrue(context.clearForTesting()) }
        return context
    }

    private var engine = RuntimeSpyEngine()

    private func makeApp() -> (AppState, RuntimeSpyManager, TailscaleSetupRuntimeSpy) {
        engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let runtime = TailscaleSetupRuntimeSpy()
        let app = AppState(engine: engine, tunnelManager: manager, tailscaleSetupRuntime: runtime,
                           persistence: makePersistence())
        var profile = Profile.bootstrap()
        profile.lines[1].vpnServer = "gateway.example.com"
        profile.lines[1].vpnUsername = "tester"
        profile.lines[1].vpnPassword = "secret"
        profile.lines.append(Line(id: "tail", name: "Home Tailnet", type: "tailscale"))
        profile.scenarios = [Scenario(id: "test-scenario", name: "Test", defaultLineID: "vpn")]
        profile.activeScenarioID = "test-scenario"
        profile.ensureConnectivityTestConfiguration()
        app.profile = profile
        return (app, manager, runtime)
    }

    private func startSetup(_ app: AppState) {
        app.prepareTailscaleLogin(lineID: "tail") { _ in }
        XCTAssertEqual(app.tailscaleSetupLineID, "tail")
    }

    private func settle() async {
        for _ in 0..<5 { await Task.yield() }
    }

    func testPauseStopsTheRuntimeAndResumeRestartsTheSameLine() async {
        let (app, manager, runtime) = makeApp()
        startSetup(app)
        var paused = false
        app.pauseTailscaleSetupForBackground { paused = true }
        XCTAssertTrue(paused)
        XCTAssertEqual(runtime.stopCallCount, 1, "stopping the runtime releases its state lock")
        XCTAssertFalse(runtime.isActive)
        XCTAssertNil(app.tailscaleSetupLineID)
        XCTAssertEqual(manager.systemOnDemandSetupSuspensions, [true, false])

        app.resumeTailscaleSetupAfterBackground()
        await settle()
        XCTAssertEqual(runtime.startCalls.map(\.lineID), ["tail", "tail"])
        XCTAssertEqual(app.tailscaleSetupLineID, "tail")
        XCTAssertEqual(app.resumedTailscaleSetupLineID, "tail")
        app.acknowledgeResumedTailscaleSetup()
        XCTAssertNil(app.resumedTailscaleSetupLineID)

        // 只恢复一次：之后再回到前台不会重复启动。
        app.resumeTailscaleSetupAfterBackground()
        await settle()
        XCTAssertEqual(runtime.startCalls.count, 2)
    }

    func testPauseWithoutSetupDoesNothing() {
        let (app, _, runtime) = makeApp()
        var paused = false
        app.pauseTailscaleSetupForBackground { paused = true }
        XCTAssertTrue(paused)
        XCTAssertEqual(runtime.stopCallCount, 0)
        app.resumeTailscaleSetupAfterBackground()
        XCTAssertTrue(runtime.startCalls.isEmpty)
    }

    func testResumeWaitsForTheStopToFinish() async {
        let (app, _, runtime) = makeApp()
        startSetup(app)
        runtime.deferStopCompletion = true
        let (guardian, log) = makeGuard(app, grace: .seconds(60))
        guardian.enteredBackground()
        log.expiration?()
        guardian.becameActive() // 回到前台时锁还没放完
        await settle()
        XCTAssertEqual(runtime.startCalls.count, 1, "must not start while the previous runtime still holds the lock")
        runtime.completeStop()
        await settle()
        XCTAssertEqual(log.ended.count, 1)
        XCTAssertEqual(runtime.startCalls.count, 2)
        XCTAssertEqual(app.tailscaleSetupLineID, "tail")
    }

    func testCancellingWhileTheBackgroundStopIsPendingIsNotUndone() async {
        let (app, _, runtime) = makeApp()
        startSetup(app)
        runtime.deferStopCompletion = true
        let (guardian, log) = makeGuard(app, grace: .seconds(60))
        guardian.enteredBackground()
        log.expiration?()
        guardian.becameActive() // 回到前台时锁还没放完
        app.finishTailscaleSetup() // 用户点拨盘取消设置
        await settle()
        runtime.completeStop()
        await settle()
        XCTAssertEqual(runtime.startCalls.count, 1, "an explicitly cancelled setup must not restart")
        XCTAssertNil(app.tailscaleSetupLineID)
        XCTAssertNil(app.resumedTailscaleSetupLineID)
    }

    func testResumeIsSkippedWhenTheLineIsGone() async {
        let (app, _, runtime) = makeApp()
        startSetup(app)
        app.pauseTailscaleSetupForBackground {}
        app.profile.lines.removeAll { $0.id == "tail" }
        app.resumeTailscaleSetupAfterBackground()
        await settle()
        XCTAssertEqual(runtime.startCalls.count, 1)
        XCTAssertNil(app.tailscaleSetupLineID)
        XCTAssertNil(app.resumedTailscaleSetupLineID)
    }

    func testResumeIsSkippedWhileAFormalConnectionIsStarting() async {
        let (app, _, runtime) = makeApp()
        startSetup(app)
        app.pauseTailscaleSetupForBackground {}
        engine.setStatus("connecting")
        app.resumeTailscaleSetupAfterBackground()
        await settle()
        XCTAssertEqual(runtime.startCalls.count, 1)
        XCTAssertNil(app.tailscaleSetupLineID)
    }

    // MARK: - Grace period before suspension

    private final class TaskLog {
        var begun = 0
        var ended: [UIBackgroundTaskIdentifier] = []
        var expiration: (@MainActor () -> Void)?
    }

    private func makeGuard(_ app: AppState, grace: Duration,
                           identifier: UIBackgroundTaskIdentifier = UIBackgroundTaskIdentifier(rawValue: 42)) -> (TailscaleSetupBackgroundGuard, TaskLog) {
        let log = TaskLog()
        let tasks = TailscaleSetupBackgroundGuard.BackgroundTasks(
            begin: { expiration in
                log.begun += 1
                log.expiration = expiration
                return identifier
            },
            end: { log.ended.append($0) }
        )
        return (TailscaleSetupBackgroundGuard(app: app, grace: grace, tasks: tasks), log)
    }

    func testShortTripAwayKeepsTheSignInRunning() async throws {
        let (app, _, runtime) = makeApp()
        startSetup(app)
        let (guardian, log) = makeGuard(app, grace: .milliseconds(300))
        guardian.enteredBackground()
        XCTAssertEqual(log.begun, 1)
        try await Task.sleep(for: .milliseconds(50))
        guardian.becameActive() // 比如去验证器 App 看了一眼两步验证码
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(runtime.stopCallCount, 0)
        XCTAssertEqual(app.tailscaleSetupLineID, "tail")
        XCTAssertEqual(log.ended.count, 1)
    }

    func testStayingAwayReleasesTheLockBeforeTheBackgroundTaskEnds() async throws {
        let (app, _, runtime) = makeApp()
        startSetup(app)
        let (guardian, log) = makeGuard(app, grace: .milliseconds(50))
        guardian.enteredBackground()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(runtime.stopCallCount, 1)
        XCTAssertFalse(runtime.isActive)
        XCTAssertEqual(log.ended.count, 1, "the background task ends only after the stop completed")

        guardian.becameActive()
        await settle()
        XCTAssertEqual(runtime.startCalls.count, 2)
        XCTAssertEqual(app.resumedTailscaleSetupLineID, "tail")
    }

    func testExpiringBackgroundTimePausesAtOnce() async {
        let (app, _, runtime) = makeApp()
        startSetup(app)
        let (guardian, log) = makeGuard(app, grace: .seconds(60))
        guardian.enteredBackground()
        log.expiration?()
        XCTAssertEqual(runtime.stopCallCount, 1)
        XCTAssertEqual(log.ended.count, 1)
        _ = guardian
    }

    func testDeniedBackgroundTimeStopsImmediatelyAndWaitsForLockRelease() async {
        let (app, _, runtime) = makeApp()
        startSetup(app)
        runtime.deferStopCompletion = true
        let (guardian, log) = makeGuard(app, grace: .seconds(60), identifier: .invalid)
        guardian.enteredBackground()
        XCTAssertEqual(runtime.stopCallCount, 1)
        XCTAssertTrue(log.ended.isEmpty)
        guardian.becameActive()
        XCTAssertEqual(runtime.startCalls.count, 1)
        runtime.completeStop()
        await settle()
        XCTAssertEqual(runtime.startCalls.count, 2)
        XCTAssertTrue(log.ended.isEmpty, "never end an invalid background task")
    }

    func testBackgroundProtectionJoinsAnExplicitStopWithoutResumingIt() async {
        let (app, _, runtime) = makeApp()
        startSetup(app)
        runtime.deferStopCompletion = true
        app.finishTailscaleSetup()
        let (guardian, log) = makeGuard(app, grace: .seconds(60))
        guardian.enteredBackground()
        log.expiration?()
        log.expiration?() // duplicate expiration must not finish protection early
        XCTAssertEqual(runtime.stopCallCount, 1)
        XCTAssertTrue(log.ended.isEmpty)
        guardian.becameActive()
        runtime.completeStop()
        await settle()
        XCTAssertEqual(log.ended.count, 1)
        XCTAssertEqual(runtime.startCalls.count, 1, "an explicit finish must stay finished")
    }

    func testStopCompletionUsesTheLatestForegroundState() async {
        // Exercise both protected expiration and denied execution time, with
        // repeated foreground/background transitions before the stop completes.
        for denied in [false, true] {
            for transitions in 0...5 {
                let (app, _, runtime) = makeApp()
                startSetup(app)
                runtime.deferStopCompletion = true
                let identifier = denied ? UIBackgroundTaskIdentifier.invalid
                    : UIBackgroundTaskIdentifier(rawValue: 42)
                let (guardian, log) = makeGuard(app, grace: .seconds(60), identifier: identifier)
                guardian.enteredBackground()
                if !denied { log.expiration?() }
                for step in 0..<transitions {
                    if step.isMultiple(of: 2) {
                        guardian.becameActive()
                    } else {
                        guardian.enteredBackground()
                    }
                }
                XCTAssertEqual(runtime.startCalls.count, 1)
                XCTAssertEqual(runtime.stopCallCount, 1)
                XCTAssertTrue(log.ended.isEmpty)
                runtime.completeStop()
                await settle()
                let active = !transitions.isMultiple(of: 2)
                XCTAssertEqual(runtime.startCalls.count, active ? 2 : 1,
                               "denied=\(denied), transitions=\(transitions)")
                XCTAssertEqual(log.ended.count, denied ? 0 : 1)
                if !active {
                    XCTAssertNil(app.tailscaleSetupLineID)
                    guardian.becameActive()
                    await settle()
                    XCTAssertEqual(runtime.startCalls.count, 2, "keep the paused line for next foreground")
                }
                guardian.becameActive()
                await settle()
                XCTAssertEqual(runtime.startCalls.count, 2, "duplicate foreground must not restart twice")
            }
        }
    }

    func testInactiveBeforeStopCompletionDefersResumeUntilActive() async {
        let (app, _, runtime) = makeApp()
        startSetup(app)
        runtime.deferStopCompletion = true
        let (guardian, log) = makeGuard(app, grace: .seconds(60))
        guardian.enteredBackground()
        log.expiration?()
        guardian.becameActive()
        guardian.becameInactive()
        runtime.completeStop()
        await settle()
        XCTAssertEqual(runtime.startCalls.count, 1)
        XCTAssertEqual(log.ended.count, 1)
        guardian.becameActive()
        await settle()
        XCTAssertEqual(runtime.startCalls.count, 2)
    }

    func testNoBackgroundTaskWithoutSetup() {
        let (app, _, _) = makeApp()
        let (guardian, log) = makeGuard(app, grace: .milliseconds(50))
        guardian.enteredBackground()
        XCTAssertEqual(log.begun, 0)
    }
}

/// 启动失败：先报连接中，再回到未连接。
@MainActor
private final class FailingStartManager: TunnelManaging {
    let isProfileInstalled = true
    private(set) var startCallCount = 0
    private weak var engine: RuntimeSpyEngine?

    init(engine: RuntimeSpyEngine) { self.engine = engine }

    func refreshProfileStatus(completion: @escaping @Sendable (Bool) -> Void) { completion(true) }

    func startTunnel(
        profile: Profile,
        anyConnect: AnyConnectCredentials?,
        allowSystemOnDemand: Bool,
        origin: ConnectionTimeline.StartOrigin,
        completion: @escaping @Sendable (Result<Void, Error>) -> Void
    ) {
        startCallCount += 1
        engine?.setStatus("connecting")
        engine?.setStatus("disconnected")
        completion(.failure(NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "gateway unreachable"])))
    }

    func stopTunnel() {}
}

/// 「打开 XDial 后自动连接」的启动生命周期。
@MainActor
final class ConnectOnOpenTests: XCTestCase {
    private func makePersistence(connectOnOpen: Bool? = nil) -> AppPersistenceContext {
        let context = AppPersistenceContext.testing(identifier: "open-" + UUID().uuidString)
        XCTAssertTrue(context.clearForTesting())
        addTeardownBlock { XCTAssertTrue(context.clearForTesting()) }
        context.defaults.set(AppState.dataUseNoticeVersion, forKey: context.dataUseNoticeKey)
        if let connectOnOpen { context.defaults.set(connectOnOpen, forKey: context.connectOnOpenKey) }
        return context
    }

    private func configuredProfile() -> Profile {
        var profile = Profile.bootstrap()
        profile.lines[1].vpnServer = "gateway.example.com"
        profile.lines[1].vpnUsername = "tester"
        profile.lines[1].vpnPassword = "secret"
        profile.scenarios = [Scenario(id: "test-scenario", name: "Test", defaultLineID: "vpn")]
        profile.activeScenarioID = "test-scenario"
        profile.ensureConnectivityTestConfiguration()
        return profile
    }

    private func launch(_ persistence: AppPersistenceContext) -> (AppState, RuntimeSpyEngine, RuntimeSpyManager) {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: persistence)
        app.profile = configuredProfile()
        return (app, engine, manager)
    }

    func testOffByDefaultAndDoesNothing() async {
        let (app, _, manager) = launch(makePersistence())
        XCTAssertFalse(app.connectOnOpenEnabled)
        let started = await app.connectAfterOpeningIfWanted()
        XCTAssertFalse(started)
        XCTAssertEqual(manager.startCallCount, 0)
    }

    func testPreferenceIsSavedForTheNextLaunch() {
        let persistence = makePersistence()
        let (first, _, _) = launch(persistence)
        first.connectOnOpenEnabled = true
        let (next, _, _) = launch(persistence)
        XCTAssertTrue(next.connectOnOpenEnabled)
        next.connectOnOpenEnabled = false
        let (last, _, _) = launch(persistence)
        XCTAssertFalse(last.connectOnOpenEnabled)
    }

    func testConnectsOnceAfterOpeningAndNotOnLaterForegrounds() async {
        let (app, engine, manager) = launch(makePersistence(connectOnOpen: true))
        XCTAssertTrue(app.canConnect, app.activeConfigurationIssues.joined(separator: "\n"))
        let started = await app.connectAfterOpeningIfWanted()
        XCTAssertTrue(started)
        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertEqual(manager.lastOrigin, .launch)
        // 掉线后回到前台、首页重新渲染：都不再由这里发起连接。
        engine.setStatus("disconnected")
        let again = await app.connectAfterOpeningIfWanted()
        XCTAssertFalse(again)
        XCTAssertEqual(manager.startCallCount, 1)
    }

    func testStaleNetworkDoesNotConsumeLaunchConnection() async {
        let (app, _, manager) = launch(makePersistence(connectOnOpen: true))
        let pilot = ScenarioAutoPilot()
        let generation = pilot.networkGeneration
        pilot.noteNetworkChanged()
        let stale = await app.connectAfterOpeningIfWanted {
            generation == pilot.networkGeneration
        }
        XCTAssertFalse(stale)
        XCTAssertEqual(manager.startCallCount, 0)

        // 新网络判断完毕后仍保留启动机会；没有匹配场景也可以继续。
        let currentGeneration = pilot.networkGeneration
        let current = await app.connectAfterOpeningIfWanted {
            currentGeneration == pilot.networkGeneration
        }
        XCTAssertTrue(current)
        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertEqual(manager.lastOrigin, .launch)
    }

    func testManualDisconnectIsNotUndoneByReturningToTheApp() async {
        let (app, _, manager) = launch(makePersistence(connectOnOpen: true))
        await app.connectAfterOpeningIfWanted()
        app.disconnect()
        XCTAssertEqual(manager.stopCallCount, 1)
        let afterForeground = await app.connectAfterOpeningIfWanted()
        XCTAssertFalse(afterForeground)
        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertFalse(app.isConnected)
    }

    func testUserActionBeforeTheDecisionWins() async {
        let (app, _, manager) = launch(makePersistence(connectOnOpen: true))
        app.disconnect() // 首页还没来得及判断，用户先点了断开
        let started = await app.connectAfterOpeningIfWanted()
        XCTAssertFalse(started)
        XCTAssertEqual(manager.startCallCount, 0)
    }

    func testDoesNotStartAgainWhenAlreadyConnectedOrConnecting() async {
        for status in ["connected", "connecting", "reconnecting"] {
            let (app, engine, manager) = launch(makePersistence(connectOnOpen: true))
            engine.setStatus(status) // 系统里的 VPN 已经在跑，或别的入口正在连
            let started = await app.connectAfterOpeningIfWanted()
            XCTAssertFalse(started, status)
            XCTAssertEqual(manager.startCallCount, 0, status)
        }
    }

    func testOpeningDuringFailedSystemStartHandsOffOnceWhenIdle() async {
        let (app, engine, manager) = launch(makePersistence(connectOnOpen: true))
        engine.setStatus("connecting")
        _ = await app.connectAfterOpeningIfWanted()
        XCTAssertEqual(manager.startCallCount, 0)
        engine.setStatus("disconnected")
        _ = await app.connectAfterOpeningIfWanted()
        _ = await app.connectAfterOpeningIfWanted()
        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertEqual(manager.lastOrigin, .launch)
    }

    func testSuccessfulSystemStartConsumesLaunchDecision() async {
        let (app, engine, manager) = launch(makePersistence(connectOnOpen: true))
        engine.setStatus("connecting")
        _ = await app.connectAfterOpeningIfWanted()
        engine.setStatus("connected")
        engine.setStatus("disconnected")
        _ = await app.connectAfterOpeningIfWanted()
        XCTAssertEqual(manager.startCallCount, 0)
    }

    func testIncompleteAccountIsSkippedWithoutRetrying() async {
        let (app, _, manager) = launch(makePersistence(connectOnOpen: true))
        app.profile.lines[1].vpnPassword = ""
        XCTAssertFalse(app.isConnectionConfigured)
        let started = await app.connectAfterOpeningIfWanted()
        XCTAssertFalse(started)
        // 补好账号后也不会自己连：本次启动的机会已经用掉，由用户决定。
        app.profile = configuredProfile()
        let later = await app.connectAfterOpeningIfWanted()
        XCTAssertFalse(later)
        XCTAssertEqual(manager.startCallCount, 0)
    }

    func testTurningTheSwitchOffBeforeTheDecisionCancelsIt() async {
        let (app, _, manager) = launch(makePersistence(connectOnOpen: true))
        app.connectOnOpenEnabled = false
        let started = await app.connectAfterOpeningIfWanted()
        XCTAssertFalse(started)
        XCTAssertEqual(manager.startCallCount, 0)
    }

    func testFailedStartIsNotRetried() async throws {
        let persistence = makePersistence(connectOnOpen: true)
        let engine = RuntimeSpyEngine()
        let manager = FailingStartManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: persistence)
        app.profile = configuredProfile()
        let started = await app.connectAfterOpeningIfWanted()
        XCTAssertTrue(started)
        // 掉线重连最短 1 秒后重试；等过这个时间也不应再发起。
        try await Task.sleep(for: .seconds(2.5))
        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertEqual(engine.lastError, "gateway unreachable")
        let afterForeground = await app.connectAfterOpeningIfWanted()
        XCTAssertFalse(afterForeground)
        XCTAssertEqual(manager.startCallCount, 1)
    }
}

/// 新设备首次从 iCloud 拿到配置：不问保留哪份；Apple TV 直接连接。
@MainActor
final class FirstCloudConfigurationTests: XCTestCase {
    private func makePersistence() -> AppPersistenceContext {
        let context = AppPersistenceContext.testing(identifier: "first-cloud-" + UUID().uuidString)
        XCTAssertTrue(context.clearForTesting())
        addTeardownBlock { XCTAssertTrue(context.clearForTesting()) }
        context.defaults.set(AppState.dataUseNoticeVersion, forKey: context.dataUseNoticeKey)
        return context
    }

    private func cloudCopy() -> CloudConfiguration {
        var profile = Profile.bootstrap()
        profile.lines[1].vpnServer = "gateway.example.com"
        profile.lines[1].vpnUsername = "tester"
        profile.lines[1].vpnPassword = "secret"
        profile.scenarios = [Scenario(id: "cloud-scenario", name: "Cloud", defaultLineID: "vpn")]
        profile.activeScenarioID = "cloud-scenario"
        profile.ensureConnectivityTestConfiguration()
        return CloudConfiguration(profile: profile.forCloud, settings: ["connectOnOpen": "false"])
    }

    private func newDevice(
        _ persistence: AppPersistenceContext,
        connects: Bool = true,
        foregroundActive: Bool = true
    ) -> (AppState, RuntimeSpyEngine, RuntimeSpyManager) {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: persistence,
                           connectsAfterFirstCloudConfiguration: connects)
        app.cloudSetupForegroundActive = foregroundActive
        return (app, engine, manager)
    }

    private func makeLocalSnapshot(
        _ config: CloudConfiguration,
        isDefaultOnly: Bool = false,
        profileUpdatedAt: TimeInterval = 0,
        settingsUpdatedAt: [String: TimeInterval] = [:]
    ) throws -> ConfigurationSync.LocalSnapshot {
        ConfigurationSync.LocalSnapshot(
            configuration: config,
            profileHash: try ConfigurationSync.profileDigest(config.profile),
            libraryHash: try config.library.map(ConfigurationSync.libraryDigest),
            entityHashes: try ConfigurationSync.entityDigests(for: config.profile),
            isDefaultOnly: isDefaultOnly,
            profileUpdatedAt: profileUpdatedAt,
            settingsUpdatedAt: settingsUpdatedAt
        )
    }

    private func makeRemoteSnapshot(
        tag: String,
        _ config: CloudConfiguration,
        recordModifiedAt: TimeInterval = 0
    ) throws -> ConfigurationSync.RemoteSnapshot {
        try ConfigurationSync.makeRemoteSnapshot(
            tag: tag,
            configuration: config,
            recordModifiedAt: recordModifiedAt
        )
    }

    func testNeverSyncedDefaultsTakeTheCloudCopyWithoutAsking() throws {
        var defaultProfile = Profile.bootstrap()
        defaultProfile.ensureConnectivityTestConfiguration()
        let defaultConfig = CloudConfiguration(profile: defaultProfile.forCloud, settings: ["language": "en"])
        let remoteConfig = cloudCopy()

        // 新设备遇到云端配置：直接采用云端配置，不询问。
        let fresh = try ConfigurationSync.resolve(
            state: .empty,
            local: try makeLocalSnapshot(defaultConfig, isDefaultOnly: true),
            remote: try makeRemoteSnapshot(tag: "t1", remoteConfig, recordModifiedAt: 100)
        )
        guard case .applyLocal(let adopted) = fresh.action else {
            return XCTFail("Expected pristine device to apply cloud copy, got \(fresh.action)")
        }
        XCTAssertEqual(adopted.profile.canonicalForCloudSync, remoteConfig.profile.canonicalForCloudSync)

        // iCloud 还没有配置：默认值不上传，等别的设备。
        let empty = try ConfigurationSync.resolve(
            state: .empty,
            local: try makeLocalSnapshot(defaultConfig, isDefaultOnly: true),
            remote: nil
        )
        XCTAssertEqual(empty.action, .waitsForCloud)

        // 老设备曾保存过未填凭据的预置（非 pristine），遇到已配置好的云端：自动采用云端。
        var unconfiguredSaved = Profile.bootstrap()
        unconfiguredSaved.lines[1].vpnServer = "gateway.example.com"
        unconfiguredSaved.scenarios = [Scenario(id: "preset-a", name: "Preset A", defaultLineID: "vpn")]
        unconfiguredSaved.activeScenarioID = "preset-a"
        let savedUnconfigured = CloudConfiguration(profile: unconfiguredSaved.forCloud, settings: [:])
        let adoptConfigured = try ConfigurationSync.resolve(
            state: .empty,
            local: try makeLocalSnapshot(savedUnconfigured, isDefaultOnly: true, profileUpdatedAt: 999),
            remote: try makeRemoteSnapshot(tag: "t1", remoteConfig, recordModifiedAt: 100)
        )
        guard case .applyLocal(let appliedFromCloud) = adoptConfigured.action else {
            return XCTFail("Expected unconfigured saved device to adopt configured cloud, got \(adoptConfigured.action)")
        }
        XCTAssertEqual(appliedFromCloud.profile.lines[1].vpnUsername, "tester")

        let customized = try ConfigurationSync.resolve(
            state: .empty,
            local: try makeLocalSnapshot(savedUnconfigured, profileUpdatedAt: 999),
            remote: try makeRemoteSnapshot(tag: "t1", remoteConfig, recordModifiedAt: 100)
        )
        guard case .uploadCloud(let uploaded) = customized.action else {
            return XCTFail("Expected newer custom configuration without credentials to be retained")
        }
        XCTAssertEqual(uploaded.profile.scenarios, savedUnconfigured.profile.scenarios)
    }

    func testOfflineProfileObservationUsesSaveTimeAndDoesNotRedateCloudApply() throws {
        let persistence = makePersistence()
        let sync = ConfigurationSync(defaults: persistence.defaults)
        var savedAt: Date?
        let original = cloudCopy()
        sync.configure(noticeAccepted: false, capture: { original }, apply: { _ in }, localModifiedAt: { savedAt })
        sync.refreshLocalObservation(for: original, now: 50)

        var offline = original
        offline.profile.lines[1].vpnPassword = "offline"
        savedAt = Date(timeIntervalSince1970: 100)
        sync.refreshLocalObservation(for: offline, now: 300)
        let key = "xdial.cloud.v1.localProfileUpdatedAt"
        XCTAssertEqual(persistence.defaults.double(forKey: key), 100)

        var cloud = original
        cloud.profile.lines[1].vpnPassword = "cloud"
        let result = try ConfigurationSync.resolve(
            state: .init(tag: "base", profileHash: ConfigurationSync.profileDigest(original.profile), libraryHash: nil,
                         entityHashes: ConfigurationSync.entityDigests(for: original.profile), syncedSettings: original.settings),
            local: makeLocalSnapshot(offline, profileUpdatedAt: persistence.defaults.double(forKey: key)),
            remote: makeRemoteSnapshot(tag: "new", cloud, recordModifiedAt: 200)
        )
        guard case .applyLocal(let resolved) = result.action else { return XCTFail("Expected newer cloud edit") }
        XCTAssertEqual(resolved.profile.lines[1].vpnPassword, "cloud")

        sync.rememberLocalObservation(cloud, profileUpdatedAt: result.profileUpdatedAt, settingsUpdatedAt: [:])
        sync.refreshLocalObservation(for: cloud, now: 400)
        XCTAssertEqual(persistence.defaults.double(forKey: key), 200)

        savedAt = nil
        sync.refreshLocalObservation(for: offline, now: 500)
        XCTAssertEqual(persistence.defaults.double(forKey: key), 500)
    }

    func testOfflinePreferenceEditSurvivesRestartWithoutBecomingNewerThanCloud() throws {
        let persistence = makePersistence()
        let sync = ConfigurationSync(defaults: persistence.defaults)
        sync.setEnabled(false)
        var base = cloudCopy()
        base.settings = ["appearance": "system", "language": "en"]
        sync.observeLocalPreferences(base.settings, now: 50)

        var offline = base
        offline.settings["appearance"] = "light"
        sync.observeLocalPreferences(offline.settings, now: 100)
        let restarted = ConfigurationSync(defaults: persistence.defaults)
        restarted.refreshLocalObservation(for: offline, now: 300)
        let times = try XCTUnwrap(persistence.defaults.dictionary(forKey: "xdial.cloud.v1.localSettingsUpdatedAt") as? [String: TimeInterval])
        XCTAssertEqual(times, ["appearance": 100])

        var cloud = base
        cloud.settings["appearance"] = "dark"
        let resolution = try ConfigurationSync.resolve(
            state: .init(tag: "base", profileHash: ConfigurationSync.profileDigest(base.profile), libraryHash: nil,
                         entityHashes: ConfigurationSync.entityDigests(for: base.profile), syncedSettings: base.settings),
            local: makeLocalSnapshot(offline, settingsUpdatedAt: times),
            remote: makeRemoteSnapshot(tag: "remote", cloud, recordModifiedAt: 200)
        )
        guard case .applyLocal(let winner) = resolution.action else { return XCTFail("Expected the later cloud preference") }
        XCTAssertEqual(winner.settings["appearance"], "dark")
        restarted.rememberLocalObservation(winner, profileUpdatedAt: 0, settingsUpdatedAt: resolution.settingsUpdatedAt)
        restarted.refreshLocalObservation(for: winner, now: 400)
        XCTAssertEqual(persistence.defaults.dictionary(forKey: "xdial.cloud.v1.localSettingsUpdatedAt")?["appearance"] as? TimeInterval, 200)
    }

    func testUploadAcknowledgementDoesNotRedatePreferenceEditedInFlight() throws {
        let persistence = makePersistence()
        let sync = ConfigurationSync(defaults: persistence.defaults)
        var uploaded = cloudCopy()
        uploaded.settings = ["appearance": "system", "language": "en"]
        sync.observeLocalPreferences(uploaded.settings, now: 50)
        uploaded.settings["appearance"] = "light"
        sync.observeLocalPreferences(uploaded.settings, now: 100)
        let sent = try makeLocalSnapshot(uploaded, settingsUpdatedAt: ["appearance": 100])

        var current = uploaded
        current.settings["appearance"] = "dark"
        sync.observeLocalPreferences(current.settings, now: 200)
        sync.recordCheckpoint(owner: "owner", tag: "uploaded", localSnapshot: sent, syncedSettings: uploaded.settings,
                              profileUpdatedAt: 0, settingsUpdatedAt: ["appearance": 100, "language": 90])
        sync.refreshLocalObservation(for: current, now: 300)

        let times = persistence.defaults.dictionary(forKey: "xdial.cloud.v1.localSettingsUpdatedAt") as? [String: TimeInterval]
        XCTAssertEqual(times, ["appearance": 200, "language": 90])
    }

    func testConflictingMergeUploadDoesNotResurrectACloudLineDeletedBeforeRetry() async throws {
        enum SaveError: Error { case conflict }
        let persistence = makePersistence()
        let sync = ConfigurationSync(defaults: persistence.defaults)
        let base = cloudCopy()
        var current = base
        current.profile.lines[1].vpnPassword = "local edit"
        sync.configure(noticeAccepted: false, capture: { current }, apply: { current = $0 })
        let local = try makeLocalSnapshot(current, profileUpdatedAt: 30)
        let state = try ConfigurationSync.SyncState(tag: "base", profileHash: ConfigurationSync.profileDigest(base.profile),
                                                     libraryHash: nil, entityHashes: ConfigurationSync.entityDigests(for: base.profile),
                                                     syncedSettings: base.settings)
        var remote = base
        let added = Line(id: "remote-only", name: "Remote-only line", type: "direct")
        remote.profile.lines.append(added)
        let first = try ConfigurationSync.resolve(state: state, local: local,
                                                  remote: makeRemoteSnapshot(tag: "added", remote, recordModifiedAt: 20))
        guard case .applyAndUpload(let merged) = first.action else { return XCTFail("Expected a mixed merge") }
        do {
            _ = try await sync.uploadAndApplyMerge(merged, basedOn: local, owner: "owner", readTag: "added") { archive in
                XCTAssertTrue(archive.profile.lines.contains(where: { $0.id == added.id }))
                XCTAssertFalse(current.profile.lines.contains(where: { $0.id == added.id }))
                throw SaveError.conflict
            }
            XCTFail("Expected the upload conflict to reach the retry loop")
        } catch SaveError.conflict {}
        XCTAssertEqual(current, local.configuration)
        XCTAssertNil(persistence.defaults.dictionary(forKey: "xdial.cloud.v1.marker")?["tag"])

        let retry = try ConfigurationSync.resolve(state: state, local: makeLocalSnapshot(current, profileUpdatedAt: 30),
                                                  remote: makeRemoteSnapshot(tag: "deleted", base, recordModifiedAt: 40))
        guard case .uploadCloud(let retried) = retry.action else { return XCTFail("Expected only the local edit to upload") }
        XCTAssertFalse(retried.profile.lines.contains(where: { $0.id == added.id }))
        XCTAssertEqual(retried.profile.lines[1].vpnPassword, "local edit")
    }

    func testSuccessfulMergeUploadDoesNotApplyOverAnEditMadeDuringTheWrite() async throws {
        let persistence = makePersistence()
        let sync = ConfigurationSync(defaults: persistence.defaults)
        var current = cloudCopy()
        let added = Line(id: "locally-added", name: "Local line", type: "direct")
        current.profile.lines.append(added)
        current.settings["language"] = "en"
        var archive = current
        archive.settings["language"] = "zh"
        let local = try makeLocalSnapshot(current, profileUpdatedAt: 100)
        var applied = false
        sync.configure(noticeAccepted: false, capture: { current }, apply: { _ in applied = true })
        let completed = try await sync.uploadAndApplyMerge(archive, basedOn: local, owner: "owner", readTag: "before") { _ in
            current.profile.lines.removeAll { $0.id == added.id }
            return "written"
        }
        XCTAssertFalse(completed)
        XCTAssertFalse(applied)

        let checkpoint = try XCTUnwrap(persistence.defaults.dictionary(forKey: "xdial.cloud.v1.marker") as? [String: String])
        XCTAssertEqual(checkpoint["tag"], "before")
        let state = ConfigurationSync.SyncState(
            tag: checkpoint["tag"], profileHash: checkpoint["profileHash"], libraryHash: nil,
            entityHashes: persistence.defaults.dictionary(forKey: "xdial.cloud.v1.syncedEntities") as? [String: String] ?? [:],
            syncedSettings: persistence.defaults.dictionary(forKey: "xdial.cloud.v1.syncedSettings") as? [String: String] ?? [:]
        )
        let retry = try ConfigurationSync.resolve(state: state, local: makeLocalSnapshot(current, profileUpdatedAt: 200),
                                                  remote: makeRemoteSnapshot(tag: "written", archive, recordModifiedAt: 150))
        guard case .applyAndUpload(let rebased) = retry.action else { return XCTFail("Expected to merge the intervening edit") }
        XCTAssertFalse(rebased.profile.lines.contains(where: { $0.id == added.id }))
        XCTAssertEqual(rebased.settings["language"], "zh")
    }

    func testDisablingSyncDuringMergeUploadDoesNotApplyOrCheckpointTheUpload() async throws {
        let persistence = makePersistence()
        let sync = ConfigurationSync(defaults: persistence.defaults)
        let current = cloudCopy()
        let local = try makeLocalSnapshot(current)
        var applied = false
        sync.configure(noticeAccepted: false, capture: { current }, apply: { _ in applied = true })
        let completed = try await sync.uploadAndApplyMerge(current, basedOn: local, owner: "owner", readTag: "before") { _ in
            sync.setEnabled(false)
            return "written"
        }
        XCTAssertFalse(completed)
        XCTAssertFalse(applied)
        XCTAssertNil(persistence.defaults.dictionary(forKey: "xdial.cloud.v1.marker")?["tag"])
    }

    func testConfirmedMergeAppliesAndMarksTheNewCloudVersion() async throws {
        let persistence = makePersistence()
        let sync = ConfigurationSync(defaults: persistence.defaults)
        var current = cloudCopy()
        let local = try makeLocalSnapshot(current)
        var archive = current
        archive.settings["language"] = "zh"
        sync.configure(noticeAccepted: false, capture: { current }, apply: { current = $0 })
        let completed = try await sync.uploadAndApplyMerge(archive, basedOn: local, owner: "owner", readTag: "before") { _ in
            XCTAssertEqual(current, local.configuration)
            return "written"
        }
        XCTAssertTrue(completed)
        XCTAssertEqual(current, archive)
        XCTAssertEqual(persistence.defaults.dictionary(forKey: "xdial.cloud.v1.marker")?["tag"] as? String, "written")
    }

    func testChangingLanguageWhileSyncIsDisabledRecordsThePreferenceAtTheSetter() throws {
        let persistence = makePersistence()
        let (app, _, _) = newDevice(persistence)
        app.cloudSync.setEnabled(false)
        app.cloudSync.observeLocalPreferences(app.cloudPreferences())
        let beforeEdit = Date().timeIntervalSince1970
        app.language = app.language == .en ? .zh : .en
        let times = try XCTUnwrap(persistence.defaults.dictionary(forKey: "xdial.cloud.v1.localSettingsUpdatedAt") as? [String: TimeInterval])
        XCTAssertEqual(Set(times.keys), ["language"])
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(times["language"]), beforeEdit)
    }

    func testConcurrentDisjointEditsMergeAutomaticallyAndPreserveBothSides() throws {
        let base = cloudCopy()
        let baseState = ConfigurationSync.SyncState(
            tag: "t1",
            profileHash: try ConfigurationSync.profileDigest(base.profile),
            libraryHash: nil,
            entityHashes: try ConfigurationSync.entityDigests(for: base.profile),
            syncedSettings: base.settings
        )

        // 手机改了 VPN 密码与 iOS 专属偏好
        var mobileProfile = base.profile
        mobileProfile.lines[1].vpnPassword = "rotated-password"
        let mobileConfig = CloudConfiguration(
            profile: mobileProfile.forCloud,
            settings: ["connectOnOpen": "false", "iosLiveActivity": "true"]
        )

        // Mac 新增了规则集、把规则绑到场景里，并改了 Mac 专属偏好
        var macProfile = base.profile
        let rule = RuleSet(id: "rule-ai", name: "AI", type: "manual", domains: ["example.ai"])
        macProfile.ruleSets.append(rule)
        macProfile.scenarios[0].bindings.append(RuleBinding(ruleSetID: "rule-ai", lineID: "vpn"))
        let macConfig = CloudConfiguration(
            profile: macProfile.forCloud,
            library: Data("{\"profiles\":[]}".utf8),
            settings: ["connectOnOpen": "true", "macSOCKSPort": "1080"],
            profileUpdatedAt: 200,
            settingsUpdatedAt: ["connectOnOpen": 200, "macSOCKSPort": 200]
        )

        let resolution = try ConfigurationSync.resolve(
            state: baseState,
            local: try makeLocalSnapshot(
                mobileConfig,
                profileUpdatedAt: 150,
                settingsUpdatedAt: ["connectOnOpen": 100, "iosLiveActivity": 150]
            ),
            remote: try makeRemoteSnapshot(tag: "t2", macConfig, recordModifiedAt: 200),
            validate: { try MobileConfigurationService.validate($0.profile) }
        )

        guard case .applyAndUpload(let merged) = resolution.action else {
            return XCTFail("Expected 3-way merge applyAndUpload, got \(resolution.action)")
        }
        // 同时保留手机的新密码与 Mac 的新规则/绑定，以及两端各自平台的偏好。
        XCTAssertEqual(merged.profile.lines.first { $0.id == "vpn" }?.vpnPassword, "rotated-password")
        XCTAssertTrue(merged.profile.ruleSets.contains { $0.id == "rule-ai" })
        XCTAssertTrue(merged.profile.scenarios[0].bindings.contains { $0.ruleSetID == "rule-ai" })
        XCTAssertEqual(merged.library, macConfig.library)
        XCTAssertEqual(merged.settings["iosLiveActivity"], "true")
        XCTAssertEqual(merged.settings["macSOCKSPort"], "1080")
        XCTAssertEqual(merged.settings["connectOnOpen"], "true")
    }

    func testContradictoryStructuralMergeFallsBackToLatestTimestamp() throws {
        var baseProfile = cloudCopy().profile
        var extra = Line(id: "proxy-1", name: "Proxy", type: "trojan")
        extra.trojanServer = "proxy.example.com"
        extra.trojanPassword = "secret"
        baseProfile.lines.append(extra)
        let rule = RuleSet(id: "rule-1", name: "Rule", type: "manual", domains: ["example.org"])
        baseProfile.ruleSets.append(rule)
        let baseState = ConfigurationSync.SyncState(
            tag: "t1",
            profileHash: try ConfigurationSync.profileDigest(baseProfile),
            libraryHash: nil,
            entityHashes: try ConfigurationSync.entityDigests(for: baseProfile),
            syncedSettings: [:]
        )

        // 本机把 rule-1 绑定到 proxy-1（时间 300，更新）
        var localProfile = baseProfile
        localProfile.scenarios[0].bindings.append(RuleBinding(ruleSetID: "rule-1", lineID: "proxy-1"))

        // 云端删除了 proxy-1（时间 200，更早）
        var remoteProfile = baseProfile
        remoteProfile.lines.removeAll { $0.id == "proxy-1" }

        let resolution = try ConfigurationSync.resolve(
            state: baseState,
            local: try makeLocalSnapshot(
                CloudConfiguration(profile: localProfile.forCloud, settings: [:]),
                profileUpdatedAt: 300
            ),
            remote: try makeRemoteSnapshot(
                tag: "t2",
                CloudConfiguration(profile: remoteProfile.forCloud, settings: [:], profileUpdatedAt: 200),
                recordModifiedAt: 200
            ),
            validate: { try MobileConfigurationService.validate($0.profile) }
        )
        guard case .uploadCloud(let winner) = resolution.action else {
            return XCTFail("Expected LWW fallback uploadCloud when merged profile is invalid, got \(resolution.action)")
        }
        XCTAssertTrue(winner.profile.lines.contains { $0.id == "proxy-1" })
        XCTAssertNoThrow(try MobileConfigurationService.validate(winner.profile))
    }

    func testFirstSyncWithTwoConfiguredDevicesPrefersRealTimestampThenRicherCopy() throws {
        let bare = cloudCopy()
        var richProfile = bare.profile
        var extra = Line(id: "proxy-1", name: "Tokyo", type: "trojan")
        extra.trojanServer = "tokyo.example.com"
        extra.trojanPassword = "pw"
        richProfile.lines.append(extra)
        let rich = CloudConfiguration(profile: richProfile.forCloud, settings: [:])

        // 有真实修改时间的一方胜过无时间戳的旧版配置
        let realBeatsLegacy = try ConfigurationSync.resolve(
            state: .empty,
            local: try makeLocalSnapshot(rich, profileUpdatedAt: 500),
            remote: try makeRemoteSnapshot(tag: "t1", bare, recordModifiedAt: 0)
        )
        guard case .uploadCloud(let uploaded) = realBeatsLegacy.action else {
            return XCTFail("Expected timestamped local to beat legacy remote, got \(realBeatsLegacy.action)")
        }
        XCTAssertTrue(uploaded.profile.lines.contains { $0.id == "proxy-1" })

        // 双方都无时间戳时，更丰富的配置胜出
        let richerWins = try ConfigurationSync.resolve(
            state: .empty,
            local: try makeLocalSnapshot(rich, profileUpdatedAt: 0),
            remote: try makeRemoteSnapshot(tag: "t1", bare, recordModifiedAt: 0)
        )
        guard case .uploadCloud = richerWins.action else {
            return XCTFail("Expected richer legacy config to win, got \(richerWins.action)")
        }
    }

    func testActiveScenarioSwitchIsDeviceLocalAndPreservedOnCloudUpdates() throws {
        let persistence = makePersistence()
        let (app, _, _) = newDevice(persistence)
        var initial = cloudCopy()
        initial.profile.scenarios.append(Scenario(id: "overseas", name: "Overseas", defaultLineID: "direct"))
        try app.applyCloudConfiguration(initial)
        XCTAssertEqual(app.profile.activeScenarioID, "cloud-scenario")
        XCTAssertNil(app.localConfigurationModifiedAt)

        // 本机切换到另一个场景不应改变同步摘要，也不应记录为配置修改
        let digestBefore = try ConfigurationSync.profileDigest(app.profile)
        app.profile.activeScenarioID = "overseas"
        XCTAssertTrue(app.save())
        XCTAssertEqual(try ConfigurationSync.profileDigest(app.profile), digestBefore)
        XCTAssertNil(app.localConfigurationModifiedAt)

        // 云端更新密码但仍停留在 cloud-scenario：已配置的本机保留自己的 overseas 场景
        var updated = initial
        updated.profile.lines[1].vpnPassword = "new-secret"
        updated.profile.activeScenarioID = "cloud-scenario"
        try app.applyCloudConfiguration(updated)
        XCTAssertEqual(app.profile.lines[1].vpnPassword, "new-secret")
        XCTAssertEqual(app.profile.activeScenarioID, "overseas")

        // 云端删掉 overseas 后，本机平滑回退到云端有效场景
        var removed = updated
        removed.profile.scenarios.removeAll { $0.id == "overseas" }
        try app.applyCloudConfiguration(removed)
        XCTAssertEqual(app.profile.activeScenarioID, "cloud-scenario")
    }

    func testFreshInstallIsPristineAndCanBeCaptured() throws {
        let (app, _, _) = newDevice(makePersistence())
        XCTAssertTrue(app.hasNeverSavedConfiguration)
        XCTAssertTrue(app.isDefaultOnlyConfiguration)
        XCTAssertNoThrow(try app.cloudConfiguration())
        XCTAssertTrue(app.save())
        XCTAssertFalse(app.hasNeverSavedConfiguration)
        // 仅保存默认配置（未填凭据、未改内容）仍视为 default-only，不会阻挡自动采用 iCloud 配置。
        XCTAssertTrue(app.isDefaultOnlyConfiguration)
    }

    func testCloudSyncStatusLocalizationSeparatesChineseAndEnglish() {
        let upToDateZh = ConfigurationSync.Status.upToDate(Date(timeIntervalSince1970: 1_700_000_000))
            .localizedText(chinese: true)
        let upToDateEn = ConfigurationSync.Status.upToDate(Date(timeIntervalSince1970: 1_700_000_000))
            .localizedText(chinese: false)
        XCTAssertTrue(upToDateZh.hasPrefix("已同步 · "))
        XCTAssertFalse(upToDateZh.contains("Up to date"))
        XCTAssertTrue(upToDateEn.hasPrefix("Up to date · "))
        XCTAssertFalse(upToDateEn.contains("已同步"))

        let notSignedInZh = ConfigurationSync.Status.cloudKitError(.notAuthenticated).localizedText(chinese: true)
        let notSignedInEn = ConfigurationSync.Status.cloudKitError(.notAuthenticated).localizedText(chinese: false)
        XCTAssertTrue(notSignedInZh.contains("未登录 iCloud"))
        XCTAssertFalse(notSignedInZh.contains("Sign in"))
        XCTAssertTrue(notSignedInEn.contains("Sign in to iCloud"))
        XCTAssertFalse(notSignedInEn.contains("未登录"))

        let offlineZh = ConfigurationSync.Status.cloudKitError(.networkUnavailable).localizedText(chinese: true)
        let quotaZh = ConfigurationSync.Status.cloudKitError(.quotaExceeded).localizedText(chinese: true)
        let busyEn = ConfigurationSync.Status.cloudKitError(.serviceUnavailable).localizedText(chinese: false)
        XCTAssertTrue(offlineZh.contains("网络不可用"))
        XCTAssertTrue(quotaZh.contains("储存空间不足"))
        XCTAssertTrue(busyEn.contains("temporarily busy"))

        let deferredZh = ConfigurationSync.Status.issue(.deferredUntilDisconnect).localizedText(chinese: true)
        let deferredEn = ConfigurationSync.Status.issue(.deferredUntilDisconnect).localizedText(chinese: false)
        XCTAssertTrue(deferredZh.contains("断开后"))
        XCTAssertFalse(deferredZh.contains("disconnect"))
        XCTAssertTrue(deferredEn.contains("disconnect"))
        XCTAssertFalse(deferredEn.contains("断开"))
    }

    func testFreshCompanyPresetInstallIsPristineAndCanBeCaptured() throws {
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/Seed.example.json")
        let seed = try MobileSeed.decode(Data(contentsOf: example))
        let app = AppState(engine: RuntimeSpyEngine(), persistence: makePersistence(),
                           seed: seed.profileSeed, connectsAfterFirstCloudConfiguration: true)
        XCTAssertTrue(app.hasCompanyPreset)
        XCTAssertTrue(app.hasNeverSavedConfiguration)
        XCTAssertNoThrow(try app.cloudConfiguration())
    }

    func testTVConnectsOnceAfterItsFirstCloudConfiguration() async throws {
        let persistence = makePersistence()
        let (app, engine, manager) = newDevice(persistence)
        try app.applyCloudConfiguration(cloudCopy())
        XCTAssertFalse(app.hasNeverSavedConfiguration)
        XCTAssertTrue(app.canConnect, app.activeConfigurationIssues.joined(separator: "\n"))

        // 云端「打开即连接」是关的，也不影响这一次。
        XCTAssertFalse(app.connectOnOpenEnabled)
        let started = await app.connectAfterFirstCloudConfiguration()
        XCTAssertTrue(started)
        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertEqual(manager.lastOrigin, .launch)

        engine.setStatus("disconnected")
        let again = await app.connectAfterFirstCloudConfiguration()
        XCTAssertFalse(again)
        // 之后的云端更新不再触发连接。
        try app.applyCloudConfiguration(cloudCopy())
        let later = await app.connectAfterFirstCloudConfiguration()
        XCTAssertFalse(later)
        XCTAssertEqual(manager.startCallCount, 1)
    }

    func testDeviceWithItsOwnConfigurationDoesNotConnect() async throws {
        let (app, _, manager) = newDevice(makePersistence())
        XCTAssertTrue(app.save())
        try app.applyCloudConfiguration(cloudCopy())
        let started = await app.connectAfterFirstCloudConfiguration()
        XCTAssertFalse(started)
        XCTAssertEqual(manager.startCallCount, 0)
    }

    func testWaitsForForegroundWhenCloudConfigurationArrivesInBackground() async throws {
        let (app, _, manager) = newDevice(makePersistence(), foregroundActive: false)
        try app.applyCloudConfiguration(cloudCopy())
        XCTAssertFalse(app.cloudSetupConnectionReady)
        let inBackground = await app.connectAfterFirstCloudConfiguration()
        XCTAssertFalse(inBackground)
        XCTAssertEqual(manager.startCallCount, 0)

        app.cloudSetupForegroundActive = true
        XCTAssertTrue(app.cloudSetupConnectionReady)
        let inForeground = await app.connectAfterFirstCloudConfiguration()
        XCTAssertTrue(inForeground)
        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertFalse(app.cloudSetupConnectionReady)
    }

    func testLeavingForegroundDuringStatusRefreshDoesNotConsumeConnection() async throws {
        let (app, _, manager) = newDevice(makePersistence())
        try app.applyCloudConfiguration(cloudCopy())
        manager.onRefreshProfileStatus = { app.cloudSetupForegroundActive = false }
        let interrupted = await app.connectAfterFirstCloudConfiguration()
        manager.onRefreshProfileStatus = nil
        XCTAssertFalse(interrupted)
        XCTAssertEqual(manager.startCallCount, 0)

        app.cloudSetupForegroundActive = true
        let resumed = await app.connectAfterFirstCloudConfiguration()
        XCTAssertTrue(resumed)
        XCTAssertEqual(manager.startCallCount, 1)
    }

    func testUserDisconnectBeforeTheDecisionWins() async throws {
        let (app, _, manager) = newDevice(makePersistence())
        try app.applyCloudConfiguration(cloudCopy())
        app.disconnect()
        let started = await app.connectAfterFirstCloudConfiguration()
        XCTAssertFalse(started)
        XCTAssertEqual(manager.startCallCount, 0)
    }

    func testUserDisconnectWhileWaitingForCloudConfigurationWins() async throws {
        let (app, _, manager) = newDevice(makePersistence())
        app.disconnect()
        try app.applyCloudConfiguration(cloudCopy())
        let started = await app.connectAfterFirstCloudConfiguration()
        XCTAssertFalse(started)
        XCTAssertEqual(manager.startCallCount, 0)
    }

    func testIPhoneOnlyTakesTheConfiguration() async throws {
        let (app, _, manager) = newDevice(makePersistence(), connects: false)
        try app.applyCloudConfiguration(cloudCopy())
        XCTAssertEqual(app.profile.activeScenarioID, "cloud-scenario")
        let started = await app.connectAfterFirstCloudConfiguration()
        XCTAssertFalse(started)
        XCTAssertEqual(manager.startCallCount, 0)
    }

    func testPlatformDefault() {
        XCTAssertFalse(AppState.platformConnectsAfterFirstCloudConfiguration)
    }
}

/// 公开版的「数据使用说明」：确认之前不使用服务。
@MainActor
final class DataUseNoticeTests: XCTestCase {
    private func makePersistence(accepted: Bool) -> AppPersistenceContext {
        let context = AppPersistenceContext.testing(identifier: "notice-" + UUID().uuidString)
        XCTAssertTrue(context.clearForTesting())
        addTeardownBlock { XCTAssertTrue(context.clearForTesting()) }
        if accepted { context.defaults.set(AppState.dataUseNoticeVersion, forKey: context.dataUseNoticeKey) }
        return context
    }

    private func configuredProfile() -> Profile {
        var profile = Profile.bootstrap()
        profile.lines[1].vpnServer = "gateway.example.com"
        profile.lines[1].vpnUsername = "tester"
        profile.lines[1].vpnPassword = "secret"
        profile.scenarios = [Scenario(id: "test-scenario", name: "Test", defaultLineID: "vpn")]
        profile.activeScenarioID = "test-scenario"
        profile.ensureConnectivityTestConfiguration()
        return profile
    }

    private func makeApp(_ persistence: AppPersistenceContext) -> (AppState, RuntimeSpyEngine, RuntimeSpyManager) {
        let engine = RuntimeSpyEngine()
        let manager = RuntimeSpyManager(engine: engine)
        let app = AppState(engine: engine, tunnelManager: manager, persistence: persistence)
        app.profile = configuredProfile()
        return (app, engine, manager)
    }

    func testNoConnectionBeforeTheNoticeIsConfirmed() async {
        let (app, engine, manager) = makeApp(makePersistence(accepted: false))
        XCTAssertFalse(app.dataUseNoticeAccepted)
        app.connect()
        await Task.yield()
        XCTAssertEqual(manager.startCallCount, 0)
        XCTAssertNotNil(engine.lastError)

        app.acceptDataUseNotice()
        app.connect()
        await Task.yield()
        XCTAssertEqual(manager.startCallCount, 1)
    }

    func testUpgradingWithAuthorizedBackgroundSpeedWaitsForNewNotice() async {
        final class AuthorizedLocationManager: CLLocationManager {
            override var authorizationStatus: CLAuthorizationStatus { .authorizedWhenInUse }
            var onStart: (() -> Void)?
            override func startUpdatingLocation() { onStart?() }
        }

        let defaults = UserDefaults.standard
        let keys = [ConnectionActivityController.preferenceKey, ConnectionActivityController.backgroundSpeedKey]
        let original = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, original) { defaults.set(value, forKey: key) } }
        for key in keys { defaults.set(true, forKey: key) }

        for previousVersion in [4, 5, 6] {
            let persistence = makePersistence(accepted: false)
            persistence.defaults.set(previousVersion, forKey: persistence.dataUseNoticeKey)
            let (app, engine, _) = makeApp(persistence)
            engine.setStatus("connected")

            let manager = AuthorizedLocationManager()
            let location = LocationScenarios(manager: manager)
            manager.onStart = { XCTFail("Started location before confirming the new notice") }
            location.attach(app)
            location.reconcile()
            XCTAssertFalse(app.dataUseNoticeAccepted)
            XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
            // Drain the initial status/profile delivery before testing the consent change alone.
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            let started = expectation(description: "Start background location after confirmation")
            manager.onStart = { started.fulfill() }
            app.acceptDataUseNotice()
            await fulfillment(of: [started], timeout: 3)
            XCTAssertTrue(manager.allowsBackgroundLocationUpdates)
            XCTAssertTrue(makeApp(persistence).0.dataUseNoticeAccepted)
        }
    }

    func testConfirmationIsRememberedForTheCurrentVersion() {
        let persistence = makePersistence(accepted: false)
        let (first, _, _) = makeApp(persistence)
        first.acceptDataUseNotice()
        let (next, _, _) = makeApp(persistence)
        XCTAssertTrue(next.dataUseNoticeAccepted)
        // 说明内容升级后需要重新确认。
        persistence.defaults.set(AppState.dataUseNoticeVersion - 1, forKey: persistence.dataUseNoticeKey)
        let (older, _, _) = makeApp(persistence)
        XCTAssertFalse(older.dataUseNoticeAccepted)
    }

    func testConnectOnOpenWaitsForTheConfirmation() async {
        let persistence = makePersistence(accepted: false)
        persistence.defaults.set(true, forKey: persistence.connectOnOpenKey)
        let (app, engine, manager) = makeApp(persistence)
        let early = await app.connectAfterOpeningIfWanted()
        XCTAssertFalse(early)
        XCTAssertEqual(manager.startCallCount, 0)
        XCTAssertNil(engine.lastError, "no error is shown for a launch connection that is still waiting")

        app.acceptDataUseNotice()
        let started = await app.connectAfterOpeningIfWanted()
        XCTAssertTrue(started)
        XCTAssertEqual(manager.startCallCount, 1)
    }

    func testPostAppUpdateRecoveryReconnectsEvenWithoutConnectOnOpenOrWhileOnDemandArmed() async {
        let persistence = makePersistence(accepted: true)
        persistence.defaults.set(false, forKey: persistence.connectOnOpenKey)
        let (app, _, manager) = makeApp(persistence)
        manager.simulateSystemOnDemandActive()
        manager.hasPendingAppUpdateRecovery = true

        let started = await app.connectAfterOpeningIfWanted()
        XCTAssertTrue(started)
        XCTAssertEqual(manager.startCallCount, 1)
        XCTAssertEqual(manager.lastOrigin, .updateRecovery)
        XCTAssertFalse(manager.hasPendingAppUpdateRecovery)
    }

    func testPostAppUpdateRecoveryClearsMarkerIfOnDemandAlreadyReconnected() async {
        let persistence = makePersistence(accepted: true)
        persistence.defaults.set(false, forKey: persistence.connectOnOpenKey)
        let (app, engine, manager) = makeApp(persistence)
        engine.setStatus("connected")
        manager.hasPendingAppUpdateRecovery = true

        let started = await app.connectAfterOpeningIfWanted()
        XCTAssertFalse(started)
        XCTAssertEqual(manager.startCallCount, 0)
        XCTAssertFalse(manager.hasPendingAppUpdateRecovery)
    }

    func testPublicBuildHasNoCompanyPresetAndNoRegionLookupClaim() {
        let (app, _, _) = makeApp(makePersistence(accepted: true))
        XCTAssertFalse(app.hasCompanyPreset)
        let publicText = DataUseNotice.sections(isChinese: false, companyPreset: false).flatMap(\.points).joined()
        let companyText = DataUseNotice.sections(isChinese: false, companyPreset: true).flatMap(\.points).joined()
        XCTAssertFalse(publicText.contains("gspe1-ssl.ls.apple.com"), "the public build never looks up the exit region")
        XCTAssertTrue(companyText.contains("gspe1-ssl.ls.apple.com"))
        // Every third-party service the code contacts automatically is named.
        for service in ["1.1.1.1", "1.0.0.1", "www.apple.com", "223.5.5.5", "www.gstatic.com", "checkip.amazonaws.com", "GitHub"] {
            XCTAssertTrue(publicText.contains(service), service)
        }
        for zh in [true, false] {
            XCTAssertEqual(DataUseNotice.sections(isChinese: zh, companyPreset: false).count, 6)
        }
    }

    func testCollectionClaimCoversOnlyTheClientAndCompanyLinesNeedAnOwnAccount() {
        for zh in [true, false] {
            for preset in [true, false] {
                let text = DataUseNotice.sections(isChinese: zh, companyPreset: preset).flatMap(\.points).joined()
                // 公司网关由公司运营：说明只为客户端作承诺，不说「不运行收集数据的服务器」。
                XCTAssertFalse(text.contains("不运行收集") || text.contains("runs no server"))
                XCTAssertTrue(text.contains(zh ? "自己的公司账号" : "your own company account"))
                XCTAssertTrue(text.contains(zh ? "以公司的规定为准" : "governed by your company's policies"))
            }
        }
    }

    func testPrivacyPolicyLinkMatchesTheStoreRecord() {
        // 与 App Store Connect 里填写的隐私政策地址一致；说明页和设置都链接到它。
        XCTAssertEqual(DataUseNoticeView.privacyPolicyURL?.absoluteString, "https://xindong.github.io/XDial/privacy/")
    }

    func testPublicBuildWordingDoesNotAssumeACompanyAccount() {
        let problem = ConnectionProblem.classify("dial tcp: connection refused", isChinese: false, companyPreset: false)
        XCTAssertEqual(problem?.title, "Can't reach the VPN server")
        let company = ConnectionProblem.classify("dial tcp: connection refused", isChinese: false)
        XCTAssertEqual(company?.title, "Can't reach the company VPN server")
    }
}
