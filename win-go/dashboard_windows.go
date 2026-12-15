//go:build windows

package main

import (
	"fmt"
	"syscall"
	"unsafe"
)

type rect struct{ left, top, right, bottom int32 }
type paintInfo struct {
	DC                   uintptr
	erase                int32
	area                 rect
	restore, incremental int32
	reserved             [32]byte
}
type drawItem struct {
	kind, id, index, action, state uint32
	hwnd, dc                       uintptr
	box                            rect
	data                           uintptr
}

var (
	beginPaint       = user32.NewProc("BeginPaint")
	endPaint         = user32.NewProc("EndPaint")
	invalidate       = user32.NewProc("InvalidateRect")
	drawText         = user32.NewProc("DrawTextW")
	fillRect         = user32.NewProc("FillRect")
	drawIcon         = user32.NewProc("DrawIconEx")
	getClientRect    = user32.NewProc("GetClientRect")
	adjustRect       = user32.NewProc("AdjustWindowRectEx")
	moveWindow       = user32.NewProc("MoveWindow")
	compatibleDC     = gdi32.NewProc("CreateCompatibleDC")
	compatibleBitmap = gdi32.NewProc("CreateCompatibleBitmap")
	bitBlt           = gdi32.NewProc("BitBlt")
	deleteDC         = gdi32.NewProc("DeleteDC")
	deleteObj        = gdi32.NewProc("DeleteObject")
	selectObj        = gdi32.NewProc("SelectObject")
	roundRect        = gdi32.NewProc("RoundRect")
	createPen        = gdi32.NewProc("CreatePen")
	darkTitle        = syscall.NewLazyDLL("dwmapi.dll").NewProc("DwmSetWindowAttribute")
)

const (
	canvasWidth  = 844 + sidebar
	canvasHeight = 670
	buttonStyle  = 0x0001000B // WS_TABSTOP | BS_OWNERDRAW
)

var (
	ink    = rgb(240, 244, 252)
	dim    = rgb(161, 176, 201)
	panel  = rgb(28, 35, 49)
	stroke = rgb(46, 57, 75)
	blue   = rgb(84, 196, 252)
	iris   = rgb(167, 159, 255)
	mint   = rgb(75, 221, 172)
	amber  = rgb(255, 197, 109)
)

func box(x, y, w, h int32) rect { return rect{x, y, x + w, y + h} }
func label(dc, font, color uintptr, b rect, text string, align uintptr) {
	old, _, _ := selectObj.Call(dc, font)
	procSetBkMode.Call(dc, TRANSPARENT)
	procSetTextColor.Call(dc, color)
	drawText.Call(dc, uintptr(unsafe.Pointer(u16(text))), 0xffffffff, uintptr(unsafe.Pointer(&b)), 0x8824|align)
	selectObj.Call(dc, old)
}
func pill(dc uintptr, b rect, r int32, fill, edge uintptr) {
	brush, _, _ := procCreateSolidBrush.Call(fill)
	pen, _, _ := createPen.Call(0, 1, edge)
	ob, _, _ := selectObj.Call(dc, brush)
	op, _, _ := selectObj.Call(dc, pen)
	roundRect.Call(dc, uintptr(b.left), uintptr(b.top), uintptr(b.right), uintptr(b.bottom), uintptr(r*2), uintptr(r*2))
	selectObj.Call(dc, op)
	selectObj.Call(dc, ob)
	deleteObj.Call(pen)
	deleteObj.Call(brush)
}

