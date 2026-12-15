//go:build windows

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"syscall"

	"unicode/utf16"
	"unsafe"
)

var (
	user32   = syscall.NewLazyDLL("user32.dll")
	kernel32 = syscall.NewLazyDLL("kernel32.dll")
	shell32  = syscall.NewLazyDLL("shell32.dll")
	gdi32    = syscall.NewLazyDLL("gdi32.dll")
	comdlg32 = syscall.NewLazyDLL("comdlg32.dll")
	dxva2    = syscall.NewLazyDLL("dxva2.dll")
	advapi32 = syscall.NewLazyDLL("advapi32.dll")

	procGetModuleHandleW        = kernel32.NewProc("GetModuleHandleW")
	procCreateMutexW            = kernel32.NewProc("CreateMutexW")
	procGlobalAlloc             = kernel32.NewProc("GlobalAlloc")
	procGlobalLock              = kernel32.NewProc("GlobalLock")
	procGlobalUnlock            = kernel32.NewProc("GlobalUnlock")
	procRegisterClassExW        = user32.NewProc("RegisterClassExW")
	procCreateWindowExW         = user32.NewProc("CreateWindowExW")
	procDestroyWindow           = user32.NewProc("DestroyWindow")
	procFindWindowW             = user32.NewProc("FindWindowW")
	procDefWindowProcW          = user32.NewProc("DefWindowProcW")
	procShowWindow              = user32.NewProc("ShowWindow")
	procUpdateWindow            = user32.NewProc("UpdateWindow")
	procGetMessageW             = user32.NewProc("GetMessageW")
	procTranslateMessage        = user32.NewProc("TranslateMessage")
	procDispatchMessageW        = user32.NewProc("DispatchMessageW")
	procPostQuitMessage         = user32.NewProc("PostQuitMessage")
	procPostMessageW            = user32.NewProc("PostMessageW")
	procSendMessageW            = user32.NewProc("SendMessageW")
	procSetWindowTextW          = user32.NewProc("SetWindowTextW")
	procGetWindowTextW          = user32.NewProc("GetWindowTextW")
	procLoadIconW               = user32.NewProc("LoadIconW")
	procLoadCursorW             = user32.NewProc("LoadCursorW")
	procSetWindowsHookExW       = user32.NewProc("SetWindowsHookExW")
	procUnhookWindowsHookEx     = user32.NewProc("UnhookWindowsHookEx")
	procCallNextHookEx          = user32.NewProc("CallNextHookEx")
	procSendInput               = user32.NewProc("SendInput")
	procSetCursorPos            = user32.NewProc("SetCursorPos")
	procGetCursorPos            = user32.NewProc("GetCursorPos")
	procGetSystemMetrics        = user32.NewProc("GetSystemMetrics")
	procGetAsyncKeyState        = user32.NewProc("GetAsyncKeyState")
	procAddClipboardListener    = user32.NewProc("AddClipboardFormatListener")
	procRemoveClipboardListener = user32.NewProc("RemoveClipboardFormatListener")
	procOpenClipboard           = user32.NewProc("OpenClipboard")
	procCloseClipboard          = user32.NewProc("CloseClipboard")
	procEmptyClipboard          = user32.NewProc("EmptyClipboard")
	procGetClipboardData        = user32.NewProc("GetClipboardData")
	procSetClipboardData        = user32.NewProc("SetClipboardData")
	procCreatePopupMenu         = user32.NewProc("CreatePopupMenu")
	procAppendMenuW             = user32.NewProc("AppendMenuW")
	procTrackPopupMenu          = user32.NewProc("TrackPopupMenu")
	procDestroyMenu             = user32.NewProc("DestroyMenu")
	procSetForegroundWindow     = user32.NewProc("SetForegroundWindow")
	procMessageBoxW             = user32.NewProc("MessageBoxW")
	procEnumDisplayMonitors     = user32.NewProc("EnumDisplayMonitors")
	procMonitorFromPoint        = user32.NewProc("MonitorFromPoint")
	procCreateSolidBrush        = gdi32.NewProc("CreateSolidBrush")
	procCreateFontW             = gdi32.NewProc("CreateFontW")
	procSetTextColor            = gdi32.NewProc("SetTextColor")
	procSetBkMode               = gdi32.NewProc("SetBkMode")
	procSetBkColor              = gdi32.NewProc("SetBkColor")
	procShellNotifyIconW        = shell32.NewProc("Shell_NotifyIconW")
	procDragAcceptFiles         = shell32.NewProc("DragAcceptFiles")
	procDragQueryFileW          = shell32.NewProc("DragQueryFileW")
	procDragFinish              = shell32.NewProc("DragFinish")
	procSHGetSpecialFolderPathW = shell32.NewProc("SHGetSpecialFolderPathW")
	procGetOpenFileNameW        = comdlg32.NewProc("GetOpenFileNameW")
	procGetNumPhysMonitors      = dxva2.NewProc("GetNumberOfPhysicalMonitorsFromHMONITOR")
	procGetPhysMonitors         = dxva2.NewProc("GetPhysicalMonitorsFromHMONITOR")
	procGetVCPFeature           = dxva2.NewProc("GetVCPFeatureAndVCPFeatureReply")
	procSetVCPFeature           = dxva2.NewProc("SetVCPFeature")
	procDestroyPhysMonitors     = dxva2.NewProc("DestroyPhysicalMonitors")

	procRegOpenKeyExW    = advapi32.NewProc("RegOpenKeyExW")
	procRegCreateKeyExW  = advapi32.NewProc("RegCreateKeyExW")
	procRegQueryValueExW = advapi32.NewProc("RegQueryValueExW")
	procRegSetValueExW   = advapi32.NewProc("RegSetValueExW")
	procRegDeleteValueW  = advapi32.NewProc("RegDeleteValueW")
	procRegCloseKey      = advapi32.NewProc("RegCloseKey")
)

