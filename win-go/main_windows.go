//go:build windows

package main

import (
	"fmt"
	"hash/fnv"
	"os"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
	"unsafe"
)

const (
	idWin          = 1004
	idMac          = 1005
	idBtnSendFile  = 1001
	idBtnApplyIP   = 1002
	idChkAutoStart = 1003
	idTrayOpen     = 2001
	idTrayAutoRun  = 2002
	idTrayRelease  = 2003
	idTrayTestFB   = 2004
	idTrayExit     = 2005
)

type App struct {
	page                     int
	mapping                  [4]byte
	pendingMap, mapSupported bool
	outgoing, incoming       heldKeys
	lan                      *LanClient
	mutexHandle              uintptr
	hInst                    uintptr
	hwnd                     uintptr
	hIcon                    uintptr

	// UI handles
	buttons                      map[uint32]uintptr
	txtMacIP, listLog, heroBrush uintptr
	autoStart                    bool
	bgBrush                      uintptr
	cardBrush                    uintptr
	inputBrush                   uintptr
	fontTitle                    uintptr
	fontBody                     uintptr
	fontMono                     uintptr

	// State
	mu                                                      sync.Mutex
	mode                                                    string
	lidOpen                                                 bool
	focus                                                   string
	rttMs                                                   float64
	fileText                                                string
	externalLeft, dragScreen, fromLeft, hoverFiles, oleDrop bool
	dragStart, dragOffset                                   int32
	winMouse, macMouse                                      string
	pendingSide                                             *bool
	fileQueue                                               []string
	fileBusy                                                bool
	filePct                                                 int
	animationStart                                          time.Time
	animating                                               bool
	synced, kvm                                             bool
	displayStatus                                           string
	ddcSeq                                                  atomic.Uint64
	crossAfter                                              time.Time
	lastClipH                                               uint64

	// KVM Hook state (atomics for zero-lock hook callbacks)
	forwardToMac   atomic.Bool
	allowEdgeCross atomic.Bool
	anchorX        atomic.Int32
	anchorY        atomic.Int32
	mouseHook      uintptr
	kbdHook        uintptr

	uiQueueMu sync.Mutex
	uiQueue   []func()
}

var globalApp *App

func main() {
	runtime.LockOSThread()

	// #2: Single-instance check — prompt and activate existing background window if already running!
	mtx, alreadyRunning := acquireSingleInstanceMutex()
	if alreadyRunning {
		showAlreadyRunningPromptAndActivate()
		os.Exit(0)
	}

	app := &App{
		lan:         NewLanClient(),
		mutexHandle: mtx,
		mode:        "win",
		lidOpen:     true,
		focus:       "win",
		fileText:    "拖入窗口，直达 Mac 桌面",
		winMouse:    "检测中", macMouse: "主机离线",
	}
	globalApp = app
	app.initAutoStartState()
	app.run()
}

// #1: Works even for standalone single-file EXE! Initializes auto-start on first run,
// and refreshes the current EXE path if already enabled (in case user moved the single-file EXE).
func (a *App) initAutoStartState() {
	cfg := loadLocalConfig()
	if !cfg.AutoStartInitialized {
		_, _ = setAutoStartRegistered(true)
		cfg.AutoStartInitialized = true
		saveLocalConfig(cfg)
	} else if isAutoStartRegistered() {
		// Keep registry pointing to current single-file EXE path
		_, _ = setAutoStartRegistered(true)
	}
}

func isMinimizedLaunch() bool {
	for _, arg := range os.Args[1:] {
		if strings.EqualFold(arg, "--minimized") || strings.EqualFold(arg, "--autostart") {
			return true
		}
	}
	return false
}

