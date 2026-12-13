using System.Runtime.InteropServices;

namespace DeskBridgeWin;

/// <summary>
/// Captures Windows physical peripherals (Mchose 2.4G mouse + wired keyboard) via WH_MOUSE_LL / WH_KEYBOARD_LL
/// and injects remote Mac Bluetooth mouse / keyboard events via SendInput.
/// </summary>
public sealed class KvmHookEngine : IDisposable
{
    private IntPtr _mouseHook = IntPtr.Zero;
    private IntPtr _keyboardHook = IntPtr.Zero;
    private readonly Win32Native.LowLevelProc _mouseProc;
    private readonly Win32Native.LowLevelProc _keyboardProc;

    private volatile bool _forwardToMac;
    private volatile bool _allowLeftEdgeCrossing;
    private int _anchorX;
    private int _anchorY;

    public event Action<double>? CrossedToMac;
    public event Action<int, int>? ForwardMouseMove;
    public event Action<byte, bool>? ForwardMouseButton;
    public event Action<int, int>? ForwardMouseScroll;
    public event Action<ushort, bool, byte>? ForwardKeyEvent;

    public KvmHookEngine()
    {
        _mouseProc = MouseHookCallback;
        _keyboardProc = KeyboardHookCallback;
    }

    public void Start()
    {
        var mod = Win32Native.GetModuleHandle(null);
        _mouseHook = Win32Native.SetWindowsHookEx(Win32Native.WH_MOUSE_LL, _mouseProc, mod, 0);
        _keyboardHook = Win32Native.SetWindowsHookEx(Win32Native.WH_KEYBOARD_LL, _keyboardProc, mod, 0);
    }

    public void UpdateRouting(bool forwardToMac, bool allowLeftEdgeCrossing)
    {
        _allowLeftEdgeCrossing = allowLeftEdgeCrossing;
        if (forwardToMac && !_forwardToMac)
        {
            // Park Windows cursor at center so relative deltas from Mchose 2.4G mouse never hit screen borders
            var bounds = Screen.PrimaryScreen?.Bounds ?? new Rectangle(0, 0, 1920, 1080);
            _anchorX = bounds.Left + bounds.Width / 2;
            _anchorY = bounds.Top + bounds.Height / 2;
            Win32Native.SetCursorPos(_anchorX, _anchorY);
        }
        _forwardToMac = forwardToMac;
    }

    public void WarpCursorToLeftEdge(double normalizedY)
    {
        var bounds = Screen.PrimaryScreen?.Bounds ?? new Rectangle(0, 0, 1920, 1080);
        int y = bounds.Top + (int)(Math.Clamp(normalizedY, 0.0, 1.0) * bounds.Height);
        Win32Native.SetCursorPos(bounds.Left + 8, y);
    }

    private IntPtr MouseHookCallback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            var info = Marshal.PtrToStructure<Win32Native.MSLLHOOKSTRUCT>(lParam);
            // Ignore our own injected SendInput events
            if ((info.flags & Win32Native.LLMHF_INJECTED) != 0)
                return Win32Native.CallNextHookEx(_mouseHook, nCode, wParam, lParam);

            int msg = wParam.ToInt32();