const (
	WH_KEYBOARD_LL = 13
	WH_MOUSE_LL    = 14

	WM_NULL            = 0x0000
	WM_DESTROY         = 0x0002
	WM_CLOSE           = 0x0010
	WM_QUERYENDSESSION = 0x0011
	WM_ENDSESSION      = 0x0016
	WM_COMMAND         = 0x0111
	WM_CTLCOLORSTATIC  = 0x0138
	WM_CTLCOLOREDIT    = 0x0133
	WM_CTLCOLORLISTBOX = 0x0134
	WM_KEYDOWN         = 0x0100
	WM_KEYUP           = 0x0101
	WM_SYSKEYDOWN      = 0x0104
	WM_SYSKEYUP        = 0x0105
	WM_MOUSEMOVE       = 0x0200
	WM_LBUTTONDOWN     = 0x0201
	WM_LBUTTONUP       = 0x0202
	WM_LBUTTONDBLCLK   = 0x0203
	WM_RBUTTONDOWN     = 0x0204
	WM_RBUTTONUP       = 0x0205
	WM_MBUTTONDOWN     = 0x0207
	WM_MBUTTONUP       = 0x0208
	WM_MOUSEWHEEL      = 0x020A
	WM_MOUSEHWHEEL     = 0x020E
	WM_DROPFILES       = 0x0233
	WM_CLIPBOARDUPDATE = 0x031D
	WM_APP_TRAY        = 0x8001
	WM_APP_UI          = 0x8002
	WM_APP_SHOW        = 0x8003

	WS_OVERLAPPEDWINDOW = 0x00CF0000
	WS_VISIBLE          = 0x10000000
	WS_CHILD            = 0x40000000
	WS_BORDER           = 0x00800000
	WS_VSCROLL          = 0x00200000
	WS_EX_ACCEPTFILES   = 0x00000010
	SW_HIDE             = 0
	SW_SHOW             = 5
	SW_RESTORE          = 9

	BS_PUSHBUTTON   = 0x00000000
	BS_AUTOCHECKBOX = 0x00000003
	BM_GETCHECK     = 0x00F0
	BM_SETCHECK     = 0x00F1
	BST_UNCHECKED   = 0
	BST_CHECKED     = 1

	ES_AUTOHSCROLL  = 0x0080
	LB_INSERTSTRING = 0x0181
	LB_DELETESTRING = 0x0182
	LB_GETCOUNT     = 0x018B
	WM_SETFONT      = 0x0030
	TRANSPARENT     = 1

	MF_UNCHECKED    = 0x0000
	MF_CHECKED      = 0x0008
	MF_SEPARATOR    = 0x0800
	TPM_RIGHTBUTTON = 0x0002
	TPM_RETURNCMD   = 0x0100

	MB_OK              = 0x00000000
	MB_ICONINFORMATION = 0x00000040
	MB_SETFOREGROUND   = 0x00010000

	CF_UNICODETEXT = 13
	GMEM_MOVEABLE  = 0x0002

	INPUT_MOUSE    = 0
	INPUT_KEYBOARD = 1

	MOUSEEVENTF_MOVE       = 0x0001
	MOUSEEVENTF_LEFTDOWN   = 0x0002
	MOUSEEVENTF_LEFTUP     = 0x0004
	MOUSEEVENTF_RIGHTDOWN  = 0x0008
	MOUSEEVENTF_RIGHTUP    = 0x0010
	MOUSEEVENTF_MIDDLEDOWN = 0x0020
	MOUSEEVENTF_MIDDLEUP   = 0x0040
	MOUSEEVENTF_WHEEL      = 0x0800
	MOUSEEVENTF_HWHEEL     = 0x1000
	KEYEVENTF_KEYUP        = 0x0002

	LLMHF_INJECTED = 0x00000001
	LLKHF_INJECTED = 0x00000010

	NIM_ADD     = 0x00000000
	NIM_MODIFY  = 0x00000001
	NIM_DELETE  = 0x00000002
	NIF_MESSAGE = 0x00000001
	NIF_ICON    = 0x00000002
	NIF_TIP     = 0x00000004

	HKEY_CURRENT_USER      = 0x80000001
	KEY_READ               = 0x20019
	KEY_WRITE              = 0x20006
	REG_SZ                 = 1
	CSIDL_DESKTOPDIRECTORY = 0x0010
	ERROR_ALREADY_EXISTS   = syscall.Errno(183)
)

