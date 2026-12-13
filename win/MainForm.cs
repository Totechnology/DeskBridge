using System.Drawing.Imaging;
using Microsoft.Win32;

namespace DeskBridgeWin;

/// <summary>
/// DeskBridge Windows Companion:
/// - Dark Pro Mission Control status window + System Tray icon
/// - Instant WM_QUERYENDSESSION / WM_ENDSESSION shutdown notification to Mac
/// - Real-time KVM peripheral routing (Mchose 2.4G mouse + wired keyboard)
/// - Bidirectional clipboard &amp; 2.5G drag-and-drop file transfer
/// </summary>
public sealed class MainForm : Form
{
    private readonly LanClient _lan = new();
    private readonly KvmHookEngine _kvm = new();
    private readonly NotifyIcon _trayIcon;

    private string _mode = "mac";
    private bool _lidOpen = true;
    private string _focus = "mac";
    private int _lastClipboardHash;

    // UI Controls
    private readonly Label _lblHeroTitle = new();
    private readonly Label _lblHeroSub = new();
    private readonly Label _lblFocusBadge = new();
    private readonly Label _lblLanStatus = new();
    private readonly Label _lblPeriphRoute = new();
    private readonly Label _lblFileStatus = new();
    private readonly ProgressBar _fileProgress = new();
    private readonly TextBox _txtMacIp = new();
    private readonly ListBox _logBox = new();

    public MainForm()
    {
        Text = "DeskBridge Win — 2.5G 硬件协同守护端";
        Size = new Size(760, 560);
        MinimumSize = new Size(680, 500);
        StartPosition = FormStartPosition.CenterScreen;
        BackColor = Color.FromArgb(18, 20, 26);
        ForeColor = Color.FromArgb(236, 240, 248);
        Font = new Font("Segoe UI", 9.5f);
        AllowDrop = true;
        var appIcon = Icon.ExtractAssociatedIcon(Application.ExecutablePath) ?? SystemIcons.Application;
        Icon = appIcon;

        BuildLayout();

        // System Tray
        _trayIcon = new NotifyIcon
        {
            Icon = appIcon,
            Text = "DeskBridge Win · 2.5G 协同中",
            Visible = true,
            ContextMenuStrip = BuildTrayMenu()
        };
        _trayIcon.DoubleClick += (_, _) => { Show(); WindowState = FormWindowState.Normal; Activate(); };

        // Drag & Drop Files anywhere onto the window to send over 2.5G LAN
        DragEnter += (_, e) =>
        {
            if (e.Data?.GetDataPresent(DataFormats.FileDrop) == true)
                e.Effect = DragDropEffects.Copy;
        };
        DragDrop += (_, e) =>
        {
            if (e.Data?.GetData(DataFormats.FileDrop) is string[] files)
            {
                foreach (var f in files)
                    if (File.Exists(f)) _ = _lan.SendFileAsync(f);
            }
        };

        // Minimize to tray instead of quitting
        FormClosing += (_, e) =>
        {
            if (e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                Hide();
            }
        };

        SystemEvents.SessionEnding += (_, _) =>
        {
            _lan.SendShutdownSync();
        };

        WireEngines();
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Win32Native.AddClipboardFormatListener(Handle);
        _kvm.Start();
        _lan.Start();
        AppendLog("SYS", "Windows 守护端已启动 · 正在自动发现 2.5G 局域网内的 MacBook...");
    }

    protected override void WndProc(ref Message m)
    {
        // Critical acceptance scenario: notify Mac immediately when Windows begins shutting down!
        if (m.Msg == Win32Native.WM_QUERYENDSESSION || m.Msg == Win32Native.WM_ENDSESSION)
        {
            _lan.SendShutdownSync();
        }
        else if (m.Msg == Win32Native.WM_CLIPBOARDUPDATE)
        {
            HandleLocalClipboardChange();
        }
        base.WndProc(ref m);
    }

