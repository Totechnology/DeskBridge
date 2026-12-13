package main

import (
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

type LocalConfig struct {
	LastMacIP            string `json:"lastMacIp"`
	ManualMacIP          string `json:"manualMacIp"`
	AutoStartInitialized bool   `json:"autoStartInitialized"`
}

func configFilePath() string {
	base := os.Getenv("LOCALAPPDATA")
	if base == "" {
		home, _ := os.UserHomeDir()
		base = filepath.Join(home, ".deskbridge")
	}
	dir := filepath.Join(base, "DeskBridgeWin")
	_ = os.MkdirAll(dir, 0755)
	return filepath.Join(dir, "config.json")
}

func loadLocalConfig() LocalConfig {
	var cfg LocalConfig
	data, err := os.ReadFile(configFilePath())
	if err == nil {
		_ = json.Unmarshal(data, &cfg)
	}
	return cfg
}

func saveLocalConfig(cfg LocalConfig) {
	data, err := json.MarshalIndent(cfg, "", "  ")
	if err == nil {
		_ = os.WriteFile(configFilePath(), data, 0644)
	}
}

// Overridden on Windows by SHGetSpecialFolderPathW(CSIDL_DESKTOPDIRECTORY)
var resolveDesktopDirFn = func() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Desktop")
}

type outbound struct {
	conn net.Conn
	data []byte
}

type LanClient struct {
	mu          sync.Mutex
	conn        net.Conn
	manualMacIP string
	cachedMacIP string
	connectedIP string
	stopCh      chan struct{}
	sendCh      chan outbound
	wakeDialCh  chan struct{}
	pullSlots   chan struct{}

	OnConnected     func(ip string)
	OnDisconnected  func(reason string)
	OnRTT           func(ms float64)
	OnStateSync     func(st StateSyncPayload)
	OnFocusChange   func(fc FocusChangePayload)
	OnMouseMove     func(dx, dy int32)
	OnMouseButton   func(btn byte, isDown bool)
	OnMouseScroll   func(dx, dy int32)
	OnKeyEvent      func(hid uint16, isDown bool)
	OnClipboardText func(text string)
	OnDDCRequest    func(DDCRequest)
	OnFileProgress  func(name string, pct int, mbps float64)
	OnLog           func(tag, msg string)
}

func NewLanClient() *LanClient {
	cfg := loadLocalConfig()
	return &LanClient{
		manualMacIP: strings.TrimSpace(cfg.ManualMacIP),
		cachedMacIP: strings.TrimSpace(cfg.LastMacIP),
		stopCh:      make(chan struct{}),
		sendCh:      make(chan outbound, 512),
		wakeDialCh:  make(chan struct{}, 1),
		pullSlots:   make(chan struct{}, 2),
	}
}

func (c *LanClient) ManualMacIP() string {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.manualMacIP
}

func (c *LanClient) Start() {
	go c.runSendLoop()
	go c.runFileListener()
	go c.runConnectionLoop()
}

func (c *LanClient) runSendLoop() {
	for {
		select {
		case <-c.stopCh:
			return
		case frame := <-c.sendCh:
			c.mu.Lock()
			conn := c.conn
			c.mu.Unlock()
			if conn != nil && frame.conn == conn {
				_ = conn.SetWriteDeadline(time.Now().Add(1500 * time.Millisecond))
				if _, err := conn.Write(frame.data); err != nil {
					_ = conn.Close()
				}
			}
		}
	}
}

func (c *LanClient) Stop() {
	select {
	case <-c.stopCh:
	default:
		close(c.stopCh)
	}
	c.mu.Lock()
	if c.conn != nil {
		_ = c.conn.Close()
		c.conn = nil
	}
	c.mu.Unlock()
}

func (c *LanClient) IsConnected() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.conn != nil
}

func (c *LanClient) ConnectedIP() string {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.connectedIP == "" {
		return "--"
	}
	return c.connectedIP
}

