package main

import (
	"bytes"
	"encoding/binary"
	"io"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestSwiftOfferWindowsPull(t *testing.T) {
	fixture := os.Getenv("DESKBRIDGE_OFFER_FIXTURE")
	if fixture == "" {
		t.Skip("use tests/check.sh for the Swift encoder")
	}
	wire, err := os.ReadFile(fixture)
	if err != nil || len(wire) < 25 || binary.BigEndian.Uint32(wire) != 16 || wire[4] != MsgFileOffer {
		t.Fatal("invalid Swift control frame", err)
	}
	reference, err := os.ReadFile(fixture + ".reference")
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	old := resolveDesktopDirFn
	resolveDesktopDirFn = func() string { return dir }
	defer func() { resolveDesktopDirFn = old }()
	c := NewLanClient()
	win, mac := net.Pipe()
	recv, send := net.Pipe()
	defer win.Close()
	defer mac.Close()
	defer send.Close()
	defer recv.Close()
	c.conn = win
	deadline := time.Now().Add(5 * time.Second)
	mac.SetDeadline(deadline)
	send.SetDeadline(deadline)
	done := make(chan struct{})
	go func() {
		defer close(done)
		c.receiveFrames(win, func(peer net.Conn) (net.Conn, error) {
			if peer != win {
				return nil, net.ErrClosed
			}
			return recv, nil
		})
	}()
	for _, part := range [][]byte{wire[:3], wire[3:12], wire[12:21]} {
		if _, err := mac.Write(part); err != nil {
			t.Fatal(err)
		}
	}
	reply := make([]byte, 20)
	if _, err := io.ReadFull(send, reply); err != nil || binary.BigEndian.Uint32(reply) != 0 || !bytes.Equal(reply[4:], wire[5:21]) {
		t.Fatal("invalid pull ticket", err)
	}
	// A pending file must not block control traffic.
	if _, err := mac.Write(buildFrame(MsgPing, []byte("12345678"))); err != nil {
		t.Fatal(err)
	}
	select {
	case m := <-c.sendCh:
		if m.conn != win || !bytes.Equal(m.data, buildFrame(MsgPong, []byte("12345678"))) {
			t.Fatal("unexpected heartbeat")
		}
	case <-time.After(time.Second):
		t.Fatal("control loop blocked")
	}
	for _, chunk := range [][]byte{wire[21:23], wire[23:25], wire[25:]} {
		if _, err := send.Write(chunk); err != nil {
			t.Fatal(err)
		}
	}
	var ack [1]byte
	if _, err := io.ReadFull(send, ack[:]); err != nil || ack[0] != 6 {
		t.Fatal("missing receipt", err)
	}
	files, err := os.ReadDir(dir)
	if err != nil || len(files) != 1 {
		t.Fatal("expected exactly one file on desktop", err)
	}
	saved, err := os.ReadFile(filepath.Join(dir, files[0].Name()))
	if err != nil || !bytes.Equal(saved, reference) {
		t.Fatal("saved bytes differ", err)
	}
	t.Log("byte-for-byte match at receipt", files[0].Name(), len(saved))
	mac.Close()
	<-done
}

func TestPullRejectsStaleSessionAndMalformedTickets(t *testing.T) {
	c := NewLanClient()
	win, mac := net.Pipe()
	defer win.Close()
	defer mac.Close()
	c.conn = win
	dial := func(net.Conn) (net.Conn, error) { t.Error("unexpected dial"); return nil, net.ErrClosed }
	c.startFilePull(mac, make([]byte, 16), dial)
	c.startFilePull(win, make([]byte, 15), dial)
	c.startFilePull(win, make([]byte, 17), dial)
	if len(c.pullSlots) != 0 {
		t.Fatal("invalid offer reserved a connection")
	}
	// Switch sessions mid-dial. No token or file should be sent.
	recv, send := net.Pipe()
	defer send.Close()
	c.startFilePull(win, make([]byte, 16), func(net.Conn) (net.Conn, error) {
		c.mu.Lock()
		c.conn = nil
		c.mu.Unlock()
		return recv, nil
	})
	send.SetReadDeadline(time.Now().Add(time.Second))
	if n, err := send.Read(make([]byte, 20)); n != 0 || err != io.EOF {
		t.Fatal("stale connection accepted", n, err)
	}
}