    private void WireEngines()
    {
        _lan.Connected += ip => Ui(() =>
        {
            _lblLanStatus.Text = $"2.5G LAN 已连接 · Mac: {ip}";
            _lblLanStatus.ForeColor = Color.FromArgb(52, 211, 153);
            _trayIcon.Text = $"DeskBridge Win · 已连 Mac ({ip})";
            RefreshStatusUi();
        });

        _lan.Disconnected += reason => Ui(() =>
        {
            _lblLanStatus.Text = $"未连接 · {reason}";
            _lblLanStatus.ForeColor = Color.FromArgb(251, 191, 36);
            _kvm.UpdateRouting(false, false);
            RefreshStatusUi();
        });

        _lan.RttMeasured += rtt => Ui(() =>
        {
            _lblLanStatus.Text = $"2.5G LAN 在线 · Mac: {_lan.ConnectedMacIp} · {rtt:F2} ms";
        });

        _lan.StateSynced += st => Ui(() =>
        {
            _mode = st.mode;
            _lidOpen = st.lidOpen;
            _focus = st.focus;
            ApplyKvmRouting();
            RefreshStatusUi();
            AppendLog("SYNC", $"同步状态：mode={_mode}, lidOpen={_lidOpen}, focus={_focus}");
        });

        _lan.FocusChanged += fc => Ui(() =>
        {
            _focus = fc.focus;
            if (_focus == "win")
                _kvm.WarpCursorToLeftEdge(fc.entryY);
            ApplyKvmRouting();
            RefreshStatusUi();
        });

        _lan.RemoteMouseMove += (dx, dy) => _kvm.InjectMouseMove(dx, dy);
        _lan.RemoteMouseButton += (btn, down) => _kvm.InjectMouseButton(btn, down);
        _lan.RemoteMouseScroll += (dx, dy) => _kvm.InjectMouseScroll(dx, dy);
        _lan.RemoteKeyEvent += (hid, down) => _kvm.InjectKeyEvent(hid, down);

        _lan.RemoteClipboardText += text => Ui(() =>
        {
            _lastClipboardHash = text.GetHashCode();
            try { Clipboard.SetText(text); } catch { }
            AppendLog("CLIP", "已接收 Mac 剪贴板文本");
        });

        _lan.RemoteClipboardPng += png => Ui(() =>
        {
            _lastClipboardHash = png.Length;
            try
            {
                using var ms = new MemoryStream(png);
                using var img = Image.FromStream(ms);
                Clipboard.SetImage(img);
            }
            catch { }
            AppendLog("CLIP", $"已接收 Mac 剪贴板图片 ({png.Length / 1024} KB)");
        });

        _lan.DdcRequested += (vcp, val) =>
        {
            bool ok = Win32Native.TrySetMonitorVcp(vcp, val);
            Ui(() => AppendLog("DDC", $"执行 Mac 委派的 DDC 切源 (VCP 0x{vcp:X2} -> {val}): {(ok ? "成功" : "显示器未响应")}"));
        };

        _lan.FileTransferProgress += (name, pct, mbps) => Ui(() =>
        {
            _lblFileStatus.Text = $"{name} · {pct}% · {mbps:F1} MB/s";
            _fileProgress.Value = Math.Clamp(pct, 0, 100);
        });

        _lan.Log += (tag, msg) => Ui(() => AppendLog(tag, msg));

        // Outbound KVM hooks (Mchose 2.4G mouse + wired keyboard -> Mac)
        _kvm.CrossedToMac += normY => Ui(() =>
        {
            if (_mode == "win" && _lidOpen && _lan.IsConnected)
            {
                _focus = "mac";
                ApplyKvmRouting();
                _lan.SendFocusChange("mac", normY);
                RefreshStatusUi();
                AppendLog("KVM", "鼠标跨入 Mac 内屏，迈从/有线键盘已转发至 Mac");
            }
        });
        _kvm.ForwardMouseMove += (dx, dy) => _lan.SendMouseMove(dx, dy);
        _kvm.ForwardMouseButton += (btn, down) => _lan.SendMouseButton(btn, down);
        _kvm.ForwardMouseScroll += (dx, dy) => _lan.SendMouseScroll(dx, dy);
        _kvm.ForwardKeyEvent += (hid, down, mods) => _lan.SendKeyEvent(hid, down, mods);
    }

    private void ApplyKvmRouting()
    {
        if (!_lan.IsConnected)
        {
            _kvm.UpdateRouting(false, false);
            return;
        }
        // Forward Mchose 2.4G mouse + wired keyboard to Mac whenever focus is on Mac (including Mac mode!)
        bool forwardToMac = _focus == "mac" || _mode == "mac";
        // Only allow crossing left edge into Mac when in Win + Lid Open mode!
        bool allowLeftCross = _mode == "win" && _lidOpen && _focus == "win";
        _kvm.UpdateRouting(forwardToMac, allowLeftCross);
    }

