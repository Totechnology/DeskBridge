package main

import "strings"

func mouseKind(bus, name string) string {
	bus, name = strings.ToLower(bus), strings.ToLower(name)
	has := func(keys ...string) bool {
		for _, key := range keys {
			if strings.Contains(name, key) {
				return true
			}
		}
		return false
	}
	if has("touchpad", "trackpad", "touch pad", "触摸板", "触控板", "keyboard", "virtual", "digitizer", "gamepad") {
		return ""
	}
	if bus == "bluetooth" {
		return "蓝牙"
	}
	if has("2.4g", "2.4 g", "unifying", "logi bolt") {
		return "2.4G 接收器"
	}
	if has("receiver", "dongle", "接收器", "wireless", "无线") {
		return "无线接收器"
	}
	if bus == "usb" {
		if has("wired", "有线", "cable") {
			return "有线 USB"
		}
		return "USB · 类型未确认"
	}
	return "连接方式未知"
}

func crossesToMac(left bool, x, dx, width int32, ready bool) bool {
	if !ready || width < 3 {
		return false
	}
	if left {
		return dx > 0 && int64(x)+int64(dx) >= int64(width)-2
	}
	return canEnterMac(true, x, dx, ready)
}

func windowsEntry(left bool, width int32) int32 {
	if left {
		return max(0, width-13)
	}
	return 12
}

// Use the same geometry for painting, hit-testing and committing the drop.
type screenRow struct{ center, span, width int32 }

func screenGeometry(w int32) screenRow {
	span := min(244, (w/2-28)/2)
	return screenRow{w/4 + 10, span, min(176, span-48)}
}
func (g screenRow) centerX(left bool) int32 {
	if left {
		return g.center - g.span/2
	}
	return g.center + (g.span+1)/2
}
func (g screenRow) hit(x, y int32, externalLeft bool) (bool, bool) {
	left := x < g.center
	half, top, bottom := g.width/2, int32(309), int32(378)
	if left == externalLeft {
		top = 294
	}
	cx := g.centerX(left)
	return left, x >= cx-half && x <= cx+half && y >= top && y <= bottom
}
func (g screenRow) drag(fromLeft bool, delta int32) (int32, bool) {
	sign := int32(1)
	if !fromLeft {
		sign = -1
	}
	d := max(0, min(g.span, sign*delta))
	return sign * d, 2*d >= g.span
}

func ackOK(ack byte, sent, size int64) bool { return ack == 6 && sent == size }
