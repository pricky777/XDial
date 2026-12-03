import Foundation
import Network
@preconcurrency import NetworkExtension
import OSLog

/// The byte-stream operations the SOCKS client and relay loop need. Captured
/// flows reach sing-box over `RelaySocket`; the LAN share listener still
/// speaks to its own clients and upstream through `NWConnection`.
protocol SOCKSRelayStream: AnyObject {
    func relaySend(_ data: Data) async throws
    func relayFinishSending() async throws
    func relayReceive(
        maximumLength: Int
    ) async throws -> TCPFlowSOCKSRelay.ReceiveResult
}

extension RelaySocket: SOCKSRelayStream {
    func relaySend(_ data: Data) async throws {
        try await send(data)
    }

    func relayFinishSending() async throws {
        try await finishSending()
    }

    func relayReceive(
        maximumLength: Int
    ) async throws -> TCPFlowSOCKSRelay.ReceiveResult {
        let received = try await receive(maximumLength: maximumLength)
        return TCPFlowSOCKSRelay.ReceiveResult(
            data: received.data,
            isComplete: received.isComplete,
            error: received.error
        )
    }
}

extension NWConnection: SOCKSRelayStream {
    func relaySend(_ data: Data) async throws {
        let _: Void = try await awaitRelayCallback { completion in
            self.send(content: data, completion: .contentProcessed { error in
                if let error {
                    completion(.failure(error))
                } else {
                    completion(.success(()))
                }
            })
        }
    }

    /// Network framework documents a final, complete send as the TCP FIN
    /// equivalent; the receive side stays open until its own EOF or error.
    func relayFinishSending() async throws {
        let _: Void = try await awaitRelayCallback { completion in
            self.send(
                content: nil,
                contentContext: .finalMessage,
                isComplete: true,
                completion: .contentProcessed { error in
                    if let error {
                        completion(.failure(error))
                    } else {
                        completion(.success(()))
                    }
                }
            )
        }
    }

    func relayReceive(
        maximumLength: Int
    ) async throws -> TCPFlowSOCKSRelay.ReceiveResult {
        try await awaitRelayCallback { completion in
            self.receive(
                minimumIncompleteLength: 1,
                maximumLength: maximumLength
            ) { data, _, isComplete, error in
                // Network.framework may deliver the final bytes together with
                // either FIN or an error. Preserve those bytes before applying
                // the terminal state; dropping them corrupts the stream tail.
                completion(
                    .success(
                        TCPFlowSOCKSRelay.ReceiveResult(
                            data: data ?? Data(),
                            isComplete: isComplete,
                            error: error
                        )
                    )
                )
            }
        }
    }
}

enum TCPFlowSOCKSRelay {
    private struct RelayDestination {
        let host: String
        let port: UInt16
        let encodedFlowMetadata: Data?
    }

    enum RelayError: Error {
        case invalidDestination
        case socksUnavailable
        case socksProtocol(String)
        case connectRejected(UInt8)
        case flowClosed
    }