    private void HandleLocalClipboardChange()
    {
        if (!_lan.IsConnected) return;
        try
        {
            if (Clipboard.ContainsText())
            {
                string text = Clipboard.GetText();
                if (!string.IsNullOrEmpty(text) && text.GetHashCode() != _lastClipboardHash)
                {
                    _lastClipboardHash = text.GetHashCode();
                    _lan.SendClipboardText(text);
                }
            }
            else if (Clipboard.ContainsImage())
            {
                using var img = Clipboard.GetImage();
                if (img != null)
                {
                    using var ms = new MemoryStream();
                    img.Save(ms, ImageFormat.Png);
                    var bytes = ms.ToArray();
                    if (bytes.Length != _lastClipboardHash)
                    {
                        _lastClipboardHash = bytes.Length;
                        _lan.SendClipboardPng(bytes);
                    }
                }
            }
        }
        catch { }
    }

    private void RefreshStatusUi()
    {
        bool isWin = _mode == "win";
        _lblHeroTitle.Text = isWin
            ? "当前运行态：Win 模式 · DP 1.4 正在输出"
            : "当前运行态：Mac 模式 · 外接屏已切至 HDMI 2.1";
        _lblHeroSub.Text = $"MacBook 屏盖：{(_lidOpen ? "开盖" : "合盖")} · 关机自动回切保护：已挂载 (WM_QUERYENDSESSION)";
        _lblFocusBadge.Text = _focus == "win" ? "当前焦点：Windows 外接屏" : "当前焦点：MacBook";
        _lblFocusBadge.ForeColor = _focus == "win" ? Color.FromArgb(56, 189, 248) : Color.FromArgb(129, 140, 248);
        _lblPeriphRoute.Text = (_focus == "mac" || _mode == "mac")
            ? "迈从 2.4G 鼠标 + 有线键盘 → 正在经 2.5G LAN 转发至 Mac"
            : "迈从 2.4G 鼠标 + 有线键盘 → 本地控制 Windows（左边缘" + (_lidOpen ? "可跨入 Mac" : "已锁定") + "）";
    }

    private void BuildLayout()
    {
        var root = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            Padding = new Padding(16),
            RowCount = 5,
            ColumnCount = 1
        };
        root.RowStyles.Add(new RowStyle(SizeType.Absolute, 96));
        root.RowStyles.Add(new RowStyle(SizeType.Absolute, 58));
        root.RowStyles.Add(new RowStyle(SizeType.Absolute, 68));
        root.RowStyles.Add(new RowStyle(SizeType.Absolute, 52));
        root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

        // 1. Hero Status Card
        var hero = new Panel { Dock = DockStyle.Fill, BackColor = Color.FromArgb(26, 30, 40), Padding = new Padding(14) };
        _lblHeroTitle.Text = "等待连接 MacBook 主控端...";
        _lblHeroTitle.Font = new Font("Segoe UI", 12.5f, FontStyle.Bold);
        _lblHeroTitle.AutoSize = true;
        _lblHeroTitle.Location = new Point(14, 12);

        _lblHeroSub.Text = "2.5G 局域网自动发现中 · 关机自动回切钩子已就绪";
        _lblHeroSub.ForeColor = Color.FromArgb(156, 163, 175);
        _lblHeroSub.AutoSize = true;
        _lblHeroSub.Location = new Point(14, 42);

        _lblFocusBadge.Text = "当前焦点：待同步";
        _lblFocusBadge.Font = new Font("Segoe UI", 10f, FontStyle.Bold);
        _lblFocusBadge.ForeColor = Color.FromArgb(56, 189, 248);
        _lblFocusBadge.AutoSize = true;
        _lblFocusBadge.Location = new Point(14, 66);

        hero.Controls.AddRange(new Control[] { _lblHeroTitle, _lblHeroSub, _lblFocusBadge });
        root.Controls.Add(hero, 0, 0);

        // 2. LAN & Peripheral Routing Strip
        var mid = new Panel { Dock = DockStyle.Fill, BackColor = Color.FromArgb(24, 27, 35), Padding = new Padding(12, 8, 12, 8), Margin = new Padding(0, 8, 0, 0) };
        _lblLanStatus.Text = "2.5G LAN 自动发现中 (UDP 47892)...";
        _lblLanStatus.ForeColor = Color.FromArgb(251, 191, 36);
        _lblLanStatus.AutoSize = true;
        _lblLanStatus.Location = new Point(12, 8);

        _lblPeriphRoute.Text = "迈从 2.4G 鼠标 + 有线键盘 → 本地控制 Windows";
        _lblPeriphRoute.ForeColor = Color.FromArgb(209, 213, 219);
        _lblPeriphRoute.AutoSize = true;
        _lblPeriphRoute.Location = new Point(12, 30);

        mid.Controls.AddRange(new Control[] { _lblLanStatus, _lblPeriphRoute });
        root.Controls.Add(mid, 0, 1);

