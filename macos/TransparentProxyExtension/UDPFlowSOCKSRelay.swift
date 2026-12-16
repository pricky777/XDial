import Foundation
import Network
@preconcurrency import NetworkExtension
import OSLog

/// Relays one `NEAppProxyUDPFlow` over SOCKS5 UDP ASSOCIATE.
///
/// The flow and the association have different lifetimes. A SOCKS association
/// belongs to one engine generation and dies with it; the flow belongs to an
/// application socket that macOS will never hand us again. The supervisor
/// therefore owns the flow, each association registers itself with the relay
/// registry on its own, and a replaced generation only tears the association
/// down — the flow is re-associated against the new generation instead of
/// being closed underneath the application.
enum UDPFlowSOCKSRelay {
    /// One association attempt against the registry's current generation.
    struct AssociationTicket: @unchecked Sendable {
        let socksPort: UInt16
        let credentials: SOCKSCredentials?
        let generation: String
        /// Registers the association handle with the relay registry.
        let attach: (ProviderRelayHandle) -> Bool
        /// Releases the registry reservation this ticket holds.
        let finish: () -> Void

        init(
            socksPort: UInt16,
            credentials: SOCKSCredentials?,
            generation: String,
            attach: @escaping (ProviderRelayHandle) -> Bool,
            finish: @escaping () -> Void
        ) {
            self.socksPort = socksPort
            self.credentials = credentials
            self.generation = generation
            self.attach = attach
            self.finish = finish
        }
    }

    private enum RelayError: Error {
        case invalidEndpoint
        case socksUnavailable
        case socksProtocol(String)
        case flowClosed
        case generationUnavailable
        case associationEnded
    }

    /// Raised by the downlink half when the application flow itself failed.
    /// Re-associating cannot help, so the supervisor stops.
    private struct FlowFailure: Error {
        let underlying: Error
    }

    private enum AssociationOutcome {
        case associationEnded(stage: String, error: Error?, duration: TimeInterval)
        case flowEnded(stage: String, error: Error?)
    }

    static func start(
        flow: NEAppProxyUDPFlow,
        initialEndpoint: Network.NWEndpoint?,
        initialTicket: AssociationTicket,
        nextTicket: @escaping @Sendable () -> AssociationTicket?,
        policy: RelayReassociationPolicy = .default,
        traffic: ProviderTrafficLedger,
        logger: Logger
    ) {
        let channel = UDPFlowChannel(flow: flow, initialEndpoint: initialEndpoint)
        Task.detached(priority: .userInitiated) {
            await supervise(
                channel: channel,
                initialTicket: initialTicket,
                nextTicket: nextTicket,
                policy: policy,
                traffic: traffic,
                logger: logger
            )
        }
    }