func (a *App) run() {
	a.hInst, _, _ = procGetModuleHandleW.Call(0)
	a.hIcon, _, _ = procLoadIconW.Call(a.hInst, 1)
	if a.hIcon == 0 {
		a.hIcon, _, _ = procLoadIconW.Call(0, 32512)
	}
	hCursor, _, _ := procLoadCursorW.Call(0, 32512)

	a.bgBrush, _, _ = procCreateSolidBrush.Call(rgb(16, 22, 33))
	a.cardBrush, _, _ = procCreateSolidBrush.Call(panel)
	a.heroBrush, _, _ = procCreateSolidBrush.Call(rgb(28, 43, 65))
	a.inputBrush, _, _ = procCreateSolidBrush.Call(rgb(17, 23, 34))
	neg := func(v int32) uintptr { return uintptr(v) }
	a.fontTitle, _, _ = procCreateFontW.Call(neg(-21), 0, 0, 0, 700, 0, 0, 0, 1, 0, 0, 5, 0, uintptr(unsafe.Pointer(u16("Microsoft YaHei UI"))))
	a.fontBody, _, _ = procCreateFontW.Call(neg(-14), 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 5, 0, uintptr(unsafe.Pointer(u16("Microsoft YaHei UI"))))
	a.fontMono, _, _ = procCreateFontW.Call(neg(-15), 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 5, 0, uintptr(unsafe.Pointer(u16("Consolas"))))

	clsName := u16("DeskBridgeWinClass")
	wc := WNDCLASSEXW{
		CbSize:        uint32(unsafe.Sizeof(WNDCLASSEXW{})),
		LpfnWndProc:   syscall.NewCallback(wndProc),
		HInstance:     a.hInst,
		HIcon:         a.hIcon,
		HIconSm:       a.hIcon,
		HCursor:       hCursor,
		HbrBackground: a.bgBrush,
		LpszClassName: clsName,
	}
	procRegisterClassExW.Call(uintptr(unsafe.Pointer(&wc)))

	winStyle := uintptr(WS_OVERLAPPEDWINDOW | 0x02000000)
	size := box(0, 0, canvasWidth, canvasHeight)
	adjustRect.Call(uintptr(unsafe.Pointer(&size)), winStyle, 0, WS_EX_ACCEPTFILES)
	a.hwnd, _, _ = procCreateWindowExW.Call(
		0,
		uintptr(unsafe.Pointer(clsName)),
		uintptr(unsafe.Pointer(u16("DeskBridge 1.7.0   ·   Windows 控制台"))),
		winStyle,
		0x80000000, 0x80000000, uintptr(size.right-size.left), uintptr(size.bottom-size.top),
		0, 0, a.hInst, 0,
	)

	a.loadLayout()
	a.loadKeys()
	a.buildControls()
	a.addTrayIcon()
	a.enableDrops()
	procAddClipboardListener.Call(a.hwnd)

	a.installHooks()
	if a.mouseHook == 0 || a.kbdHook == 0 {
		a.appendLog("KVM", "键鼠挂钩未完全加载，请重启程序")
	}
	a.wireLan()
	a.lan.Start()
	go a.watchMice()
	autoState := "未开启"
	if isAutoStartRegistered() {
		autoState = "已开启"
	}
	a.appendLog("SYS", fmt.Sprintf("DeskBridge Win v1.7.0 已启动 · 开机自启：%s · 正在极速连接 MacBook...", autoState))
	a.refreshUI()

	if !isMinimizedLaunch() {
		procShowWindow.Call(a.hwnd, SW_SHOW)
		procUpdateWindow.Call(a.hwnd)
	}

	var msg MSG
	for {
		r, _, _ := procGetMessageW.Call(uintptr(unsafe.Pointer(&msg)), 0, 0, 0)
		if int32(r) <= 0 {
			break
		}
		procTranslateMessage.Call(uintptr(unsafe.Pointer(&msg)))
		procDispatchMessageW.Call(uintptr(unsafe.Pointer(&msg)))
	}

	a.cleanup()
}

func (a *App) syncAutoStartCheckbox() {
	a.autoStart = isAutoStartRegistered()
	a.refreshUI()
}

func (a *App) toggleAutoStart(targetEnabled bool) {
	path, err := setAutoStartRegistered(targetEnabled)
	a.syncAutoStartCheckbox()
	if err != nil {
		a.appendLog("SYS", "设置开机自启失败: "+err.Error())
		return
	}
	if targetEnabled {
		a.appendLog("SYS", "已开启开机自启动 → "+path)
	} else {
		a.appendLog("SYS", "已关闭开机自启动")
	}
}

func (a *App) addTrayIcon() {
	nid := NOTIFYICONDATAW{
		CbSize:           uint32(unsafe.Sizeof(NOTIFYICONDATAW{})),
		Hwnd:             a.hwnd,
		UID:              1,
		UFlags:           NIF_MESSAGE | NIF_ICON | NIF_TIP,
		UCallbackMessage: WM_APP_TRAY,
		HIcon:            a.hIcon,
	}
	copy(nid.SzTip[:], syscall.StringToUTF16("DeskBridge Win 1.7.0 · 右键可设置自启或彻底退出"))
	procShellNotifyIconW.Call(NIM_ADD, uintptr(unsafe.Pointer(&nid)))
}