        // 3. 2.5G File Transfer Drop Bar
        var ftPanel = new Panel { Dock = DockStyle.Fill, BackColor = Color.FromArgb(24, 27, 35), Padding = new Padding(12, 8, 12, 8), Margin = new Padding(0, 8, 0, 0) };
        _lblFileStatus.Text = "拖入任意文件到此窗口，通过 2.5G 局域网直传 MacBook";
        _lblFileStatus.AutoSize = true;
        _lblFileStatus.Location = new Point(12, 8);

        var btnPick = new Button
        {
            Text = "选择文件发往 Mac",
            FlatStyle = FlatStyle.Flat,
            BackColor = Color.FromArgb(56, 189, 248),
            ForeColor = Color.Black,
            Size = new Size(136, 26),
            Anchor = AnchorStyles.Top | AnchorStyles.Right,
            Location = new Point(570, 6)
        };
        btnPick.Click += (_, _) =>
        {
            using var dlg = new OpenFileDialog { Multiselect = true };
            if (dlg.ShowDialog() == DialogResult.OK)
                foreach (var f in dlg.FileNames) _ = _lan.SendFileAsync(f);
        };

        _fileProgress.Location = new Point(12, 38);
        _fileProgress.Size = new Size(694, 14);
        _fileProgress.Anchor = AnchorStyles.Left | AnchorStyles.Right | AnchorStyles.Top;
        ftPanel.Controls.AddRange(new Control[] { _lblFileStatus, btnPick, _fileProgress });
        root.Controls.Add(ftPanel, 0, 2);

        // 4. Optional Manual Mac IP override
        var ipPanel = new FlowLayoutPanel { Dock = DockStyle.Fill, Margin = new Padding(0, 8, 0, 0), BackColor = Color.Transparent };
        ipPanel.Controls.Add(new Label { Text = "手动指定 Mac IP (留空则自动发现):", AutoSize = true, Padding = new Padding(0, 6, 6, 0), ForeColor = Color.FromArgb(156, 163, 175) });
        _txtMacIp.Width = 170;
        _txtMacIp.BackColor = Color.FromArgb(30, 34, 45);
        _txtMacIp.ForeColor = Color.White;
        _txtMacIp.BorderStyle = BorderStyle.FixedSingle;
        var btnApplyIp = new Button { Text = "应用 IP", FlatStyle = FlatStyle.Flat, BackColor = Color.FromArgb(55, 65, 81), ForeColor = Color.White, Height = 26 };
        btnApplyIp.Click += (_, _) =>
        {
            _lan.ManualMacIp = _txtMacIp.Text.Trim();
            AppendLog("LAN", string.IsNullOrEmpty(_lan.ManualMacIp) ? "已切换为局域网自动发现" : $"已指定 Mac IP: {_lan.ManualMacIp}");
        };
        ipPanel.Controls.Add(_txtMacIp);
        ipPanel.Controls.Add(btnApplyIp);
        root.Controls.Add(ipPanel, 0, 3);

        // 5. Real-time Event Log
        _logBox.Dock = DockStyle.Fill;
        _logBox.BackColor = Color.FromArgb(13, 15, 20);
        _logBox.ForeColor = Color.FromArgb(203, 213, 225);
        _logBox.Font = new Font("Consolas", 9f);
        _logBox.BorderStyle = BorderStyle.FixedSingle;
        root.Controls.Add(_logBox, 0, 4);

        Controls.Add(root);
    }

    private ContextMenuStrip BuildTrayMenu()
    {
        var menu = new ContextMenuStrip();
        menu.Items.Add("打开状态主控台", null, (_, _) => { Show(); WindowState = FormWindowState.Normal; Activate(); });
        menu.Items.Add("立即发送关机回切测试", null, (_, _) => _lan.SendShutdownSync());
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("退出 DeskBridge Win", null, (_, _) =>
        {
            _trayIcon.Visible = false;
            Application.Exit();
        });
        return menu;
    }

    private void AppendLog(string tag, string msg)
    {
        string line = $"[{DateTime.Now:HH:mm:ss}] [{tag}] {msg}";
        _logBox.Items.Insert(0, line);
        if (_logBox.Items.Count > 80) _logBox.Items.RemoveAt(_logBox.Items.Count - 1);
    }

    private void Ui(Action action)
    {
        if (IsDisposed) return;
        if (InvokeRequired) BeginInvoke(action);
        else action();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            Win32Native.RemoveClipboardFormatListener(Handle);
            _kvm.Dispose();
            _lan.Dispose();
            _trayIcon.Dispose();
        }
        base.Dispose(disposing);
    }
}