    private static func supervise(
        channel: UDPFlowChannel,
        initialTicket: AssociationTicket,
        nextTicket: @escaping @Sendable () -> AssociationTicket?,
        policy: RelayReassociationPolicy,
        traffic: ProviderTrafficLedger,
        logger: Logger
    ) async {
        let trialID = initialTicket.generation
        do {
            // UDP callers may send and close before a SOCKS association can
            // finish. Open immediately so NetworkExtension retains and buffers
            // the flow while the fail-closed relay is prepared.
            try await open(channel.flow)
        } catch {
            if isExpectedFlowClosure(error) {
                logger.debug(
                    "udp-relay-closed trial=\(trialID, privacy: .public) flow=\(channel.diagnosticID, privacy: .public) stage=flow-open code=\(diagnosticCode(error), privacy: .public)"
                )
            } else {
                logger.error(
                    "udp-relay-error trial=\(trialID, privacy: .public) flow=\(channel.diagnosticID, privacy: .public) stage=flow-open code=\(diagnosticCode(error), privacy: .public)"
                )
            }
            initialTicket.finish()
            channel.close(with: error)
            return
        }

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await uplink(
                    channel: channel,
                    trialID: trialID,
                    traffic: traffic,
                    logger: logger
                )
            }
            group.addTask {
                await associationLoop(
                    channel: channel,
                    initialTicket: initialTicket,
                    nextTicket: nextTicket,
                    policy: policy,
                    traffic: traffic,
                    logger: logger
                )
            }
            await group.next()
            // Whichever half finished has already closed the channel, which
            // unblocks the pending NetworkExtension callback of the other.
            group.cancelAll()
            await group.waitForAll()
        }
        logger.debug(
            "udp-relay-finished trial=\(trialID, privacy: .public) flow=\(channel.diagnosticID, privacy: .public)"
        )
    }

    /// Reads the application's datagrams for the whole life of the flow.
    ///
    /// When no association is ready, this loop retains only the bounded batch
    /// already returned by NetworkExtension. This prevents the first datagram
    /// from being consumed during the initial SOCKS handshake without creating
    /// an unbounded application-side queue.
    private static func uplink(
        channel: UDPFlowChannel,
        trialID: String,
        traffic: ProviderTrafficLedger,
        logger: Logger
    ) async {
        let remoteHostname = channel.flow.remoteHostname
        do {
            while !Task.isCancelled {
                let datagrams = try await readDatagrams(from: channel.flow)
                guard let datagrams, !datagrams.isEmpty else {
                    channel.close(with: nil)
                    return
                }
                for (payload, endpoint) in datagrams {
                    guard let association = try await channel.waitForCurrent()
                    else { return }
                    try Task.checkCancellation()
                    guard let datagramConnection = association.datagramConnection
                    else {
                        channel.release(association)
                        continue
                    }
                    let packet: Data
                    do {
                        packet = try channel.codec.encode(
                            payload: payload,
                            destination: endpoint,
                            remoteHostname: remoteHostname
                        )
                    } catch {
                        logger.debug(
                            "udp-send-dropped trial=\(trialID, privacy: .public) flow=\(channel.diagnosticID, privacy: .public) code=\(diagnosticCode(error), privacy: .public)"
                        )
                        continue
                    }
                    do {
                        try await send(packet, to: datagramConnection)
                    } catch NWError.posix(.ENOBUFS) {
                        // An application datagram may be dropped when the
                        // interface queue is full. Keep the association.
                        continue
                    } catch {
                        // An upstream send failure invalidates the association,
                        // not the flow. Retire it and let the supervisor
                        // re-associate.
                        channel.release(association, with: error)
                        continue
                    }
                    traffic.recordUpload(
                        payload.count,
                        transactionID: association.generation
                    )
                }
            }
        } catch {
            if Task.isCancelled {
                return
            }
            if isExpectedFlowClosure(error) {
                logger.debug(
                    "udp-relay-closed trial=\(trialID, privacy: .public) flow=\(channel.diagnosticID, privacy: .public) stage=flow-read code=\(diagnosticCode(error), privacy: .public)"
                )
            } else {
                logger.error(
                    "udp-relay-error trial=\(trialID, privacy: .public) flow=\(channel.diagnosticID, privacy: .public) stage=flow-read code=\(diagnosticCode(error), privacy: .public)"
                )
            }
            channel.close(with: error)
        }
    }

    private static func associationLoop(
        channel: UDPFlowChannel,
        initialTicket: AssociationTicket,
        nextTicket: @escaping @Sendable () -> AssociationTicket?,
        policy: RelayReassociationPolicy,
        traffic: ProviderTrafficLedger,
        logger: Logger
    ) async {
        let trialID = initialTicket.generation
        var ticket = initialTicket
        var budget = RelayReassociationBudget(policy: policy)

        while !Task.isCancelled {
            let outcome = await runAssociation(
                channel: channel,
                ticket: ticket,
                traffic: traffic,
                logger: logger
            )
            if channel.isClosed || Task.isCancelled {
                return
            }
            switch outcome {
            case let .flowEnded(stage, error):
                if let error, isExpectedFlowClosure(error) {
                    logger.debug(
                        "udp-relay-closed trial=\(trialID, privacy: .public) flow=\(channel.diagnosticID, privacy: .public) stage=\(stage, privacy: .public) code=\(diagnosticCode(error), privacy: .public)"
                    )
                } else if let error {
                    logger.error(
                        "udp-relay-error trial=\(trialID, privacy: .public) flow=\(channel.diagnosticID, privacy: .public) stage=\(stage, privacy: .public) code=\(diagnosticCode(error), privacy: .public)"
                    )
                }
                channel.close(with: error)
                return
            case let .associationEnded(stage, error, duration):
                guard
                    let delay = budget.nextDelay(
                        afterAssociationLasting: duration
                    )
                else {
                    logger.error(
                        "udp-relay-reassociate-exhausted trial=\(trialID, privacy: .public) flow=\(channel.diagnosticID, privacy: .public) stage=\(stage, privacy: .public) attempt=\(budget.attempt) code=\(diagnosticCode(error), privacy: .public)"
                    )
                    channel.close(
                        with: error ?? AppProxyFlowCloseError.aborted
                    )
                    return
                }
                if delay > 0 {
                    do {
                        try await Task.sleep(
                            nanoseconds: UInt64(delay * 1_000_000_000)
                        )
                    } catch {
                        return
                    }
                }
                guard let next = nextTicket() else {
                    logger.notice(
                        "udp-relay-reassociate-unavailable trial=\(trialID, privacy: .public) flow=\(channel.diagnosticID, privacy: .public) stage=\(stage, privacy: .public) attempt=\(budget.attempt)"
                    )
                    channel.close(with: AppProxyFlowCloseError.aborted)
                    return
                }
                logger.notice(
                    "udp-relay-reassociate trial=\(trialID, privacy: .public) flow=\(channel.diagnosticID, privacy: .public) generation=\(next.generation, privacy: .public) attempt=\(budget.attempt) stage=\(stage, privacy: .public) code=\(diagnosticCode(error), privacy: .public)"
                )
                ticket = next
            }
        }
    }

    /// Runs one association to completion and reports why it ended.
    ///
    /// The handle registered here owns only the association's loopback
    /// connections: registry cancellation tears those down promptly — keeping
    /// the bounded handoff drain honest — and never touches the flow.
    private static func runAssociation(
        channel: UDPFlowChannel,
        ticket: AssociationTicket,
        traffic: ProviderTrafficLedger,
        logger: Logger
    ) async -> AssociationOutcome {
        guard ticket.socksPort != 0 else {
            ticket.finish()
            return .associationEnded(
                stage: "control-connect",
                error: RelayError.invalidEndpoint,
                duration: 0
            )
        }
        let control = RelaySocket(
            kind: .stream,
            endpoint: .loopbackIPv4(port: ticket.socksPort)
        )
        let association = UDPAssociation(
            control: control,
            generation: ticket.generation
        )
        let shutdown = RelayTaskShutdown { error in
            association.tearDown(with: error)
        }
        let box = UDPRelayOneShotBox<AssociationOutcome>()
        let handle = ProviderRelayHandle(
            shutdown: shutdown,
            operation: {
                let outcome = await withTaskCancellationHandler {
                    await establish(
                        channel: channel,
                        association: association,
                        control: control,
                        ticket: ticket,
                        shutdown: shutdown,
                        traffic: traffic,
                        logger: logger
                    )
                } onCancel: {
                    shutdown.finish(with: AppProxyFlowCloseError.aborted)
                }
                channel.release(association)
                shutdown.finish(with: AppProxyFlowCloseError.aborted)
                box.resolve(
                    outcome
                )
            }
        )
        guard ticket.attach(handle) else {
            // The generation moved on between the reservation and here.
            ticket.finish()
            association.tearDown(with: AppProxyFlowCloseError.aborted)
            return .associationEnded(
                stage: "attach",
                error: RelayError.generationUnavailable,
                duration: 0
            )
        }
        guard handle.start(onFinish: { ticket.finish() }) else {
            ticket.finish()
            association.tearDown(with: AppProxyFlowCloseError.aborted)
            return .associationEnded(
                stage: "attach",
                error: RelayError.generationUnavailable,
                duration: 0
            )
        }
        return await box.wait()
    }

    private static func establish(
        channel: UDPFlowChannel,
        association: UDPAssociation,
        control: RelaySocket,
        ticket: AssociationTicket,
        shutdown: RelayTaskShutdown,
        traffic: ProviderTrafficLedger,
        logger: Logger
    ) async -> AssociationOutcome {
        var stage = "control-connect"
        var healthClock = RelayAssociationHealthClock()
        do {
            try await control.connect()
            stage = "udp-associate"
            let systemInterface = FlowSystemInterface(
                isBound: channel.flow.isBound,
                interfaceName: channel.flow.interface?.name
            )
            if systemInterface == .invalid {
                throw RelayError.invalidEndpoint
            }
            let boundInterface = systemInterface.name
            let localPort = Self.localPort(for: channel.flow.localFlowEndpoint)
            let relayEndpoint = try await associateUDP(
                control,
                credentials: ticket.credentials,
                boundInterface: boundInterface,
                localPort: localPort
            )
            stage = "relay-connect"
            let datagramConnection = RelaySocket(
                kind: .datagram,
                endpoint: relayEndpoint
            )
            association.install(datagram: datagramConnection)
            try await datagramConnection.connect()
            if boundInterface != nil || localPort != nil {
                stage = "bound-association-marker"
                // sing 的 SOCKS 服务端丢弃 UDP ASSOCIATE 的请求地址，只把首个
                // 数据报的目标交给处理器。先发一个标记包携带系统选定的接口与
                // 本地源端口，sing-box 读取后丢弃它；之后的每个数据报才是 App 的真实流量。
                guard let marker =
                        TransparentProxyFlowMetadata.udpAssociationMarkerDatagram(
                            boundInterface: boundInterface,
                            localPort: localPort
                        )
                else {
                    throw RelayError.invalidEndpoint
                }
                try await send(marker, to: datagramConnection)
            }
            guard channel.adopt(association) else {
                throw RelayError.flowClosed
            }
            healthClock.markReady()
            logger.debug(
                "udp-relay-started trial=\(ticket.generation, privacy: .public) flow=\(channel.diagnosticID, privacy: .public)"
            )
            stage = "relay"
            try await RelayTaskGroup.run(
                operations: [
                    {
                        try await downlink(
                            channel: channel,
                            association: association,
                            traffic: traffic,
                            logger: logger
                        )
                    },
                    {
                        try await monitorControl(control)
                    },
                ],
                shutdown: shutdown
            )
            return .associationEnded(
                stage: stage,
                error: RelayError.associationEnded,
                duration: healthClock.duration()
            )
        } catch let failure as FlowFailure {
            return .flowEnded(stage: "flow-write", error: failure.underlying)
        } catch {
            return .associationEnded(
                stage: stage,
                error: error,
                duration: healthClock.duration()
            )
        }
    }

    private static func downlink(
        channel: UDPFlowChannel,
        association: UDPAssociation,
        traffic: ProviderTrafficLedger,
        logger: Logger
    ) async throws {
        while !Task.isCancelled {
            guard let datagramConnection = association.datagramConnection else {
                throw RelayError.socksUnavailable
            }
            let packet = try await receiveMessage(from: datagramConnection)
            if packet.isEmpty {
                return
            }
            let decoded: (payload: Data, endpoint: Network.NWEndpoint)?
            do {
                decoded = try channel.codec.decode(packet: packet)
            } catch {
                // A single malformed datagram is not a reason to retire the
                // association, let alone the application's socket.
                logger.debug(
                    "udp-receive-dropped trial=\(association.generation, privacy: .public) flow=\(channel.diagnosticID, privacy: .public) code=\(diagnosticCode(error), privacy: .public)"
                )
                continue
            }
            guard let decoded else {
                logger.debug(
                    "udp-receive-unmapped trial=\(association.generation, privacy: .public) flow=\(channel.diagnosticID, privacy: .public)"
                )
                continue
            }
            do {
                try await writeDatagrams(
                    [(decoded.payload, decoded.endpoint)],
                    to: channel.flow
                )
            } catch {
                throw FlowFailure(underlying: error)
            }
            traffic.recordDownload(
                decoded.payload.count,
                transactionID: association.generation
            )
        }
    }

    private static func isExpectedFlowClosure(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NEAppProxyErrorDomain else {
            return false
        }
        // NEAppProxyFlowErrorPeerReset / NEAppProxyFlowErrorAborted.
        return nsError.code == 2 || nsError.code == 5
    }

    private static func diagnosticCode(_ error: Error?) -> String {
        guard let error else {
            return "none"
        }
        switch error {
        case RelayError.invalidEndpoint:
            return "invalid-endpoint"
        case RelayError.socksUnavailable:
            return "socks-unavailable"
        case RelayError.socksProtocol:
            return "socks-protocol"
        case RelayError.flowClosed:
            return "flow-closed"
        case RelayError.generationUnavailable:
            return "generation-unavailable"
        case RelayError.associationEnded:
            return "association-ended"
        case UDPRelayDatagramError.invalidDestination:
            return "invalid-endpoint"
        case UDPRelayDatagramError.fragmentedDatagram:
            return "fragmented-datagram"
        case UDPRelayDatagramError.malformedPacket:
            return "socks-protocol"
        default:
            return RelaySystemDiagnostic.code(for: error)
        }
    }

    private static func localPort(
        for endpoint: Network.NWEndpoint?
    ) -> UInt16? {
        guard
            case let .hostPort(_, port) = endpoint,
            port.rawValue != 0
        else {
            return nil
        }
        return port.rawValue
    }

    private static func associateUDP(
        _ connection: RelaySocket,
        credentials: SOCKSCredentials?,
        boundInterface: String?,
        localPort: UInt16?
    ) async throws -> RelaySocket.Endpoint {
        let method: UInt8 = credentials == nil ? 0x00 : 0x02
        try await send(Data([0x05, 0x01, method]), to: connection)
        let greeting = try await receiveExactly(2, from: connection)
        guard greeting == Data([0x05, method]) else {
            throw RelayError.socksProtocol("authentication rejected")
        }
        if let credentials {
            try await authenticate(credentials, connection: connection)
        }

        // UDP ASSOCIATE with 0.0.0.0:0 asks the server to select its relay.
        // A bound or port-pinned flow uses the authenticated domain envelope to
        // preserve the interface/local port macOS already assigned; it is not a
        // routing destination.
        var request = Data([0x05, 0x03, 0x00])
        if boundInterface != nil || localPort != nil {
            guard let metadata =
                    TransparentProxyFlowMetadata.encodeUDPAssociationMetadata(
                        boundInterface: boundInterface,
                        localPort: localPort
                    )
            else {
                throw RelayError.invalidEndpoint
            }
            request.append(0x03)
            request.append(UInt8(metadata.count))
            request.append(metadata)
        } else {
            request.append(contentsOf: [0x01, 0x00, 0x00, 0x00, 0x00])
        }
        request.append(contentsOf: [0x00, 0x00])
        try await send(request, to: connection)
        let header = try await receiveExactly(4, from: connection)
        guard header[0] == 0x05, header[1] == 0x00 else {
            throw RelayError.socksProtocol("UDP associate rejected")
        }
        // sing-box answers with the numeric address it listens on; an
        // unspecified address means "the address you reached me on".
        let address: RelaySocket.Endpoint.Address
        switch header[3] {
        case 0x01:
            let raw = try await receiveExactly(4, from: connection)
            address = raw == Data([0, 0, 0, 0])
                ? .ipv4([127, 0, 0, 1])
                : .ipv4(Array(raw))
        case 0x04:
            let raw = try await receiveExactly(16, from: connection)
            address = raw == Data(count: 16)
                ? .ipv6(Array(repeating: 0, count: 15) + [1])
                : .ipv6(Array(raw))
        default:
            throw RelayError.socksProtocol("invalid relay address type")
        }
        let portData = try await receiveExactly(2, from: connection)
        let port = UInt16(portData[0]) << 8 | UInt16(portData[1])
        guard port != 0 else {
            throw RelayError.socksProtocol("invalid relay port")
        }
        return RelaySocket.Endpoint(address: address, port: port)
    }

    private static func authenticate(
        _ credentials: SOCKSCredentials,
        connection: RelaySocket
    ) async throws {
        let username = Array(credentials.username.utf8)
        let password = Array(credentials.password.utf8)
        guard
            !username.isEmpty,
            username.count <= 255,
            !password.isEmpty,
            password.count <= 255
        else {
            throw RelayError.socksProtocol("invalid credentials")
        }
        var request = Data([0x01, UInt8(username.count)])
        request.append(contentsOf: username)
        request.append(UInt8(password.count))
        request.append(contentsOf: password)
        try await send(request, to: connection)
        let response = try await receiveExactly(2, from: connection)
        guard response == Data([0x01, 0x00]) else {
            throw RelayError.socksProtocol("authentication failed")
        }
    }

    private static func readDatagrams(
        from flow: NEAppProxyUDPFlow
    ) async throws -> [(Data, Network.NWEndpoint)]? {
        try await awaitRelayCallback { completion in
            flow.readDatagrams { datagrams, error in
                if let error {
                    completion(.failure(error))
                } else {
                    completion(.success(datagrams))
                }
            }
        }
    }

    private static func writeDatagrams(
        _ datagrams: [(Data, Network.NWEndpoint)],
        to flow: NEAppProxyUDPFlow
    ) async throws {
        let _: Void = try await awaitRelayCallback { completion in
            flow.writeDatagrams(datagrams) { error in
                if let error {
                    completion(.failure(error))
                } else {
                    completion(.success(()))
                }
            }
        }
    }

    /// A SOCKS UDP association exists only while its TCP control connection is
    /// alive. Any EOF, error, or unexpected payload invalidates the UDP relay.
    private static func monitorControl(
        _ connection: RelaySocket
    ) async throws {
        let received = try await connection.receive(maximumLength: 1)
        if let error = received.error {
            throw error
        }
        if !received.data.isEmpty {
            throw RelayError.socksProtocol("unexpected UDP control payload")
        }
        if received.isComplete {
            throw RelayError.associationEnded
        }
        throw RelayError.socksUnavailable
    }

    private static func open(_ flow: NEAppProxyFlow) async throws {
        let _: Void = try await awaitRelayCallback { completion in
            let gate = UDPRelayGate()
            flow.open(withLocalFlowEndpoint: nil) { error in
                guard gate.take() else {
                    return
                }
                if let error {
                    completion(.failure(error))
                } else {
                    completion(.success(()))
                }
            }
        }
    }

    private static func send(
        _ data: Data,
        to connection: RelaySocket
    ) async throws {
        try await connection.send(data)
    }

    private static func receiveExactly(
        _ length: Int,
        from connection: RelaySocket
    ) async throws -> Data {
        var result = Data()
        while result.count < length {
            let chunk = try await connection.receive(
                maximumLength: length - result.count
            )
            if let error = chunk.error {
                throw error
            }
            guard !chunk.data.isEmpty else {
                throw RelayError.socksUnavailable
            }
            result.append(chunk.data)
        }
        return result
    }

    private static func receiveMessage(
        from connection: RelaySocket
    ) async throws -> Data {
        try await connection.receiveDatagram()
    }

}

