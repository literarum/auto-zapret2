// Окно Zapret2 Adaptive Suite. Только показывает и запускает: все решения
// принимает Install.ps1 и сообщает о них строками, начинающимися с @.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle("Zapret2 Adaptive Suite")]
[assembly: AssemblyProduct("Zapret2 Adaptive Suite")]
[assembly: AssemblyVersion("3.2.0.0")]
[assembly: AssemblyFileVersion("3.2.0.0")]

static class Launcher {
    [STAThread] static int Main(string[] args) {
        string dir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\', '/');
        string arg = args.Length == 1 ? args[0] : "";
        if (args.Length > 1) return 2;
        // Установщик Zapret2.exe - это же окно, внутри которого лежит комплект.
        bool setup = Setup.Exists;
        if (setup) dir = Setup.NewFolder();
        bool complete = setup || File.Exists(Path.Combine(dir, "Install.ps1")) && File.Exists(Path.Combine(dir, "Adaptive", "Engine.ps1"))
            && File.Exists(Path.Combine(dir, "Zapret2", "bin", "winws2.exe"));
        if (arg == "--self-test") return complete ? 0 : 2;
        string mode;
        switch (arg) {
            case "": mode = null; break;
            case "--force": mode = "Force"; break;
            case "--menu": mode = "Menu"; break;
            case "--check": mode = "Check"; break;
            case "--uninstall": mode = "Remove"; break;
            default: return 2;
        }
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        if (!complete) {
            MessageBox.Show("Часть файлов программы отсутствует. Скачайте Zapret2 заново.",
                "Zapret2", MessageBoxButtons.OK, MessageBoxIcon.Information);
            return 2;
        }
        bool first, restart = false;
        using (new Mutex(true, "Local\\Zapret2AdaptiveSuite-Window", out first)) {
            if (!first) {
                MessageBox.Show("Окно Zapret2 уже открыто.", "Zapret2", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return 0;
            }
            // Не удерживаем папку установки: иначе её нельзя обновить или удалить.
            Environment.CurrentDirectory = Environment.SystemDirectory;
            var window = new PanelWindow(dir, mode, setup);
            Application.Run(window);
            restart = window.Restart;
            if (setup) Setup.Remove(dir);
        }
        // После обновления открываем окно новой версии. Права администратора уже есть.
        if (restart) Process.Start(Path.Combine(setup ? Setup.Installed : dir, "Launcher.exe"));
        return 0;
    }
}

// Комплект внутри Zapret2.exe. Распаковывается в Program Files: писать туда может только
// администратор, поэтому подменить файлы перед запуском обычная программа не сможет.
static class Setup {
    static readonly string programs = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
    public static readonly string Installed = Path.Combine(programs, "Zapret2AdaptiveSuite");
    public static bool Exists { get { return Assembly.GetExecutingAssembly().GetManifestResourceInfo("package") != null; } }
    public static string NewFolder() { return Path.Combine(programs, "Zapret2Setup-" + Guid.NewGuid().ToString("N")); }
    public static void Unpack(string dir) {
        // Остатки установщика, который закрыли аварийно.
        foreach (string old in Directory.GetDirectories(programs, "Zapret2Setup-*")) Remove(old);
        string root = Directory.CreateDirectory(dir).FullName + Path.DirectorySeparatorChar;
        using (var zip = new ZipArchive(Assembly.GetExecutingAssembly().GetManifestResourceStream("package"), ZipArchiveMode.Read))
            foreach (var e in zip.Entries) {
                string to = Path.GetFullPath(Path.Combine(root, e.FullName.Replace('/', Path.DirectorySeparatorChar)));
                if (!to.StartsWith(root, StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException(e.FullName);
                Directory.CreateDirectory(Path.GetDirectoryName(to));
                using (var a = e.Open()) using (var b = File.Create(to)) a.CopyTo(b);
            }
    }
    public static void Remove(string dir) {
        for (int i = 0; i < 10 && Directory.Exists(dir); i++) try { Directory.Delete(dir, true); } catch (Exception) { Thread.Sleep(300); }
    }
}

// Цвета и масштаб. Тема берётся из Windows; при высокой контрастности - только системные цвета.
static class Ui {
    public static readonly bool Contrast = SystemInformation.HighContrast;
    public static readonly bool Dark = !Contrast && ReadDark();
    public static readonly Color Back = Pick(SystemColors.Window, 0xF5F5F7, 0x1E1E20), Card = Pick(SystemColors.Window, 0xFFFFFF, 0x2C2C2F),
        Ink = Pick(SystemColors.WindowText, 0x1D1D1F, 0xF5F5F7), Muted = Pick(SystemColors.WindowText, 0x5F5F64, 0xA8A8AE),
        Line = Pick(SystemColors.WindowText, 0xE1E1E6, 0x3D3D41), Soft = Pick(SystemColors.Control, 0xE4E4E9, 0x3F3F44),
        Accent = Pick(SystemColors.Highlight, 0x0066CC, 0x0A6FD6), AccentInk = Pick(SystemColors.HighlightText, 0xFFFFFF, 0xFFFFFF),
        Link = Pick(SystemColors.HotTrack, 0x0066CC, 0x5AB0FF), Green = Pick(SystemColors.WindowText, 0x1E8E3E, 0x4CC26A),
        Orange = Pick(SystemColors.WindowText, 0xC25E00, 0xFF9F43), Red = Pick(SystemColors.WindowText, 0xD70015, 0xFF6961), Gray = Pick(SystemColors.GrayText, 0x8E8E93, 0x8E8E93);
    static readonly float scale = ReadScale();
    public static int S(int v) { return (int)Math.Round(v * scale); }
    static Color Pick(Color system, int light, int dark) { return Contrast ? system : Color.FromArgb(255, Color.FromArgb(Dark ? dark : light)); }
    static float ReadScale() { using (var g = Graphics.FromHwnd(IntPtr.Zero)) return g.DpiX / 96f; }
    static bool ReadDark() {
        try { return (int)Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1) == 0; }
        catch (Exception) { return false; }
    }
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attribute, ref int value, int size);
    public static void DarkTitle(IntPtr h) {
        int on = 1; if (!Dark) return;
        // 20 - Windows 10 2004 и новее, 19 - более ранние.
        try { if (DwmSetWindowAttribute(h, 20, ref on, 4) != 0) DwmSetWindowAttribute(h, 19, ref on, 4); } catch (Exception) { }
    }
    public static GraphicsPath Round(RectangleF r, float radius) {
        float d = Math.Min(radius * 2, Math.Min(r.Width, r.Height)); var p = new GraphicsPath();
        p.AddArc(r.X, r.Y, d, d, 180, 90); p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90); p.AddArc(r.X, r.Bottom - d, d, d, 90, 90); p.CloseFigure(); return p;
    }
}

