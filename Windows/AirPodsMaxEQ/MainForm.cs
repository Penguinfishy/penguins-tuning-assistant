using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using Microsoft.Win32;
using NAudio.CoreAudioApi;

namespace AirPodsMaxEQ;

public sealed class MainForm : Form
{
    readonly AudioEngine engine = new();
    readonly Settings settings = Settings.Load();
    readonly bool startHidden;
    bool reallyExit, trayHintShown;

    readonly Button toggleBtn = new() { Height = 56, Dock = DockStyle.Top, Font = new Font("Segoe UI", 16, FontStyle.Bold), FlatStyle = FlatStyle.Flat };
    readonly TrackBar intensity = new() { Minimum = 0, Maximum = 100, TickFrequency = 10, Dock = DockStyle.Fill };
    readonly Label intensityLbl = new() { AutoSize = true, Anchor = AnchorStyles.Left };
    readonly GraphPanel graph = new() { Dock = DockStyle.Top, Height = 210 };
    readonly ComboBox inputBox = new() { DropDownStyle = ComboBoxStyle.DropDownList, Dock = DockStyle.Fill };
    readonly ComboBox outputBox = new() { DropDownStyle = ComboBoxStyle.DropDownList, Dock = DockStyle.Fill };
    readonly Button startBtn = new() { Text = "Start audio", Width = 120, Height = 32 };
    readonly Label status = new() { AutoSize = true, Anchor = AnchorStyles.Left, ForeColor = Color.DimGray };
    readonly CheckBox autoStart = new() { Text = "Start audio automatically when the app opens", AutoSize = true };
    readonly CheckBox autoRoute = new() { Text = "While running, make \"" + Routing.EqDeviceName + "\" the Windows output (puts the AirPods back on stop/exit)", AutoSize = true };
    readonly LinkLabel getCable = new() { Text = "No virtual cable found: install VB-Audio Virtual Cable (free), reboot, then press ↻", AutoSize = true, Visible = false };
    readonly CheckBox runAtLogin = new() { Text = "Run when Windows starts (in the tray)", AutoSize = true };
    readonly NotifyIcon tray = new() { Text = "AirPods Max EQ" };
    readonly ToolStripMenuItem trayToggle = new("EQ on");
    readonly Icon iconOn = MakeIcon(Color.FromArgb(0, 160, 90)), iconOff = MakeIcon(Color.Gray);

    const int HotkeyId = 1;
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";