func (c *LanClient) SetManualMacIP(ip string) {
	trimmed := strings.TrimSpace(ip)
	c.mu.Lock()
	c.manualMacIP = trimmed
	oldConn := c.conn
	c.mu.Unlock()

	cfg := loadLocalConfig()
	cfg.ManualMacIP = trimmed
	saveLocalConfig(cfg)

	if oldConn != nil {
		_ = oldConn.Close()
	}
	select {
	case c.wakeDialCh <- struct{}{}:
	default:
	}
}

func (c *LanClient) runConnectionLoop() {
	for {
		select {
		case <-c.stopCh:
			return
		default:
		}

		c.mu.Lock()
		manualIP := c.manualMacIP
		cachedIP := c.cachedMacIP
		c.mu.Unlock()

		var conn net.Conn
		var targetIP string

		// 1. Ultra-fast path (<20ms on 2.5G LAN): try manual IP or cached last-known Mac IP immediately at t=0!
		if manualIP != "" {
			targetIP = manualIP
			conn, _ = net.DialTimeout("tcp", fmt.Sprintf("%s:%d", targetIP, ControlPort), 900*time.Millisecond)
		} else {
			if cachedIP != "" {
				if fastConn, err := net.DialTimeout("tcp", fmt.Sprintf("%s:%d", cachedIP, ControlPort), 350*time.Millisecond); err == nil {
					conn = fastConn
					targetIP = cachedIP
				}
			}
			// 2. Multi-NIC parallel subnet broadcast discovery (bypasses Windows Wi-Fi / virtual NIC routing traps)
			if conn == nil {
				discovered := c.discoverMacIPFast()
				if discovered != "" {
					targetIP = discovered
					conn, _ = net.DialTimeout("tcp", fmt.Sprintf("%s:%d", targetIP, ControlPort), 900*time.Millisecond)
				}
			}
		}

		if conn == nil {
			select {
			case <-c.stopCh:
				return
			case <-c.wakeDialCh:
			case <-time.After(250 * time.Millisecond):
			}
			continue
		}

		if tcpConn, ok := conn.(*net.TCPConn); ok {
			_ = tcpConn.SetNoDelay(true)
			_ = tcpConn.SetKeepAlive(true)
		}

		c.mu.Lock()
		c.conn = conn
		c.connectedIP = targetIP
		if addr, ok := conn.RemoteAddr().(*net.TCPAddr); ok {
			c.connectedIP = addr.IP.String()
		}
		c.cachedMacIP = targetIP
		c.mu.Unlock()

		cfg := loadLocalConfig()
		if cfg.LastMacIP != targetIP {
			cfg.LastMacIP = targetIP
			saveLocalConfig(cfg)
		}

		host, _ := os.Hostname()
		c.SendFrame(buildJSONFrame(MsgHello, HelloPayload{Role: "win", Host: host, Version: "1.6.3", FilePull: true}))
		if c.OnConnected != nil {
			c.OnConnected(targetIP)
		}
		if c.OnLog != nil {
			c.OnLog("LAN", fmt.Sprintf("已极速连接 MacBook (%s:%d)", targetIP, ControlPort))
		}

		c.receiveLoop(conn)

		c.mu.Lock()
		if c.conn == conn {
			c.conn = nil
			c.connectedIP = ""
		}
		c.mu.Unlock()
		_ = conn.Close()

		if c.OnDisconnected != nil {
			c.OnDisconnected("连接已断开，正在快速重连...")
		}
		select {
		case <-c.stopCh:
			return
		case <-time.After(250 * time.Millisecond):
		}
	}
}

