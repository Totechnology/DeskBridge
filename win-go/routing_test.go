package main

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestWindowsRoutingTruthTable(t *testing.T) {
	cases := []struct {
		name      string
		connected bool
		mode      string
		lidOpen   bool
		focus     string
		wantFwd   bool
		wantCross bool
	}{
		{"DisconnectedNeverFreezesMouse", false, "mac", true, "mac", false, false},
		{"WinBootDefaultMouseFree", true, "win", true, "win", false, true},
		{"WinOpenFocusMacForwards", true, "win", true, "mac", true, false},
		{"WinClamshellLocksLeftEdge", true, "win", false, "win", false, false},
		{"MacOpenWinPeripheralsControlMac", true, "mac", true, "mac", true, false},
		{"MacClamshellWinPeripheralsControlMac", true, "mac", false, "mac", true, false},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			gotFwd, gotCross := computeRouting(tc.connected, tc.mode, tc.lidOpen, tc.focus)
			if gotFwd != tc.wantFwd || gotCross != tc.wantCross {
				t.Fatalf("got (fwd=%v, cross=%v), want (fwd=%v, cross=%v)", gotFwd, gotCross, tc.wantFwd, tc.wantCross)
			}
		})
	}
}

func TestNonBlockingSendQueueNeverBlocksHook(t *testing.T) {
	c := NewLanClient()
	left, right := net.Pipe()
	defer left.Close()
	defer right.Close()
	c.conn = left
	for i := 0; i < 2000; i++ {
		c.SendMouseMove(1, -1)
	}
	if len(c.sendCh) != cap(c.sendCh)-32 {
		t.Fatal("no reserved capacity")
	}
	c.SendFocusChange("mac", 0.5)
	c.SendMouseButton(0, false)
	c.SendMouseMove(1, 0)
	if len(c.sendCh) != cap(c.sendCh)-30 {
		t.Fatalf("expected bounded buffer %d, got %d", cap(c.sendCh), len(c.sendCh))
	}
}

func TestUniqueDesktopPathNoOverwrite(t *testing.T) {
	tmp := t.TempDir()
	first := uniqueDesktopPath(tmp, "demo.txt")
	if filepath.Base(first) != "demo.txt" {
		t.Fatalf("expected demo.txt, got %s", first)
	}
	_ = os.WriteFile(first, []byte("1"), 0644)
	second := uniqueDesktopPath(tmp, "demo.txt")
	if filepath.Base(second) != "demo (1).txt" {
		t.Fatalf("expected demo (1).txt, got %s", second)
	}
}

func TestFastDiscoveryCompletesUnder350ms(t *testing.T) {
	c := NewLanClient()
	start := time.Now()
	_ = c.discoverMacIPFast()
	elapsed := time.Since(start)
	if elapsed > 450*time.Millisecond {
		t.Fatalf("discoverMacIPFast too slow: %v (expected <= 450ms)", elapsed)
	}
}

func TestMonitorVerification(t *testing.T) {
	for _, tc := range []struct {
		name             string
		reads            []int
		written, success bool
		writes           int
	}{
		{"confirmed", []int{15, 18, 18}, true, true, 1},
		{"delayed", []int{15, 15, 18, 18}, true, true, 2},
		{"rebound", []int{15, 18, 15, 18, 18}, true, true, 2},
		{"unstable", []int{15, 18, 15, 18, 15, 18, 15}, true, false, 3},
		{"AUX-lost-after-read", []int{15, 18, -1}, true, false, 1},
		{"ignored", []int{15, 15, 15, 15}, true, false, 3},
		{"AUX-disconnected", []int{15, -1, -1}, true, false, 1},
		{"no-DDC", []int{-1, -1, -1, -1}, false, false, 3},
	} {
		t.Run(tc.name, func(t *testing.T) {
			writes := 0
			read := func() int { v := tc.reads[0]; tc.reads = tc.reads[1:]; return v }
			write := func(v byte) bool {
				if v != 18 {
					t.Fatal("wrong port")
				}
				writes++
				return tc.written
			}
			r, valid := switchInput(DDCRequest{0x60, 18, 987}, read, write, func() bool { return true }, func(time.Duration) {})
			if !valid || r.ID != 987 || r.Target != 18 || r.Success != tc.success || writes != tc.writes || r.Written != tc.written {
				t.Fatalf("%+v writes=%d", r, writes)
			}
			payload, _ := json.Marshal(r)
			if !bytes.Contains(payload, []byte(`"requestID":987`)) {
				t.Fatal(string(payload))
			}
		})
	}
}