    public MainForm(bool minimized)
    {
        startHidden = minimized;
        Text = "AirPods Max EQ";
        Font = new Font("Segoe UI", 9.5f);
        ClientSize = new Size(640, 700);
        MinimumSize = new Size(560, 660);
        Padding = new Padding(12);
        Icon = iconOn;

        // ---- layout ----
        var intensityRow = new TableLayoutPanel { Dock = DockStyle.Top, Height = 46, ColumnCount = 3 };
        intensityRow.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        intensityRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        intensityRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 52));
        intensityRow.Controls.Add(new Label { Text = "Strength", AutoSize = true, Anchor = AnchorStyles.Left }, 0, 0);
        intensityRow.Controls.Add(intensity, 1, 0);
        intensityRow.Controls.Add(intensityLbl, 2, 0);

        var devices = new TableLayoutPanel { Dock = DockStyle.Top, Height = 72, ColumnCount = 3 };
        devices.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        devices.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        devices.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        var refresh = new Button { Text = "↻", Width = 32, Height = 26 };
        devices.Controls.Add(new Label { Text = "EQ device (cable):", AutoSize = true, Anchor = AnchorStyles.Left }, 0, 0);
        devices.Controls.Add(inputBox, 1, 0);
        devices.Controls.Add(refresh, 2, 0);
        devices.Controls.Add(new Label { Text = "To (AirPods Max):", AutoSize = true, Anchor = AnchorStyles.Left }, 0, 1);
        devices.Controls.Add(outputBox, 1, 1);

        var runRow = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 40, WrapContents = false };
        runRow.Controls.Add(startBtn);
        runRow.Controls.Add(status);
        status.Margin = new Padding(8, 9, 0, 0);

        var opts = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 104, FlowDirection = FlowDirection.TopDown };
        opts.Controls.Add(getCable);
        opts.Controls.Add(autoRoute);
        opts.Controls.Add(autoStart);
        opts.Controls.Add(runAtLogin);

        var tools = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 38 };
        var renameBtn = new Button { Text = "Name the cable \"" + Routing.EqDeviceName + "\"", AutoSize = true };
        tools.Controls.Add(renameBtn);
        var soundBtn = new Button { Text = "Windows sound settings…", AutoSize = true };
        var apoBtn = new Button { Text = "Export Equalizer APO config…", AutoSize = true };
        tools.Controls.Add(soundBtn);
        tools.Controls.Add(apoBtn);

        var help = new Label
        {
            Dock = DockStyle.Top, Height = 64, ForeColor = Color.DimGray,
            Text = "Windows apps → \"" + Routing.EqDeviceName + "\" (the virtual cable) → this EQ → AirPods Max. " +
                   "Press Start and all Windows audio goes through the EQ; it is the last step before the headphones.\n" +
                   "Ctrl+Alt+E flips EQ on/off from anywhere. Both settings play at the same loudness, so the comparison is fair."
        };

        // Dock=Top stacks in reverse add order
        foreach (Control c in new Control[] { help, Spacer(4), tools, opts, runRow, devices, Spacer(8), graph, intensityRow, Spacer(6), toggleBtn })
            Controls.Add(c);

        // ---- tray ----
        var menu = new ContextMenuStrip();
        menu.Items.Add(trayToggle);
        menu.Items.Add("Show window", null, (_, _) => ShowFromTray());
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("Exit", null, (_, _) => { reallyExit = true; Close(); });
        tray.ContextMenuStrip = menu;
        tray.Visible = true;
        tray.DoubleClick += (_, _) => ShowFromTray();
        trayToggle.Click += (_, _) => SetEq(!engine.EqEnabled);

        // ---- events ----
        toggleBtn.Click += (_, _) => SetEq(!engine.EqEnabled);
        intensity.ValueChanged += (_, _) =>
        {
            engine.Intensity = intensity.Value / 100.0;
            graph.Intensity = engine.Intensity;
            intensityLbl.Text = intensity.Value + "%";
            settings.Intensity = intensity.Value;
        };
        refresh.Click += (_, _) => LoadDevices();
        startBtn.Click += (_, _) => { if (engine.Running) StopAudio(); else StartAudio(); };
        autoStart.CheckedChanged += (_, _) => settings.AutoStart = autoStart.Checked;
        autoRoute.CheckedChanged += (_, _) => settings.AutoRoute = autoRoute.Checked;
        renameBtn.Click += (_, _) => RenameCable();
        getCable.LinkClicked += (_, _) => System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("https://vb-audio.com/Cable/") { UseShellExecute = true });
        runAtLogin.CheckedChanged += (_, _) => SetRunAtLogin(runAtLogin.Checked);
        soundBtn.Click += (_, _) => System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("mmsys.cpl") { UseShellExecute = true });
        apoBtn.Click += (_, _) => ExportApo();
        engine.Stopped += msg => BeginInvoke(() => { RestoreDefault(); UpdateRunState(); status.Text = msg; status.ForeColor = Color.Firebrick; });

        // ---- initial state ----
        engine.EqEnabled = settings.EqOn;
        intensity.Value = Math.Clamp(settings.Intensity, 0, 100);
        engine.Intensity = graph.Intensity = intensity.Value / 100.0;
        intensityLbl.Text = intensity.Value + "%";
        autoStart.Checked = settings.AutoStart;
        autoRoute.Checked = settings.AutoRoute;
        using (var k = Registry.CurrentUser.OpenSubKey(RunKey))
            runAtLogin.Checked = k?.GetValue("AirPodsMaxEQ") != null;
        LoadDevices();
        UpdateEqState();
        UpdateRunState();
    }

    protected override void OnLoad(EventArgs e)
    {
        base.OnLoad(e);
        if (!RegisterHotKey(Handle, HotkeyId, 0x0001 | 0x0002 | 0x4000 /*Alt|Ctrl|NoRepeat*/, (uint)Keys.E))
            status.Text = "(Ctrl+Alt+E is taken by another app)";
        if (settings.AutoStart && inputBox.SelectedItem != null && outputBox.SelectedItem != null)
            StartAudio();
        else
            RestoreDefault(); // e.g. after a crash left Windows pointed at the cable
        if (startHidden) BeginInvoke(() => Hide());
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == 0x0312 && m.WParam == HotkeyId) // WM_HOTKEY
        {
            SetEq(!engine.EqEnabled);
            tray.ShowBalloonTip(800, "AirPods Max EQ", engine.EqEnabled ? "EQ ON" : "EQ OFF (bypass)", ToolTipIcon.None);
        }
        base.WndProc(ref m);
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (!reallyExit && e.CloseReason == CloseReason.UserClosing)
        {
            e.Cancel = true;
            Hide();
            if (!trayHintShown)
            {
                tray.ShowBalloonTip(2000, "Still running", "AirPods Max EQ is in the tray. Right-click it to exit.", ToolTipIcon.Info);
                trayHintShown = true;
            }
            return;
        }
        engine.Dispose();
        RestoreDefault();
        settings.Save();
        UnregisterHotKey(Handle, HotkeyId);
        tray.Visible = false;
        tray.Dispose();
        base.OnFormClosing(e);
    }

    void ShowFromTray()
    {
        Show();
        WindowState = FormWindowState.Normal;
        Activate();
    }

    void SetEq(bool on)
    {
        engine.EqEnabled = on;
        settings.EqOn = on;
        settings.Save();
        UpdateEqState();
    }

    void UpdateEqState()
    {
        bool on = engine.EqEnabled;
        toggleBtn.Text = on ? "EQ ON" : "EQ OFF (bypass)";
        toggleBtn.BackColor = on ? Color.FromArgb(0, 160, 90) : Color.FromArgb(120, 120, 120);
        toggleBtn.ForeColor = Color.White;
        trayToggle.Checked = on;
        tray.Icon = on ? iconOn : iconOff;
        tray.Text = "AirPods Max EQ: " + (on ? "ON" : "OFF");
        graph.EqOn = on;
    }

    sealed record DeviceItem(string Id, string Name) { public override string ToString() => Name; }

    void LoadDevices()
    {
        // Input: only virtual cables (never a microphone). Output: only real devices (never the cable).
        var caps = AudioEngine.List(DataFlow.Capture).Where(Routing.IsVirtual).ToList();
        var outs = AudioEngine.List(DataFlow.Render).Where(d => !Routing.IsVirtual(d)).ToList();
        Fill(inputBox, caps, settings.InputId, new[] { "VB-Audio Virtual Cable", "CABLE Output" });
        // prefer the AirPods' stereo endpoint over the low-quality Hands-Free one
        Fill(outputBox, outs.OrderBy(d => d.FriendlyName.Contains("Hands-Free", StringComparison.OrdinalIgnoreCase)).ToList(),
             settings.OutputId, new[] { "AirPods" });
        getCable.Visible = caps.Count == 0;

        static void Fill(ComboBox box, List<MMDevice> devs, string? savedId, string[] hints)
        {
            box.Items.Clear();
            foreach (var d in devs) { box.Items.Add(new DeviceItem(d.ID, d.FriendlyName)); d.Dispose(); }
            var items = box.Items.Cast<DeviceItem>().ToList();
            box.SelectedItem = items.FirstOrDefault(i => i.Id == savedId)
                ?? hints.Select(h => items.FirstOrDefault(i => i.Name.Contains(h, StringComparison.OrdinalIgnoreCase))).FirstOrDefault(i => i != null)
                ?? items.FirstOrDefault();
        }
    }

    /// <summary>Point Windows' default output at the cable (= the EQ), remembering what it was.</summary>
    void RouteToEq(string captureId)
    {
        using var cable = Routing.CablePlaybackFor(captureId);
        if (cable == null) throw new InvalidOperationException("Couldn't find the playback side of the virtual cable.");
        var current = Routing.DefaultOutputId();
        if (current != null && current != cable.ID)
        {
            settings.PreviousDefaultId = current;
            settings.Save();
        }
        if (current != cable.ID) Routing.SetDefaultOutput(cable.ID);
    }

    /// <summary>If the Windows default is still the cable, put the previous device (usually the AirPods) back.</summary>
    void RestoreDefault()
    {
        if (!settings.AutoRoute || settings.InputId == null) return;
        try
        {
            using var cable = Routing.CablePlaybackFor(settings.InputId);
            if (cable == null || Routing.DefaultOutputId() != cable.ID) return;
            string? back = settings.PreviousDefaultId is { } p && p != cable.ID && Routing.IsActive(p) ? p
                         : settings.OutputId is { } o && Routing.IsActive(o) ? o : null;
            if (back != null) Routing.SetDefaultOutput(back);
        }
        catch { }
    }

    void RenameCable()
    {
        if (inputBox.SelectedItem is not DeviceItem inp) { status.Text = "No virtual cable found."; return; }
        try
        {
            using var cable = Routing.CablePlaybackFor(inp.Id) ?? throw new InvalidOperationException("cable not found");
            Routing.Rename(cable.ID, Routing.EqDeviceName);
            LoadDevices();
            status.Text = "Renamed. Pick \"" + Routing.EqDeviceName + "\" in Windows' output list any time.";
            status.ForeColor = Color.FromArgb(0, 130, 70);
        }
        catch (Exception ex)
        {
            MessageBox.Show(this,
                "Windows wouldn't let the app rename it (" + ex.Message + ").\n\nTo rename it yourself: Sound settings → " +
                "\"CABLE Input\" → Properties → change the name to \"" + Routing.EqDeviceName + "\".",
                "Rename", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
    }

    void StartAudio()
    {
        if (inputBox.SelectedItem is not DeviceItem inp || outputBox.SelectedItem is not DeviceItem outp)
        {
            status.Text = "Pick both devices first.";
            return;
        }
        try
        {
            engine.Start(inp.Id, outp.Id);
            if (settings.AutoRoute) RouteToEq(inp.Id);
            settings.InputId = inp.Id;
            settings.OutputId = outp.Id;
            settings.Save();
            status.Text = "Running · " + engine.FormatInfo + (settings.AutoRoute ? " · all Windows audio → EQ" : "");
            status.ForeColor = Color.FromArgb(0, 130, 70);
        }
        catch (Exception ex)
        {
            engine.Stop();
            status.Text = "Couldn't start: " + ex.Message;
            status.ForeColor = Color.Firebrick;
        }
        UpdateRunState();
    }

    void StopAudio()
    {
        engine.Stop();
        RestoreDefault();
        status.Text = "Stopped";
        status.ForeColor = Color.DimGray;
        UpdateRunState();
    }

    void UpdateRunState()
    {
        startBtn.Text = engine.Running ? "Stop audio" : "Start audio";
        inputBox.Enabled = outputBox.Enabled = !engine.Running;
    }

    void SetRunAtLogin(bool on)
    {
        using var k = Registry.CurrentUser.CreateSubKey(RunKey);
        if (on) k.SetValue("AirPodsMaxEQ", $"\"{Environment.ProcessPath}\" --minimized");
        else k.DeleteValue("AirPodsMaxEQ", false);
    }

    void ExportApo()
    {
        using var dlg = new SaveFileDialog { FileName = "AirPodsMax-flat.txt", Filter = "Equalizer APO config|*.txt" };
        if (dlg.ShowDialog(this) == DialogResult.OK)
            File.WriteAllText(dlg.FileName, EqDesign.ToEqualizerApo());
    }

    static Control Spacer(int h) => new Panel { Dock = DockStyle.Top, Height = h };

    static Icon MakeIcon(Color c)
    {
        using var bmp = new Bitmap(32, 32);
        using (var g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using var b = new SolidBrush(c);
            g.FillEllipse(b, 1, 1, 30, 30);
            using var p = new Pen(Color.White, 3);
            g.DrawLine(p, 10, 9, 10, 23);
            g.DrawLine(p, 16, 6, 16, 26);
            g.DrawLine(p, 22, 11, 22, 21);
        }
        return Icon.FromHandle(bmp.GetHicon());
    }

    [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr hWnd, int id);
}

/// <summary>Plots the measured response, the correction, and the predicted result.</summary>
sealed class GraphPanel : Panel
{
    // digitized from the AirPods Max measurement (Hz, dB SPL)
    static readonly (double f, double db)[] Measured =
    {
        (20,83.8),(23,85.5),(25,87),(28,89),(30,89.7),(33,90),(36,91.3),(40,90.6),(43,91.3),(47,91),(50,89.8),
        (60,88.3),(70,87.4),(80,86.6),(100,85.3),(120,85),(150,85),(200,84.9),(250,84.9),(300,84.6),(350,83.7),
        (400,83.6),(500,84.4),(600,85),(800,85.1),(1000,84.8),(1100,84.4),(1300,82.8),(1500,81.6),(1800,79.6),
        (2000,79.7),(2300,80.8),(2600,82.4),(2800,83.1),(3100,82),(3500,79.8),(4000,78.2),(4300,82),(4550,86.5),
        (4800,80),(5100,72.5),(5300,71),(5600,73),(6000,78.5),(6500,80),(7000,81.5),(7500,85.5),(8000,89),
        (8300,89.4),(8700,87),(9100,85.3),(9500,86.5),(10000,85.5),(10500,85.5),(11000,87),(11700,89.6),
        (12300,88.6),(13000,86.8),(13500,86.4),(14500,88.2),(15500,88.7),(16500,88.2),(17500,89.5),
        (18500,89.3),(19000,89.7),(19500,88),
    };
    const double Ref = 85;

    double intensity = 1;
    bool eqOn = true;
    public double Intensity { get => intensity; set { intensity = value; Invalidate(); } }
    public bool EqOn { get => eqOn; set { eqOn = value; Invalidate(); } }

    public GraphPanel() { DoubleBuffered = true; BackColor = Color.White; BorderStyle = BorderStyle.FixedSingle; }

    static double Interp(double f)
    {
        var m = Measured;
        if (f <= m[0].f) return m[0].db;
        for (int i = 1; i < m.Length; i++)
            if (f <= m[i].f)
            {
                double t = (Math.Log(f) - Math.Log(m[i - 1].f)) / (Math.Log(m[i].f) - Math.Log(m[i - 1].f));
                return m[i - 1].db + t * (m[i].db - m[i - 1].db);
            }
        return m[^1].db;
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        var r = new RectangleF(34, 8, Width - 44, Height - 30);
        float X(double f) => r.Left + (float)((Math.Log10(f) - Math.Log10(20)) / 3 * r.Width);
        float Y(double db) => r.Top + (float)((15 - db) / 30 * r.Height); // ±15 dB around reference

        using var grid = new Pen(Color.FromArgb(230, 230, 230));
        using var txt = new SolidBrush(Color.Gray);
        using var small = new Font("Segoe UI", 7.5f);
        foreach (var f in new[] { 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000 })
        {
            g.DrawLine(grid, X(f), r.Top, X(f), r.Bottom);
            g.DrawString(f >= 1000 ? f / 1000 + "k" : f.ToString(), small, txt, X(f) - 8, r.Bottom + 2);
        }
        for (int db = -15; db <= 15; db += 5)
        {
            g.DrawLine(db == 0 ? Pens.Silver : grid, r.Left, Y(db), r.Right, Y(db));
            g.DrawString((db > 0 ? "+" : "") + db, small, txt, 2, Y(db) - 7);
        }

        const double fs = 48000;
        var design = new EqDesign(fs, intensity);
        double preDb = 20 * Math.Log10(design.Preamp);
        var meas = new List<PointF>(); var corr = new List<PointF>(); var res = new List<PointF>();
        for (int i = 0; i <= 300; i++)
        {
            double f = 20 * Math.Pow(1000, i / 300.0);
            double m = Interp(f) - Ref;
            double c = design.ResponseDb(f, fs) - preDb; // show the curve shape without the headroom offset
            meas.Add(new PointF(X(f), Y(m)));
            corr.Add(new PointF(X(f), Y(c)));
            res.Add(new PointF(X(f), Y(m + (eqOn ? c : 0))));
        }
        using var pm = new Pen(Color.FromArgb(150, 110, 90, 200), 1.5f);
        using var pc = new Pen(Color.FromArgb(200, 230, 140, 30), 1.5f) { DashStyle = DashStyle.Dash };
        using var pr = new Pen(eqOn ? Color.FromArgb(0, 150, 85) : Color.FromArgb(110, 90, 200), 2.5f);
        g.DrawLines(pm, meas.ToArray());
        if (eqOn) g.DrawLines(pc, corr.ToArray());
        g.DrawLines(pr, res.ToArray());

        g.DrawString("— measured   - - correction   — what you hear", small, txt, r.Left + 4, r.Top + 2);
    }
}