private final class UDPRelayGate: @unchecked Sendable {
    private let lock = NSLock()
    private var available = true

    func take() -> Bool {
        lock.lock()
        defer {
            lock.unlock()
        }
        guard available else {
            return false
        }
        available = false
        return true
    }
}

/// The loopback connections of one SOCKS UDP association.
///
/// Tearing an association down is idempotent and never touches the flow, so a
/// registry cancellation and a natural failure cannot turn into a double close
/// or into an application-visible socket death.
private final class UDPAssociation: @unchecked Sendable {
    let id = UUID()
    let generation: String

    private let lock = NSLock()
    private let control: RelaySocket
    private var datagram: RelaySocket?
    private var torn = false

    init(control: RelaySocket, generation: String) {
        self.control = control
        self.generation = generation
    }

    var datagramConnection: RelaySocket? {
        lock.lock()
        defer { lock.unlock() }
        return torn ? nil : datagram
    }

    func install(datagram: RelaySocket) {
        lock.lock()
        if torn {
            lock.unlock()
            RelayConnectionCancellation.cancel(
                datagram,
                error: AppProxyFlowCloseError.aborted
            )
            return
        }
        self.datagram = datagram
        lock.unlock()
    }

    func tearDown(with error: Error?) {
        lock.lock()
        guard !torn else {
            lock.unlock()
            return
        }
        torn = true
        let datagramConnection = datagram
        datagram = nil
        lock.unlock()

        // An association is only ever retired because its engine generation or
        // its listener is gone. Graceful protocol shutdown of a loopback
        // connection whose peer has vanished can hang, so always force.
        let cancellationError = error ?? AppProxyFlowCloseError.aborted
        RelayConnectionCancellation.cancel(control, error: cancellationError)
        if let datagramConnection {
            RelayConnectionCancellation.cancel(
                datagramConnection,
                error: cancellationError
            )
        }
    }
}