func init() {
	resolveDesktopDirFn = getWindowsDesktopDir
}

type POINT struct {
	X, Y int32
}

type MSG struct {
	Hwnd    uintptr
	Message uint32
	WParam  uintptr
	LParam  uintptr
	Time    uint32
	Pt      POINT
}

type WNDCLASSEXW struct {
	CbSize        uint32
	Style         uint32
	LpfnWndProc   uintptr
	CbClsExtra    int32
	CbWndExtra    int32
	HInstance     uintptr
	HIcon         uintptr
	HCursor       uintptr
	HbrBackground uintptr
	LpszMenuName  *uint16
	LpszClassName *uint16
	HIconSm       uintptr
}

type MSLLHOOKSTRUCT struct {
	Pt          POINT
	MouseData   uint32
	Flags       uint32
	Time        uint32
	DwExtraInfo uintptr
}

type KBDLLHOOKSTRUCT struct {
	VkCode      uint32
	ScanCode    uint32
	Flags       uint32
	Time        uint32
	DwExtraInfo uintptr
}

type MOUSEINPUT struct {
	Dx          int32
	Dy          int32
	MouseData   uint32
	DwFlags     uint32
	Time        uint32
	DwExtraInfo uintptr
}

type KEYBDINPUT struct {
	WVk         uint16
	WScan       uint16
	DwFlags     uint32
	Time        uint32
	DwExtraInfo uintptr
	_pad        [8]byte
}

type INPUT_MOUSE_WRAP struct {
	Type uint32
	_pad uint32
	Mi   MOUSEINPUT
}

type INPUT_KEYBD_WRAP struct {
	Type uint32
	_pad uint32
	Ki   KEYBDINPUT
}

type NOTIFYICONDATAW struct {
	CbSize           uint32
	Hwnd             uintptr
	UID              uint32
	UFlags           uint32
	UCallbackMessage uint32
	HIcon            uintptr
	SzTip            [128]uint16
}