    static func makeHandle(
        flow: NEAppProxyTCPFlow,
        socksPort: UInt16,
        credentials: SOCKSCredentials? = nil,
        trialID: String,
        traffic: ProviderTrafficLedger,
        logger: Logger
    ) -> ProviderRelayHandle {
        let connection = RelaySocket(
            kind: .stream,
            endpoint: .loopbackIPv4(port: socksPort)
        )
        let flowID = UUID().uuidString
        let resources = TCPRelayResources(
            flow: flow,
            connection: connection
        )
        let shutdown = RelayTaskShutdown { error in
            resources.close(with: (error as? FlowIOFailure)?.underlying ?? error)
        }
        return ProviderRelayHandle(
            shutdown: shutdown,
            operation: {
                var stage = "destination"
                await withTaskCancellationHandler {
                    do {
                        let destination = try destination(for: flow)
                        stage = "control-connect"
                        try await connection.connect()
                        stage = "socks-negotiate"
                        try await negotiateSOCKS(
                            connection,
                            credentials: credentials,
                            host: destination.host,
                            port: destination.port,
                            encodedFlowMetadata:
                                destination.encodedFlowMetadata
                        )
                        stage = "flow-open"
                        try await open(flow)
                        logger.debug(
                            "relay-started trial=\(trialID, privacy: .public) flow=\(flowID, privacy: .public)"
                        )
                        stage = "relay"
                        try await relay(
                            flow: flow,
                            connection: connection,
                            resources: resources,
                            shutdown: shutdown,
                            transactionID: trialID,
                            flowID: flowID,
                            logger: logger,
                            traffic: traffic
                        )
                        logger.debug(
                            "relay-finished trial=\(trialID, privacy: .public) flow=\(flowID, privacy: .public)"
                        )
                        shutdown.finish(with: nil)
                    } catch {
                        let failure = error as? FlowIOFailure
                        let stage = failure?.stage ?? stage
                        let cause = failure?.underlying ?? error
                        if isExpectedFlowClosure(cause) {
                            logger.debug(
                                "relay-closed trial=\(trialID, privacy: .public) flow=\(flowID, privacy: .public) stage=\(stage, privacy: .public) code=\(diagnosticCode(cause), privacy: .public)"
                            )
                        } else {
                            logger.error(
                                "relay-error trial=\(trialID, privacy: .public) flow=\(flowID, privacy: .public) stage=\(stage, privacy: .public) code=\(diagnosticCode(cause), privacy: .public)"
                            )
                        }
                        shutdown.finish(with: error)
                    }
                } onCancel: {
                    shutdown.finish(with: CancellationError())
                }
            }
        )
    }

    private static func isExpectedFlowClosure(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NEAppProxyErrorDomain else {
            return false
        }
        // NEAppProxyFlowErrorPeerReset / NEAppProxyFlowErrorAborted.
        return nsError.code == 2 || nsError.code == 5
    }

    static func diagnosticCode(_ error: Error) -> String {
        switch error {
        case RelayError.invalidDestination:
            return "invalid-destination"
        case RelayError.socksUnavailable:
            return "socks-unavailable"
        case RelayError.socksProtocol, RelayError.connectRejected:
            return "socks-protocol"
        case RelayError.flowClosed:
            return "flow-closed"
        default:
            return RelaySystemDiagnostic.code(for: error)
        }
    }

    private static func destination(
        for flow: NEAppProxyTCPFlow
    ) throws -> RelayDestination {
        guard case let .hostPort(endpointHost, endpointPort) = flow.remoteFlowEndpoint else {
            throw RelayError.invalidDestination
        }
        let host = flow.remoteHostname ?? String(describing: endpointHost)
        guard !host.isEmpty else {
            throw RelayError.invalidDestination
        }
        let encodedFlowMetadata = try encodeFlowMetadata(
            hostname: flow.remoteHostname,
            endpointHost: endpointHost,
            isBound: flow.isBound,
            interfaceName: flow.interface?.name
        )
        return RelayDestination(
            host: host,
            port: endpointPort.rawValue,
            encodedFlowMetadata: encodedFlowMetadata
        )
    }

    static func encodeFlowMetadata(
        hostname: String?,
        endpointHost: Network.NWEndpoint.Host,
        isBound: Bool,
        interfaceName: String?
    ) throws -> Data? {
        let systemInterface = FlowSystemInterface(
            isBound: isBound,
            interfaceName: interfaceName
        )
        switch (systemInterface, endpointHost) {
        case (.invalid, _):
            throw RelayError.invalidDestination
        case (.none, _), (.routed, .name):
            break
        case let (.bound(name), _), let (.routed(name), _):
            guard let encoded = TransparentProxyFlowMetadata.encodeBoundFlow(
                hostname: hostname,
                endpointHost: endpointHost,
                boundInterface: name
            ) else {
                throw RelayError.invalidDestination
            }
            return encoded
        }
        return hostname.flatMap {
            TransparentProxyFlowMetadata.encode(
                hostname: $0,
                endpointHost: endpointHost
            )
        }
    }

    static func start(_ connection: NWConnection) async throws {
        try await awaitRelayCallback { completion in
            let gate = OneShotGate()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if gate.take() {
                        completion(.success(()))
                    }
                case let .failed(error):
                    if gate.take() {
                        completion(.failure(error))
                    }
                case .cancelled:
                    if gate.take() {
                        completion(.failure(RelayError.socksUnavailable))
                    }
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }
    }

