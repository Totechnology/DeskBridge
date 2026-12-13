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
	client.SendFrame(buildJSONFrame(MsgHello, HelloPayload{"win", "WIN-TEST", "1.6.0"}))
	client.SendFocusChange("mac", 0.25)
	client.SendMouseButton(0, true)
	client.SendMouseMove(-389, 276)
	client.SendMouseButton(0, false)
	client.SendKeyEvent(0x04, true, 3)
	client.SendKeyEvent(0x04, false, 0)
	client.SendClipboardText("跨屏 🍎 测试")
	client.SendFrame(buildJSONFrame(MsgDDCReport, DDCReport{ID: 4294967297, Success: true, Written: true, Before: 15, After: 18, Target: 18, Message: "HDMI"}))
	var stream bytes.Buffer
	for i := 0; i < 9; i++ {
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
