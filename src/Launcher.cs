// Окно Zapret2 Adaptive Suite. Только показывает и запускает: все решения
// принимает Install.ps1 и сообщает о них строками, начинающимися с @.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

[assembly: AssemblyTitle("Zapret2 Adaptive Suite")]
[assembly: AssemblyProduct("Zapret2 Adaptive Suite")]
[assembly: AssemblyVersion("3.0.0.0")]
[assembly: AssemblyFileVersion("3.0.0.0")]

static class Launcher {
    [STAThread] static int Main(string[] args) {
        string dir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\', '/');
        string arg = args.Length == 1 ? args[0] : "";
        if (args.Length > 1) return 2;
        bool complete = File.Exists(Path.Combine(dir, "Install.ps1")) && File.Exists(Path.Combine(dir, "Adaptive", "Engine.ps1"))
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
            // Частый случай: Launcher.exe запустили прямо из архива.
            MessageBox.Show("Сначала распакуйте архив целиком, затем запустите Launcher.exe из распакованной папки.\r\n\r\nЕсли архив распакован, проверьте журнал антивируса: он мог изолировать файл winws2.exe.",
                "Zapret2", MessageBoxButtons.OK, MessageBoxIcon.Information);
            return 2;
        }
        bool first;
        using (new Mutex(true, "Local\\Zapret2AdaptiveSuite-Window", out first)) {
            if (!first) {
                MessageBox.Show("Окно Zapret2 уже открыто.", "Zapret2", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return 0;
            }
            // Не удерживаем папку установки: иначе её нельзя обновить или удалить.
            Environment.CurrentDirectory = Environment.SystemDirectory;
            Application.Run(new PanelWindow(dir, mode));
        }
        return 0;
    }
}

sealed class StatusDot : Control {
    Color color = Color.Silver;
    public StatusDot() { SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer, true); TabStop = false; }
    public void Set(Color c) { color = c; Invalidate(); }
    protected override void OnPaint(PaintEventArgs e) {
        e.Graphics.Clear(Parent == null ? Color.White : Parent.BackColor);
        e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        int d = Math.Min(Width, Height) - 4;
        using (var b = new SolidBrush(color)) e.Graphics.FillEllipse(b, (Width - d) / 2, (Height - d) / 2, d, d);
    }
}

sealed class PanelWindow : Form {
    static readonly Color Blue = Color.FromArgb(0, 102, 204), Ink = Color.FromArgb(29, 29, 31), Muted = Color.FromArgb(95, 95, 100);
    readonly string source;
    readonly StatusDot dot = new StatusDot();
    readonly Label title = new Label(), detail = new Label(), step = new Label();
    readonly Button primary = new Button(), update = new Button(), rescan = new Button(), more = new Button(), showLog = new Button();
    readonly ProgressBar bar = new ProgressBar();
    readonly TextBox log = new TextBox();
    readonly ContextMenuStrip menu = new ContextMenuStrip();
    readonly ToolStripMenuItem repair, remove;
    readonly Dictionary<string, string> state = new Dictionary<string, string>();
    readonly List<Button> buttons = new List<Button>();
    readonly string autoMode;
    string action = "Install", failCode, failTitle, failAdvice, done;
    bool running;