func (a *App) removeTrayIcon() {
	nid := NOTIFYICONDATAW{
		CbSize: uint32(unsafe.Sizeof(NOTIFYICONDATAW{})),
		Hwnd:   a.hwnd,
		UID:    1,
	}
	procShellNotifyIconW.Call(NIM_DELETE, uintptr(unsafe.Pointer(&nid)))
}

func (a *App) installHooks() {
	a.mouseHook, _, _ = procSetWindowsHookExW.Call(WH_MOUSE_LL, syscall.NewCallback(mouseHookProc), a.hInst, 0)
	a.kbdHook, _, _ = procSetWindowsHookExW.Call(WH_KEYBOARD_LL, syscall.NewCallback(kbdHookProc), a.hInst, 0)
}

func (a *App) wireLan() {
	a.lan.OnConnected = func(ip string) {
		a.postUI(func() {
			a.lan.SendFrame(buildFrame(MsgMouseStatus, []byte(a.winMouse)))
			a.requestPendingSide()
			a.mapSupported = false
			a.refreshUI()
		})
	}
	a.lan.OnDisconnected = func(reason string) {
		a.ddcSeq.Add(1)
		a.postUI(func() {
			a.synced = false
			a.mode, a.focus = "win", "win"
			a.displayStatus = ""
			a.macMouse = "主机离线"
			a.fileQueue = nil
			a.updateRouting()
			a.appendLog("LAN", reason)
			a.refreshUI()
		})
	}
	a.lan.OnRTT = func(ms float64) {
		a.mu.Lock()
		a.rttMs = ms
		a.mu.Unlock()
		a.postUI(func() { a.refreshUI() })
	}
	// Run hook state changes and injection in FIFO order on the hook thread.
	a.lan.OnStateSync = func(st StateSyncPayload) {
		a.postUI(func() {
			a.synced = true
			a.syncKeys(st.KeyMap)
			a.kvm = (st.KVM == nil || *st.KVM) && a.mouseHook != 0
			a.mode, a.lidOpen, a.focus = st.Mode, st.LidOpen, st.Focus
			a.displayStatus = st.Status
			a.macMouse = st.MacMouse
			if a.macMouse == "" {
				a.macMouse = "等待设备信息"
			}
			if st.ExternalLeft != nil {
				a.syncLayout(*st.ExternalLeft)
			}
			a.updateRouting()
			a.appendLog("SYNC", fmt.Sprintf("显示模式 %s   ·   键鼠 %s   %s", st.Mode, st.Focus, st.Status))
			a.refreshUI()
		})
	}
	a.lan.OnFocusChange = func(fc FocusChangePayload) {
		a.postUI(func() {
			if fc.Focus != "win" || a.mode != "win" || !a.synced || !a.kvm {
				return
			}
			a.focus = "win"
			a.crossAfter = time.Now().Add(160 * time.Millisecond)
			a.updateRouting()
			w, h := screenSize()
			y := int32(max(0.0, min(1.0, fc.EntryY)) * float64(h-1))
			procSetCursorPos.Call(uintptr(windowsEntry(a.externalLeft, w)), uintptr(y))
			a.refreshUI()
		})
	}
	a.lan.OnMouseMove = func(dx, dy int32) {
		a.postUI(func() {
			if !a.acceptInput() {
				return
			}
			if a.allowEdgeCross.Load() && dx != 0 {
				var pt POINT
				ok, _, _ := procGetCursorPos.Call(uintptr(unsafe.Pointer(&pt)))
				if ok != 0 && a.crossesEdge(pt.X, dx) && !mouseButtonsHeld() {
					_, h := screenSize()
					a.crossToMac(max(0.0, min(1.0, float64(pt.Y)/float64(h))))
					return
				}
			}
			injectMouseMove(dx, dy)
		})
	}
	a.lan.OnMouseButton = func(btn byte, down bool) {
		a.postUI(func() {
			if a.acceptInput() {
				injectMouseButton(btn, down)
			}
		})
	}
	a.lan.OnMouseScroll = func(dx, dy int32) {
		a.postUI(func() {
			if a.acceptInput() {
				injectMouseScroll(dx, dy)
			}
		})
	}
	a.lan.OnKeyEvent = func(hid uint16, down bool) {
		a.postUI(func() {
			if a.acceptInput() {
				a.incoming.change(hid, down)
				injectKeyEvent(hid, down)
			}
		})
	}
	a.lan.OnClipboardText = func(text string) {
		a.postUI(func() {
			a.mu.Lock()
			a.lastClipH = hashStr(text)
			a.mu.Unlock()
			setClipboardText(a.hwnd, text)
			a.appendLog("CLIP", "已接收 Mac 剪贴板文本")
		})
	}
	a.lan.OnDDCRequest = func(req DDCRequest) {
		seq := a.ddcSeq.Add(1)
		go func() {
			ddcMu.Lock()
			defer ddcMu.Unlock()
			report, valid := switchInput(req, func() int { return primaryVCP(0) }, func(val byte) bool { return primaryVCP(val) > 0 }, func() bool { return seq == a.ddcSeq.Load() && a.lan.IsConnected() }, time.Sleep)
			if valid {
				a.lan.SendFrame(buildJSONFrame(MsgDDCReport, report))
				a.postUI(func() { a.appendLog("DDC", report.Message) })
			}
		}()
	}
	a.lan.OnFileProgress = func(name string, pct int, mbps float64) {
		a.postUI(func() { a.transferUpdate(name, pct, mbps) })
	}
	a.lan.OnLog = func(tag, msg string) {
		a.postUI(func() { a.appendLog(tag, msg) })
	}
}

