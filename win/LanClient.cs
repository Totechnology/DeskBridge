using System.Buffers.Binary;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;

namespace DeskBridgeWin;

/// <summary>
/// 2.5G LAN client for Windows: auto-discovers MacBook via UDP 47892, maintains a low-latency
/// TCP_NODELAY link on 47890, sends instant SHUTDOWN frames, and streams files on TCP 47891.
/// </summary>
public sealed class LanClient : IDisposable
{
    private readonly CancellationTokenSource _cts = new();
    private TcpClient? _controlClient;
    private NetworkStream? _controlStream;
    private TcpListener? _fileListener;
    private readonly SemaphoreSlim _sendLock = new(1, 1);

    public string? ManualMacIp { get; set; }
    public string ConnectedMacIp { get; private set; } = "--";
    public bool IsConnected => _controlClient?.Connected == true;

    public event Action<string>? Connected;
    public event Action<string>? Disconnected;
    public event Action<double>? RttMeasured;
    public event Action<StateSyncPayload>? StateSynced;
    public event Action<FocusChangePayload>? FocusChanged;
    public event Action<int, int>? RemoteMouseMove;
    public event Action<byte, bool>? RemoteMouseButton;
    public event Action<int, int>? RemoteMouseScroll;
    public event Action<ushort, bool>? RemoteKeyEvent;
    public event Action<string>? RemoteClipboardText;
    public event Action<byte[]>? RemoteClipboardPng;
    public event Action<byte, byte>? DdcRequested;
    public event Action<string, int, double>? FileTransferProgress;
    public event Action<string, string>? Log;

    public void Start()
    {
        _ = Task.Run(() => RunFileListenerAsync(_cts.Token));
        _ = Task.Run(() => RunConnectionLoopAsync(_cts.Token));
    }

    private async Task RunConnectionLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                string? targetIp = !string.IsNullOrWhiteSpace(ManualMacIp)
                    ? ManualMacIp.Trim()
                    : await DiscoverMacIpAsync(ct);

                if (string.IsNullOrEmpty(targetIp))
                {
                    await Task.Delay(1200, ct);
                    continue;
                }

                var client = new TcpClient { NoDelay = true };
                using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                timeoutCts.CancelAfter(3000);
                await client.ConnectAsync(targetIp, ProtocolCodec.ControlPort, timeoutCts.Token);

                _controlClient = client;
                _controlStream = client.GetStream();
                ConnectedMacIp = targetIp;
                Connected?.Invoke(targetIp);
                Log?.Invoke("LAN", $"已通过 2.5G 局域网连接 MacBook ({targetIp}:{ProtocolCodec.ControlPort})");

                await SendFrameAsync(ProtocolCodec.BuildJsonFrame(
                    ProtocolMsgType.Hello,
                    new HelloPayload("win", Environment.MachineName, "1.0")
                ));

                await ReceiveLoopAsync(_controlStream, ct);
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch (Exception ex)
            {
                Log?.Invoke("LAN", $"等待 MacBook 上线 ({ex.Message})");
            }
            finally
            {
                if (_controlClient != null)
                {
                    _controlClient.Close();
                    _controlClient = null;
                    _controlStream = null;
                    Disconnected?.Invoke("连接已断开，自动重连中...");
                }
            }