type OPENFILENAMEW struct {
	LStructSize       uint32
	HwndOwner         uintptr
	HInstance         uintptr
	LpstrFilter       *uint16
	LpstrCustomFilter *uint16
	NMaxCustFilter    uint32
	NFilterIndex      uint32
	LpstrFile         *uint16
	NMaxFile          uint32
	LpstrFileTitle    *uint16
	NMaxFileTitle     uint32
	LpstrInitialDir   *uint16
	LpstrTitle        *uint16
	Flags             uint32
	NFileOffset       uint16
	NFileExtension    uint16
	LpstrDefExt       *uint16
	LCustData         uintptr
	LpfnHook          uintptr
	LpTemplateName    *uint16
	PvReserved        uintptr
	DwReserved        uint32
	FlagsEx           uint32
}

type PHYSICAL_MONITOR struct {
	HPhysicalMonitor uintptr
	Description      [128]uint16
}

func u16(s string) *uint16 {
	p, _ := syscall.UTF16PtrFromString(s)
	return p
}

func rgb(r, g, b byte) uintptr {
	return uintptr(r) | uintptr(g)<<8 | uintptr(b)<<16
}

// Single-Instance Mutex & Prompt (#2)
func acquireSingleInstanceMutex() (uintptr, bool) {
	h, _, err := procCreateMutexW.Call(0, 1, uintptr(unsafe.Pointer(u16(`Local\DeskBridgeWin_SingleInstance_Mutex`))))
	if err == ERROR_ALREADY_EXISTS {
		return h, true
	}
	return h, false
}

func showAlreadyRunningPromptAndActivate() {
	procMessageBoxW.Call(
		0,
		uintptr(unsafe.Pointer(u16("DeskBridge Win 已在后台运行中！\n\n可在屏幕右下角系统托盘查看或右键彻底退出；\n点击「确定」将为您唤出主控台窗口。"))),
		uintptr(unsafe.Pointer(u16("DeskBridge Win 已在运行"))),
		MB_OK|MB_ICONINFORMATION|MB_SETFOREGROUND,
	)
	existing, _, _ := procFindWindowW.Call(uintptr(unsafe.Pointer(u16("DeskBridgeWinClass"))), 0)
	if existing != 0 {
		procPostMessageW.Call(existing, WM_APP_SHOW, 0, 0)
		procSetForegroundWindow.Call(existing)
	}
}

// Native Registry Auto-Start for Standalone Single-File EXE (#1)
const runRegSubKey = `Software\Microsoft\Windows\CurrentVersion\Run`
const runRegValueName = "DeskBridgeWin"

func isAutoStartRegistered() bool {
	var hKey uintptr
	r, _, _ := procRegOpenKeyExW.Call(
		HKEY_CURRENT_USER,
		uintptr(unsafe.Pointer(u16(runRegSubKey))),
		0,
		KEY_READ,
		uintptr(unsafe.Pointer(&hKey)),
	)
	if r != 0 {
		return false
	}
	defer procRegCloseKey.Call(hKey)

	var dataType uint32
	var dataLen uint32
	r, _, _ = procRegQueryValueExW.Call(
		hKey,
		uintptr(unsafe.Pointer(u16(runRegValueName))),
		0,
		uintptr(unsafe.Pointer(&dataType)),
		0,
		uintptr(unsafe.Pointer(&dataLen)),
	)
	return r == 0 && dataLen > 2
}

func setAutoStartRegistered(enable bool) (string, error) {
	var hKey uintptr
	var disp uint32
	r, _, _ := procRegCreateKeyExW.Call(
		HKEY_CURRENT_USER,
		uintptr(unsafe.Pointer(u16(runRegSubKey))),
		0,
		0,
		0,
		KEY_WRITE,
		0,
		uintptr(unsafe.Pointer(&hKey)),
		uintptr(unsafe.Pointer(&disp)),
	)
	if r != 0 {
		return "", fmt.Errorf("打开注册表失败 (%d)", r)
	}
	defer procRegCloseKey.Call(hKey)

	if !enable {
		procRegDeleteValueW.Call(hKey, uintptr(unsafe.Pointer(u16(runRegValueName))))
		return "", nil
	}

	exePath, err := os.Executable()
	if err != nil || exePath == "" {
		return "", fmt.Errorf("获取程序路径失败")
	}
	exePath, _ = filepath.Abs(exePath)
	cmdVal := fmt.Sprintf(`"%s" --minimized`, exePath)
	utf16Bytes := syscall.StringToUTF16(cmdVal)

	r, _, _ = procRegSetValueExW.Call(
		hKey,
		uintptr(unsafe.Pointer(u16(runRegValueName))),
		0,
		REG_SZ,
		uintptr(unsafe.Pointer(&utf16Bytes[0])),
		uintptr(len(utf16Bytes)*2),
	)
	if r != 0 {
		return "", fmt.Errorf("写入注册表失败 (%d)", r)
	}
	return exePath, nil
}

