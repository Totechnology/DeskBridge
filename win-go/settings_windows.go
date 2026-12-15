package main

import (
	"os"
	"path/filepath"
)

const sidebar = 190

var sections = []string{"实时状态总览", "显示器与 DDC/CI", "键鼠与跨屏边缘", "剪贴板与文件队列", "关机回切与诊断日志"}
var winLabels = []string{"Ctrl", "Shift", "Alt", "Win"}
var macLabels = []string{"Control", "Shift", "Option", "Command"}
var origin = gdi32.NewProc("SetViewportOrgEx")

func (a *App) clearIncoming() {
	a.incoming.release(func(h uint16, down bool, _ byte) { injectKeyEvent(h, down) })
}
func keyPath() string { return filepath.Join(filepath.Dir(configFilePath()), "keys.bin") }
func (a *App) loadKeys() {
	a.mapping = defaultMapping
	b, e := os.ReadFile(keyPath())
	if e == nil && len(b) == 5 && validMapping([]int{int(b[0]), int(b[1]), int(b[2]), int(b[3])}) {
		copy(a.mapping[:], b)
		a.pendingMap = b[4] == 1
	}
}
func (a *App) saveKeys() {
	var pending byte
	if a.pendingMap {
		pending = 1
	}
	if os.WriteFile(keyPath(), append(a.mapping[:], pending), 0600) != nil {
		a.appendLog("KVM", "键盘映射保存失败")
	}
}
func (a *App) syncKeys(v []int) {
	if !validMapping(v) {
		return
	}
	first := !a.mapSupported
	a.mapSupported = true
	var next [4]byte
	for i, n := range v {
		next[i] = byte(n)
	}
	if a.pendingMap && a.mapping != next {
		if first {
			a.lan.SendFrame(buildFrame(MsgKeyMap, a.mapping[:]))
		}
		return
	}
	if a.pendingMap || a.mapping != next {
		a.mapping = next
		a.pendingMap = false
		a.saveKeys()
	}
}
func (a *App) settingsCommand(id int) bool {
	switch {
	case id >= 3000 && id < 3005:
		a.page = id - 3000
		a.layout()
		return true
	case id >= 3100 && id < 3116:
		a.mapping = assignMapping(a.mapping, (id-3100)/4, byte(id%4))
	case id == 3120:
		a.mapping = defaultMapping
	case id == 3121:
		a.releaseToWindowsLocal()
		return true
	default:
		return false
	}
	a.pendingMap = true
	a.saveKeys()
	if a.mapSupported && a.lan.IsConnected() {
		a.lan.SendFrame(buildFrame(MsgKeyMap, a.mapping[:]))
	}
	a.refreshUI()
	return true
}
func (a *App) settingsLayout(w, h int32) {
	place := func(hw uintptr, on bool, x, y, width, height int32) {
		if !on {
			procShowWindow.Call(hw, SW_HIDE)
			return
		}
		moveWindow.Call(hw, uintptr(x), uintptr(y), uintptr(width), uintptr(height), 1)
		procShowWindow.Call(hw, SW_SHOW)
	}
	for i := range sections {
		place(a.buttons[3000+uint32(i)], true, 10, 84+int32(i)*46, sidebar-20, 38)
	}
	p := a.page
	for i := 0; i < 16; i++ {
		cw := (w - 204) / 4
		place(a.buttons[3100+uint32(i)], p == 2, sidebar+150+int32(i%4)*cw, 452+int32(i/4)*40, cw-8, 32)
	}
	place(a.buttons[3120], p == 2, sidebar+w-152, 411, 106, 31)
	place(a.buttons[3121], p == 2 || p == 1, sidebar+w-236, 195, 170, 32)
	place(a.buttons[idWin], p < 3, sidebar+w-320, 93, 132, 44)
	place(a.buttons[idMac], p < 3, sidebar+w-180, 93, 132, 44)
	files := p == 0 || p == 3
	place(a.buttons[idBtnSendFile], files, sidebar+w/2-148, 427, 96, 36)
	place(a.buttons[idBtnApplyIP], files, sidebar+w-128, 450, 80, 32)
	place(a.txtMacIP, files, sidebar+w/2+35, 457, w/2-180, 21)
	logs := files || p == 4
	y := int32(510)
	if p == 4 {
		y = 261
	}
	place(a.buttons[idChkAutoStart], logs, sidebar+w-194, y+5, 148, 28)
	place(a.listLog, logs, sidebar+46, y+44, w-92, h-y-90)
}
func (a *App) drawSide(dc uintptr, h int32) {
	pill(dc, box(-1, -1, sidebar+1, h+2), 0, panel, stroke)
	drawIcon.Call(dc, 18, 20, a.hIcon, 32, 32, 0, 0, 3)
	label(dc, a.fontTitle, ink, box(58, 16, 128, 38), "DeskBridge", 0)
	label(dc, a.fontBody, dim, box(20, 322, 160, 28), "节点在线状态", 0)
	for i, t := range []string{"Windows · 本机", "MacBook"} {
		y := int32(366 + 86*i)
		color := mint
		desc := a.winMouse
		if i == 1 {
			desc = a.macMouse
			if !a.synced {
				color = amber
				desc = "等待连接"
			}
		}
		pill(dc, box(20, y+9, 8, 8), 4, color, color)
		label(dc, a.fontBody, ink, box(36, y, 149, 26), t, 0)
		label(dc, a.fontBody, dim, box(20, y+29, 160, 26), desc, 0)
	}
	label(dc, a.fontBody, dim, box(20, h-78, 160, 28), "Ctrl + Alt + Esc 收回", 0)
	label(dc, a.fontMono, dim, box(20, h-48, 160, 25), "v1.7.0", 0)
}
func (a *App) drawExtra(dc uintptr, w, h int32) {
	p := a.page
	if p == 2 {
		pill(dc, box(24, 402, w-48, 251), 14, panel, stroke)
		state := "已同步"
		if !a.synced {
			state = "连接后同步"
		} else if !a.mapSupported {
			state = "请更新 Mac 端"
		} else if a.pendingMap {
			state = "同步中"
		}
		label(dc, a.fontBody, ink, box(46, 412, w-212, 28), "键盘映射    Windows  ↔  macOS     ·     "+state, 0)
		for i, t := range winLabels {
			label(dc, a.fontBody, dim, box(46, 452+int32(i)*40, 98, 32), t+"    ↔", 0)
		}
		label(dc, a.fontBody, dim, box(46, 612, w-92, 28), "左右键共用设置，选中已占用的键会自动互换。按键全部松开后应用。", 0)
	}
	if p == 1 || p == 3 {
		y := int32(404)
		lines := []string{"显示器连接", "MacBook  →  HDMI                 Windows  →  DisplayPort", "在显示器菜单开启 DDC/CI，设置 Windows 外屏为主显示器。", "开盖时，可从相邻边缘跨屏。合盖时暂停跨屏。"}
		if p == 3 {
			y = 256
			lines = []string{"双向剪贴板与文件互传", "复制文本后在对端粘贴。剪贴板开关位于 Mac 控制台。", "拖入文件即可发送，对端自动保存至桌面。同名文件加编号。"}
		}
		pill(dc, box(24, y, w-48, int32(len(lines))*36+24), 14, panel, stroke)
		for i, line := range lines {
			c := dim
			if i == 0 {
				c = ink
			}
			label(dc, a.fontBody, c, box(46, y+11+int32(i)*36, w-92, 32), line, 0)
		}
	}
	if p == 0 || p == 3 || p == 4 {
		y := int32(510)
		if p == 4 {
			y = 261
		}
		pill(dc, box(24, y, w-48, h-y-24), 13, panel, stroke)
		label(dc, a.fontBody, ink, box(46, y+7, w-270, 24), "活动记录", 0)
	}
}