    public PanelWindow(string dir, string mode) {
        source = dir; autoMode = mode;
        SuspendLayout();
        AutoScaleDimensions = new SizeF(96, 96); AutoScaleMode = AutoScaleMode.Dpi;
        Text = "Zapret2"; Font = new Font("Segoe UI", 10f); BackColor = Color.White; ForeColor = Ink;
        StartPosition = FormStartPosition.CenterScreen; ClientSize = new Size(560, 300); MinimumSize = new Size(520, 330);
        try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch (Exception) { }

        var root = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(28, 24, 28, 16), ColumnCount = 2, RowCount = 6 };
        root.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 44)); root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        for (int i = 0; i < 5; i++) root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

        dot.Size = new Size(28, 28); dot.Margin = new Padding(0, 6, 0, 0);
        title.AutoSize = true; title.Font = new Font("Segoe UI Semibold", 18f); title.Margin = new Padding(0); title.Text = "Проверяю состояние…";
        detail.AutoSize = true; detail.ForeColor = Muted; detail.Margin = new Padding(3, 4, 0, 14); detail.MaximumSize = new Size(440, 0);
        root.Controls.Add(dot, 0, 0); root.Controls.Add(title, 1, 0); root.Controls.Add(detail, 1, 1);

        var row = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill, Margin = new Padding(0, 0, 0, 10) };
        Style(primary, "Установить", true); Style(update, "Обновить", true); Style(rescan, "Подобрать заново", false); Style(more, "Ещё ▾", false);
        update.Visible = false; rescan.Visible = false;
        primary.Click += delegate { Start(action); };
        update.Click += delegate { Start("Install"); };
        rescan.Click += delegate { Start("Force"); };
        more.Click += delegate { menu.Show(more, new Point(0, more.Height)); };
        row.Controls.AddRange(new Control[] { primary, update, rescan, more });
        root.Controls.Add(row, 1, 2);

        bar.Dock = DockStyle.Top; bar.Height = 6; bar.Margin = new Padding(3, 4, 3, 4); bar.Visible = false;
        step.AutoSize = true; step.ForeColor = Muted; step.Margin = new Padding(3, 2, 0, 4); step.MaximumSize = new Size(440, 0);
        root.Controls.Add(bar, 1, 3);
        var foot = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, Margin = new Padding(0) };
        showLog.Text = "Показать подробности"; showLog.AutoSize = true; showLog.FlatStyle = FlatStyle.Flat; showLog.FlatAppearance.BorderSize = 0;
        showLog.ForeColor = Blue; showLog.Cursor = Cursors.Hand; showLog.Margin = new Padding(0); showLog.Padding = new Padding(0);
        showLog.Click += delegate { ToggleLog(!log.Visible); };
        foot.Controls.Add(step); foot.Controls.Add(showLog); root.Controls.Add(foot, 1, 4);

        log.Multiline = true; log.ReadOnly = true; log.ScrollBars = ScrollBars.Vertical; log.Dock = DockStyle.Fill; log.Visible = false;
        log.BackColor = Color.FromArgb(247, 247, 248); log.BorderStyle = BorderStyle.None; log.Font = new Font("Consolas", 9f); log.AccessibleName = "Подробный журнал";
        root.Controls.Add(log, 0, 5); root.SetColumnSpan(log, 2);
        Controls.Add(root);

        Item("Проверить целостность", "Check"); Item("Полный тест (без изменений в системе)", "Test"); Item("Расширенное меню Zapret2", "Menu"); Item("Открыть отчёты", "Reports");
        menu.Items.Add(new ToolStripSeparator()); repair = Item("Переустановить или исправить", "Install"); remove = Item("Удалить…", "Remove");
        ResumeLayout();

        FormClosing += delegate(object o, FormClosingEventArgs e) {
            if (!running || e.CloseReason == CloseReason.WindowsShutDown) return;
            e.Cancel = true;
            MessageBox.Show(this, "Операция ещё выполняется. Окно можно будет закрыть, когда она закончится.", "Zapret2", MessageBoxButtons.OK, MessageBoxIcon.Information);
        };
        Shown += async delegate { await Refresh_(); if (autoMode != null) Start(autoMode); };
    }

    void Style(Button b, string text, bool accent) {
        b.Text = text; b.AutoSize = true; b.MinimumSize = new Size(0, 36); b.Padding = new Padding(10, 2, 10, 2); b.Margin = new Padding(3, 0, 6, 0);
        b.FlatStyle = FlatStyle.Flat; b.Cursor = Cursors.Hand; b.FlatAppearance.BorderSize = 0;
        b.BackColor = accent ? Blue : Color.FromArgb(232, 232, 237); b.ForeColor = accent ? Color.White : Ink;
        buttons.Add(b);
    }
    ToolStripMenuItem Item(string text, string mode) {
        var i = new ToolStripMenuItem(text); i.Click += delegate { Start(mode); }; menu.Items.Add(i); return i;
    }
    void ToggleLog(bool on) {
        if (on == log.Visible) return;
        log.Visible = on; showLog.Text = on ? "Скрыть подробности" : "Показать подробности";
        int d = (int)(220 * DeviceDpi_());
        Height += on ? d : -d;
    }
    float DeviceDpi_() { using (var g = CreateGraphics()) return g.DpiX / 96f; }

    async void Start(string mode) {
        if (running) return;
        if (mode == "Remove" && MessageBox.Show(this, "Удалить Zapret2 с этого компьютера?\r\n\r\nВаши списки, настройки и отчёты сохранятся.", "Удаление", MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
        if (mode == "Force" && MessageBox.Show(this, "Подбор занимает до 10 минут. Всё это время соединения будут ненадолго прерываться: звонки и игры лучше закончить.\r\n\r\nНачать?", "Подобрать заново", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
        await Run(mode, "");
        string conflict;
        if (failCode == "CONFLICT" && state.TryGetValue("conflict", out conflict)) {
            if (MessageBox.Show(this, "На компьютере уже есть другая программа обхода:\r\n" + conflict + "\r\n\r\nДве такие программы мешают друг другу. Отключить её и продолжить?\r\nПри удалении Zapret2 она будет возвращена.",
                "Zapret2", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes) await Run(mode, " -TakeOver");
        }
        // Дождаться обновления состояния, затем показать итог операции.
        string code = failCode, t = failTitle, a = failAdvice, d = done;
        await Refresh_();
        if (code != null) { dot.Set(Color.FromArgb(215, 0, 21)); title.Text = t; detail.Text = a; step.Text = ""; }
        else step.Text = d ?? "";
    }

    async Task Refresh_() {
        state.Clear();
        await Run("Status", "");
        if (failCode != null) { dot.Set(Color.FromArgb(215, 0, 21)); title.Text = failTitle; detail.Text = failAdvice; primary.Visible = false; return; }
        string color = Get("color", "gray");
        dot.Set(color == "green" ? Color.FromArgb(40, 167, 69) : color == "orange" ? Color.FromArgb(230, 126, 0) : color == "red" ? Color.FromArgb(215, 0, 21) : Color.Silver);
        title.Text = Get("title", "Zapret2"); detail.Text = Get("detail", "") + (Get("strategy", "") == "" ? "" : "\r\nСтратегия: " + Get("strategy", ""));
        action = Get("primary", "Install"); primary.Text = Get("primaryText", "Установить"); primary.Visible = true;
        bool quiet = action == "Disable";   // выключение - не главное действие
        primary.BackColor = quiet ? Color.FromArgb(232, 232, 237) : Blue; primary.ForeColor = quiet ? Ink : Color.White;
        update.Visible = Get("update", "") == "1" && action != "Install";
        rescan.Visible = quiet && Get("update", "") != "1"; repair.Visible = Get("installed", "0") == "1"; remove.Visible = Get("removable", "0") == "1";
    }
    string Get(string k, string d) { string v; return state.TryGetValue(k, out v) ? v : d; }

    async Task Run(string mode, string extra) {
        running = true; failCode = failTitle = failAdvice = done = null;
        foreach (var b in buttons) b.Enabled = false;
        bool status = mode == "Status";
        if (!status) { step.Text = "Начинаю…"; Append("--- " + mode + " ---"); }
        bar.Style = ProgressBarStyle.Marquee; bar.Visible = true;
        try {
            int code = await Task.Run(() => Execute(mode, extra));
            // Строки вывода приходят через очередь окна; даём ей опустеть.
            await Task.Yield();
            if (code != 0 && failCode == null) {
                failCode = "START"; failTitle = "Не удалось выполнить операцию";
                failAdvice = "Возможно, запуск сценариев PowerShell запрещён политикой Windows. Код " + code + ". Откройте подробности.";
            }
        } catch (Exception e) {
            Append(e.Message); failCode = "START"; failTitle = "Не удалось запустить PowerShell"; failAdvice = e.Message;
        } finally {
            running = false; bar.Visible = false; if (status) { } else step.Text = "";
            foreach (var b in buttons) b.Enabled = true;
        }
    }

    int Execute(string mode, string extra) {
        string ps = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
        // Bypass действует только на этот процесс: скачанные файлы помечены Windows и иначе
        // не запустятся. Целостность комплекта проверяет сам Install.ps1 по SHA-256.
        var si = new ProcessStartInfo(ps, "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" + Path.Combine(source, "Install.ps1")
            + "\" -Mode " + mode + " -HostPid " + Process.GetCurrentProcess().Id + extra) {
            UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Environment.SystemDirectory,
            RedirectStandardOutput = true, RedirectStandardError = true, StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8
        };
        using (var p = new Process { StartInfo = si }) {
            p.OutputDataReceived += (o, e) => Post(e.Data); p.ErrorDataReceived += (o, e) => Post(e.Data);
            p.Start(); p.BeginOutputReadLine(); p.BeginErrorReadLine(); p.WaitForExit();
            return p.ExitCode;
        }
    }
    void Post(string s) { if (!string.IsNullOrEmpty(s) && IsHandleCreated && !IsDisposed) Invoke(new Action<string>(Line), s); }
    void Append(string s) { log.AppendText(s + Environment.NewLine); }
    void Line(string s) {
        if (s.StartsWith("@SET ")) { int i = s.IndexOf('='); if (i > 5) state[s.Substring(5, i - 5)] = s.Substring(i + 1); return; }
        if (s.StartsWith("@DONE ")) { done = s.Substring(6); Append(done); return; }
        if (s.StartsWith("@FAIL ")) {
            var f = s.Substring(6).Split(new[] { '|' }, 3);
            if (f.Length == 3) { failCode = f[0]; failTitle = f[1]; failAdvice = f[2]; Append("Ошибка: " + f[1] + ". " + f[2]); return; }
        }
        if (s.StartsWith("@STEP ")) {
            int sp = s.IndexOf(' ', 6), sl = s.IndexOf('/', 6), n, t;
            if (sp > 0 && sl > 0 && sl < sp && int.TryParse(s.Substring(6, sl - 6), out n) && int.TryParse(s.Substring(sl + 1, sp - sl - 1), out t)) {
                step.Text = s.Substring(sp + 1);
                if (t > 1) { bar.Style = ProgressBarStyle.Continuous; bar.Maximum = t; bar.Value = Math.Max(0, Math.Min(t, n)); } else bar.Style = ProgressBarStyle.Marquee;
                return;
            }
        }
        Append(s);
    }
}