            if (_forwardToMac)
            {
                switch (msg)
                {
                    case Win32Native.WM_MOUSEMOVE:
                        int dx = info.pt.x - _anchorX;
                        int dy = info.pt.y - _anchorY;
                        if (dx != 0 || dy != 0)
                        {
                            ForwardMouseMove?.Invoke(dx, dy);
                            Win32Native.SetCursorPos(_anchorX, _anchorY);
                        }
                        return (IntPtr)1;
                    case Win32Native.WM_LBUTTONDOWN:
                        ForwardMouseButton?.Invoke(0, true);
                        return (IntPtr)1;
                    case Win32Native.WM_LBUTTONUP:
                        ForwardMouseButton?.Invoke(0, false);
                        return (IntPtr)1;
                    case Win32Native.WM_RBUTTONDOWN:
                        ForwardMouseButton?.Invoke(1, true);
                        return (IntPtr)1;
                    case Win32Native.WM_RBUTTONUP:
                        ForwardMouseButton?.Invoke(1, false);
                        return (IntPtr)1;
                    case Win32Native.WM_MBUTTONDOWN:
                        ForwardMouseButton?.Invoke(2, true);
                        return (IntPtr)1;
                    case Win32Native.WM_MBUTTONUP:
                        ForwardMouseButton?.Invoke(2, false);
                        return (IntPtr)1;
                    case Win32Native.WM_MOUSEWHEEL:
                        short deltaY = (short)((info.mouseData >> 16) & 0xFFFF);
                        ForwardMouseScroll?.Invoke(0, deltaY / 40);
                        return (IntPtr)1;
                    case Win32Native.WM_MOUSEHWHEEL:
                        short deltaX = (short)((info.mouseData >> 16) & 0xFFFF);
                        ForwardMouseScroll?.Invoke(deltaX / 40, 0);
                        return (IntPtr)1;
                }
            }
            else if (_allowLeftEdgeCrossing && msg == Win32Native.WM_MOUSEMOVE)
            {
                var bounds = Screen.PrimaryScreen?.Bounds ?? new Rectangle(0, 0, 1920, 1080);
                if (info.pt.x <= bounds.Left + 1)
                {
                    double normY = (double)(info.pt.y - bounds.Top) / Math.Max(1, bounds.Height);
                    CrossedToMac?.Invoke(Math.Clamp(normY, 0.0, 1.0));
                    return (IntPtr)1;
                }
            }
        }
        return Win32Native.CallNextHookEx(_mouseHook, nCode, wParam, lParam);
    }

    private IntPtr KeyboardHookCallback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0 && _forwardToMac)
        {
            var info = Marshal.PtrToStructure<Win32Native.KBDLLHOOKSTRUCT>(lParam);
            if ((info.flags & Win32Native.LLKHF_INJECTED) == 0)
            {
                int msg = wParam.ToInt32();
                bool isDown = msg == Win32Native.WM_KEYDOWN || msg == Win32Native.WM_SYSKEYDOWN;
                bool isUp = msg == Win32Native.WM_KEYUP || msg == Win32Native.WM_SYSKEYUP;

                if ((isDown || isUp) && ProtocolCodec.VkToHid.TryGetValue((int)info.vkCode, out ushort hid))
                {
                    byte mods = CaptureModifiers();
                    ForwardKeyEvent?.Invoke(hid, isDown, mods);
                    return (IntPtr)1;
                }
            }
        }
        return Win32Native.CallNextHookEx(_keyboardHook, nCode, wParam, lParam);
    }

    private static byte CaptureModifiers()
    {
        byte m = 0;
        if ((Win32Native.GetAsyncKeyState(0x11) & 0x8000) != 0) m |= 0x01; // Ctrl
        if ((Win32Native.GetAsyncKeyState(0x10) & 0x8000) != 0) m |= 0x02; // Shift
        if ((Win32Native.GetAsyncKeyState(0x12) & 0x8000) != 0) m |= 0x04; // Alt
        if ((Win32Native.GetAsyncKeyState(0x5B) & 0x8000) != 0 || (Win32Native.GetAsyncKeyState(0x5C) & 0x8000) != 0) m |= 0x08; // Win/Cmd
        return m;
    }

    // MARK: - Inject Mac Input into Windows

    public void InjectMouseMove(int dx, int dy)
    {
        if (_allowLeftEdgeCrossing && Win32Native.GetCursorPos(out var pt))
        {
            var bounds = Screen.PrimaryScreen?.Bounds ?? new Rectangle(0, 0, 1920, 1080);
            if (pt.x + dx <= bounds.Left + 1)
            {
                double normY = (double)(pt.y - bounds.Top) / Math.Max(1, bounds.Height);
                CrossedToMac?.Invoke(Math.Clamp(normY, 0.0, 1.0));
                return;
            }
        }

        var input = new Win32Native.INPUT[1];
        input[0].type = Win32Native.INPUT_MOUSE;
        input[0].U.mi.dx = dx;
        input[0].U.mi.dy = dy;
        input[0].U.mi.dwFlags = Win32Native.MOUSEEVENTF_MOVE;
        Win32Native.SendInput(1, input, Marshal.SizeOf<Win32Native.INPUT>());
    }

    public void InjectMouseButton(byte button, bool isDown)
    {
        uint flag = button switch
        {
            1 => isDown ? Win32Native.MOUSEEVENTF_RIGHTDOWN : Win32Native.MOUSEEVENTF_RIGHTUP,
            2 => isDown ? Win32Native.MOUSEEVENTF_MIDDLEDOWN : Win32Native.MOUSEEVENTF_MIDDLEUP,
            _ => isDown ? Win32Native.MOUSEEVENTF_LEFTDOWN : Win32Native.MOUSEEVENTF_LEFTUP
        };
        var input = new Win32Native.INPUT[1];
        input[0].type = Win32Native.INPUT_MOUSE;
        input[0].U.mi.dwFlags = flag;
        Win32Native.SendInput(1, input, Marshal.SizeOf<Win32Native.INPUT>());
    }

    public void InjectMouseScroll(int dx, int dy)
    {
        if (dy != 0)
        {
            var input = new Win32Native.INPUT[1];
            input[0].type = Win32Native.INPUT_MOUSE;
            input[0].U.mi.dwFlags = Win32Native.MOUSEEVENTF_WHEEL;
            input[0].U.mi.mouseData = unchecked((uint)(dy * 40));
            Win32Native.SendInput(1, input, Marshal.SizeOf<Win32Native.INPUT>());
        }
        if (dx != 0)
        {
            var input = new Win32Native.INPUT[1];
            input[0].type = Win32Native.INPUT_MOUSE;
            input[0].U.mi.dwFlags = Win32Native.MOUSEEVENTF_HWHEEL;
            input[0].U.mi.mouseData = unchecked((uint)(dx * 40));
            Win32Native.SendInput(1, input, Marshal.SizeOf<Win32Native.INPUT>());
        }
    }

    public void InjectKeyEvent(ushort hidUsage, bool isDown)
    {
        if (!ProtocolCodec.HidToVk.TryGetValue(hidUsage, out int vk)) return;
        var input = new Win32Native.INPUT[1];
        input[0].type = Win32Native.INPUT_KEYBOARD;
        input[0].U.ki.wVk = (ushort)vk;
        input[0].U.ki.dwFlags = isDown ? 0 : Win32Native.KEYEVENTF_KEYUP;
        Win32Native.SendInput(1, input, Marshal.SizeOf<Win32Native.INPUT>());
    }

    public void Dispose()
    {
        if (_mouseHook != IntPtr.Zero)
        {
            Win32Native.UnhookWindowsHookEx(_mouseHook);
            _mouseHook = IntPtr.Zero;
        }
        if (_keyboardHook != IntPtr.Zero)
        {
            Win32Native.UnhookWindowsHookEx(_keyboardHook);
            _keyboardHook = IntPtr.Zero;
        }
    }
}