func (a *App) buildControls() {
	if darkTitle.Find() == nil {
		enabled := int32(1)
		darkTitle.Call(a.hwnd, 20, uintptr(unsafe.Pointer(&enabled)), 4)
	}
	create := func(class, text string, style, id, font uintptr) uintptr {
		h, _, _ := procCreateWindowExW.Call(0, uintptr(unsafe.Pointer(u16(class))), uintptr(unsafe.Pointer(u16(text))), WS_CHILD|WS_VISIBLE|style, 0, 0, 1, 1, a.hwnd, id, a.hInst, 0)
		procSendMessageW.Call(h, WM_SETFONT, font, 1)
		return h
	}
	a.buttons = map[uint32]uintptr{}
	for i, t := range sections {
		buttonText[3000+uint32(i)] = t
	}
	for i := 0; i < 16; i++ {
		buttonText[3100+uint32(i)] = macLabels[i%4]
	}
	buttonText[3120] = "恢复默认"
	buttonText[3121] = "收回键鼠控制"
	for id, t := range buttonText {
		if id >= 3000 {
			a.buttons[id] = create("BUTTON", t, buttonStyle, uintptr(id), a.fontBody)
		}
	}
	for _, id := range []uint32{idWin, idMac, idBtnSendFile, idBtnApplyIP, idChkAutoStart} {
		a.buttons[id] = create("BUTTON", buttonText[id], buttonStyle, uintptr(id), a.fontBody)
	}
	a.txtMacIP = create("EDIT", a.lan.ManualMacIP(), 0x10000|ES_AUTOHSCROLL, 0, a.fontMono)
	procSendMessageW.Call(a.txtMacIP, 0xc5, 63, 0)
	a.listLog = create("LISTBOX", "", WS_VSCROLL|0x10100|0x100000, 0, a.fontMono)
	procSendMessageW.Call(a.listLog, 0x0194, 1400, 0)
	a.syncAutoStartCheckbox()
	a.layout()
}

func (a *App) layout() {
	if a.listLog == 0 {
		return
	}
	var b rect
	getClientRect.Call(a.hwnd, uintptr(unsafe.Pointer(&b)))
	w, h := max(canvasWidth, b.right), max(canvasHeight, b.bottom)
	a.settingsLayout(w-sidebar, h)
	a.refreshUI()
}
func (a *App) refreshUI() {
	invalidate.Call(a.hwnd, 0, 0)
	for _, hw := range a.buttons {
		invalidate.Call(hw, 0, 0)
	}
}

var buttonText = map[uint32]string{idWin: "Windows  ·  DP", idMac: "Mac  ·  HDMI", idBtnSendFile: "选择文件", idBtnApplyIP: "应用", idChkAutoStart: "开机自动启动"}

func (a *App) drawButton(d *drawItem) {
	dc, b := d.dc, d.box
	back := a.cardBrush
	if d.id == idWin || d.id == idMac {
		back = a.heroBrush
	}
	fillRect.Call(dc, uintptr(unsafe.Pointer(&b)), back)
	if d.id == idChkAutoStart {
		label(dc, a.fontBody, dim, box(0, 0, 98, 28), buttonText[d.id], 0)
		c, x := stroke, int32(108)
		if a.autoStart {
			c = mint
			x = 124
		}
		pill(dc, box(105, 4, 38, 20), 10, c, c)
		pill(dc, box(x, 7, 14, 14), 7, ink, ink)
		return
	}
	bg, fg := rgb(45, 57, 78), ink
	if d.id >= 3000 && d.id < 3005 {
		bg = panel
		fg = dim
		if int(d.id)-3000 == a.page {
			bg = rgb(46, 77, 120)
			fg = ink
		}
	}
	if d.id >= 3100 && d.id < 3116 && a.mapping[(d.id-3100)/4] == byte(d.id%4) {
		bg = blue
		fg = panel
	}
	if d.id == idBtnSendFile || (d.id == idWin && a.mode == "win") {
		bg, fg = blue, rgb(8, 29, 45)
	}
	if d.id == idMac && a.mode == "mac" {
		bg, fg = iris, rgb(26, 23, 60)
	}
	if d.state&1 != 0 {
		bg, fg = ink, panel
	}
	edge := bg
	if d.state&16 != 0 {
		edge = ink
	}
	pill(dc, b, 9, bg, edge)
	label(dc, a.fontBody, fg, b, buttonText[d.id], 1)
}