// Круг состояния со знаком внутри: смысл понятен и без цвета.
sealed class Badge : Control {
    Color color = Ui.Gray; string sign = "busy";
    public Badge() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer, true);
        TabStop = false; Size = new Size(Ui.S(72), Ui.S(72)); AccessibleRole = AccessibleRole.Graphic;
    }
    public void Set(Color c, string s) { color = c; sign = s; Invalidate(); }
    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics; g.Clear(Ui.Back); g.SmoothingMode = SmoothingMode.AntiAlias;
        float w = Width - 2;
        using (var b = new SolidBrush(color)) g.FillEllipse(b, 1, 1, w, w);
        using (var p = new Pen(Ui.Contrast ? Ui.Back : Color.White, w * .085f) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round })
        using (var b = new SolidBrush(p.Color)) {
            if (sign == "ok") g.DrawLines(p, new[] { new PointF(w * .31f, w * .53f), new PointF(w * .45f, w * .67f), new PointF(w * .71f, w * .37f) });
            else if (sign == "warn") { g.DrawLine(p, w * .51f, w * .27f, w * .51f, w * .55f); g.FillEllipse(b, w * .455f, w * .67f, w * .11f, w * .11f); }
            else if (sign == "off") { g.DrawArc(p, w * .29f, w * .31f, w * .44f, w * .44f, -50, 280); g.DrawLine(p, w * .51f, w * .25f, w * .51f, w * .48f); }
            else for (int i = -1; i < 2; i++) g.FillEllipse(b, w * (.51f + i * .17f) - w * .045f, w * .465f, w * .09f, w * .09f);
        }
    }
}

