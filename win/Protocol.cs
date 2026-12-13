using System.Buffers.Binary;
using System.Text;
using System.Text.Json;

namespace DeskBridgeWin;

public enum ProtocolMsgType : byte
{
    Hello = 0x01,
    Ping = 0x02,
    Pong = 0x03,
    StateSync = 0x04,
    FocusChange = 0x05,
    Shutdown = 0x06,
    MouseMoveRel = 0x10,
    MouseButton = 0x11,
    MouseScroll = 0x12,
    KeyEvent = 0x13,
    ClipboardText = 0x20,
    ClipboardPng = 0x21,
    DdcRequest = 0x30
}

public record HelloPayload(string role, string host, string version);
public record StateSyncPayload(string mode, bool lidOpen, string focus);
public record FocusChangePayload(string focus, double entryY);
public record FileHeaderPayload(string fileName, long fileSize);

public static class ProtocolCodec
{
    public const int ControlPort = 47890;
    public const int FilePort = 47891;
    public const int DiscoveryPort = 47892;

    public static byte[] BuildFrame(ProtocolMsgType type, ReadOnlySpan<byte> payload)
    {
        var frame = new byte[5 + payload.Length];
        BinaryPrimitives.WriteUInt32BigEndian(frame.AsSpan(0, 4), (uint)payload.Length);
        frame[4] = (byte)type;
        payload.CopyTo(frame.AsSpan(5));
        return frame;
    }

    public static byte[] BuildJsonFrame<T>(ProtocolMsgType type, T obj)
    {
        var json = JsonSerializer.SerializeToUtf8Bytes(obj);
        return BuildFrame(type, json);
    }

    /// <summary>
    /// Bidirectional Win32 Virtual-Key (VK_*) &lt;-&gt; USB HID Usage Page 0x07 map.
    /// Matches macOS HIDKeyMap.swift exactly.
    /// </summary>
    public static readonly Dictionary<int, ushort> VkToHid = new()
    {
        [0x41] = 0x04, [0x42] = 0x05, [0x43] = 0x06, [0x44] = 0x07, [0x45] = 0x08,
        [0x46] = 0x09, [0x47] = 0x0A, [0x48] = 0x0B, [0x49] = 0x0C, [0x4A] = 0x0D,
        [0x4B] = 0x0E, [0x4C] = 0x0F, [0x4D] = 0x10, [0x4E] = 0x11, [0x4F] = 0x12,
        [0x50] = 0x13, [0x51] = 0x14, [0x52] = 0x15, [0x53] = 0x16, [0x54] = 0x17,
        [0x55] = 0x18, [0x56] = 0x19, [0x57] = 0x1A, [0x58] = 0x1B, [0x59] = 0x1C,
        [0x5A] = 0x1D,
        [0x31] = 0x1E, [0x32] = 0x1F, [0x33] = 0x20, [0x34] = 0x21, [0x35] = 0x22,
        [0x36] = 0x23, [0x37] = 0x24, [0x38] = 0x25, [0x39] = 0x26, [0x30] = 0x27,
        [0x0D] = 0x28, // Return
        [0x1B] = 0x29, // Escape
        [0x08] = 0x2A, // Backspace
        [0x09] = 0x2B, // Tab
        [0x20] = 0x2C, // Space
        [0xBD] = 0x2D, // Minus
        [0xBB] = 0x2E, // Equal
        [0xDB] = 0x2F, // [
        [0xDD] = 0x30, // ]
        [0xDC] = 0x31, // Backslash
        [0xBA] = 0x33, // ;
        [0xDE] = 0x34, // '
        [0xC0] = 0x35, // Grave
        [0xBC] = 0x36, // ,
        [0xBE] = 0x37, // .
        [0xBF] = 0x38, // /
        [0x14] = 0x39, // CapsLock
        [0x70] = 0x3A, [0x71] = 0x3B, [0x72] = 0x3C, [0x73] = 0x3D,
        [0x74] = 0x3E, [0x75] = 0x3F, [0x76] = 0x40, [0x77] = 0x41,
        [0x78] = 0x42, [0x79] = 0x43, [0x7A] = 0x44, [0x7B] = 0x45,
        [0x2E] = 0x4C, // Delete
        [0x27] = 0x4F, // Right
        [0x25] = 0x50, // Left
        [0x28] = 0x51, // Down
        [0x26] = 0x52, // Up
        [0xA2] = 0xE0, // LCtrl
        [0xA0] = 0xE1, // LShift
        [0xA4] = 0xE2, // LAlt
        [0x5B] = 0xE3, // LWin
        [0xA3] = 0xE4, // RCtrl
        [0xA1] = 0xE5, // RShift
        [0xA5] = 0xE6, // RAlt
        [0x5C] = 0xE7  // RWin
    };

    public static readonly Dictionary<ushort, int> HidToVk = VkToHid
        .GroupBy(kv => kv.Value)
        .ToDictionary(g => g.Key, g => g.First().Key);
}
