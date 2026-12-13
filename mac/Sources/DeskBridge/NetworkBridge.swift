import Foundation
import Network

/// 2.5G LAN TCP Control/KVM/Clipboard server (47890), high-speed File Transfer server/client (47891),
/// and UDP LAN discovery responder (47892).
final class NetworkBridge: @unchecked Sendable {
    static let isTestMode = ProcessInfo.processInfo.environment["DESKBRIDGE_TEST_MODE"] == "1"
    static let controlPort: UInt16 = isTestMode ? 57890 : 47890
    static let filePort: UInt16 = isTestMode ? 57891 : 47891
    static let discoveryPort: UInt16 = isTestMode ? 57892 : 47892

    private let queue = DispatchQueue(label: "com.deskbridge.network", qos: .userInteractive)
    private var controlListener: NWListener?
    private var fileListener: NWListener?
    private var discoveryListener: NWListener?
    private var activeConnection: NWConnection?
    private var receiveBuffer = Data()
    private var peerHostIP: String?

    // Callbacks (dispatched on background queue; coordinator hops to MainActor)
    var onPeerConnected: ((String, String) -> Void)?
    var onPeerDisconnected: ((String) -> Void)?
    var onRTTMeasured: ((Double) -> Void)?
    var onShutdownSignal: ((String) -> Void)?
    var onPeerGracefulExit: ((String) -> Void)?
    var onSwitchModeRequested: ((DisplayMode) -> Void)?
    var onDDCReportFromPeer: ((DDCReportPayload) -> Void)?
    var onFocusChangeFromPeer: ((FocusHost, Double) -> Void)?
    var onRemoteMouseMove: ((Int32, Int32) -> Void)?
    var onRemoteMouseButton: ((UInt8, Bool) -> Void)?
    var onRemoteMouseScroll: ((Int32, Int32) -> Void)?
    var onRemoteKeyEvent: ((UInt16, Bool, UInt8) -> Void)?
    var onRemoteClipboardText: ((String) -> Void)?
    var onRemoteClipboardPNG: ((Data) -> Void)?
    var onFileTransferProgress: ((FileTransferState) -> Void)?
    var onLog: ((String, String, Bool) -> Void)?

    private var pingTimer: DispatchSourceTimer?
    private var lastPongTime: CFAbsoluteTime = 0
    private var isConnected: Bool = false
    private var supportsDDCReport = false
    private var peerExitedGracefully: Bool = false

    func start() {
        startControlListener()
        startFileListener()
        startDiscoveryListener()
        startHeartbeatTimer()
    }

    func stop() {
        pingTimer?.cancel()
        pingTimer = nil
        activeConnection?.cancel()
        controlListener?.cancel()
        fileListener?.cancel()
        discoveryListener?.cancel()
    }

    // MARK: - Control Server (TCP 47890, TCP_NODELAY)

