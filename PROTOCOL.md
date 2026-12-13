# DeskBridge Protocol v1 (2.5G LAN)

All communication between the macOS host (`DeskBridge`) and Windows companion (`DeskBridgeWin`) runs over the 2.5G wired LAN.

## Ports
- **UDP `47892`**: LAN auto-discovery beacons (`DESKBRIDGE_DISCOVER_V1` / `DESKBRIDGE_HELLO_V1`).
- **TCP `47890`**: Low-latency control, heartbeat, KVM input (mouse/keyboard), and clipboard sync (`TCP_NODELAY` enabled).
- **TCP `47891`**: High-throughput raw file transfer stream (4 MB chunked streaming).

## Control Frame Format (TCP `47890`)
Every message is length-prefixed in big-endian:
```
[4 bytes: uint32 payload_length][1 byte: uint8 msg_type][N bytes: payload]
```

### Message Types
| Code | Name | Direction | Payload |
| :--- | :--- | :--- | :--- |
| `0x01` | `HELLO` | Both | UTF-8 JSON `{ "role": "mac"\|"win", "host": "...", "version": "1.6.0" }` |
| `0x02` | `PING` | Both | 8-byte int64 timestamp (ms) |
| `0x03` | `PONG` | Both | Echoed 8-byte int64 timestamp (ms) |
| `0x04` | `STATE_SYNC` | Mac → Win | UTF-8 JSON `{ "mode": "win"\|"mac", "lidOpen": bool, "focus": "win"\|"mac", "kvmEnabled": bool, "displayStatus": string }` |
| `0x05` | `FOCUS_CHANGE` | Both | UTF-8 JSON `{ "focus": "win"\|"mac", "entryY": 0.0..1.0 }` |
| `0x06` | `SHUTDOWN` | Win → Mac | Empty or JSON `{ "reason": "shutdown"\|"reboot"\|"sleep" }` — triggers immediate Mac HDMI auto-fallback |
| `0x07` | `APP_EXIT` | Win → Mac | Manual tray shutdown, release input without automatic display takeover |
| `0x08` | `SWITCH_MODE_REQ` | Win → Mac | UTF-8 `win` or `mac` |
| `0x10` | `MOUSE_MOVE_REL` | Both | 8 bytes: `int32 dx`, `int32 dy` (big-endian) |
| `0x11` | `MOUSE_BUTTON` | Both | 2 bytes: `uint8 button` (0=left, 1=right, 2=middle), `uint8 isDown` (0/1) |
| `0x12` | `MOUSE_SCROLL` | Both | 8 bytes: `int32 dx`, `int32 dy` (big-endian) |
| `0x13` | `KEY_EVENT` | Both | 4 bytes: `uint16 hidUsage` (USB HID Usage Page 0x07), `uint8 isDown` (0/1), `uint8 modifiers` |
| `0x20` | `CLIPBOARD_TEXT` | Both | UTF-8 string bytes |
| `0x21` | `CLIPBOARD_PNG` | Both | Raw PNG image bytes |
| `0x30` | `DDC_REQUEST` | Mac → Win | VCP 0x60, input value (1 byte each), then uint64 big-endian request ID for peers ≥ 1.5.0. Legacy requests use only the first two bytes. |
| `0x31` | `DDC_REPORT` | Win → Mac | JSON with requestID, written, success, beforeVCP, afterVCP, appliedVCP (target), message. An unreadable VCP is -1. |

A successful report requires a matching readback. For HDMI values ≥ 17, Windows samples again after 1.1 seconds to detect fallback. The Mac separately verifies the active, non-mirrored desktop and its position. A written but unreadable input is marked unconfirmed. The coordinator discards stale reports. The Windows client only accepts shared input when Windows owns focus, KVM is enabled and the peer is connected. The Mac applies the same rules for Mac focus. Control and mouse messages share FIFO ordering.

## File Transfer Protocol (TCP `47891`)
1. Sender connects to receiver's TCP `47891`.
2. Sender writes `[4 bytes uint32 header_len][UTF-8 JSON header]`:
   ```json
   { "fileName": "example.zip", "fileSize": 123456789 }
   ```
3. Sender streams exact `fileSize` raw bytes.
4. Receiver saves to `~/Desktop/<fileName>` (Mac) or `<Windows Desktop>\<fileName>` (Win) and responds with 1 byte `0x06` (ACK).
