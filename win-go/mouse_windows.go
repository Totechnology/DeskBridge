package main

import (
	"sort"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

var (
	rawList       = user32.NewProc("GetRawInputDeviceList")
	rawInfo       = user32.NewProc("GetRawInputDeviceInfoW")
	configMgr     = syscall.NewLazyDLL("cfgmgr32.dll")
	locateNode    = configMgr.NewProc("CM_Locate_DevNodeW")
	getParentNode = configMgr.NewProc("CM_Get_Parent")
	getNodeID     = configMgr.NewProc("CM_Get_Device_IDW")
	getNodeProp   = configMgr.NewProc("CM_Get_DevNode_PropertyW")
)

type rawDevice struct {
	handle uintptr
	kind   uint32
}
type devPropKey struct {
	guid syscall.GUID
	pid  uint32
}

var busName = devPropKey{syscall.GUID{Data1: 0x540b947e, Data2: 0x8b40, Data3: 0x45bc, Data4: [8]byte{0xa8, 0xa2, 0x6a, 0x0b, 0x89, 0x4c, 0xbd, 0xa2}}, 4}

// Follow just this live mouse's parent chain. A paired Bluetooth device
// without a Raw Input handle is not a connected mouse.
func rawMouseKind(h uintptr) string {
	var path [1024]uint16
	n := uint32(len(path))
	rc, _, _ := rawInfo.Call(h, 0x20000007, uintptr(unsafe.Pointer(&path[0])), uintptr(unsafe.Pointer(&n)))
	if uint32(rc) == 0xffffffff {
		return "检测失败"
	}
	parts := strings.Split(strings.TrimPrefix(strings.ToUpper(syscall.UTF16ToString(path[:])), `\\?\`), "#")
	if len(parts) < 3 || parts[0] != "HID" {
		return ""
	}
	id := strings.Join(parts[:3], `\`)
	if strings.Contains(id, "RDP_") || strings.Contains(id, "VIRTUAL") {
		return ""
	}
	var node uint32
	rc, _, _ = locateNode.Call(uintptr(unsafe.Pointer(&node)), uintptr(unsafe.Pointer(u16(id))), 0)
	if rc != 0 {
		return "连接方式未知"
	}
	bus, name := "", ""
	for i := 0; i < 6; i++ {
		var buf [512]uint16
		rc, _, _ = getNodeID.Call(uintptr(node), uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)), 0)
		if rc != 0 {
			break
		}
		parentID := strings.ToUpper(syscall.UTF16ToString(buf[:]))
		var dtype uint32
		size := uint32(unsafe.Sizeof(buf))
		rc, _, _ = getNodeProp.Call(uintptr(node), uintptr(unsafe.Pointer(&busName)), uintptr(unsafe.Pointer(&dtype)), uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&size)), 0)
		if rc == 0 && dtype == 18 {
			name += " " + syscall.UTF16ToString(buf[:])
		}
		if strings.HasPrefix(parentID, "BTH") || strings.Contains(parentID, "HID\\{00001812") {
			bus = "bluetooth"
			break
		}
		if strings.HasPrefix(parentID, "USB\\VID_") {
			bus = "usb"
			if !strings.Contains(parentID, "&MI_") {
				break
			}
		}
		if strings.HasPrefix(parentID, "ACPI\\") || strings.HasPrefix(parentID, "ROOT\\") || strings.HasPrefix(parentID, "VMBUS\\") {
			return ""
		}
		var parent uint32
		rc, _, _ = getParentNode.Call(uintptr(unsafe.Pointer(&parent)), uintptr(node), 0)
		if rc != 0 {
			break
		}
		node = parent
	}
	return mouseKind(bus, name)
}
func readMice() string {
	var n uint32
	stride := unsafe.Sizeof(rawDevice{})
	rc, _, _ := rawList.Call(0, uintptr(unsafe.Pointer(&n)), stride)
	if uint32(rc) == 0xffffffff || n > 4096 {
		return "检测失败"
	}
	if n == 0 {
		return "未连接"
	}
	devices := make([]rawDevice, n)
	rc, _, _ = rawList.Call(uintptr(unsafe.Pointer(&devices[0])), uintptr(unsafe.Pointer(&n)), stride)
	if rc > uintptr(len(devices)) {
		return "检测失败"
	}
	seen := map[string]bool{}
	var list []string
	for _, d := range devices[:rc] {
		if d.kind != 0 {
			continue
		}
		if label := rawMouseKind(d.handle); label != "" && !seen[label] {
			list = append(list, label)
			seen[label] = true
		}
	}
	if len(list) == 0 {
		return "未连接"
	}
	sort.Strings(list)
	return strings.Join(list, " / ")
}
func (a *App) watchMice() {
	for {
		label := readMice()
		a.postUI(func() {
			if a.winMouse != label {
				a.winMouse = label
				a.lan.SendFrame(buildFrame(MsgMouseStatus, []byte(label)))
				a.refreshUI()
			}
		})
		select {
		case <-time.After(2 * time.Second):
		case <-a.lan.stopCh:
			return
		}
	}
}