    static func connectRequest(
        host: String,
        port: UInt16,
        encodedFlowMetadata: Data?,
        authenticated: Bool
    ) throws -> Data {
        var request = Data([0x05, 0x01, 0x00])
        var extendedMetadata: Data?
        if let encodedFlowMetadata {
            guard !encodedFlowMetadata.isEmpty else {
                throw RelayError.invalidDestination
            }
            var destination = encodedFlowMetadata
            if destination.count > 255 {
                let magic = TransparentProxyFlowMetadata.boundFlowMetadataMagic
                guard authenticated,
                      destination.count <= TransparentProxyFlowMetadata.maximumBoundFlowMetadataLength,
                      destination.starts(with: magic)
                else {
                    throw RelayError.invalidDestination
                }
                extendedMetadata = destination
                destination = magic
            }
            request.append(0x03)
            request.append(UInt8(destination.count))
            request.append(destination)
        } else if let address = IPv4Address(host) {
            request.append(0x01)
            request.append(contentsOf: address.rawValue)
        } else if let address = IPv6Address(host) {
            request.append(0x04)
            request.append(contentsOf: address.rawValue)
        } else {
            let bytes = Array(host.utf8)
            guard !bytes.isEmpty, bytes.count <= 255 else {
                throw RelayError.invalidDestination
            }
            request.append(0x03)
            request.append(UInt8(bytes.count))
            request.append(contentsOf: bytes)
        }
        request.append(UInt8(port >> 8))
        request.append(UInt8(port & 0xff))
        if let extendedMetadata {
            request.append(UInt8(extendedMetadata.count >> 8))
            request.append(UInt8(extendedMetadata.count & 0xff))
            request.append(extendedMetadata)
        }
        return request
    }

    static func negotiateSOCKS(
        _ connection: some SOCKSRelayStream,
        credentials: SOCKSCredentials?,
        host: String,
        port: UInt16,
        encodedFlowMetadata: Data?
    ) async throws {
        let request = try connectRequest(
            host: host,
            port: port,
            encodedFlowMetadata: encodedFlowMetadata,
            authenticated: credentials != nil
        )
        let method: UInt8 = credentials == nil ? 0x00 : 0x02
        try await send(Data([0x05, 0x01, method]), to: connection)
        let greeting = try await receiveExactly(2, from: connection)
        guard greeting == Data([0x05, method]) else {
            throw RelayError.socksProtocol("authentication rejected")
        }
        if let credentials {
            try await authenticate(credentials, connection: connection)
        }
        try await send(request, to: connection)

        let response = try await receiveExactly(4, from: connection)
        guard response[response.startIndex] == 0x05 else {
            throw RelayError.socksProtocol("invalid response version")
        }
        guard response[response.index(response.startIndex, offsetBy: 1)] == 0x00 else {
            throw RelayError.connectRejected(
                response[response.index(response.startIndex, offsetBy: 1)]
            )
        }
        switch response[response.index(response.startIndex, offsetBy: 3)] {
        case 0x01:
            _ = try await receiveExactly(6, from: connection)
        case 0x04:
            _ = try await receiveExactly(18, from: connection)
        case 0x03:
            let length = try await receiveExactly(1, from: connection)
            _ = try await receiveExactly(Int(length[length.startIndex]) + 2, from: connection)
        default:
            throw RelayError.socksProtocol("invalid address type")
        }
    }

