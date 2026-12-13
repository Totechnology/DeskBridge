package main

import (
	"net"
	"time"
)

// The offer carries no address or path. Use the existing control peer and
// the same network interface as the live control connection.
func dialFilePeer(control net.Conn) (net.Conn, error) {
	remote, ok := control.RemoteAddr().(*net.TCPAddr)
	if !ok || remote.IP == nil {
		return nil, net.ErrClosed
	}
	d := net.Dialer{Timeout: 7 * time.Second}
	if src, ok := control.LocalAddr().(*net.TCPAddr); ok {
		d.LocalAddr = &net.TCPAddr{IP: src.IP, Zone: src.Zone}
	}
	dst := &net.TCPAddr{IP: remote.IP, Zone: remote.Zone, Port: FilePort}
	return d.Dial("tcp", dst.String())
}

func (c *LanClient) currentControl(control net.Conn) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return control != nil && control == c.conn
}

// Keep heartbeats responsive. Allow a second offer while the previous ACK
// callback is finishing, but bound outstanding TCP dials and receiver buffers.
func (c *LanClient) startFilePull(control net.Conn, ticket []byte, dial func(net.Conn) (net.Conn, error)) {
	if len(ticket) != 16 || !c.currentControl(control) {
		return
	}
	select {
	case c.pullSlots <- struct{}{}:
	default:
		return
	}
	var hello [20]byte
	// Four zero bytes are reserved (a normal JSON file header is nonempty).
	copy(hello[4:], ticket)
	go func() {
		defer func() { <-c.pullSlots }()
		conn, err := dial(control)
		if err != nil {
			if c.OnLog != nil {
				c.OnLog("FILE", "无法连接 Mac 文件端口，请检查连接")
			}
			return
		}
		if !c.currentControl(control) {
			conn.Close()
			return
		}
		conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
		if n, err := conn.Write(hello[:]); err != nil || n != len(hello) {
			conn.Close()
			return
		}
		// A large transfer can take longer than the handshake deadline.
		conn.SetWriteDeadline(time.Time{})
		c.receiveFile(conn)
	}()
}