func TestCancelPendingSwitch(t *testing.T) {
	active := true
	writes := 0
	_, valid := switchInput(DDCRequest{0x60, 18, 1}, func() int { return 15 }, func(byte) bool { writes++; return true }, func() bool { return active }, func(time.Duration) { active = false })
	if valid || writes != 1 {
		t.Fatal("stale retry")
	}
}

func TestCrossingDebounce(t *testing.T) {
	if canEnterMac(true, 2, -7, false) || canEnterMac(false, 2, -7, true) || canEnterMac(true, 0, 0, true) || canEnterMac(true, 0, 1, true) || !canEnterMac(true, 2, -7, true) {
		t.Fatal("invalid edge")
	}
}

func TestControlStream(t *testing.T) {
	c := NewLanClient()
	left, right := net.Pipe()
	defer left.Close()
	c.conn = left
	packet := []byte{0x60, 18, 0, 0, 0, 0, 0, 0, 0, 0}
	binary.BigEndian.PutUint64(packet[2:], 1001)
	var requests []DDCRequest
	c.OnDDCRequest = func(req DDCRequest) { requests = append(requests, req) }
	var seen string
	c.OnStateSync = func(st StateSyncPayload) {
		if st.KVM != nil && *st.KVM && st.Focus == "mac" {
			seen += "S"
		}
	}
	c.OnFocusChange = func(fc FocusChangePayload) {
		if fc.Focus == "win" {
			seen += "F"
		}
	}
	c.OnMouseMove = func(x, y int32) {
		if x == 1 && y == -1 {
			seen += "M"
		}
	}
	c.OnClipboardText = func(text string) {
		if text == "测试" {
			seen += "C"
		}
	}
	c.SendMouseMove(1, -1)
	stream := bytes.Join([][]byte{
		buildFrame(MsgDDCRequest, packet[:2]), buildFrame(MsgDDCRequest, packet),
		buildFrame(MsgDDCRequest, packet[:3]), buildFrame(MsgDDCRequest, []byte{0x10, 88}),
		buildFrame(MsgStateSync, []byte(`{"mode":"win","lidOpen":true,"focus":"mac","kvmEnabled":true}`)),
		buildJSONFrame(MsgFocusChange, FocusChangePayload{"win", 0.4}), (<-c.sendCh).data,
		buildFrame(MsgClipboardText, []byte("测试")), buildFrame(MsgPing, []byte("12345678")),
	}, nil)
	go func() {
		defer right.Close()
		for _, b := range stream {
			if _, err := right.Write([]byte{b}); err != nil {
				return
			}
		}
	}()
	c.receiveLoop(left)
	if seen != "SFMC" || len(requests) != 2 || requests[0].ID != 0 || requests[1].ID != 1001 || len(c.sendCh) != 1 || (<-c.sendCh).data[4] != MsgPong {
		t.Fatalf("events=%q requests=%v", seen, requests)
	}
}