/// Owns the application-facing flow across every association it outlives.
private final class UDPFlowChannel: @unchecked Sendable {
    let flow: NEAppProxyUDPFlow
    let diagnosticID = UUID().uuidString
    let codec: UDPRelayDatagramCodec

    private let associationSlot = RelayAssociationSlot<UDPAssociation>()

    init(flow: NEAppProxyUDPFlow, initialEndpoint: Network.NWEndpoint?) {
        self.flow = flow
        codec = UDPRelayDatagramCodec(initialDestination: initialEndpoint)
    }

    var isClosed: Bool {
        associationSlot.isClosed
    }

    func waitForCurrent() async throws -> UDPAssociation? {
        try await associationSlot.waitForCurrent()
    }

    /// Publishes a ready association. Returns false once the flow has ended.
    func adopt(_ candidate: UDPAssociation) -> Bool {
        let result = associationSlot.adopt(candidate)
        guard result.accepted else {
            return false
        }
        if let previous = result.replaced, previous.id != candidate.id {
            previous.tearDown(with: AppProxyFlowCloseError.aborted)
        }
        return true
    }

    func release(
        _ candidate: UDPAssociation,
        with error: Error? = AppProxyFlowCloseError.aborted
    ) {
        associationSlot.release(candidate)
        candidate.tearDown(with: error)
    }

    /// Closes the application's flow exactly once. This is the only place a
    /// UDP flow dies, and it happens only when the flow itself failed or no
    /// engine generation can carry it any more.
    func close(with error: Error?) {
        let result = associationSlot.close()
        guard result.didClose else {
            return
        }

        result.current?.tearDown(
            with: error ?? AppProxyFlowCloseError.aborted
        )
        let sourceError = AppProxyFlowCloseError.normalize(error)
        flow.closeReadWithError(sourceError)
        flow.closeWriteWithError(sourceError)
    }
}

/// One-shot hand-off from the association's unstructured task to the
/// supervisor awaiting its outcome.
private final class UDPRelayOneShotBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Value?
    private var continuation: CheckedContinuation<Value, Never>?
    private var resolved = false

    func resolve(_ value: Value) {
        lock.lock()
        guard !resolved else {
            lock.unlock()
            return
        }
        resolved = true
        let waiter = continuation
        continuation = nil
        if waiter == nil {
            pending = value
        }
        lock.unlock()
        waiter?.resume(returning: value)
    }

    func wait() async -> Value {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let value = pending {
                pending = nil
                lock.unlock()
                continuation.resume(returning: value)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }
    }
}