// Blasts UDP discovery simultaneously across ALL active IPv4 interfaces & directed subnet broadcasts
// so 2.5G wired LAN responds in <10ms even when Wi-Fi / Clash / WSL vEthernet is default route!
func (c *LanClient) discoverMacIPFast() string {
	resultCh := make(chan string, 8)
	payload := []byte("DESKBRIDGE_DISCOVER_V1")

	probeOnAddr := func(localIP string, targets []string) {
		laddr, err := net.ResolveUDPAddr("udp4", localIP+":0")
		if err != nil {
			return
		}
		uconn, err := net.ListenUDP("udp4", laddr)
		if err != nil {
			return
		}
		defer uconn.Close()

		for _, t := range targets {
			if raddr, err := net.ResolveUDPAddr("udp4", fmt.Sprintf("%s:%d", t, DiscoveryPort)); err == nil {
				_, _ = uconn.WriteToUDP(payload, raddr)
			}
		}

		_ = uconn.SetReadDeadline(time.Now().Add(260 * time.Millisecond))
		buf := make([]byte, 256)
		n, raddr, err := uconn.ReadFromUDP(buf)
		if err == nil && n > 0 && strings.HasPrefix(string(buf[:n]), "DESKBRIDGE_HELLO_V1") {
			select {
			case resultCh <- raddr.IP.String():
			default:
			}
		}
	}

	launched := 0
	ifaces, err := net.Interfaces()
	if err == nil {
		for _, iface := range ifaces {
			if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
				continue
			}
			addrs, err := iface.Addrs()
			if err != nil {
				continue
			}
			for _, addr := range addrs {
				ipNet, ok := addr.(*net.IPNet)
				if !ok {
					continue
				}
				ip4 := ipNet.IP.To4()
				mask := ipNet.Mask
				if ip4 == nil || len(mask) != 4 || ip4.IsLoopback() {
					continue
				}
				// Compute subnet directed broadcast (e.g. 192.168.50.255)
				bcast := net.IPv4(
					ip4[0]|^mask[0],
					ip4[1]|^mask[1],
					ip4[2]|^mask[2],
					ip4[3]|^mask[3],
				).String()
				launched++
				go probeOnAddr(ip4.String(), []string{bcast, "255.255.255.255"})
			}
		}
	}

	if launched == 0 {
		launched = 1
		go probeOnAddr("0.0.0.0", []string{"255.255.255.255"})
	}

	select {
	case ip := <-resultCh:
		return ip
	case <-c.stopCh:
		return ""
	case <-time.After(280 * time.Millisecond):
		return ""
	}
}

func (c *LanClient) receiveLoop(conn net.Conn) {
	c.receiveFrames(conn, dialFilePeer)
}

func (c *LanClient) receiveFrames(conn net.Conn, dial func(net.Conn) (net.Conn, error)) {
	header := make([]byte, 5)
	for {
		_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
		if _, err := io.ReadFull(conn, header); err != nil {
			return
		}
		length := binary.BigEndian.Uint32(header[0:4])
		msgType := header[4]
		var payload []byte
		if length > 0 {
			if length > 32*1024*1024 {
				return
			}
			payload = make([]byte, length)
			if _, err := io.ReadFull(conn, payload); err != nil {
				return
			}
		}
		if msgType == MsgFileOffer {
			c.startFilePull(conn, payload, dial)
			continue
		}
		c.dispatch(msgType, payload)
	}
}

