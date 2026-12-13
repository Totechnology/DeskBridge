package main

import (
	"fmt"
	"math"
	"os"
	"path/filepath"
	"syscall"
	"time"
	"unsafe"
)

// OLE IDropTarget for the x64 UI thread. POINTL is passed in one 64-bit slot.
// CF_HDROP is copied before ReleaseStgMedium. Never request a MOVE effect.
var (
	ole           = syscall.NewLazyDLL("ole32.dll")
	oleInit       = ole.NewProc("OleInitialize")
	oleEnd        = ole.NewProc("OleUninitialize")
	registerDrop  = ole.NewProc("RegisterDragDrop")
	revokeDrop    = ole.NewProc("RevokeDragDrop")
	releaseMedium = ole.NewProc("ReleaseStgMedium")
	setTimer      = user32.NewProc("SetTimer")
	killTimer     = user32.NewProc("KillTimer")
	dropTable     = [7]uintptr{syscall.NewCallback(dropQuery), syscall.NewCallback(dropRef), syscall.NewCallback(dropRelease), syscall.NewCallback(dropEnter), syscall.NewCallback(dropOver), syscall.NewCallback(dropLeave), syscall.NewCallback(dropCommit)}
	dropObject    = struct{ methods *[7]uintptr }{&dropTable}
)

type formatEtc struct {
	format uint16
	target uintptr
	aspect uint32
	index  int32
	medium uint32
}
type stgMedium struct {
	medium        uint32
	data, release uintptr
}

const animTimer = 0x161

func dropQuery(this, iid, out uintptr) uintptr {
	if out == 0 || iid == 0 {
		return 0x80004003
	}
	p := (*uintptr)(unsafe.Pointer(out))
	*p = 0
	guid := *(*syscall.GUID)(unsafe.Pointer(iid))
	tail := [8]byte{0xc0, 0, 0, 0, 0, 0, 0, 0x46}
	if guid.Data2 != 0 || guid.Data3 != 0 || guid.Data4 != tail || (guid.Data1 != 0 && guid.Data1 != 0x122) {
		return 0x80004002
	}
	*p = this
	return 0
}