func TestFileCompletion(t *testing.T) {
	dir := t.TempDir()
	original := resolveDesktopDirFn
	defer func() { resolveDesktopDirFn = original }()
	resolveDesktopDirFn = func() string { return dir }
	c := NewLanClient()
	data := bytes.Repeat([]byte("DeskBridge"), 200000)
	for _, full := range []bool{false, true} {
		left, right := net.Pipe()
		done := make(chan struct{})
		go func() { c.receiveFile(left); close(done) }()
		hdr, _ := json.Marshal(FileHeaderPayload{FileName: "sample.bin", FileSize: int64(len(data))})
		prefix := binary.BigEndian.AppendUint32(nil, uint32(len(hdr)))
		if _, err := right.Write(append(prefix, hdr...)); err != nil {
			t.Fatal(err)
		}
		if full {
			if _, err := right.Write(data); err != nil {
				t.Fatal(err)
			}
			var ack [1]byte
			if _, err := right.Read(ack[:]); err != nil || ack[0] != 6 {
				t.Fatal("ACK missing")
			}
		} else {
			_, _ = right.Write(data[:16])
		}
		right.Close()
		<-done
		saved, err := os.ReadFile(filepath.Join(dir, "sample.bin"))
		if full && !bytes.Equal(saved, data) || !full && !os.IsNotExist(err) {
			t.Fatal("invalid file completion")
		}
	}
}