func (a *App) acceptInput() bool {
	return a.synced && a.kvm && a.mode == "win" && a.focus == "win" && !a.forwardToMac.Load() && a.lan.IsConnected()
}

func (a *App) updateRouting() {
	fwd, cross := computeRouting(a.synced && a.kvm && a.lan.IsConnected(), a.mode, a.lidOpen, a.focus)
	if fwd && !a.forwardToMac.Load() {
		var pt POINT
		procGetCursorPos.Call(uintptr(unsafe.Pointer(&pt)))
		a.anchorX.Store(pt.X)
		a.anchorY.Store(pt.Y)
	}
	if !fwd {
		a.outgoing.release(a.lan.SendKeyEvent)
	}
	if fwd || !a.synced || !a.kvm || a.mode != "win" || a.focus != "win" {
		a.clearIncoming()
	}
	a.forwardToMac.Store(fwd)
	a.allowEdgeCross.Store(cross)
}

func (a *App) crossToMac(normY float64) {
	a.mu.Lock()
	if a.mode != "win" || !a.lidOpen || a.focus == "mac" {
		a.mu.Unlock()
		return
	}
	a.focus = "mac"
	a.mu.Unlock()
	a.updateRouting()
	a.lan.SendFocusChange("mac", normY)
	a.postUI(func() {
		a.appendLog("KVM", "鼠标跨入 Mac 内屏，键鼠焦点已移交")
		a.refreshUI()
	})
}

func (a *App) appendLog(tag, msg string) {
	line := fmt.Sprintf("[%s] [%s] %s", time.Now().Format("15:04:05"), tag, msg)
	procSendMessageW.Call(a.listLog, LB_INSERTSTRING, 0, uintptr(unsafe.Pointer(u16(line))))
	cnt, _, _ := procSendMessageW.Call(a.listLog, LB_GETCOUNT, 0, 0)
	if cnt > 80 {
		procSendMessageW.Call(a.listLog, LB_DELETESTRING, cnt-1, 0)
	}
}

func (a *App) postUI(fn func()) {
	a.uiQueueMu.Lock()
	wake := len(a.uiQueue) == 0
	a.uiQueue = append(a.uiQueue, fn)
	a.uiQueueMu.Unlock()
	if wake && a.hwnd != 0 {
		procPostMessageW.Call(a.hwnd, WM_APP_UI, 0, 0)
	}
}

func (a *App) drainUI() {
	a.uiQueueMu.Lock()
	q := a.uiQueue
	a.uiQueue = nil
	a.uiQueueMu.Unlock()
	for _, fn := range q {
		fn()
	}
}

func (a *App) handleClipboardUpdate() {
	if !a.lan.IsConnected() {
		return
	}
	text := getClipboardText(a.hwnd)
	if text == "" {
		return
	}
	h := hashStr(text)
	a.mu.Lock()
	same := (h == a.lastClipH)
	if !same {
		a.lastClipH = h
	}
	a.mu.Unlock()
	if !same {
		a.lan.SendClipboardText(text)
		a.appendLog("CLIP", "已同步 Windows 剪贴板文本 → Mac")
	}
}

