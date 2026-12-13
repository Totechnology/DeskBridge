package main

import (
	"fmt"
	"time"
)

type DDCRequest struct {
	Code, Target byte
	ID           uint64
}

type DDCReport struct {
	ID      uint64 `json:"requestID"`
	Success bool   `json:"success"`
	Written bool   `json:"written"`
	Before  int    `json:"beforeVCP"`
	After   int    `json:"afterVCP"`
	Target  int    `json:"appliedVCP"`
	Message string `json:"message"`
}

// Some monitors disconnect the DP AUX channel as soon as they select HDMI.
// A write accepted by the driver is not proof of the selected input.
func switchInput(req DDCRequest, read func() int, write func(byte) bool, current func() bool, pause func(time.Duration)) (DDCReport, bool) {
	r := DDCReport{ID: req.ID, Target: int(req.Target), Before: -1, After: -1}
	if req.Code != 0x60 || req.Target == 0 || !current() {
		return r, false
	}
	r.Before = read()
	for _, delay := range []time.Duration{650, 1100, 1650} {
		if !current() {
			return r, false
		}
		r.Written = write(req.Target) || r.Written
		pause(delay * time.Millisecond)
		if !current() {
			return r, false
		}
		r.After = read()
		if r.After < 0 && r.Written {
			// An input change can take the DP AUX channel offline.
			pause(550 * time.Millisecond)
			if !current() {
				return r, false
			}
			r.After = read()
		}
		if r.After == r.Target && r.Target >= 17 {
			// A monitor without a stable HDMI link may fall back to DP.
			pause(1100 * time.Millisecond)
			if !current() {
				return r, false
			}
			r.After = read()
		}
		r.Success = r.After == r.Target
		if r.Success || (r.After < 0 && r.Written) {
			break
		}
	}
	switch {
	case r.Success:
		r.Message = fmt.Sprintf("显示器已确认输入源 VCP %d", r.Target)
	case r.After > 0:
		r.Message = fmt.Sprintf("目标 VCP %d，显示器仍返回 %d，请检查输入端口", r.Target, r.After)
	case r.Written:
		r.Message = fmt.Sprintf("已写入 VCP %d，切源后无法读回", r.Target)
	default:
		r.Message = "无法确认输入源，请检查显示器 DDC/CI 开关和连接"
	}
	return r, current()
}

func computeRouting(connected bool, mode string, lidOpen bool, focus string) (forwardToMac, allowLeftCross bool) {
	if !connected {
		return false, false
	}
	return mode == "mac" || focus == "mac", mode == "win" && lidOpen && focus == "win"
}

func canEnterMac(allowed bool, x, dx int32, ready bool) bool {
	return allowed && ready && dx < 0 && int64(x)+int64(dx) <= 1
}