// Process-lifetime singleton, rooted until the message loop exits.
func dropRef(this uintptr) uintptr     { return 2 }
func dropRelease(this uintptr) uintptr { return 1 }
func dropData(data uintptr, medium *stgMedium) bool {
	if data == 0 {
		return false
	}
	methods := *(**[6]uintptr)(unsafe.Pointer(data))
	format := formatEtc{format: 15, aspect: 1, index: -1, medium: 1}
	var hr uintptr
	if medium == nil {
		hr, _, _ = syscall.SyscallN(methods[5], data, uintptr(unsafe.Pointer(&format)))
	} else {
		hr, _, _ = syscall.SyscallN(methods[3], data, uintptr(unsafe.Pointer(&format)), uintptr(unsafe.Pointer(medium)))
	}
	return int32(hr) == 0
}
func dropEnter(this, data, keys, point, effect uintptr) uintptr {
	a := globalApp
	a.hoverFiles = dropData(data, nil)
	if a.hoverFiles {
		a.animate()
	}
	return dropOver(this, keys, point, effect)
}
func dropOver(this, keys, point, effect uintptr) uintptr {
	if effect == 0 {
		return 0x80004003
	}
	p := (*uint32)(unsafe.Pointer(effect))
	if globalApp.hoverFiles && globalApp.lan.IsConnected() && globalApp.synced {
		*p &= 1
	} else {
		*p = 0
	}
	return 0
}
func dropLeave(this uintptr) uintptr {
	globalApp.hoverFiles = false
	invalidate.Call(globalApp.hwnd, 0, 0)
	return 0
}
func dropCommit(this, data, keys, point, effect uintptr) uintptr {
	if effect == 0 {
		return 0x80004003
	}
	p := (*uint32)(unsafe.Pointer(effect))
	allowed := *p&1 != 0
	*p = 0
	dropLeave(this)
	var medium stgMedium
	if allowed && dropData(data, &medium) {
		defer releaseMedium.Call(uintptr(unsafe.Pointer(&medium)))
		if medium.medium == 1 && medium.data != 0 && globalApp.takeDrop(medium.data) {
			*p = 1
		}
	}
	return 0
}
func (a *App) enableDrops() {
	hr, _, _ := oleInit.Call(0)
	if int32(hr) >= 0 {
		hr, _, _ = registerDrop.Call(a.hwnd, uintptr(unsafe.Pointer(&dropObject)))
		if int32(hr) >= 0 {
			a.oleDrop = true
			return
		}
		oleEnd.Call()
	}
	procDragAcceptFiles.Call(a.hwnd, 1)
}
func (a *App) disableDrops() {
	if a.oleDrop {
		revokeDrop.Call(a.hwnd)
		oleEnd.Call()
		a.oleDrop = false
	}
}
func (a *App) takeDrop(h uintptr) bool {
	n, _, _ := procDragQueryFileW.Call(h, 0xffffffff, 0, 0)
	var paths []string
	for i := uintptr(0); i < n; i++ {
		size, _, _ := procDragQueryFileW.Call(h, i, 0, 0)
		if size == 0 || size > 32767 {
			continue
		}
		buf := make([]uint16, size+1)
		got, _, _ := procDragQueryFileW.Call(h, i, uintptr(unsafe.Pointer(&buf[0])), size+1)
		if got == size {
			paths = append(paths, syscall.UTF16ToString(buf))
		}
	}
	return a.enqueueFiles(paths)
}
func (a *App) enqueueFiles(paths []string) bool {
	if !a.lan.IsConnected() || !a.synced {
		a.transferUpdate("请先连接 Mac", -1, 0)
		return false
	}
	before := len(a.fileQueue)
	for _, path := range paths {
		if info, e := os.Stat(path); e == nil && info.Mode().IsRegular() {
			a.fileQueue = append(a.fileQueue, path)
		} else {
			a.appendLog("FILE", "已跳过文件夹或不可读项目 · "+filepath.Base(path))
		}
	}
	if len(a.fileQueue) == before {
		a.transferUpdate("请拖入普通文件", -1, 0)
		return false
	}
	a.nextFile()
	return true
}
func (a *App) nextFile() {
	if a.fileBusy || len(a.fileQueue) == 0 {
		return
	}
	path := a.fileQueue[0]
	a.fileQueue = a.fileQueue[1:]
	a.fileBusy = true
	a.transferUpdate("正在发送 · "+filepath.Base(path), 0, 0)
	go func() {
		a.lan.SendFile(path)
		a.postUI(func() { a.fileBusy = false; a.nextFile() })
	}()
}
func (a *App) animate() {
	a.animationStart = time.Now()
	a.animating = true
	setTimer.Call(a.hwnd, animTimer, 25, 0)
	invalidate.Call(a.hwnd, 0, 0)
}
func (a *App) tickAnimation() {
	if !a.hoverFiles && time.Since(a.animationStart) > 1300*time.Millisecond {
		killTimer.Call(a.hwnd, animTimer)
		a.animating = false
	}
	invalidate.Call(a.hwnd, 0, 0)
}
func (a *App) transferUpdate(name string, pct int, mbps float64) {
	a.filePct = pct
	switch {
	case pct < 0:
		a.fileText = "未完成 · " + name
		a.appendLog("FILE", a.fileText)
		a.animate()
	case pct == 100:
		a.fileText = "✓ " + name
		a.appendLog("FILE", a.fileText)
		a.animate()
	case pct == 0:
		a.fileText = name
		a.animate()
	default:
		a.fileText = fmt.Sprintf("%d%%  %.1f MB/s  %s", pct, mbps, name)
	}
	invalidate.Call(a.hwnd, 0, 0)
}
func (a *App) drawTransfer(dc uintptr, w int32) {
	color, bg, edge := dim, panel, stroke
	title := "桌面快传"
	elapsed := time.Since(a.animationStart).Seconds()
	if a.hoverFiles {
		title = "↓  松开即送达 Mac 桌面"
		color = blue
		edge = blue
		if !a.lan.IsConnected() || !a.synced {
			title = "请先连接 Mac"
			color = amber
			edge = amber
		}
		bg = rgb(29, 55, 78)
	} else if a.filePct == 100 {
		color = mint
		title = "✓  传输完成"
		if a.animating {
			bg = rgb(22, 64, 61)
			edge = mint
		}
	} else if a.filePct < 0 {
		color = amber
		title = "传输未完成"
	} else if a.fileBusy {
		title = "正在发送"
		color = blue
	}
	pill(dc, box(24, 402, w/2-30, 96), 13, bg, edge)
	y := int32(414)
	if a.animating {
		if a.hoverFiles {
			y += int32(4 * math.Sin(8*elapsed))
		} else {
			y -= int32(8 * math.Sin(12*elapsed) * math.Exp(-4*elapsed))
		}
	}
	label(dc, a.fontBody, color, box(46, y, w/2-205, 25), title, 0)
	detail := a.fileText
	if a.hoverFiles {
		detail = "自动保存，无需对方操作"
		if !a.synced || !a.lan.IsConnected() {
			detail = "连接后再拖入文件"
		}
	}
	label(dc, a.fontBody, ink, box(46, 446, w/2-205, 28), detail, 0)
	length := w/2 - 76
	pill(dc, box(46, 482, length, 4), 2, stroke, stroke)
	if a.hoverFiles || (a.animating && a.filePct == 0 && a.fileBusy) {
		x := 46 + int32(float64(length-54)*(1-math.Cos(elapsed*5))/2)
		pill(dc, box(x, 482, 54, 4), 2, color, color)
	} else if a.filePct > 0 {
		bar := length * int32(a.filePct) / 100
		if a.filePct == 100 && a.animating {
			bar = int32(float64(bar) * min(1, elapsed*3))
		}
		pill(dc, box(46, 482, max(2, bar), 4), 2, color, color)
	}
}