// Обычная кнопка Windows с другим рисунком: клавиатура и экранный диктор работают как всегда.
sealed class PillButton : Button {
    bool hover, down; public bool Accent;
    public PillButton() { SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer, true); Cursor = Cursors.Hand; }
    protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hover = down = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnMouseDown(MouseEventArgs e) { down = true; Invalidate(); base.OnMouseDown(e); }
    protected override void OnMouseUp(MouseEventArgs e) { down = false; Invalidate(); base.OnMouseUp(e); }
    protected override void OnGotFocus(EventArgs e) { Invalidate(); base.OnGotFocus(e); }
    protected override void OnLostFocus(EventArgs e) { Invalidate(); base.OnLostFocus(e); }
    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics; g.Clear(Ui.Back); g.SmoothingMode = SmoothingMode.AntiAlias;
        Color fill = Accent ? Ui.Accent : Ui.Soft, ink = Accent ? Ui.AccentInk : Ui.Ink;
        if (!Enabled) { fill = Ui.Soft; ink = Ui.Gray; }
        else if (!Ui.Contrast && (hover || down)) fill = ControlPaint.Dark(fill, down ? .06f : .01f);
        var r = new RectangleF(Ui.S(3), Ui.S(3), Width - Ui.S(6) - 1, Height - Ui.S(6) - 1);
        using (var p = Ui.Round(r, Ui.S(9))) using (var b = new SolidBrush(fill)) {
            g.FillPath(b, p); if (Ui.Contrast) using (var n = new Pen(Ui.Ink)) g.DrawPath(n, p);
        }
        if (Focused && ShowFocusCues) using (var p = Ui.Round(new RectangleF(1, 1, Width - 3, Height - 3), Ui.S(11))) using (var n = new Pen(Ui.Link, Ui.S(2))) g.DrawPath(n, p);
        TextRenderer.DrawText(g, Text, Font, ClientRectangle, ink, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
    }
}

sealed class ProgressLine : Control {
    readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer { Interval = 30 };
    float value = -1, phase;
    public ProgressLine() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer, true);
        TabStop = false; timer.Tick += delegate { phase = (phase + .018f) % 1.3f; Invalidate(); };
        AccessibleRole = AccessibleRole.ProgressBar;
    }
    // Отрицательное значение - длительность неизвестна.
    public void Set(float v) { value = v; timer.Enabled = Visible && v < 0; Invalidate(); }
    protected override void OnVisibleChanged(EventArgs e) { timer.Enabled = Visible && value < 0; base.OnVisibleChanged(e); }
    protected override void Dispose(bool d) { if (d) timer.Dispose(); base.Dispose(d); }
    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics; g.Clear(Ui.Back); g.SmoothingMode = SmoothingMode.AntiAlias;
        float x = value < 0 ? (phase - .3f) * Width : 0, w = value < 0 ? Width * .3f : Math.Max(Height, Width * Math.Min(1, value));
        using (var track = Ui.Round(new RectangleF(0, 0, Width - 1, Height - 1), Height / 2f)) using (var b = new SolidBrush(Ui.Soft)) {
            g.FillPath(b, track); g.SetClip(track);
            using (var p = Ui.Round(new RectangleF(x, 0, w, Height - 1), Height / 2f)) using (var a = new SolidBrush(Ui.Accent)) g.FillPath(a, p);
        }
    }
}