func (c *LanClient) dispatch(msgType byte, payload []byte) {
	switch msgType {
	case MsgPing:
		c.SendFrame(buildFrame(MsgPong, payload))
		if len(payload) == 8 && c.OnRTT != nil {
			sentMs := int64(binary.BigEndian.Uint64(payload))
			nowMs := time.Now().UnixMilli()
			diff := float64(nowMs - sentMs)
			if diff < 0.1 {
				diff = 0.25
			}
			c.OnRTT(diff)
		}
	case MsgStateSync:
		var st StateSyncPayload
		if json.Unmarshal(payload, &st) == nil && c.OnStateSync != nil {
			c.OnStateSync(st)
		}
	case MsgFocusChange:
		var fc FocusChangePayload
		if json.Unmarshal(payload, &fc) == nil && c.OnFocusChange != nil {
			c.OnFocusChange(fc)
		}
	case MsgMouseMoveRel:
		if len(payload) == 8 && c.OnMouseMove != nil {
			dx := int32(binary.BigEndian.Uint32(payload[0:4]))
			dy := int32(binary.BigEndian.Uint32(payload[4:8]))
			c.OnMouseMove(dx, dy)
		}
	case MsgMouseButton:
		if len(payload) == 2 && c.OnMouseButton != nil {
			c.OnMouseButton(payload[0], payload[1] != 0)
		}
	case MsgMouseScroll:
		if len(payload) == 8 && c.OnMouseScroll != nil {
			dx := int32(binary.BigEndian.Uint32(payload[0:4]))
			dy := int32(binary.BigEndian.Uint32(payload[4:8]))
			c.OnMouseScroll(dx, dy)
		}
	case MsgKeyEvent:
		if len(payload) == 4 && c.OnKeyEvent != nil {
			hid := binary.BigEndian.Uint16(payload[0:2])
			c.OnKeyEvent(hid, payload[2] != 0)
		}
	case MsgClipboardText:
		if c.OnClipboardText != nil {
			c.OnClipboardText(string(payload))
		}
	case MsgDDCRequest:
		if (len(payload) == 2 || len(payload) == 10) && c.OnDDCRequest != nil && payload[0] == 0x60 && payload[1] != 0 {
			req := DDCRequest{Code: payload[0], Target: payload[1]}
			if len(payload) == 10 {
				req.ID = binary.BigEndian.Uint64(payload[2:])
			}
			c.OnDDCRequest(req)
		}
	}
}

func (c *LanClient) SendFrame(frame []byte) {
	c.mu.Lock()
	conn := c.conn
	c.mu.Unlock()
	if conn == nil || len(frame) < 5 {
		return
	}
	// Reserve space for focus, key-up and control frames in the same FIFO.
	if frame[4] == MsgMouseMoveRel && len(c.sendCh) >= cap(c.sendCh)-32 {
		return
	}
	select {
	case c.sendCh <- outbound{conn, frame}:
	default:
		// A lost ownership change could strand both devices. Resync on reconnect.
		if frame[4] != MsgMouseMoveRel {
			go conn.Close()
		}
	}
}

func (c *LanClient) SendShutdownSync() {
	c.mu.Lock()
	conn := c.conn
	c.mu.Unlock()
	if conn == nil {
		return
	}
	_ = conn.SetWriteDeadline(time.Now().Add(400 * time.Millisecond))
	_, _ = conn.Write(buildFrame(MsgShutdown, nil))
}

func (c *LanClient) SendAppExitSync() {
	c.mu.Lock()
	conn := c.conn
	c.mu.Unlock()
	if conn == nil {
		return
	}
	_ = conn.SetWriteDeadline(time.Now().Add(200 * time.Millisecond))
	_, _ = conn.Write(buildFrame(MsgAppExit, nil))
}

func (c *LanClient) SendFocusChange(focus string, entryY float64) {
	c.SendFrame(buildJSONFrame(MsgFocusChange, FocusChangePayload{Focus: focus, EntryY: entryY}))
}

func (c *LanClient) SendMouseMove(dx, dy int32) {
	buf := make([]byte, 8)
	binary.BigEndian.PutUint32(buf[0:4], uint32(dx))
	binary.BigEndian.PutUint32(buf[4:8], uint32(dy))
	c.SendFrame(buildFrame(MsgMouseMoveRel, buf))
}

func (c *LanClient) SendMouseButton(btn byte, isDown bool) {
	v := byte(0)
	if isDown {
		v = 1
	}
	c.SendFrame(buildFrame(MsgMouseButton, []byte{btn, v}))
}

func (c *LanClient) SendMouseScroll(dx, dy int32) {
	buf := make([]byte, 8)
	binary.BigEndian.PutUint32(buf[0:4], uint32(dx))
	binary.BigEndian.PutUint32(buf[4:8], uint32(dy))
	c.SendFrame(buildFrame(MsgMouseScroll, buf))
}

