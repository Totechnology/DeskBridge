package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"time"
	"unsafe"
)

var setCapture = user32.NewProc("SetCapture")
var releaseCapture = user32.NewProc("ReleaseCapture")

type layoutConfig struct {
	Left    bool
	Pending *bool
}

func layoutPath() string { return filepath.Join(filepath.Dir(configFilePath()), "layout.json") }
func (a *App) loadLayout() {
	var cfg layoutConfig
	b, err := os.ReadFile(layoutPath())
	if err == nil && json.Unmarshal(b, &cfg) == nil {
		a.externalLeft = cfg.Left
		a.pendingSide = cfg.Pending
	}
}
func (a *App) saveLayout() {
	b, _ := json.Marshal(layoutConfig{a.externalLeft, a.pendingSide})
	if err := os.WriteFile(layoutPath(), b, 0600); err != nil {
		a.appendLog("KVM", "无法保存屏幕排列")
	}
}
func (a *App) requestPendingSide() {
	if a.pendingSide != nil && a.lan.IsConnected() {
		side := byte(0)
		if *a.pendingSide {
			side = 1
		}
		a.lan.SendFrame(buildFrame(MsgLayoutRequest, []byte{side}))
	}
}
func (a *App) syncLayout(left bool) {
	if a.pendingSide != nil && left != *a.pendingSide {
		return
	}
	if left == a.externalLeft && a.pendingSide == nil {
		return
	}
	a.pendingSide = nil
	a.externalLeft = left
	a.saveLayout()
}
func (a *App) crossesEdge(x, dx int32) bool {
	w, _ := screenSize()
	return crossesToMac(a.externalLeft, x, dx, w, time.Now().After(a.crossAfter))
}

var toClient = user32.NewProc("ScreenToClient")
var setCursor = user32.NewProc("SetCursor")

func (a *App) screenGeometry() screenRow {
	var b rect
	getClientRect.Call(a.hwnd, uintptr(unsafe.Pointer(&b)))
	return screenGeometry(max(canvasWidth, b.right) - sidebar)
}
func (a *App) screenCursor() bool {
	if a.hwnd == 0 || a.page > 2 {
		return false
	}
	var p POINT
	procGetCursorPos.Call(uintptr(unsafe.Pointer(&p)))
	toClient.Call(a.hwnd, uintptr(unsafe.Pointer(&p)))
	if _, hit := a.screenGeometry().hit(p.X-sidebar, p.Y, a.externalLeft); !a.dragScreen && !hit {
		return false
	}
	id := uintptr(32649) // IDC_HAND
	if a.dragScreen {
		id = 32644
	} // IDC_SIZEWE
	h, _, _ := procLoadCursorW.Call(0, id)
	setCursor.Call(h)
	return true
}
func (a *App) screenDrag(msg uint32, x, y int32) bool {
	if !a.dragScreen && msg != WM_LBUTTONDOWN {
		return false
	}
	g := a.screenGeometry()
	switch msg {
	case WM_LBUTTONDOWN:
		left, hit := g.hit(x, y, a.externalLeft)
		if !hit {
			return false
		}
		a.dragScreen = true
		a.fromLeft = left
		a.dragStart = x
		a.dragOffset = 0
		setCapture.Call(a.hwnd)
		a.screenCursor()
	case WM_MOUSEMOVE:
		a.dragOffset, _ = g.drag(a.fromLeft, x-a.dragStart)
	case WM_LBUTTONUP, 0x215:
		a.dragScreen = false
		a.dragOffset = 0
		if msg == WM_LBUTTONUP {
			releaseCapture.Call()
			_, swap := g.drag(a.fromLeft, x-a.dragStart)
			if swap {
				next := !a.externalLeft
				a.pendingSide = &next
				a.externalLeft = next
				a.saveLayout()
				a.requestPendingSide()
			}
		}
	}
	invalidate.Call(a.hwnd, 0, 0)
	return true
}