sealed class MenuColors : ProfessionalColorTable {
    public MenuColors() { UseSystemColors = false; }
    public override Color ToolStripDropDownBackground { get { return Ui.Card; } }
    public override Color ImageMarginGradientBegin { get { return Ui.Card; } }
    public override Color ImageMarginGradientMiddle { get { return Ui.Card; } }
    public override Color ImageMarginGradientEnd { get { return Ui.Card; } }
    public override Color MenuBorder { get { return Ui.Line; } }
    public override Color MenuItemBorder { get { return Ui.Soft; } }
    public override Color MenuItemSelected { get { return Ui.Soft; } }
    public override Color SeparatorDark { get { return Ui.Line; } }
    public override Color SeparatorLight { get { return Ui.Card; } }
    public override Color CheckBackground { get { return Ui.Dark ? Ui.Accent : Ui.Soft; } }
    public override Color CheckSelectedBackground { get { return Ui.Dark ? Ui.Accent : Ui.Soft; } }
}

// Ответ одного запуска Install.ps1.
sealed class Answer {
    public readonly Dictionary<string, string> State = new Dictionary<string, string>();
    public string Code, Title, Advice, Done;
    public string Get(string k, string d) { string v; return State.TryGetValue(k, out v) ? v : d; }
}

sealed class PanelWindow : Form {
    const int Wide = 440, Inner = 384;
    readonly string source, autoMode;
    readonly Badge badge = new Badge();
    readonly Label title = new Label(), detail = new Label();
    readonly PillButton primary = new PillButton(), second = new PillButton();
    readonly Button more = new Button();
    readonly ProgressLine bar = new ProgressLine();
    readonly TextBox log = new TextBox();
    readonly TableLayoutPanel root = new TableLayoutPanel();
    readonly ContextMenuStrip menu = new ContextMenuStrip();
    readonly ToolStripMenuItem rescan, auto, checkUpdate, showLog, advanced, repair, remove, version;
    readonly ToolStripSeparator line1 = new ToolStripSeparator(), line2 = new ToolStripSeparator();
    readonly System.Windows.Forms.Timer poll = new System.Windows.Forms.Timer { Interval = 60000 };
    string action = "Install", secondAction = "Force";
    readonly bool setup;
    bool opened, running, polling, hold, autoOn = true;
    DateTime refreshed;
    public bool Restart;