// #4: Fixed TPM_RETURNCMD handling + real complete process termination!
func (a *App) showTrayMenu() {
	menu, _, _ := procCreatePopupMenu.Call()
	autoFlag := uintptr(MF_UNCHECKED)
	if isAutoStartRegistered() {
		autoFlag = MF_CHECKED
	}
	procAppendMenuW.Call(menu, 0, idTrayOpen, uintptr(unsafe.Pointer(u16("打开 DeskBridge 主控台"))))
	procAppendMenuW.Call(menu, autoFlag, idTrayAutoRun, uintptr(unsafe.Pointer(u16("开机自动启动 (单文件生效)"))))
	procAppendMenuW.Call(menu, 0, idTrayRelease, uintptr(unsafe.Pointer(u16("释放鼠标回 Windows (Ctrl+Alt+Esc)"))))
	procAppendMenuW.Call(menu, 0, idTrayTestFB, uintptr(unsafe.Pointer(u16("测试关机回切通知"))))
	procAppendMenuW.Call(menu, MF_SEPARATOR, 0, 0)
	procAppendMenuW.Call(menu, 0, idTrayExit, uintptr(unsafe.Pointer(u16("彻底退出后台程序"))))

	var pt POINT
	procGetCursorPos.Call(uintptr(unsafe.Pointer(&pt)))
	procSetForegroundWindow.Call(a.hwnd)
	cmd, _, _ := procTrackPopupMenu.Call(menu, TPM_RETURNCMD|TPM_RIGHTBUTTON, uintptr(pt.X), uintptr(pt.Y), 0, a.hwnd, 0)
	procPostMessageW.Call(a.hwnd, WM_NULL, 0, 0)
	procDestroyMenu.Call(menu)

	if cmd != 0 {
		a.executeCommand(uint16(cmd))
	}
}

func (a *App) showMainWindow() {
	procShowWindow.Call(a.hwnd, SW_SHOW)
	procShowWindow.Call(a.hwnd, SW_RESTORE)
	procSetForegroundWindow.Call(a.hwnd)
	a.syncAutoStartCheckbox()
}

func (a *App) quitCompletely() {
	a.clearIncoming()
	a.outgoing.release(a.lan.SendKeyEvent)
	a.forwardToMac.Store(false)
	a.allowEdgeCross.Store(false)
	a.lan.SendAppExitSync()
	a.cleanup()
	if a.hwnd != 0 {
		procDestroyWindow.Call(a.hwnd)
		a.hwnd = 0
	}
	os.Exit(0)
}

func (a *App) cleanup() {
	a.disableDrops()
	if a.mouseHook != 0 {
		procUnhookWindowsHookEx.Call(a.mouseHook)
		a.mouseHook = 0
	}
	if a.kbdHook != 0 {
		procUnhookWindowsHookEx.Call(a.kbdHook)
		a.kbdHook = 0
	}
	if a.hwnd != 0 {
		procRemoveClipboardListener.Call(a.hwnd)
	}
	a.removeTrayIcon()
	a.lan.Stop()
}