// Draw the bezel, desktop pedestal or laptop hinge, and grab dots separately.
func (a *App) monitor(dc uintptr, cx, width int32, ext, lifted bool) {
	title, accent, bg := "MacBook", iris, rgb(59, 51, 111)
	y, height := int32(309), int32(61)
	shell := rgb(130, 146, 173)
	if ext {
		y, height = 294, 69
		title, accent, bg = "Windows", blue, rgb(24, 73, 102)
		if a.mode == "mac" {
			title = "Mac 外屏"
		}
	} else {
		width -= 14
		if a.synced && !a.lidOpen {
			title = "Mac 已合盖"
			bg = stroke
			accent = dim
		}
	}
	if lifted {
		y -= 6
		shell = accent
		pill(dc, box(cx-width/2-3, y+4, width+6, height+4), 11, rgb(9, 14, 23), rgb(9, 14, 23))
	}
	x := cx - width/2
	pill(dc, box(x, y, width, height), 8, shell, shell)
	pill(dc, box(x+2, y+2, width-4, height-4), 7, rgb(13, 19, 32), rgb(13, 19, 32))
	pill(dc, box(x+5, y+5, width-10, height-10), 5, bg, bg)
	for i := int32(0); i < 4; i++ {
		pill(dc, box(cx-11+i*6, y+13, 4, 4), 2, accent, accent)
	}
	label(dc, a.fontBody, ink, box(x+6, y+height/2-7, width-12, 26), title, 1)
	if ext {
		pill(dc, box(cx-5, y+height, 10, 10), 1, shell, shell)
		pill(dc, box(cx-26, y+height+9, 52, 5), 2, shell, shell)
	} else {
		pill(dc, box(x-7, y+height, width+14, 7), 3, shell, shell)
		pill(dc, box(cx-14, y+height, 28, 3), 1, panel, panel)
	}
}
func (a *App) drawLayout(dc uintptr, w int32) {
	pill(dc, box(24, 256, w-48, 136), 13, panel, stroke)
	g := screenGeometry(w)
	_, swap := g.drag(a.fromLeft, a.dragOffset)
	hint, tint := "按住任一显示器，左右拖动", blue
	if a.pendingSide != nil {
		hint = "等待 Mac 同步 · 可拖动调整"
		tint = amber
	}
	if a.dragScreen {
		hint = "拖过中线即可互换"
		if swap {
			hint = "松开交换位置"
			tint = mint
		}
	}
	label(dc, a.fontBody, ink, box(44, 262, 76, 25), "屏幕排列", 0)
	label(dc, a.fontBody, tint, box(124, 262, w/2-137, 25), hint, 0)
	pill(dc, box(w/2+9, 272, 1, 104), 0, stroke, stroke)
	if !a.dragScreen {
		label(dc, a.fontTitle, dim, box(g.center-22, 313, 44, 38), "↔", 1)
	}
	for _, left := range []bool{!a.fromLeft, a.fromLeft} {
		cx := g.centerX(left)
		lifted := a.dragScreen && left == a.fromLeft
		if lifted {
			cx += a.dragOffset
		} else if swap {
			cx = g.centerX(!left)
		}
		a.monitor(dc, cx, g.width, left == a.externalLeft, lifted)
	}
	label(dc, a.fontBody, ink, box(w/2+31, 262, 144, 25), "鼠标连接", 0)
	for i, m := range [][2]string{{"Mac 鼠标", a.macMouse}, {"Win 鼠标", a.winMouse}} {
		y := 296 + int32(i)*44
		color := iris
		if i == 1 {
			color = blue
		}
		pill(dc, box(w/2+32, y+12, 7, 7), 3, color, color)
		label(dc, a.fontBody, dim, box(w/2+49, y, 85, 30), m[0], 0)
		label(dc, a.fontBody, ink, box(w/2+137, y, w/2-174, 30), m[1], 0)
	}
}