    public PanelWindow(string dir, string mode, bool isSetup) {
        source = dir; autoMode = mode; setup = isSetup;
        AutoScaleMode = AutoScaleMode.None; Text = "Zapret2"; Font = new Font("Segoe UI", 10f); BackColor = Ui.Back; ForeColor = Ui.Ink;
        StartPosition = FormStartPosition.CenterScreen; FormBorderStyle = FormBorderStyle.FixedSingle; MaximizeBox = false;
        try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch (Exception) { }

        root.ColumnCount = 1; root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100)); root.Width = Ui.S(Wide);
        root.Padding = new Padding(Ui.S(28), Ui.S(26), Ui.S(28), Ui.S(12)); root.BackColor = Ui.Back;

        badge.Anchor = AnchorStyles.None; badge.Margin = new Padding(0, 0, 0, Ui.S(12));
        Center(title, new Font("Segoe UI Semibold", 18f), Ui.Ink, 4); Center(detail, Font, Ui.Muted, 16);
        title.Text = setup ? Busy("Install") : "Подождите…";
        foreach (var b in new[] { primary, second }) { b.Dock = DockStyle.Fill; b.Height = Ui.S(46); b.Margin = new Padding(0, 0, 0, Ui.S(4)); b.Visible = false; }
        primary.Font = new Font("Segoe UI Semibold", 11f); primary.Accent = true;
        primary.Click += delegate { Start(action); }; second.Click += delegate { Start(secondAction); };
        bar.Dock = DockStyle.Fill; bar.Height = Ui.S(6); bar.Margin = new Padding(Ui.S(3), Ui.S(10), Ui.S(3), Ui.S(6)); bar.Visible = false;
        Detail("");

        more.Text = "Ещё ▾"; more.AutoSize = true; more.Anchor = AnchorStyles.None; more.FlatStyle = FlatStyle.Flat; more.FlatAppearance.BorderSize = 0;
        more.BackColor = Ui.Back; more.ForeColor = Ui.Link; more.Cursor = Cursors.Hand; more.Margin = new Padding(0, Ui.S(4), 0, 0); more.Visible = false;
        more.FlatAppearance.MouseOverBackColor = more.FlatAppearance.MouseDownBackColor = Ui.Soft;
        more.Click += delegate { menu.Show(more, new Point(0, more.Height)); };

        log.Multiline = true; log.ReadOnly = true; log.ScrollBars = ScrollBars.Vertical; log.Dock = DockStyle.Fill; log.Height = Ui.S(190); log.Visible = false;
        log.BackColor = Ui.Card; log.ForeColor = Ui.Ink; log.BorderStyle = BorderStyle.FixedSingle; log.Font = new Font("Consolas", 9f); log.AccessibleName = "Журнал"; log.Margin = new Padding(0, Ui.S(6), 0, Ui.S(8));
        foreach (var c in new Control[] { badge, title, detail, second, primary, bar, more, log }) { root.RowStyles.Add(new RowStyle(SizeType.AutoSize)); root.Controls.Add(c, 0, root.RowStyles.Count - 1); }
        Controls.Add(root);

        menu.Renderer = new ToolStripProfessionalRenderer(Ui.Contrast ? new ProfessionalColorTable() : new MenuColors()); menu.Font = Font;
        rescan = Item("Подобрать заново", delegate { Start("Force"); }); checkUpdate = Item("Проверить обновления", delegate { Start("Update"); });
        auto = Item("Автообновление", delegate { Start(autoOn ? "AutoOff" : "AutoOn"); }); menu.Items.Add(line1);
        showLog = Item("Журнал", delegate { log.Visible = showLog.Checked = !log.Visible; Fit(); }); advanced = Item("Расширенное меню", delegate { Start("Menu"); }); menu.Items.Add(line2);
        repair = Item("Переустановить", delegate { Start("Install"); }); remove = Item("Удалить…", delegate { Start("Remove"); }); version = Item("", null); version.Enabled = false;
        if (!Ui.Contrast) foreach (ToolStripItem i in menu.Items) i.ForeColor = Ui.Ink;
        Menu_(false, false, false);

        HandleCreated += delegate { Ui.DarkTitle(Handle); };
        FormClosing += delegate(object o, FormClosingEventArgs e) {
            if (!running || e.CloseReason == CloseReason.WindowsShutDown) return;
            e.Cancel = true;
            MessageBox.Show(this, "Дождитесь завершения.", "Zapret2", MessageBoxButtons.OK, MessageBoxIcon.Information);
        };
        poll.Tick += delegate { Poll(); }; Activated += delegate { if ((DateTime.UtcNow - refreshed).TotalSeconds > 10) Poll(); };
        Shown += delegate { Open_(); };
        Fit();
    }

    async void Open_() {
        if (setup) {
            running = true; badge.Set(Ui.Accent, "busy"); bar.Visible = true; bar.Set(-1); Fit();
            string error = null;
            try { await Task.Run(() => Setup.Unpack(source)); } catch (Exception e) { error = e.Message; }
            running = false; bar.Visible = false;
            if (error != null) { Append(error); Problem(new Answer { Title = "Не получилось", Advice = "Освободите место на диске или добавьте Zapret2 в исключения антивируса и запустите программу ещё раз." }); return; }
        }
        var r = await Work("Status");
        while (r.Get("busy", "") == "1" && !IsDisposed) { await Task.Delay(3000); r = await Work("Status"); }
        if (IsDisposed) return;
        opened = true; poll.Start();
        // Установщик ставит сразу. Установленная программа, если что-то сломано, чинит себя сама.
        bool install = r.Get("repair", "") == "1" || setup && (r.Get("installed", "0") != "1" || r.Get("update", "") == "1");
        if (autoMode != null) Start(autoMode); else if (r.Code == null && install) Start("Install");
    }

    static void Center(Label l, Font f, Color c, int gap) {
        l.AutoSize = true; l.Anchor = AnchorStyles.None; l.TextAlign = ContentAlignment.MiddleCenter; l.Font = f; l.ForeColor = c;
        l.MaximumSize = new Size(Ui.S(Inner), 0); l.Margin = new Padding(0, 0, 0, Ui.S(gap)); l.UseMnemonic = false;
    }
    ToolStripMenuItem Item(string text, EventHandler click) { var i = new ToolStripMenuItem(text); if (click != null) i.Click += click; menu.Items.Add(i); return i; }
    void Menu_(bool installed, bool on, bool removable) {
        rescan.Visible = advanced.Visible = installed && on; checkUpdate.Visible = auto.Visible = line1.Visible = repair.Visible = version.Visible = installed;
        remove.Visible = removable; line2.Visible = installed || removable; more.Visible = installed || removable;
    }
    static string Busy(string mode) {
        switch (mode) {
            case "Install": return "Устанавливаю…"; case "Update": return "Обновляю…"; case "Remove": return "Удаляю…"; case "Force": return "Подбираю…";
            case "Enable": return "Включаю…"; case "Disable": return "Выключаю…"; default: return "Подождите…";
        }
    }
    // Высота окна всегда равна содержимому.
    void Fit() {
        int h = root.GetPreferredSize(new Size(Ui.S(Wide), 0)).Height; root.Height = h; ClientSize = new Size(Ui.S(Wide), h);
        var area = Screen.FromControl(this).WorkingArea; if (IsHandleCreated && Bottom > area.Bottom) Top = Math.Max(area.Top, area.Bottom - Height);
    }

    async void Start(string mode) {
        if (running) return;
        if (mode == "Remove" && MessageBox.Show(this, "Удалить Zapret2?", "Zapret2", MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
        if (mode == "Force" && MessageBox.Show(this, "Подбор займёт до 5 минут, связь будет прерываться. Начать?", "Zapret2", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
        hold = false;
        var r = await Work(mode);
        if (mode == "Update" && r.Code == null && (r.Done ?? "").StartsWith("Обновлено")) { Restart = true; Close(); return; }
        await Work("Status");
        // Итог операции показываем поверх нового состояния и не затираем его опросом.
        if (r.Code != null) { hold = true; Problem(r); if (action == "Install") primary.Text = "Повторить"; } else if (mode == "Update") { Detail(r.Done); Fit(); }
    }

    void Detail(string text) { detail.Text = text ?? ""; detail.Visible = detail.Text != ""; title.Margin = new Padding(0, 0, 0, Ui.S(detail.Visible ? 4 : 18)); }
    void Problem(Answer r) { badge.Set(Ui.Red, "warn"); title.Text = r.Title; Detail(r.Advice); more.Visible = true; Fit(); }

    void ShowState(Answer r) {
        refreshed = DateTime.UtcNow;
        if (r.Code != null) { primary.Visible = second.Visible = false; Problem(r); return; }
        if (r.Get("busy", "") == "1") {
            // Установку или обновление ведёт фоновое задание: ждём его конца.
            badge.Set(Ui.Accent, "busy"); title.Text = r.Get("title", ""); Detail(""); primary.Visible = second.Visible = false; Menu_(false, false, false);
            bar.Visible = true; bar.Set(-1); poll.Interval = 4000; Fit(); return;
        }
        poll.Interval = 60000; bar.Visible = false;
        string color = r.Get("color", "gray");
        badge.Set(color == "green" ? Ui.Green : color == "orange" ? Ui.Orange : color == "red" ? Ui.Red : Ui.Gray, color == "green" ? "ok" : color == "gray" ? "off" : "warn");
        title.Text = r.Get("title", "Zapret2"); Detail(r.Get("detail", "")); badge.AccessibleName = title.Text;
        bool installed = r.Get("installed", "0") == "1", newer = r.Get("update", "") == "1"; string release = r.Get("release", "");
        action = r.Get("primary", "Install"); primary.Text = r.Get("primaryText", "Установить"); primary.Visible = true;
        primary.Accent = action != "Disable"; second.Visible = false; second.Accent = false;
        if (installed && (newer || release != "") && action != "Install") {
            // Вторая кнопка появляется, только когда есть что предложить.
            second.Visible = second.Accent = true; primary.Accent = false; secondAction = newer ? "Install" : "Update";
            second.Text = newer ? "Обновить" : "Обновить";
        }
        primary.Invalidate(); second.Invalidate(); AcceptButton = primary.Accent ? primary : second.Visible ? second : null;
        version.Text = "Версия " + r.Get("version", ""); autoOn = r.Get("auto", "1") == "1"; auto.Checked = autoOn;
        Menu_(installed, action == "Disable", r.Get("removable", "0") == "1");
        Fit();
    }

    // Тихое обновление состояния: окно не мигает и кнопки не блокируются.
    async void Poll() {
        if (!opened || running || polling || hold || !Visible || WindowState == FormWindowState.Minimized || menu.Visible) return;
        polling = true; var r = new Answer();
        try { await Task.Run(() => Execute("Status", r, true)); if (!running && !hold && !IsDisposed && r.State.Count > 0) ShowState(r); }
        catch (Exception) { }
        finally { polling = false; }
    }

    async Task<Answer> Work(string mode) {
        var r = new Answer(); bool status = mode == "Status";
        running = true; primary.Enabled = second.Enabled = more.Enabled = false;
        if (!status) { badge.Set(Ui.Accent, "busy"); title.Text = Busy(mode); Detail(""); primary.Visible = second.Visible = false; Append("--- " + mode + " ---"); }
        bar.Visible = true; bar.Set(-1); Fit();
        try {
            int code = await Task.Run(() => Execute(mode, r, false));
            if (code != 0 && r.Code == null) {
                r.Code = "START"; r.Title = "Не получилось";
                r.Advice = "Возможно, в Windows запрещён PowerShell. Код " + code + ".";
            }
        } catch (Exception e) {
            Append(e.Message); r.Code = "START"; r.Title = "Не получилось"; r.Advice = e.Message;
        } finally {
            running = false; bar.Visible = false; primary.Enabled = second.Enabled = more.Enabled = true;
        }
        if (status) ShowState(r);
        return r;
    }

    int Execute(string mode, Answer r, bool quiet) {
        string ps = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
        // Bypass действует только на этот процесс: скачанные файлы помечены Windows и иначе
        // не запустятся. Целостность комплекта проверяет сам Install.ps1 по SHA-256.
        var si = new ProcessStartInfo(ps, "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" + Path.Combine(source, "Install.ps1")
            + "\" -Mode " + mode + " -HostPid " + Process.GetCurrentProcess().Id) {
            UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Environment.SystemDirectory,
            RedirectStandardOutput = true, RedirectStandardError = true, StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8
        };
        using (var p = new Process { StartInfo = si }) {
            DataReceivedEventHandler take = (o, e) => {
                if (!string.IsNullOrEmpty(e.Data) && IsHandleCreated && !IsDisposed) try { Invoke(new Action(() => Line(e.Data, r, quiet))); } catch (InvalidOperationException) { }
            };
            p.OutputDataReceived += take; p.ErrorDataReceived += take;
            p.Start(); p.BeginOutputReadLine(); p.BeginErrorReadLine(); p.WaitForExit();
            return p.ExitCode;
        }
    }
    void Append(string s) { log.AppendText(s + Environment.NewLine); }
    void Line(string s, Answer r, bool quiet) {
        if (s.StartsWith("@SET ")) { int i = s.IndexOf('='); if (i > 5) r.State[s.Substring(5, i - 5)] = s.Substring(i + 1); return; }
        if (s.StartsWith("@DONE ")) { r.Done = s.Substring(6); if (!quiet) Append(r.Done); return; }
        if (s.StartsWith("@FAIL ")) {
            var f = s.Substring(6).Split(new[] { '|' }, 3);
            if (f.Length == 3) { r.Code = f[0]; r.Title = f[1]; r.Advice = f[2]; if (!quiet) Append("Ошибка: " + f[1] + ". " + f[2]); return; }
        }
        if (quiet) return;
        if (s.StartsWith("@STEP ")) {
            int sp = s.IndexOf(' ', 6), sl = s.IndexOf('/', 6), n, t;
            if (sp > 0 && sl > 0 && sl < sp && int.TryParse(s.Substring(6, sl - 6), out n) && int.TryParse(s.Substring(sl + 1, sp - sl - 1), out t)) {
                bar.Set(t > 1 ? (float)n / t : -1); Append(s.Substring(sp + 1)); return;
            }
        }
        Append(s);
    }
}