func (a *App) executeCommand(id uint16) {
	if a.settingsCommand(int(id)) {
		return
	}
	switch id {
	case idWin, idMac:
		if !a.lan.IsConnected() {
			a.appendLog("LAN", "请先连接 Mac")
			return
		}
		target := "win"
		if id == idMac {
			target = "mac"
		}
		a.lan.SendFrame(buildFrame(MsgSwitchMode, []byte(target)))
		a.appendLog("DDC", "已请求切换至 "+target)
	case idBtnSendFile:
		path := pickFileDialog(a.hwnd)
		if path != "" {
			a.enqueueFiles([]string{path})
		}
	case idBtnApplyIP:
		buf := make([]uint16, 128)
		procGetWindowTextW.Call(a.txtMacIP, uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
		ip := syscall.UTF16ToString(buf)
		a.lan.SetManualMacIP(ip)
		if ip == "" {
			a.appendLog("LAN", "已切换为局域网多网卡自动发现")
		} else {
			a.appendLog("LAN", "已指定 MacBook IP 并立即重连: "+ip)
		}
	case idChkAutoStart:
		a.toggleAutoStart(!a.autoStart)
	case idTrayAutoRun:
		a.toggleAutoStart(!isAutoStartRegistered())
	case idTrayOpen:
		a.showMainWindow()
	case idTrayRelease:
		a.releaseToWindowsLocal()
	case idTrayTestFB:
		a.lan.SendShutdownSync()
		a.appendLog("GUARD", "已手动发送关机回切测试信号给 Mac")
	case idTrayExit:
		a.quitCompletely()
	}
}

func wndProc(hwnd uintptr, msg uint32, wParam, lParam uintptr) uintptr {
	a := globalApp
	switch msg {
	case 0x24: // WM_GETMINMAXINFO
		limits := (*[5]POINT)(unsafe.Pointer(lParam))
		size := box(0, 0, canvasWidth, canvasHeight)
		adjustRect.Call(uintptr(unsafe.Pointer(&size)), WS_OVERLAPPEDWINDOW, 0, WS_EX_ACCEPTFILES)
		limits[3] = POINT{size.right - size.left, size.bottom - size.top}
		return 0
	case 5: // WM_SIZE
		if wParam != 1 {
			a.layout()
		}
		return 0
	case 0x14:
		return 1 // WM_ERASEBKGND
	case 0x0F:
		a.paint(hwnd)
		return 0
	case 0x2B:
		a.drawButton((*drawItem)(unsafe.Pointer(lParam)))
		return 1
	case WM_QUERYENDSESSION, WM_ENDSESSION:
		if a != nil {
			a.lan.SendShutdownSync()
		}
		return 1

	case WM_APP_SHOW:
		if a != nil {
			a.showMainWindow()
		}
		return 0

	case WM_APP_UI:
		if a != nil {
			a.drainUI()
		}
		return 0

	case WM_CLIPBOARDUPDATE:
		if a != nil {
			a.handleClipboardUpdate()
		}
		return 0

	case WM_DROPFILES:
		a.takeDrop(wParam)
		procDragFinish.Call(wParam)
		return 0
	case 0x20: // WM_SETCURSOR
		if wParam == hwnd && uint16(lParam) == 1 && a.screenCursor() {
			return 1
		}
	case WM_LBUTTONDOWN, WM_MOUSEMOVE, WM_LBUTTONUP, 0x215:
		if a.page <= 2 && a.screenDrag(msg, int32(int16(lParam))-sidebar, int32(int16(lParam>>16))) {
			return 0
		}
	case 0x113:
		if wParam == animTimer {
			a.tickAnimation()
			return 0
		}
	case WM_APP_TRAY:
		if a != nil {
			if lParam == WM_LBUTTONUP || lParam == WM_LBUTTONDBLCLK {
				a.showMainWindow()
			} else if lParam == WM_RBUTTONUP {
				a.showTrayMenu()
			}
		}
		return 0

	case WM_COMMAND:
		if a != nil {
			id := uint16(wParam & 0xFFFF)
			a.executeCommand(id)
		}
		return 0

	case WM_CTLCOLORSTATIC:
		procSetTextColor.Call(wParam, rgb(232, 237, 245))
		procSetBkMode.Call(wParam, TRANSPARENT)
		return a.bgBrush

	case WM_CTLCOLORLISTBOX:
		procSetTextColor.Call(wParam, dim)
		procSetBkColor.Call(wParam, panel)
		return a.cardBrush
	case WM_CTLCOLOREDIT:
		procSetTextColor.Call(wParam, rgb(208, 220, 235))
		procSetBkColor.Call(wParam, rgb(17, 23, 34))
		return a.inputBrush

	case WM_CLOSE:
		procShowWindow.Call(hwnd, SW_HIDE)
		return 0

	case WM_DESTROY:
		procPostQuitMessage.Call(0)
		return 0
	}
	r, _, _ := procDefWindowProcW.Call(hwnd, uintptr(msg), wParam, lParam)
	return r
}

func (a *App) releaseToWindowsLocal() {
	a.outgoing.release(a.lan.SendKeyEvent)
	a.clearIncoming()
	a.forwardToMac.Store(false)
	a.mu.Lock()
	a.focus = "win"
	a.synced = false
	a.allowEdgeCross.Store(false)
	a.mu.Unlock()
	if a.lan.IsConnected() {
		a.lan.SendFrame(buildFrame(MsgSwitchMode, []byte("win")))
	}
	a.postUI(func() {
		a.appendLog("KVM", "已强制释放鼠标与键盘回 Windows 本机")
		a.refreshUI()
	})
}

func mouseHookProc(nCode int32, wParam, lParam uintptr) uintptr {
	a := globalApp
	if nCode >= 0 && a != nil {
		info := (*MSLLHOOKSTRUCT)(unsafe.Pointer(lParam))
		if info.DwExtraInfo == bridgeMouseTag && !a.acceptInput() {
			return 1
		}
		if info.Flags&LLMHF_INJECTED == 0 {
			if a.forwardToMac.Load() {
				if !a.lan.IsConnected() {
					a.forwardToMac.Store(false)
					r, _, _ := procCallNextHookEx.Call(0, uintptr(nCode), wParam, lParam)
					return r
				}
				switch uint32(wParam) {
				case WM_MOUSEMOVE:
					ax, ay := a.anchorX.Load(), a.anchorY.Load()
					dx := info.Pt.X - ax
					dy := info.Pt.Y - ay
					if dx != 0 || dy != 0 {
						a.lan.SendMouseMove(dx, dy)
					}
					return 1
				case WM_LBUTTONDOWN:
					a.lan.SendMouseButton(0, true)
					return 1
				case WM_LBUTTONUP:
					a.lan.SendMouseButton(0, false)
					return 1
				case WM_RBUTTONDOWN:
					a.lan.SendMouseButton(1, true)
					return 1
				case WM_RBUTTONUP:
					a.lan.SendMouseButton(1, false)
					return 1
				case WM_MBUTTONDOWN:
					a.lan.SendMouseButton(2, true)
					return 1
				case WM_MBUTTONUP:
					a.lan.SendMouseButton(2, false)
					return 1
				case WM_MOUSEWHEEL:
					dy := int16((info.MouseData >> 16) & 0xFFFF)
					a.lan.SendMouseScroll(0, int32(dy)/40)
					return 1
				case WM_MOUSEHWHEEL:
					dx := int16((info.MouseData >> 16) & 0xFFFF)
					a.lan.SendMouseScroll(int32(dx)/40, 0)
					return 1
				}
			} else if a.allowEdgeCross.Load() && uint32(wParam) == WM_MOUSEMOVE {
				var prev POINT
				ok, _, _ := procGetCursorPos.Call(uintptr(unsafe.Pointer(&prev)))
				if ok != 0 && a.crossesEdge(prev.X, info.Pt.X-prev.X) && !mouseButtonsHeld() {
					_, h := screenSize()
					normY := float64(info.Pt.Y) / float64(h)
					if normY < 0 {
						normY = 0
					} else if normY > 1 {
						normY = 1
					}
					a.crossToMac(normY)
					return 1
				}
			}
		}
	}
	r, _, _ := procCallNextHookEx.Call(0, uintptr(nCode), wParam, lParam)
	return r
}

func kbdHookProc(nCode int32, wParam, lParam uintptr) uintptr {
	a := globalApp
	if nCode >= 0 && a != nil && a.forwardToMac.Load() {
		if !a.lan.IsConnected() {
			a.forwardToMac.Store(false)
			r, _, _ := procCallNextHookEx.Call(0, uintptr(nCode), wParam, lParam)
			return r
		}
		info := (*KBDLLHOOKSTRUCT)(unsafe.Pointer(lParam))
		if info.Flags&LLKHF_INJECTED == 0 {
			m := uint32(wParam)
			isDown := m == WM_KEYDOWN || m == WM_SYSKEYDOWN
			isUp := m == WM_KEYUP || m == WM_SYSKEYUP
			if isDown && info.VkCode == 0x1b && a.outgoing.mods()&5 == 5 {
				a.releaseToWindowsLocal()
				return 1
			}
			if isDown || isUp {
				if hid := physicalHID(info.VkCode, info.ScanCode, info.Flags); hid != 0 {
					mods := a.outgoing.change(hid, isDown)
					a.lan.SendKeyEvent(hid, isDown, mods)
					return 1
				}
			}
		}
	}
	r, _, _ := procCallNextHookEx.Call(0, uintptr(nCode), wParam, lParam)
	return r
}

func hashStr(s string) uint64 {
	h := fnv.New64a()
	_, _ = h.Write([]byte(s))
	return h.Sum64()
}

// Preserve the drag owner until button-up, including injected buttons.
func mouseButtonsHeld() bool {
	for _, key := range []uintptr{1, 2, 4} {
		state, _, _ := procGetAsyncKeyState.Call(key)
		if state&0x8000 != 0 {
			return true
		}
	}
	return false
}