            try { await Task.Delay(1500, ct); } catch { break; }
        }
    }

    private async Task<string?> DiscoverMacIpAsync(CancellationToken ct)
    {
        try
        {
            using var udp = new UdpClient { EnableBroadcast = true };
            udp.Client.ReceiveTimeout = 900;
            var payload = Encoding.UTF8.GetBytes("DESKBRIDGE_DISCOVER_V1");
            await udp.SendAsync(payload, payload.Length, new IPEndPoint(IPAddress.Broadcast, ProtocolCodec.DiscoveryPort));

            using var waitCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            waitCts.CancelAfter(900);
            var res = await udp.ReceiveAsync(waitCts.Token);
            var text = Encoding.UTF8.GetString(res.Buffer);
            if (text.StartsWith("DESKBRIDGE_HELLO_V1"))
            {
                return res.RemoteEndPoint.Address.ToString();
            }
        }
        catch
        {
            // Ignore timeout and retry
        }
        return null;
    }

    private async Task ReceiveLoopAsync(NetworkStream stream, CancellationToken ct)
    {
        var header = new byte[5];
        while (!ct.IsCancellationRequested)
        {
            await ReadExactAsync(stream, header, 5, ct);
            uint len = BinaryPrimitives.ReadUInt32BigEndian(header.AsSpan(0, 4));
            var type = (ProtocolMsgType)header[4];
            var payload = len > 0 ? new byte[len] : Array.Empty<byte>();
            if (len > 0)
                await ReadExactAsync(stream, payload, (int)len, ct);

            DispatchFrame(type, payload);
        }
    }

    private void DispatchFrame(ProtocolMsgType type, byte[] payload)
    {
        switch (type)
        {
            case ProtocolMsgType.Ping:
                _ = SendFrameAsync(ProtocolCodec.BuildFrame(ProtocolMsgType.Pong, payload));
                if (payload.Length == 8)
                {
                    long sentMs = BinaryPrimitives.ReadInt64BigEndian(payload);
                    long nowMs = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                    RttMeasured?.Invoke(Math.Max(0.1, Math.Abs(nowMs - sentMs)));
                }
                break;

            case ProtocolMsgType.StateSync:
                var st = JsonSerializer.Deserialize<StateSyncPayload>(payload);
                if (st != null) StateSynced?.Invoke(st);
                break;

            case ProtocolMsgType.FocusChange:
                var fc = JsonSerializer.Deserialize<FocusChangePayload>(payload);
                if (fc != null) FocusChanged?.Invoke(fc);
                break;

            case ProtocolMsgType.MouseMoveRel when payload.Length == 8:
                RemoteMouseMove?.Invoke(
                    BinaryPrimitives.ReadInt32BigEndian(payload.AsSpan(0, 4)),
                    BinaryPrimitives.ReadInt32BigEndian(payload.AsSpan(4, 4))
                );
                break;

            case ProtocolMsgType.MouseButton when payload.Length == 2:
                RemoteMouseButton?.Invoke(payload[0], payload[1] != 0);
                break;

            case ProtocolMsgType.MouseScroll when payload.Length == 8:
                RemoteMouseScroll?.Invoke(
                    BinaryPrimitives.ReadInt32BigEndian(payload.AsSpan(0, 4)),
                    BinaryPrimitives.ReadInt32BigEndian(payload.AsSpan(4, 4))
                );
                break;

            case ProtocolMsgType.KeyEvent when payload.Length == 4:
                ushort hid = BinaryPrimitives.ReadUInt16BigEndian(payload.AsSpan(0, 2));
                bool isDown = payload[2] != 0;
                RemoteKeyEvent?.Invoke(hid, isDown);
                break;

            case ProtocolMsgType.ClipboardText:
                RemoteClipboardText?.Invoke(Encoding.UTF8.GetString(payload));
                break;

            case ProtocolMsgType.ClipboardPng:
                RemoteClipboardPng?.Invoke(payload);
                break;

            case ProtocolMsgType.DdcRequest when payload.Length == 2:
                DdcRequested?.Invoke(payload[0], payload[1]);
                break;
        }
    }

    // MARK: - Outbound Control Frames

    public async Task SendFrameAsync(byte[] frame)
    {
        var stream = _controlStream;
        if (stream == null) return;
        await _sendLock.WaitAsync();
        try
        {
            await stream.WriteAsync(frame);
        }
        catch { }
        finally
        {
            _sendLock.Release();
        }
    }

    /// <summary>
    /// Synchronously flushes SHUTDOWN (0x06) immediately during WM_QUERYENDSESSION
    /// so MacBook switches the monitor to HDMI before Windows powers off DP.
    /// </summary>
    public void SendShutdownSync()
    {
        try
        {
            var stream = _controlStream;
            if (stream == null) return;
            var frame = ProtocolCodec.BuildFrame(ProtocolMsgType.Shutdown, ReadOnlySpan<byte>.Empty);
            stream.Write(frame, 0, frame.Length);
            stream.Flush();
        }
        catch { }
    }

    public void SendFocusChange(string focus, double entryY) =>
        _ = SendFrameAsync(ProtocolCodec.BuildJsonFrame(ProtocolMsgType.FocusChange, new FocusChangePayload(focus, entryY)));

    public void SendMouseMove(int dx, int dy)
    {
        var buf = new byte[8];
        BinaryPrimitives.WriteInt32BigEndian(buf.AsSpan(0, 4), dx);
        BinaryPrimitives.WriteInt32BigEndian(buf.AsSpan(4, 4), dy);
        _ = SendFrameAsync(ProtocolCodec.BuildFrame(ProtocolMsgType.MouseMoveRel, buf));
    }

    public void SendMouseButton(byte button, bool isDown) =>
        _ = SendFrameAsync(ProtocolCodec.BuildFrame(ProtocolMsgType.MouseButton, new byte[] { button, (byte)(isDown ? 1 : 0) }));

    public void SendMouseScroll(int dx, int dy)
    {
        var buf = new byte[8];
        BinaryPrimitives.WriteInt32BigEndian(buf.AsSpan(0, 4), dx);
        BinaryPrimitives.WriteInt32BigEndian(buf.AsSpan(4, 4), dy);
        _ = SendFrameAsync(ProtocolCodec.BuildFrame(ProtocolMsgType.MouseScroll, buf));
    }

    public void SendKeyEvent(ushort hid, bool isDown, byte modifiers)
    {
        var buf = new byte[4];
        BinaryPrimitives.WriteUInt16BigEndian(buf.AsSpan(0, 2), hid);
        buf[2] = (byte)(isDown ? 1 : 0);
        buf[3] = modifiers;
        _ = SendFrameAsync(ProtocolCodec.BuildFrame(ProtocolMsgType.KeyEvent, buf));
    }

    public void SendClipboardText(string text) =>
        _ = SendFrameAsync(ProtocolCodec.BuildFrame(ProtocolMsgType.ClipboardText, Encoding.UTF8.GetBytes(text)));

    public void SendClipboardPng(byte[] png) =>
        _ = SendFrameAsync(ProtocolCodec.BuildFrame(ProtocolMsgType.ClipboardPng, png));

    // MARK: - High-Speed 2.5G File Transfer (TCP 47891)

    private async Task RunFileListenerAsync(CancellationToken ct)
    {
        try
        {
            _fileListener = new TcpListener(IPAddress.Any, ProtocolCodec.FilePort);
            _fileListener.Start();
            while (!ct.IsCancellationRequested)
            {
                var client = await _fileListener.AcceptTcpClientAsync(ct);
                _ = Task.Run(() => ReceiveFileAsync(client, ct), ct);
            }
        }
        catch { }
    }

    private async Task ReceiveFileAsync(TcpClient client, CancellationToken ct)
    {
        using (client)
        {
            try
            {
                var stream = client.GetStream();
                var lenBuf = new byte[4];
                await ReadExactAsync(stream, lenBuf, 4, ct);
                int headerLen = (int)BinaryPrimitives.ReadUInt32BigEndian(lenBuf);
                var headerBuf = new byte[headerLen];
                await ReadExactAsync(stream, headerBuf, headerLen, ct);
                var header = JsonSerializer.Deserialize<FileHeaderPayload>(headerBuf);
                if (header == null) return;

                string safeName = Path.GetFileName(header.fileName);
                string destDir = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
                    "Downloads", "DeskBridge"
                );
                Directory.CreateDirectory(destDir);
                string destPath = Path.Combine(destDir, safeName);

                var sw = Stopwatch.StartNew();
                long received = 0;
                var buffer = new byte[4 * 1024 * 1024];

                await using (var fs = File.Create(destPath))
                {
                    while (received < header.fileSize)
                    {
                        int toRead = (int)Math.Min(buffer.Length, header.fileSize - received);
                        int n = await stream.ReadAsync(buffer.AsMemory(0, toRead), ct);
                        if (n <= 0) break;
                        await fs.WriteAsync(buffer.AsMemory(0, n), ct);
                        received += n;
                        double mbps = (received / 1048576.0) / Math.Max(0.05, sw.Elapsed.TotalSeconds);
                        int pct = (int)(received * 100 / Math.Max(1, header.fileSize));
                        FileTransferProgress?.Invoke($"[Mac→Win] {safeName}", pct, mbps);
                    }
                }

                await stream.WriteAsync(new byte[] { 0x06 }, ct);
                double finalMbps = (received / 1048576.0) / Math.Max(0.05, sw.Elapsed.TotalSeconds);
                Log?.Invoke("FILE", $"接收完成: {safeName} ({finalMbps:F1} MB/s) → Downloads\\DeskBridge");
            }
            catch (Exception ex)
            {
                Log?.Invoke("FILE", $"接收文件失败: {ex.Message}");
            }
        }
    }

    public async Task SendFileAsync(string filePath)
    {
        if (string.IsNullOrEmpty(ConnectedMacIp) || ConnectedMacIp == "--")
        {
            Log?.Invoke("FILE", "无法发送：未连接到 MacBook");
            return;
        }
        try
        {
            var fi = new FileInfo(filePath);
            using var client = new TcpClient();
            await client.ConnectAsync(ConnectedMacIp, ProtocolCodec.FilePort);
            var stream = client.GetStream();

            var headerBytes = JsonSerializer.SerializeToUtf8Bytes(new FileHeaderPayload(fi.Name, fi.Length));
            var lenBuf = new byte[4];
            BinaryPrimitives.WriteUInt32BigEndian(lenBuf, (uint)headerBytes.Length);
            await stream.WriteAsync(lenBuf);
            await stream.WriteAsync(headerBytes);

            var sw = Stopwatch.StartNew();
            long sent = 0;
            var buffer = new byte[4 * 1024 * 1024];

            await using var fs = File.OpenRead(filePath);
            int n;
            while ((n = await fs.ReadAsync(buffer)) > 0)
            {
                await stream.WriteAsync(buffer.AsMemory(0, n));
                sent += n;
                double mbps = (sent / 1048576.0) / Math.Max(0.05, sw.Elapsed.TotalSeconds);
                int pct = (int)(sent * 100 / Math.Max(1, fi.Length));
                FileTransferProgress?.Invoke($"[Win→Mac] {fi.Name}", pct, mbps);
            }

            double finalMbps = (sent / 1048576.0) / Math.Max(0.05, sw.Elapsed.TotalSeconds);
            Log?.Invoke("FILE", $"发送完成: {fi.Name} ({finalMbps:F1} MB/s)");
        }
        catch (Exception ex)
        {
            Log?.Invoke("FILE", $"发送文件失败: {ex.Message}");
        }
    }

    private static async Task ReadExactAsync(NetworkStream stream, byte[] buffer, int count, CancellationToken ct)
    {
        int offset = 0;
        while (offset < count)
        {
            int n = await stream.ReadAsync(buffer.AsMemory(offset, count - offset), ct);
            if (n == 0) throw new IOException("EOF");
            offset += n;
        }
    }

    public void Dispose()
    {
        _cts.Cancel();
        _fileListener?.Stop();
        _controlClient?.Close();
    }
}