// True Windows Desktop folder (#7)
func getWindowsDesktopDir() string {
	buf := make([]uint16, 520)
	r, _, _ := procSHGetSpecialFolderPathW.Call(0, uintptr(unsafe.Pointer(&buf[0])), CSIDL_DESKTOPDIRECTORY, 0)
	if r != 0 {
		if p := syscall.UTF16ToString(buf); p != "" {
			return p
		}
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Desktop")
}

func screenSize() (int32, int32) {
	w, _, _ := procGetSystemMetrics.Call(0)
	h, _, _ := procGetSystemMetrics.Call(1)
	if w == 0 {
		w = 1920
	}
	if h == 0 {
		h = 1080
	}
	return int32(w), int32(h)
}

const bridgeMouseTag = 0x44425247

func injectMouseMove(dx, dy int32) {
	in := INPUT_MOUSE_WRAP{
		Type: INPUT_MOUSE,
		Mi:   MOUSEINPUT{DwExtraInfo: bridgeMouseTag, Dx: dx, Dy: dy, DwFlags: MOUSEEVENTF_MOVE},
	}
	procSendInput.Call(1, uintptr(unsafe.Pointer(&in)), unsafe.Sizeof(in))
}

func injectMouseButton(btn byte, isDown bool) {
	var flag uint32
	switch btn {
	case 1:
		if isDown {
			flag = MOUSEEVENTF_RIGHTDOWN
		} else {
			flag = MOUSEEVENTF_RIGHTUP
		}
	case 2:
		if isDown {
			flag = MOUSEEVENTF_MIDDLEDOWN
		} else {
			flag = MOUSEEVENTF_MIDDLEUP
		}
	default:
		if isDown {
			flag = MOUSEEVENTF_LEFTDOWN
		} else {
			flag = MOUSEEVENTF_LEFTUP
		}
	}
	in := INPUT_MOUSE_WRAP{
		Type: INPUT_MOUSE,
		Mi:   MOUSEINPUT{DwExtraInfo: bridgeMouseTag, DwFlags: flag},
	}
	procSendInput.Call(1, uintptr(unsafe.Pointer(&in)), unsafe.Sizeof(in))
}

func injectMouseScroll(dx, dy int32) {
	if dy != 0 {
		in := INPUT_MOUSE_WRAP{
			Type: INPUT_MOUSE,
			Mi:   MOUSEINPUT{DwExtraInfo: bridgeMouseTag, DwFlags: MOUSEEVENTF_WHEEL, MouseData: uint32(dy * 40)},
		}
		procSendInput.Call(1, uintptr(unsafe.Pointer(&in)), unsafe.Sizeof(in))
	}
	if dx != 0 {
		in := INPUT_MOUSE_WRAP{
			Type: INPUT_MOUSE,
			Mi:   MOUSEINPUT{DwExtraInfo: bridgeMouseTag, DwFlags: MOUSEEVENTF_HWHEEL, MouseData: uint32(dx * 40)},
		}
		procSendInput.Call(1, uintptr(unsafe.Pointer(&in)), unsafe.Sizeof(in))
	}
}

func injectKeyEvent(hid uint16, isDown bool) {
	vk, ok := hidToVK[hid]
	if !ok {
		return
	}
	var flags uint32
	if hid == 0xe4 || hid == 0xe6 || hid == 0xe3 || hid == 0xe7 || (hid >= 0x4a && hid <= 0x52) {
		flags |= 1
	}
	if !isDown {
		flags |= KEYEVENTF_KEYUP
	}
	in := INPUT_KEYBD_WRAP{
		Type: INPUT_KEYBOARD,
		Ki:   KEYBDINPUT{WVk: vk, DwFlags: flags},
	}
	procSendInput.Call(1, uintptr(unsafe.Pointer(&in)), unsafe.Sizeof(in))
}

func getClipboardText(hwnd uintptr) string {
	r, _, _ := procOpenClipboard.Call(hwnd)
	if r == 0 {
		return ""
	}
	defer procCloseClipboard.Call()
	h, _, _ := procGetClipboardData.Call(CF_UNICODETEXT)
	if h == 0 {
		return ""
	}
	ptr, _, _ := procGlobalLock.Call(h)
	if ptr == 0 {
		return ""
	}
	defer procGlobalUnlock.Call(h)
	var chars []uint16
	for i := uintptr(0); i < 524288; i++ {
		ch := *(*uint16)(unsafe.Pointer(ptr + i*2))
		if ch == 0 {
			break
		}
		chars = append(chars, ch)
	}
	return string(utf16.Decode(chars))
}

func setClipboardText(hwnd uintptr, text string) {
	r, _, _ := procOpenClipboard.Call(hwnd)
	if r == 0 {
		return
	}
	defer procCloseClipboard.Call()
	procEmptyClipboard.Call()
	u := utf16.Encode([]rune(text))
	u = append(u, 0)
	hMem, _, _ := procGlobalAlloc.Call(GMEM_MOVEABLE, uintptr(len(u)*2))
	if hMem == 0 {
		return
	}
	ptr, _, _ := procGlobalLock.Call(hMem)
	if ptr != 0 {
		dst := unsafe.Slice((*uint16)(unsafe.Pointer(ptr)), len(u))
		copy(dst, u)
		procGlobalUnlock.Call(hMem)
		procSetClipboardData.Call(CF_UNICODETEXT, hMem)
	}
}

var ddcMu sync.Mutex

// Re-enumerate after every hot-plug. DeskBridge controls the shared primary
// display only, never broadcast writes to unrelated secondary monitors.
func primaryVCP(target byte) int {
	hm, _, _ := procMonitorFromPoint.Call(0, 1)
	if hm == 0 {
		return -1
	}
	var count uint32
	r, _, _ := procGetNumPhysMonitors.Call(hm, uintptr(unsafe.Pointer(&count)))
	if r == 0 || count == 0 || count > 64 {
		return -1
	}
	mons := make([]PHYSICAL_MONITOR, count)
	r, _, _ = procGetPhysMonitors.Call(hm, uintptr(count), uintptr(unsafe.Pointer(&mons[0])))
	if r == 0 {
		return -1
	}
	defer procDestroyPhysMonitors.Call(uintptr(count), uintptr(unsafe.Pointer(&mons[0])))
	for _, m := range mons {
		if target != 0 {
			ok, _, _ := procSetVCPFeature.Call(m.HPhysicalMonitor, 0x60, uintptr(target))
			if ok != 0 {
				return int(target)
			}
		} else {
			var kind, value, maxValue uint32
			ok, _, _ := procGetVCPFeature.Call(m.HPhysicalMonitor, 0x60, uintptr(unsafe.Pointer(&kind)), uintptr(unsafe.Pointer(&value)), uintptr(unsafe.Pointer(&maxValue)))
			if ok != 0 && value > 0 && value <= 255 {
				return int(value)
			}
		}
	}
	return -1
}

func pickFileDialog(owner uintptr) string {
	buf := make([]uint16, 1024)
	desktop := getWindowsDesktopDir()
	ofn := OPENFILENAMEW{
		LStructSize:     uint32(unsafe.Sizeof(OPENFILENAMEW{})),
		HwndOwner:       owner,
		LpstrFile:       &buf[0],
		NMaxFile:        uint32(len(buf)),
		LpstrInitialDir: u16(desktop),
		LpstrTitle:      u16("选择要通过 2.5G 局域网发送给 MacBook 桌面的文件"),
		Flags:           0x00081000, // OFN_EXPLORER | OFN_FILEMUSTEXIST
	}
	r, _, _ := procGetOpenFileNameW.Call(uintptr(unsafe.Pointer(&ofn)))
	if r == 0 {
		return ""
	}
	return syscall.UTF16ToString(buf)
}