func (a *App) paint(hwnd uintptr) {
	var p paintInfo
	target, _, _ := beginPaint.Call(hwnd, uintptr(unsafe.Pointer(&p)))
	defer endPaint.Call(hwnd, uintptr(unsafe.Pointer(&p)))
	var b rect
	getClientRect.Call(hwnd, uintptr(unsafe.Pointer(&b)))
	w, h := b.right, b.bottom
	if w < 1 || h < 1 {
		return
	}
	dc, _, _ := compatibleDC.Call(target)
	bmp, _, _ := compatibleBitmap.Call(target, uintptr(w), uintptr(h))
	old, _, _ := selectObj.Call(dc, bmp)
	fillRect.Call(dc, uintptr(unsafe.Pointer(&b)), a.bgBrush)
	a.drawSide(dc, h)
	origin.Call(dc, sidebar, 0, 0)
	w -= sidebar
	label(dc, a.fontTitle, ink, box(24, 12, w-286, 39), sections[a.page], 0)
	online := a.lan.IsConnected() && a.synced
	status, dot := "正在查找 Mac", amber
	title, sub, accent := "Windows 模式", "外接显示器  ·  DisplayPort", blue
	if a.mode == "mac" {
		title, sub, accent = "Mac 模式", "外接显示器  ·  HDMI", iris
	}
	focus, latency, lid := "Windows", "—", "—"
	if online {
		status, dot = "已连接   "+a.lan.ConnectedIP(), mint
		a.mu.Lock()
		rtt := a.rttMs
		a.mu.Unlock()
		if rtt > 0 {
			latency = fmt.Sprintf("%.2f ms", rtt)
		}
		lid = "已合盖"
		if a.lidOpen {
			lid = "已开盖"
		}
		if a.focus == "mac" {
			focus = "MacBook"
		}
		if !a.kvm {
			focus = "本机独立控制"
		}
		if a.displayStatus != "" {
			sub = a.displayStatus
			accent = amber
		}
	} else {
		title, sub = "等待连接", "请在总览填写 Mac 的局域网地址"
	}
	pill(dc, box(w-239, 27, 9, 9), 5, dot, dot)
	label(dc, a.fontBody, dim, box(w-220, 17, 196, 28), status, 0)

	if a.page == 3 {
		title = "桌面快传"
		sub = a.fileText
	}
	if a.page == 4 {
		title = "关机回切与诊断"
		sub = "退出或关机时通知 Mac 切回 HDMI"
	}
	hero := rgb(28, 43, 65)
	pill(dc, box(24, 64, w-48, 100), 16, hero, rgb(53, 78, 107))
	// Monitor glyph with the same blue / indigo mode accents as macOS.
	pill(dc, box(48, 88, 68, 44), 6, accent, accent)
	pill(dc, box(51, 91, 62, 38), 4, hero, hero)
	pill(dc, box(80, 131, 4, 8), 1, accent, accent)
	pill(dc, box(67, 138, 30, 3), 1, accent, accent)
	label(dc, a.fontTitle, ink, box(140, 78, w-475, 38), title, 0)
	label(dc, a.fontBody, accent, box(140, 118, w-475, 26), sub, 0)
	for i, m := range [][2]string{{"键鼠焦点", focus}, {"网络延迟", latency}, {"MacBook 屏盖", lid}} {
		if i == 2 && (a.page == 1 || a.page == 2) {
			continue
		}
		cw := (w - 72) / 3
		x := 24 + int32(i)*(cw+12)
		pill(dc, box(x, 174, cw, 72), 13, panel, stroke)
		label(dc, a.fontBody, dim, box(x+20, 180, cw-40, 24), m[0], 0)
		label(dc, a.fontTitle, ink, box(x+20, 204, cw-40, 36), m[1], 0)
	}
	if a.page <= 2 {
		a.drawLayout(dc, w)
	}
	if a.page == 0 || a.page == 3 {
		a.drawTransfer(dc, w)
		pill(dc, box(w/2+6, 402, w/2-30, 96), 13, panel, stroke)
		label(dc, a.fontBody, ink, box(w/2+26, 415, w/2-66, 26), "Mac IP     ·     留空自动发现", 0)
		pill(dc, box(w/2+26, 450, w/2-166, 32), 7, rgb(17, 23, 34), stroke)
	}
	a.drawExtra(dc, w, h)
	if a.page != 0 && a.page != 3 && (a.hoverFiles || a.animating || a.fileBusy) {
		// Position the transfer feedback over the header, clear of child controls.
		origin.Call(dc, sidebar, ^uintptr(335), 0)
		a.drawTransfer(dc, w)
	}
	origin.Call(dc, 0, 0, 0)
	w += sidebar
	bitBlt.Call(target, 0, 0, uintptr(w), uintptr(h), dc, 0, 0, 0x00CC0020)
	selectObj.Call(dc, old)
	deleteObj.Call(bmp)
	deleteDC.Call(dc)
}