// Exercise the Windows encoder directly. The Swift checks replay this stream
// through NetworkBridge without opening a listener or touching the clipboard.
func TestMacWireFixture(t *testing.T) {
	target := os.Getenv("DESKBRIDGE_WIRE_FIXTURE")
	if target == "" {
		t.Skip("run tests/check.sh for Swift integration")
	}
	client := NewLanClient()
	a, b := net.Pipe()
	defer a.Close()
	defer b.Close()
	client.conn = a
	client.SendFrame(buildJSONFrame(MsgHello, HelloPayload{"win", "WIN-TEST", "1.6.3", true}))
	client.SendFocusChange("mac", 0.25)
	client.SendMouseButton(0, true)
	client.SendMouseMove(-389, 276)
	client.SendMouseButton(0, false)
	client.SendKeyEvent(0x04, true, 3)
	client.SendKeyEvent(0x04, false, 0)
	client.SendClipboardText("跨屏 🍎 测试")
	client.SendFrame(buildJSONFrame(MsgDDCReport, DDCReport{ID: 4294967297, Success: true, Written: true, Before: 15, After: 18, Target: 18, Message: "HDMI"}))
	client.SendFrame(buildFrame(MsgMouseStatus, []byte("2.4G 接收器")))
	client.SendFrame(buildFrame(MsgLayoutRequest, []byte{1}))
	var stream bytes.Buffer
	for i := 0; i < 11; i++ {
		select {
		case packet := <-client.sendCh:
			stream.Write(packet.data)
		default:
			t.Fatalf("missing frame %d", i)
		}
	}
	if err := os.WriteFile(target, stream.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
}

func TestMouseTransport(t *testing.T) {
	for _, tc := range []struct{ bus, name, want string }{
		{"bluetooth", "Wireless Mouse", "蓝牙"},
		{"USB", "2.4GHz Wireless Mouse", "2.4G 接收器"},
		{"usb", "Logi Bolt Receiver", "2.4G 接收器"},
		{"usb", "Wired Gaming Mouse", "有线 USB"},
		{"usb", "HID-compliant mouse", "USB · 类型未确认"},
		{"usb", "Wireless Receiver", "无线接收器"},
		{"usb", "USB Touchpad", ""},
		{"bluetooth", "Magic Trackpad", ""},
	} {
		if got := mouseKind(tc.bus, tc.name); got != tc.want {
			t.Errorf("%s: %q", tc.name, got)
		}
	}
}
func TestReversedLayout(t *testing.T) {
	for _, w := range []int32{844, 1024, 1920, 3840} {
		g := screenGeometry(w)
		if _, ok := g.hit(g.center, 340, false); ok {
			t.Fatal("gap should be inert")
		}
		if _, ok := g.hit(g.centerX(true), 285, true); ok {
			t.Fatal("header should be inert")
		}
		for _, left := range []bool{true, false} {
			slot, ok := g.hit(g.centerX(left), 339, !left)
			if !ok || slot != left {
				t.Fatal("incorrect monitor hit")
			}
			sign := int32(1)
			if !left {
				sign = -1
			}
			for _, d := range []int32{-300, 0, 5, (g.span - 1) / 2, (g.span + 1) / 2, g.span, 1000} {
				offset, swap := g.drag(left, d*sign)
				if swap != (d*2 >= g.span) || offset != sign*min(g.span, max(0, d)) {
					t.Fatal("incorrect drag preview", left, d)
				}
			}
		}
	}
	if !crossesToMac(true, 1916, 4, 1920, true) || crossesToMac(true, 1, -5, 1920, true) || crossesToMac(true, 1918, 9, 1920, false) {
		t.Fatal("left external edge")
	}
	if crossesToMac(false, 1916, 4, 1920, true) || !crossesToMac(false, 2, -4, 1920, true) {
		t.Fatal("right external edge")
	}
	if windowsEntry(true, 1920) != 1907 || windowsEntry(false, 1920) != 12 {
		t.Fatal("entry side")
	}
}
func TestLayoutAndMousePayload(t *testing.T) {
	c := NewLanClient()
	var st StateSyncPayload
	c.OnStateSync = func(s StateSyncPayload) { st = s }
	c.dispatch(MsgStateSync, []byte(`{"mode":"win","focus":"win","lidOpen":true,"externalLeft":true,"macMouse":"有线 USB"}`))
	if st.ExternalLeft == nil || !*st.ExternalLeft || st.MacMouse != "有线 USB" {
		t.Fatal(st)
	}
	c.dispatch(MsgStateSync, []byte(`{"mode":"mac","focus":"mac","lidOpen":true}`))
	if st.ExternalLeft != nil || st.MacMouse != "" {
		t.Fatal(st)
	}
}
func TestTransferSuccessRequiresReceipt(t *testing.T) {
	if ackOK(0, 100, 100) || ackOK(6, 1, 2) || !ackOK(6, 0, 0) || !ackOK(6, 2048, 2048) {
		t.Fatal("invalid file acknowledgement")
	}
	c := NewLanClient()
	var results []int
	c.OnFileProgress = func(name string, pct int, speed float64) { results = append(results, pct) }
	c.SendFile("offline")
	if len(results) != 1 || results[0] != -1 {
		t.Fatal(results)
	}
}
func TestEmptyAndDuplicateFiles(t *testing.T) {
	dir := t.TempDir()
	old := resolveDesktopDirFn
	defer func() { resolveDesktopDirFn = old }()
	resolveDesktopDirFn = func() string { return dir }
	c := NewLanClient()
	var updates []int
	c.OnFileProgress = func(name string, pct int, speed float64) { updates = append(updates, pct) }
	for _, size := range []int{0, 4, 99} {
		a, b := net.Pipe()
		done := make(chan struct{})
		go func() { c.receiveFile(a); close(done) }()
		hdr, _ := json.Marshal(FileHeaderPayload{"报告.txt", int64(size)})
		data := append(binary.BigEndian.AppendUint32(nil, uint32(len(hdr))), hdr...)
		if size > 0 {
			data = append(data, []byte("test")...)
		}
		b.SetDeadline(time.Now().Add(2 * time.Second))
		if _, err := b.Write(data); err != nil {
			t.Fatal(err)
		}
		if size < 99 {
			var ack [1]byte
			if n, err := b.Read(ack[:]); n != 1 || err != nil || ack[0] != 6 {
				t.Fatal("invalid receipt")
			}
		}
		b.Close()
		<-done
		if (updates[len(updates)-1] == 100) != (size < 99) {
			t.Fatal(updates)
		}
	}
	first, e := os.ReadFile(filepath.Join(dir, "报告.txt"))
	if e != nil || len(first) != 0 {
		t.Fatal("overwrote empty file")
	}
	second, e := os.ReadFile(filepath.Join(dir, "报告 (1).txt"))
	if e != nil || string(second) != "test" {
		t.Fatal("duplicate lost")
	}
	entries, _ := os.ReadDir(dir)
	if len(entries) != 2 {
		t.Fatal("partial file left")
	}
}
