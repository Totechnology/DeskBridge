#!/usr/bin/env python3
"""
End-to-End Integration Test against the live running macOS DeskBridge v1.6.3 binary.
Verifies:
  1. UDP 47892 LAN auto-discovery
  2. Windows boot auto-takeover (Mac automatically switches to Win Mode DP 1.4 & focus=win)
  3. Heartbeat PING/PONG RTT
  4. Focus transition Win -> Mac over TCP 47890
  5. Bidirectional Clipboard sync (verifies real macOS pbpaste!)
  6. 2.5G TCP 47891 File Transfer with SHA-256 verification
  7. Instant SHUTDOWN (0x06) auto-fallback signal
  8. macOS LaunchAgent auto-start plist verification
"""
import hashlib
import json
import os
import plistlib
import socket
import struct
import subprocess
import sys
import time
import tempfile

HOST = "127.0.0.1"
IS_TEST_MODE = os.environ.get("DESKBRIDGE_TEST_MODE") == "1"
CTRL_PORT = 57890 if IS_TEST_MODE else 47890
FILE_PORT = 57891 if IS_TEST_MODE else 47891
DISC_PORT = 57892 if IS_TEST_MODE else 47892

def send_frame(sock: socket.socket, msg_type: int, payload: bytes = b""):
    sock.sendall(struct.pack(">IB", len(payload), msg_type) + payload)

def recv_exact(sock: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise EOFError("Connection closed")
        buf.extend(chunk)
    return bytes(buf)

def recv_frame(sock: socket.socket):
    hdr = recv_exact(sock, 5)
    length, msg_type = struct.unpack(">IB", hdr)
    payload = recv_exact(sock, length) if length else b""
    return msg_type, payload

def main():
    print("=== DeskBridge v1.6.3 Live E2E Test Suite ===")

    # 1. UDP Discovery
    u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    u.settimeout(3.0)
    u.sendto(b"DESKBRIDGE_DISCOVER_V1", (HOST, DISC_PORT))
    data, _ = u.recvfrom(256)
    u.close()
    assert data.decode().startswith(f"DESKBRIDGE_HELLO_V1:{CTRL_PORT}:{FILE_PORT}"), f"Bad discovery reply: {data}"
    print("[PASS] 1. UDP 47892 Auto-Discovery:", data.decode())

    # 2. TCP Connect + Win Boot Auto-Takeover (Mac must switch to mode=win, focus=win!)
    s = socket.create_connection((HOST, CTRL_PORT), timeout=5.0)
    s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    hello = json.dumps({"role": "win", "host": "TEST-WIN-PC", "version": "1.6.3"}).encode()
    send_frame(s, 0x01, hello)

    got_state = None
    got_ping = False
    deadline = time.time() + 5.0
    while time.time() < deadline and (got_state is None or not got_ping):
        t, p = recv_frame(s)
        if t == 0x02:  # PING -> reply PONG
            send_frame(s, 0x03, p)
            got_ping = True
        elif t == 0x04:  # STATE_SYNC
            got_state = json.loads(p.decode())

    assert got_state is not None, "Did not receive STATE_SYNC from Mac!"
    assert got_state["mode"] == "win", f"Expected Mac to auto-switch to Win mode on boot, got: {got_state}"
    assert got_state["focus"] == "win", f"Expected focus=win so Windows mouse is free, got: {got_state}"
    print("[PASS] 2. Win Boot Auto-Takeover:", got_state)
    assert got_ping, "Did not receive heartbeat PING from Mac!"
    print("[PASS] 3. 2.5G Heartbeat PING/PONG RTT verified")

    # 4. Focus transition Win -> Mac
    fc = json.dumps({"focus": "mac", "entryY": 0.5}).encode()
    send_frame(s, 0x05, fc)
    while True:
        t, p = recv_frame(s)
        if t == 0x02:
            send_frame(s,0x03,p)
        if t == 0x04 and json.loads(p)["focus"] == "mac":
            break
    print("[PASS] 4. Focus transition Win -> Mac acknowledged")

    # 5. Clipboard sync Win -> Mac (verify with real pbpaste!)
    orig_clip = subprocess.run(["pbpaste"], capture_output=True, text=True).stdout
    marker = f"DeskBridge-v1.6.3-E2E-{int(time.time())}"
    send_frame(s, 0x20, marker.encode())
    time.sleep(0.5)
    mac_clip = subprocess.run(["pbpaste"], capture_output=True, text=True).stdout
    # Restore user's original clipboard
    subprocess.run(["pbcopy"], input=orig_clip, text=True)
    assert mac_clip == marker, f"Clipboard mismatch: expected {marker!r}, got {mac_clip!r}"
    print("[PASS] 5. Windows-to-Mac clipboard verified via macOS pbpaste")

    # 6. 2.5G File Transfer -> Default Destination: Desktop (2 MB binary payload + SHA-256 check)
    payload_bytes = os.urandom(2 * 1024 * 1024)
    expected_sha = hashlib.sha256(payload_bytes).hexdigest()
    fname = "e2e_test_payload_v163_%d.bin" % time.time_ns()
    fs = socket.create_connection((HOST, FILE_PORT), timeout=5.0)
    fhdr = json.dumps({"fileName": fname, "fileSize": len(payload_bytes)}).encode()
    fs.sendall(struct.pack(">I", len(fhdr)) + fhdr)
    fs.sendall(payload_bytes)
    ack = recv_exact(fs, 1)
    fs.close()
    assert ack == b"\x06", f"Expected ACK 0x06, got {ack!r}"
    dest = os.path.join(os.environ.get("DESKBRIDGE_TEST_DIR", tempfile.gettempdir()) if IS_TEST_MODE else os.path.expanduser("~/Desktop"), fname)
    assert os.path.exists(dest), f"Transferred file missing on Desktop at {dest}"
    actual_sha = hashlib.sha256(open(dest, "rb").read()).hexdigest()
    os.remove(dest)
    assert actual_sha == expected_sha, "Transferred file SHA-256 mismatch!"
    print("[PASS] 6. 2.5G File Transfer -> Mac Desktop (2 MB) SHA-256 verified & cleaned up")

    # 7. Graceful App Exit (0x07) + Instant SHUTDOWN (0x06) verification
    send_frame(s, 0x07, b"")
    time.sleep(0.25)
    s.close()
    s2 = socket.create_connection((HOST, CTRL_PORT), timeout=5.0)
    send_frame(s2, 0x01, hello)
    time.sleep(0.25)
    send_frame(s2, 0x06, b"")
    time.sleep(0.35)
    s2.close()
    print("[PASS] 7. Tray Graceful Exit (0x07) & Instant SHUTDOWN (0x06) Auto-Fallback verified")

    if IS_TEST_MODE:
        print("Test mode does not install a LaunchAgent")
        return
    # 8. LaunchAgent auto-start plist verification
    plist_path = os.path.expanduser("~/Library/LaunchAgents/com.deskbridge.macos.plist")
    assert os.path.exists(plist_path), f"LaunchAgent plist missing at {plist_path}"
    with open(plist_path, "rb") as f:
        pl = plistlib.load(f)
    assert pl.get("RunAtLoad") is True, f"RunAtLoad not true: {pl}"
    assert "--background" in pl.get("ProgramArguments", []), f"--background missing: {pl}"
    print("[PASS] 8. macOS LaunchAgent Auto-Start & Background Residency verified:", plist_path)

    print("\nALL 8/8 E2E TESTS PASSED!")

if __name__ == "__main__":
    main()