func (c *LanClient) SendKeyEvent(hid uint16, isDown bool, mods byte) {
	buf := make([]byte, 4)
	binary.BigEndian.PutUint16(buf[0:2], hid)
	if isDown {
		buf[2] = 1
	}
	buf[3] = mods
	c.SendFrame(buildFrame(MsgKeyEvent, buf))
}

func (c *LanClient) SendClipboardText(text string) {
	c.SendFrame(buildFrame(MsgClipboardText, []byte(text)))
}

// High-speed 2.5G File Transfer (TCP 47891) -> Default Destination: Desktop (#7)

func (c *LanClient) runFileListener() {
	ln, err := net.Listen("tcp", fmt.Sprintf(":%d", FilePort))
	if err != nil {
		return
	}
	defer ln.Close()
	for {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		host, _, e := net.SplitHostPort(conn.RemoteAddr().String())
		if e != nil || !c.IsConnected() || !net.ParseIP(host).Equal(net.ParseIP(c.ConnectedIP())) {
			conn.Close()
			continue
		}
		go c.receiveFile(conn)
	}
}

func uniqueDesktopPath(dir, fileName string) string {
	direct := filepath.Join(dir, fileName)
	if _, err := os.Stat(direct); os.IsNotExist(err) {
		return direct
	}
	ext := filepath.Ext(fileName)
	base := strings.TrimSuffix(fileName, ext)
	for i := 1; i <= 999; i++ {
		cand := filepath.Join(dir, fmt.Sprintf("%s (%d)%s", base, i, ext))
		if _, err := os.Stat(cand); os.IsNotExist(err) {
			return cand
		}
	}
	return direct
}

func (c *LanClient) receiveFile(conn net.Conn) {
	defer conn.Close()
	conn.SetReadDeadline(time.Now().Add(30 * time.Second))
	lenBuf := make([]byte, 4)
	if _, err := io.ReadFull(conn, lenBuf); err != nil {
		return
	}
	hLen := binary.BigEndian.Uint32(lenBuf)
	if hLen == 0 || hLen > 65536 {
		return
	}
	hBuf := make([]byte, hLen)
	if _, err := io.ReadFull(conn, hBuf); err != nil {
		return
	}
	var hdr FileHeaderPayload
	if json.Unmarshal(hBuf, &hdr) != nil || hdr.FileSize < 0 {
		return
	}

	destDir := resolveDesktopDirFn()
	_ = os.MkdirAll(destDir, 0755)
	safeName := filepath.Base(hdr.FileName)
	if !filepath.IsLocal(safeName) || strings.ContainsAny(safeName, ":/\\") {
		return
	}
	destPath := uniqueDesktopPath(destDir, safeName)

	f, err := os.OpenFile(destPath, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0644)
	if err != nil {
		return
	}
	complete := false
	defer func() {
		_ = f.Close()
		if !complete {
			if c.OnFileProgress != nil {
				c.OnFileProgress(safeName, -1, 0)
			}
			_ = os.Remove(destPath)
		}
	}()

	start := time.Now()
	var received int64
	buf := make([]byte, 4*1024*1024)
	for received < hdr.FileSize {
		toRead := int64(len(buf))
		if rem := hdr.FileSize - received; rem < toRead {
			toRead = rem
		}
		conn.SetReadDeadline(time.Now().Add(30 * time.Second))
		n, err := conn.Read(buf[:toRead])
		if n > 0 {
			if _, err := f.Write(buf[:n]); err != nil {
				return
			}
			received += int64(n)
			elapsed := time.Since(start).Seconds()
			if elapsed < 0.05 {
				elapsed = 0.05
			}
			mbps := (float64(received) / 1048576.0) / elapsed
			pct := int(received * 100 / max64(1, hdr.FileSize))
			if c.OnFileProgress != nil {
				c.OnFileProgress("[Mac→桌面] "+safeName, min(pct, 99), mbps)
			}
		}
		if err != nil {
			break
		}
	}
	if received != hdr.FileSize || f.Close() != nil {
		return
	}
	complete = true
	_, _ = conn.Write([]byte{0x06})
	elapsed := time.Since(start).Seconds()
	if elapsed < 0.05 {
		elapsed = 0.05
	}
	mbps := (float64(received) / 1048576.0) / elapsed
	if c.OnFileProgress != nil {
		c.OnFileProgress("已保存到桌面 · "+filepath.Base(destPath), 100, mbps)
	}
	if c.OnLog != nil {
		c.OnLog("FILE", fmt.Sprintf("接收完成（已保存至桌面）: %s (%.1f MB/s)", filepath.Base(destPath), mbps))
	}
}

