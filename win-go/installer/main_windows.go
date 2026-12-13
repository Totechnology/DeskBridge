//go:build windows

package main

import (
	_ "embed"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"unsafe"
)

//go:embed payload/DeskBridgeWin.exe
var embeddedExe []byte

var (
	user32          = syscall.NewLazyDLL("user32.dll")
	procMessageBoxW = user32.NewProc("MessageBoxW")
)

const (
	MB_OK              = 0x00000000
	MB_OKCANCEL        = 0x00000001
	MB_ICONINFORMATION = 0x00000040
	MB_ICONERROR       = 0x00000010
	IDOK               = 1
)

func u16(s string) *uint16 {
	p, _ := syscall.UTF16PtrFromString(s)
	return p
}

func msgBox(title, text string, flags uintptr) int {
	r, _, _ := procMessageBoxW.Call(0, uintptr(unsafe.Pointer(u16(text))), uintptr(unsafe.Pointer(u16(title))), flags)
	return int(r)
}

func runHidden(name string, args ...string) {
	cmd := exec.Command(name, args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	_ = cmd.Run()
}

func main() {
	choice := msgBox(
		"DeskBridge Win 1.6.3 安装向导",
		"即将安装 DeskBridge Win v1.6.3 (2.5G 硬件协同守护端)：\n\n"+
			"• 安装路径：%LOCALAPPDATA%\\DeskBridgeWin\\DeskBridgeWin.exe\n"+
			"• 创建桌面快捷方式 & 开始菜单快捷方式\n"+
			"• 开启开机静默自启动后台常驻（支持单实例防重开、极速重连、文件直传桌面）\n"+
			"• 自动配置 2.5G 专用网络防火墙端口 (47890-47892)\n\n"+
			"点击「确定」立即安装并启动。",
		MB_OKCANCEL|MB_ICONINFORMATION,
	)
	if choice != IDOK {
		return
	}

	localAppData := os.Getenv("LOCALAPPDATA")
	if localAppData == "" {
		home, _ := os.UserHomeDir()
		localAppData = filepath.Join(home, "AppData", "Local")
	}
	installDir := filepath.Join(localAppData, "DeskBridgeWin")
	targetExe := filepath.Join(installDir, "DeskBridgeWin.exe")

	// Stop any running instance before overwriting
	runHidden("taskkill", "/F", "/IM", "DeskBridgeWin.exe")

	if err := os.MkdirAll(installDir, 0755); err != nil {
		msgBox("安装失败", "创建安装目录失败: "+err.Error(), MB_OK|MB_ICONERROR)
		return
	}
	if err := os.WriteFile(targetExe, embeddedExe, 0755); err != nil {
		msgBox("安装失败", "写入程序文件失败: "+err.Error(), MB_OK|MB_ICONERROR)
		return
	}

	// Register Auto-start in HKCU Run with --minimized for silent tray residency on Windows boot
	runHidden("reg", "add", `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`,
		"/v", "DeskBridgeWin", "/t", "REG_SZ", "/d", fmt.Sprintf(`"%s" --minimized`, targetExe), "/f")

	// Create Desktop & Start Menu shortcuts via PowerShell WScript.Shell
	psScript := fmt.Sprintf(`
$ws = New-Object -ComObject WScript.Shell
$desktop = [Environment]::GetFolderPath('Desktop')
$startMenu = [Environment]::GetFolderPath('Programs')
foreach ($dir in @($desktop, $startMenu)) {
  $sc = $ws.CreateShortcut((Join-Path $dir 'DeskBridge Win.lnk'))
  $sc.TargetPath = '%s'
  $sc.WorkingDirectory = '%s'
  $sc.IconLocation = '%s,0'
  $sc.Save()
}
`, targetExe, installDir, targetExe)
	runHidden("powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", psScript)

	// Attempt to add Windows Firewall rules (succeeds if elevated; ignored gracefully otherwise)
	runHidden("netsh", "advfirewall", "firewall", "add", "rule",
		"name=DeskBridge 2.5G LAN TCP", "dir=in", "action=allow", "protocol=TCP", "localport=47890-47891", "profile=private")
	runHidden("netsh", "advfirewall", "firewall", "add", "rule",
		"name=DeskBridge 2.5G LAN UDP", "dir=in", "action=allow", "protocol=UDP", "localport=47892", "profile=private")

	// Launch installed DeskBridgeWin.exe
	launch := exec.Command(targetExe)
	_ = launch.Start()

	msgBox(
		"安装完成",
		"DeskBridge Win 已成功安装并启动！\n\n"+
			"安装位置："+targetExe+"\n"+
			"已创建桌面快捷方式并启用开机自启。",
		MB_OK|MB_ICONINFORMATION,
	)
}