    private func startControlListener() {
        do {
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            let params = NWParameters(tls: nil, tcp: tcp)
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.controlPort)!)
            listener.newConnectionHandler = { [weak self] conn in
                self?.acceptControlConnection(conn)
            }
            listener.stateUpdateHandler = { [weak self] state in
                if case .ready = state {
                    self?.onLog?("LAN", "2.5G 控制/KVM 服务监听中 (TCP \(Self.controlPort))", false)
                }
            }
            listener.start(queue: queue)
            controlListener = listener
        } catch {
            onLog?("LAN", "控制端口监听失败: \(error.localizedDescription)", true)
        }
    }

    private func acceptControlConnection(_ conn: NWConnection) {
        activeConnection?.cancel()
        activeConnection = conn
        supportsDDCReport = false
        receiveBuffer.removeAll(keepingCapacity: true)

        if case let .hostPort(host, _) = conn.endpoint {
            peerHostIP = "\(host)".replacingOccurrences(of: "%.*", with: "", options: .regularExpression)
        }

        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self, let conn, self.activeConnection === conn else { return }
            switch state {
            case .ready:
                self.isConnected = true
                self.peerExitedGracefully = false
                self.lastPongTime = CFAbsoluteTimeGetCurrent()
                self.sendHello()
                self.receiveNextChunk(on: conn)
            case .failed(let err):
                self.handleDisconnect(reason: "连接异常: \(err.localizedDescription)")
            case .cancelled:
                self.handleDisconnect(reason: "连接已关闭")
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func handleDisconnect(reason: String) {
        guard isConnected else { return }
        isConnected = false
        activeConnection?.cancel()
        activeConnection = nil
        if peerExitedGracefully {
            peerExitedGracefully = false
            onPeerGracefulExit?("Windows 客户端已手动退出后台")
        } else {
            onPeerDisconnected?(reason)
        }
    }

    private func receiveNextChunk(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, self.activeConnection === conn else { return }
            if let data, !data.isEmpty {
                self.consume(data)
            }
            if isComplete || error != nil {
                self.handleDisconnect(reason: error?.localizedDescription ?? "对端断开连接")
                return
            }
            self.receiveNextChunk(on: conn)
        }
    }

    func consume(_ data: Data) {
        receiveBuffer.append(data)
        while receiveBuffer.count >= 5 {
            let len = receiveBuffer.withUnsafeBytes { ptr -> UInt32 in
                ptr.loadUnaligned(fromByteOffset: 0, as: UInt32.self).bigEndian
            }
            guard len <= 32*1024*1024 else { handleDisconnect(reason: "控制帧过大"); return }
            let total = 5 + Int(len)
            guard receiveBuffer.count >= total else { break }

            let typeRaw = receiveBuffer[receiveBuffer.startIndex + 4]
            let payloadStart = receiveBuffer.startIndex + 5
            let payload = receiveBuffer.subdata(in: payloadStart..<(payloadStart + Int(len)))
            receiveBuffer.removeSubrange(receiveBuffer.startIndex..<(receiveBuffer.startIndex + total))

            if let msgType = ProtocolMsgType(rawValue: typeRaw) {
                handleFrame(type: msgType, payload: payload)
            }
        }
    }

    private func handleFrame(type: ProtocolMsgType, payload: Data) {
        switch type {
        case .hello:
            if let hello = try? JSONDecoder().decode(HelloPayload.self, from: payload), hello.role == "win" {
                supportsDDCReport = hello.version.compare("1.5.0", options: .numeric) != .orderedAscending
                onPeerConnected?(peerHostIP ?? "2.5G LAN", hello.host)
            }
        case .ping:
            sendFrame(type: .pong, payload: payload)
        case .pong:
            lastPongTime = CFAbsoluteTimeGetCurrent()
            if payload.count == 8 {
                let sentMs = payload.withUnsafeBytes { $0.loadUnaligned(as: Int64.self).bigEndian }
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                let rtt = max(0.1, Double(nowMs - sentMs))
                onRTTMeasured?(rtt)
            }
        case .shutdown:
            onShutdownSignal?("收到 Windows 主动关机事件")
            activeConnection?.cancel()
        case .appExit:
            peerExitedGracefully = true
            activeConnection?.cancel()
            handleDisconnect(reason: "Windows 客户端已手动退出")
        case .switchModeReq:
            if let modeStr = String(data: payload, encoding: .utf8),
               let target = DisplayMode(rawValue: modeStr.trimmingCharacters(in: .whitespacesAndNewlines)) {
                onSwitchModeRequested?(target)
            }
        case .ddcReport:
            if let rep = try? JSONDecoder().decode(DDCReportPayload.self, from: payload) {
                onDDCReportFromPeer?(rep)
            }
        case .focusChange:
            if let fc = try? JSONDecoder().decode(FocusChangePayload.self, from: payload),
               let host = FocusHost(rawValue: fc.focus) {
                onFocusChangeFromPeer?(host, fc.entryY)
            }
        case .mouseMoveRel:
            if payload.count == 8 {
                let dx = payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: Int32.self).bigEndian }
                let dy = payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int32.self).bigEndian }
                onRemoteMouseMove?(dx, dy)
            }
        case .mouseButton:
            if payload.count == 2 {
                onRemoteMouseButton?(payload[0], payload[1] != 0)
            }
        case .mouseScroll:
            if payload.count == 8 {
                let dx = payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: Int32.self).bigEndian }
                let dy = payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int32.self).bigEndian }
                onRemoteMouseScroll?(dx, dy)
            }
        case .keyEvent:
            if payload.count == 4 {
                let hid = payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt16.self).bigEndian }
                let isDown = payload[2] != 0
                let mods = payload[3]
                onRemoteKeyEvent?(hid, isDown, mods)
            }
        case .clipboardText:
            if let text = String(data: payload, encoding: .utf8) {
                onRemoteClipboardText?(text)
            }
        case .clipboardPNG:
            onRemoteClipboardPNG?(payload)
        default:
            break
        }
    }

    // MARK: - Heartbeat & Watchdog

    private func startHeartbeatTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self, self.isConnected else { return }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000).bigEndian
            var payload = Data(count: 8)
            payload.withUnsafeMutableBytes { $0.storeBytes(of: nowMs, as: Int64.self) }
            self.sendFrame(type: .ping, payload: payload)

            // Heartbeat timeout (>2.5s) => Windows powered off or dropped off LAN
            if CFAbsoluteTimeGetCurrent() - self.lastPongTime > 2.5 {
                self.handleDisconnect(reason: "心跳超时 (>2.5s)")
            }
        }
        timer.resume()
        pingTimer = timer
    }

    // MARK: - Outbound Control Messages

    func sendFrame(type: ProtocolMsgType, payload: Data) {
        queue.async { [weak self] in
            guard let self, let conn = self.activeConnection, self.isConnected else { return }
            var frame = Data(capacity: 5 + payload.count)
            var len = UInt32(payload.count).bigEndian
            frame.append(Data(bytes: &len, count: 4))
            frame.append(type.rawValue)
            frame.append(payload)
            conn.send(content: frame, completion: .contentProcessed { _ in })
        }
    }

    func sendHello() {
        let hello = HelloPayload(role: "mac", host: Host.current().localizedName ?? "MacBook", version: "1.6.0")
        if let data = try? JSONEncoder().encode(hello) {
            sendFrame(type: .hello, payload: data)
        }
    }

    func sendStateSync(mode: DisplayMode, lidOpen: Bool, focus: FocusHost, kvmEnabled: Bool, displayStatus: String) {
        let payload = StateSyncPayload(mode: mode.rawValue, lidOpen: lidOpen, focus: focus.rawValue, kvmEnabled: kvmEnabled, displayStatus: displayStatus)
        if let data = try? JSONEncoder().encode(payload) {
            sendFrame(type: .stateSync, payload: data)
        }
    }

    func sendFocusChange(_ focus: FocusHost, entryY: Double) {
        let payload = FocusChangePayload(focus: focus.rawValue, entryY: entryY)
        if let data = try? JSONEncoder().encode(payload) {
            sendFrame(type: .focusChange, payload: data)
        }
    }

    func sendMouseMove(dx: Int32, dy: Int32) {
        var data = Data(count: 8)
        data.withUnsafeMutableBytes {
            $0.storeBytes(of: dx.bigEndian, toByteOffset: 0, as: Int32.self)
            $0.storeBytes(of: dy.bigEndian, toByteOffset: 4, as: Int32.self)
        }
        sendFrame(type: .mouseMoveRel, payload: data)
    }

    func sendMouseButton(button: UInt8, isDown: Bool) {
        sendFrame(type: .mouseButton, payload: Data([button, isDown ? 1 : 0]))
    }

    func sendMouseScroll(dx: Int32, dy: Int32) {
        var data = Data(count: 8)
        data.withUnsafeMutableBytes {
            $0.storeBytes(of: dx.bigEndian, toByteOffset: 0, as: Int32.self)
            $0.storeBytes(of: dy.bigEndian, toByteOffset: 4, as: Int32.self)
        }
        sendFrame(type: .mouseScroll, payload: data)
    }

    func sendKeyEvent(hidUsage: UInt16, isDown: Bool, modifiers: UInt8) {
        var data = Data(count: 4)
        data.withUnsafeMutableBytes {
            $0.storeBytes(of: hidUsage.bigEndian, toByteOffset: 0, as: UInt16.self)
            $0.storeBytes(of: isDown ? UInt8(1) : UInt8(0), toByteOffset: 2, as: UInt8.self)
            $0.storeBytes(of: modifiers, toByteOffset: 3, as: UInt8.self)
        }
        sendFrame(type: .keyEvent, payload: data)
    }

    func sendClipboardText(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        sendFrame(type: .clipboardText, payload: data)
    }

    func sendClipboardPNG(_ pngData: Data) {
        sendFrame(type: .clipboardPNG, payload: pngData)
    }

    func sendDDCRequest(vcp: UInt8, value: UInt8, requestID: UInt64 = 0) {
        queue.async { [weak self] in
            guard let self else { return }
            var data = Data([vcp, value])
            if self.supportsDDCReport {
                var ticket = requestID.bigEndian
                data.append(Data(bytes: &ticket, count: 8))
            }
            self.sendFrame(type: .ddcRequest, payload: data)
        }
    }

    // MARK: - UDP Discovery (Port 47892)

    private func startDiscoveryListener() {
        do {
            let params = NWParameters.udp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.discoveryPort)!)
            listener.newConnectionHandler = { [weak self] conn in
                conn.start(queue: self?.queue ?? .global())
                conn.receiveMessage { data, _, _, _ in
                    if let data, let str = String(data: data, encoding: .utf8), str.hasPrefix("DESKBRIDGE_DISCOVER_V1") {
                        let reply = "DESKBRIDGE_HELLO_V1:\(Self.controlPort):\(Self.filePort)".data(using: .utf8)!
                        conn.send(content: reply, completion: .contentProcessed { _ in
                            conn.cancel()
                        })
                    } else {
                        conn.cancel()
                    }
                }
            }
            listener.start(queue: queue)
            discoveryListener = listener
        } catch {
            onLog?("LAN", "UDP 自动发现启动失败: \(error.localizedDescription)", true)
        }
    }

    // MARK: - High-Speed 2.5G File Transfer (TCP 47891)

    private func startFileListener() {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.filePort)!)
            listener.newConnectionHandler = { [weak self] conn in
                self?.receiveIncomingFile(conn)
            }
            listener.start(queue: queue)
            fileListener = listener
        } catch {
            onLog?("FILE", "文件接收端口启动失败: \(error.localizedDescription)", true)
        }
    }

    private func receiveIncomingFile(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] lenData, _, _, err in
            guard let self, let lenData, lenData.count == 4, err == nil else {
                conn.cancel()
                return
            }
            let headerLen = Int(lenData.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
            guard (1...65536).contains(headerLen) else { conn.cancel(); return }
            conn.receive(minimumIncompleteLength: headerLen, maximumLength: headerLen) { headerData, _, _, err2 in
                guard let headerData,
                      err2 == nil,
                      let header = try? JSONDecoder().decode(FileHeaderPayload.self, from: headerData), header.fileSize >= 0 else {
                    conn.cancel()
                    return
                }

                let safeName = (header.fileName as NSString).lastPathComponent
                let desktopDir = Self.isTestMode ? URL(fileURLWithPath: ProcessInfo.processInfo.environment["DESKBRIDGE_TEST_DIR"] ?? NSTemporaryDirectory()) : FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
                try? FileManager.default.createDirectory(at: desktopDir, withIntermediateDirectories: true)
                guard !safeName.isEmpty, safeName != ".", safeName != "..", safeName != "/" else { conn.cancel(); return }
                let destURL = Self.resolveDesktopDestination(dir: desktopDir, fileName: safeName)
                do { try Data().write(to: destURL, options: .withoutOverwriting) }
                catch { conn.cancel(); return }
                guard let fileHandle = try? FileHandle(forWritingTo: destURL) else {
                    conn.cancel()
                    return
                }

                let startTime = CFAbsoluteTimeGetCurrent()
                self.streamReceiveBody(
                    destination: destURL,
                    conn: conn,
                    handle: fileHandle,
                    fileName: safeName,
                    totalBytes: header.fileSize,
                    received: 0,
                    startTime: startTime
                )
            }
        }
    }

    private func streamReceiveBody(
        destination: URL,
        conn: NWConnection,
        handle: FileHandle,
        fileName: String,
        totalBytes: Int64,
        received: Int64,
        startTime: CFAbsoluteTime
    ) {
        if received >= totalBytes {
            try? handle.close()
            let elapsed = max(0.05, CFAbsoluteTimeGetCurrent() - startTime)
            let speed = (Double(totalBytes) / 1_048_576.0) / elapsed
            conn.send(content: Data([0x06]), completion: .contentProcessed { _ in conn.cancel() })
            onFileTransferProgress?(FileTransferState(
                fileName: fileName,
                totalBytes: totalBytes,
                transferredBytes: totalBytes,
                speedMBps: speed,
                isActive: false,
                direction: "Win → Mac",
                completedText: String(format: "已保存至桌面 · %.1f MB/s", speed)
            ))
            onLog?("FILE", "接收完成（已存至桌面）: \(fileName) (\(String(format: "%.1f", speed)) MB/s)", false)
            return
        }

        let remaining = Int(min(Int64(4 * 1024 * 1024), totalBytes - received))
        conn.receive(minimumIncompleteLength: 1, maximumLength: remaining) { [weak self] data, _, isComplete, err in
            guard let self else { return }
            if let data, !data.isEmpty {
                do { try handle.write(contentsOf: data) } catch { try? handle.close(); try? FileManager.default.removeItem(at: destination); conn.cancel(); return }
                let newReceived = received + Int64(data.count)
                let elapsed = max(0.05, CFAbsoluteTimeGetCurrent() - startTime)
                let speed = (Double(newReceived) / 1_048_576.0) / elapsed
                self.onFileTransferProgress?(FileTransferState(
                    fileName: fileName,
                    totalBytes: totalBytes,
                    transferredBytes: newReceived,
                    speedMBps: speed,
                    isActive: true,
                    direction: "Win → Mac",
                    completedText: String(format: "%.0f%% · %.1f MB/s", Double(newReceived) * 100.0 / Double(max(1, totalBytes)), speed)
                ))
                self.streamReceiveBody(
                    destination: destination,
                    conn: conn,
                    handle: handle,
                    fileName: fileName,
                    totalBytes: totalBytes,
                    received: newReceived,
                    startTime: startTime
                )
            } else if isComplete || err != nil {
                try? handle.close()
                try? FileManager.default.removeItem(at: destination)
                self.onLog?("FILE", "文件接收中断，已移除不完整文件", true)
                conn.cancel()
            }
        }
    }

    func sendFile(url: URL, targetIP: String?) {
        guard let ip = targetIP ?? peerHostIP, !ip.isEmpty else {
            onLog?("FILE", "无法发送文件：Windows 主机未在线", true)
            return
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attrs[.size] as? Int64,
              let handle = try? FileHandle(forReadingFrom: url) else {
            onLog?("FILE", "读取本地文件失败: \(url.lastPathComponent)", true)
            return
        }

        let fileName = url.lastPathComponent
        let conn = NWConnection(host: NWEndpoint.Host(ip), port: NWEndpoint.Port(rawValue: Self.filePort)!, using: .tcp)
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state {
                let header = FileHeaderPayload(fileName: fileName, fileSize: fileSize)
                guard let headerData = try? JSONEncoder().encode(header) else {
                    try? handle.close()
                    conn.cancel()
                    return
                }
                var prefix = Data(capacity: 4 + headerData.count)
                var hLen = UInt32(headerData.count).bigEndian
                prefix.append(Data(bytes: &hLen, count: 4))
                prefix.append(headerData)

                let startTime = CFAbsoluteTimeGetCurrent()
                conn.send(content: prefix, completion: .contentProcessed { err in
                    if err != nil {
                        try? handle.close()
                        conn.cancel()
                        return
                    }
                    self.streamSendBody(
                        conn: conn,
                        handle: handle,
                        fileName: fileName,
                        totalBytes: fileSize,
                        sent: 0,
                        startTime: startTime
                    )
                })
            } else if case .failed(let err) = state {
                try? handle.close()
                self.onLog?("FILE", "发送文件失败: \(err.localizedDescription)", true)
            }
        }
        conn.start(queue: queue)
    }

    private func streamSendBody(
        conn: NWConnection,
        handle: FileHandle,
        fileName: String,
        totalBytes: Int64,
        sent: Int64,
        startTime: CFAbsoluteTime
    ) {
        let chunk = (try? handle.read(upToCount: 4 * 1024 * 1024)) ?? Data()
        if chunk.isEmpty {
            try? handle.close()
            guard sent == totalBytes else {
                conn.cancel()
                onLog?("FILE", "本地文件读取不完整", true)
                return
            }
            conn.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] ack, _, _, _ in
                defer { conn.cancel() }
                let ok = ack == Data([0x06])
                let elapsed = max(0.05, CFAbsoluteTimeGetCurrent() - startTime)
                let speed = (Double(totalBytes) / 1_048_576.0) / elapsed
                let result = ok ? "已发往 Win 桌面" : "未收到 Win 文件回执"
                self?.onFileTransferProgress?(FileTransferState(
                    fileName: fileName, totalBytes: totalBytes, transferredBytes: sent,
                    speedMBps: speed, isActive: false, direction: "Mac → Win", completedText: result
                ))
                self?.onLog?("FILE", "\(result) · \(fileName)", !ok)
            }
            queue.asyncAfter(deadline: .now() + 10) { conn.cancel() }
            return
        }

        let newSent = sent + Int64(chunk.count)
        let elapsed = max(0.05, CFAbsoluteTimeGetCurrent() - startTime)
        let speed = (Double(newSent) / 1_048_576.0) / elapsed
        onFileTransferProgress?(FileTransferState(
            fileName: fileName,
            totalBytes: totalBytes,
            transferredBytes: newSent,
            speedMBps: speed,
            isActive: true,
            direction: "Mac → Win",
            completedText: String(format: "%.0f%% · %.1f MB/s", Double(newSent) * 100.0 / Double(max(1, totalBytes)), speed)
        ))

        conn.send(content: chunk, completion: .contentProcessed { [weak self] err in
            if err != nil {
                try? handle.close()
                conn.cancel()
                return
            }
            self?.streamSendBody(
                conn: conn,
                handle: handle,
                fileName: fileName,
                totalBytes: totalBytes,
                sent: newSent,
                startTime: startTime
            )
        })
    }

    private static func resolveDesktopDestination(dir: URL, fileName: String) -> URL {
        let direct = dir.appendingPathComponent(fileName)
        if !FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }
        let ext = (fileName as NSString).pathExtension
        let base = (fileName as NSString).deletingPathExtension
        for idx in 1...999 {
            let candidateName = ext.isEmpty ? "\(base) (\(idx))" : "\(base) (\(idx)).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return direct
    }
}