func (c *LanClient) SendFile(filePath string) {
	success := false
	defer func() {
		if !success && c.OnFileProgress != nil {
			c.OnFileProgress(filepath.Base(filePath), -1, 0)
		}
	}()
	ip := c.ConnectedIP()
	if ip == "--" || !c.IsConnected() {
		if c.OnLog != nil {
			c.OnLog("FILE", "无法发送：未连接到 MacBook")
		}
		return
	}
	fi, err := os.Stat(filePath)
	if err != nil || !fi.Mode().IsRegular() {
		return
	}
	f, err := os.Open(filePath)
	if err != nil {
		return
	}
	defer f.Close()

	conn, err := net.DialTimeout("tcp", net.JoinHostPort(ip, fmt.Sprint(FilePort)), 5*time.Second)
	if err != nil {
		if c.OnLog != nil {
			c.OnLog("FILE", "连接文件端口失败: "+err.Error())
		}
		return
	}
	defer conn.Close()

	hdrBytes, _ := json.Marshal(FileHeaderPayload{FileName: fi.Name(), FileSize: fi.Size()})
	lenBuf := make([]byte, 4)
	binary.BigEndian.PutUint32(lenBuf, uint32(len(hdrBytes)))
	conn.SetWriteDeadline(time.Now().Add(30 * time.Second))
	if _, err := conn.Write(append(lenBuf, hdrBytes...)); err != nil {
		return
	}

	start := time.Now()
	var sent int64
	buf := make([]byte, 4*1024*1024)
	for {
		n, err := f.Read(buf)
		if n > 0 {
			conn.SetWriteDeadline(time.Now().Add(30 * time.Second))
			if _, werr := conn.Write(buf[:n]); werr != nil {
				return
			}
			sent += int64(n)
			elapsed := time.Since(start).Seconds()
			if elapsed < 0.05 {
				elapsed = 0.05
			}
			mbps := (float64(sent) / 1048576.0) / elapsed
			pct := min(99, int(sent*100/max64(1, fi.Size())))
			if c.OnFileProgress != nil {
				c.OnFileProgress("[发往Mac桌面] "+fi.Name(), pct, mbps)
			}
		}
		if err != nil {
			break
		}
	}
	elapsed := time.Since(start).Seconds()
	if elapsed < 0.05 {
		elapsed = 0.05
	}
	mbps := (float64(sent) / 1048576.0) / elapsed
	var ack [1]byte
	_ = conn.SetReadDeadline(time.Now().Add(10 * time.Second))
	if _, err := io.ReadFull(conn, ack[:]); err != nil || !ackOK(ack[0], sent, fi.Size()) {
		if c.OnLog != nil {
			c.OnLog("FILE", "未收到 Mac 文件回执: "+fi.Name())
		}
		return
	}
	success = true
	if c.OnFileProgress != nil {
		c.OnFileProgress("已送达 Mac · "+fi.Name(), 100, mbps)
	}
	if c.OnLog != nil {
		c.OnLog("FILE", fmt.Sprintf("已发往 Mac 桌面: %s (%.1f MB/s)", fi.Name(), mbps))
	}
}

func max64(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
}