    static func authenticate(
        _ credentials: SOCKSCredentials,
        connection: some SOCKSRelayStream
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

    private static func open(_ flow: NEAppProxyFlow) async throws {
        let _: Void = try await awaitRelayCallback { completion in
            let gate = OneShotGate()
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

    private struct FlowIOFailure: Error {
        let stage: String
        let underlying: Error
    }

    private static func relay(
        flow: NEAppProxyTCPFlow,
        connection: RelaySocket,
        resources: TCPRelayResources,
        shutdown: RelayTaskShutdown,
        transactionID: String,
        flowID: String,
        logger: Logger,
        traffic: ProviderTrafficLedger
    ) async throws {
        try await RelayTaskPair.run(
            first: {
                while !Task.isCancelled {
                    let data = try await read(from: flow)
                    if data.isEmpty {
                        logger.debug("relay-eof trial=\(transactionID, privacy: .public) flow=\(flowID, privacy: .public) stage=flow-read")
                        resources.closeFlowRead()
                        try await finishSending(to: connection)
                        return
                    }
                    try await send(data, to: connection)
                    traffic.recordUpload(
                        data.count,
                        transactionID: transactionID
                    )
                }
            },
            second: {
                while !Task.isCancelled {
                    let result = try await receive(from: connection)
                    if !result.data.isEmpty {
                        try await write(result.data, to: flow)
                        traffic.recordDownload(
                            result.data.count,
                            transactionID: transactionID
                        )
                    }
                    if let error = result.error {
                        throw error
                    }
                    if result.isComplete {
                        logger.debug("relay-eof trial=\(transactionID, privacy: .public) flow=\(flowID, privacy: .public) stage=upstream-read")
                        resources.closeFlowWrite()
                        return
                    }
                    guard !result.data.isEmpty else {
                        throw RelayError.socksUnavailable
                    }
                }
            },
            shutdown: shutdown
        )
    }

    static func finishSending(
        to connection: some SOCKSRelayStream
    ) async throws {
        try await connection.relayFinishSending()
    }

    private static func read(from flow: NEAppProxyTCPFlow) async throws -> Data {
        try await awaitRelayCallback { completion in
            let gate = OneShotGate()
            flow.readData { data, error in
                guard gate.take() else {
                    return
                }
                if let error {
                    completion(.failure(FlowIOFailure(stage: "flow-read", underlying: error)))
                } else {
                    completion(.success(data ?? Data()))
                }
            }
        }
    }

    private static func write(
        _ data: Data,
        to flow: NEAppProxyTCPFlow
    ) async throws {
        let _: Void = try await awaitRelayCallback { completion in
            let gate = OneShotGate()
            flow.write(data) { error in
                guard gate.take() else {
                    return
                }
                if let error {
                    completion(.failure(FlowIOFailure(stage: "flow-write", underlying: error)))
                } else {
                    completion(.success(()))
                }
            }
        }
    }

    static func send(
        _ data: Data,
        to connection: some SOCKSRelayStream
    ) async throws {
        try await connection.relaySend(data)
    }

    struct ReceiveResult {
        let data: Data
        let isComplete: Bool
        let error: Error?
    }

    static func receive(
        from connection: some SOCKSRelayStream
    ) async throws -> ReceiveResult {
        try await connection.relayReceive(maximumLength: 64 * 1024)
    }

    static func receiveExactly(
        _ length: Int,
        from connection: some SOCKSRelayStream
    ) async throws -> Data {
        var result = Data()
        while result.count < length {
            let chunk = try await connection.relayReceive(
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

}

private final class TCPRelayResources: @unchecked Sendable {
    private let lock = NSLock()
    private let flow: NEAppProxyTCPFlow
    private let connection: RelaySocket
    private var flowReadClosed = false
    private var flowWriteClosed = false
    private var closed = false

    init(
        flow: NEAppProxyTCPFlow,
        connection: RelaySocket
    ) {
        self.flow = flow
        self.connection = connection
    }

    func closeFlowRead() {
        lock.lock()
        guard !closed, !flowReadClosed else {
            lock.unlock()
            return
        }
        flowReadClosed = true
        lock.unlock()
        flow.closeReadWithError(nil)
    }

    func closeFlowWrite() {
        lock.lock()
        guard !closed, !flowWriteClosed else {
            lock.unlock()
            return
        }
        flowWriteClosed = true
        lock.unlock()
        flow.closeWriteWithError(nil)
    }

    func close(with error: Error?) {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        let shouldCloseRead = !flowReadClosed
        let shouldCloseWrite = !flowWriteClosed
        flowReadClosed = true
        flowWriteClosed = true
        lock.unlock()

        RelayConnectionCancellation.cancel(connection, error: error)
        let sourceError = AppProxyFlowCloseError.normalize(error)
        if shouldCloseRead {
            flow.closeReadWithError(sourceError)
        }
        if shouldCloseWrite {
            flow.closeWriteWithError(sourceError)
        }
    }
}

private final class OneShotGate: @unchecked Sendable {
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
