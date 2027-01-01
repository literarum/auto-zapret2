using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;
using System.Security.Principal;

static class Launcher {
    [STAThread] static int Main(string[] args) {
        string dir=AppDomain.CurrentDomain.BaseDirectory;
        if(args.Length==1 && args[0]=="--self-test") return File.Exists(Path.Combine(dir,"Install.ps1")) && Directory.Exists(Path.Combine(dir,"Zapret2")) ? 0 : 2;
        string mode=null;
        if(args.Length>1)return 2;
        if(args.Length==1) {
            if(args[0]=="--force")mode="Force";
            else if(args[0]=="--menu")mode="Menu";
            else if(args[0]=="--check")mode="Check";
            else return 2;
        }
        if(!new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator)) {
            MessageBox.Show("Для установки нужны права администратора. Подтвердите обычный запрос UAC.","Zapret2 Adaptive Suite",MessageBoxButtons.OK,MessageBoxIcon.Warning);return 3;
        }
        Application.EnableVisualStyles();Application.SetCompatibleTextRenderingDefault(false);
        Application.Run(new PanelWindow(dir,mode));return 0;
    }
}
sealed class PanelWindow:Form {
    readonly TextBox log=new TextBox();
    readonly Label status=new Label();
    readonly FlowLayoutPanel buttons=new FlowLayoutPanel();
    readonly string source; bool running;
    public PanelWindow(string sourceDir,string autoMode) {
        source=sourceDir; Text="Zapret2 Adaptive Suite";StartPosition=FormStartPosition.CenterScreen;
        Font=new Font("Segoe UI",10);ClientSize=new Size(760,520);MinimumSize=new Size(660,420);BackColor=Color.White;
        var outer=new TableLayoutPanel{Dock=DockStyle.Fill,Padding=new Padding(18),ColumnCount=1,RowCount=4};
        outer.RowStyles.Add(new RowStyle(SizeType.Absolute,64));outer.RowStyles.Add(new RowStyle(SizeType.Absolute,76));
        outer.RowStyles.Add(new RowStyle(SizeType.Percent,100));outer.RowStyles.Add(new RowStyle(SizeType.Absolute,34));
        var heading=new Label{Text="Zapret2 Adaptive Suite  |  2.4",Font=new Font("Segoe UI",18,FontStyle.Bold),Dock=DockStyle.Fill,TextAlign=ContentAlignment.MiddleLeft};
        buttons.Dock=DockStyle.Fill;buttons.WrapContents=true;
        AddButton("Установить","Install");AddButton("Проверить","Check");AddButton("Полный тест","Test");AddButton("Переподбор","Force");AddButton("Меню Zapret2","Menu");AddButton("Отчёты","Reports");AddButton("Удалить","Remove");
        log.Dock=DockStyle.Fill;log.Multiline=true;log.ReadOnly=true;log.WordWrap=true;log.ScrollBars=ScrollBars.Vertical;log.Font=new Font("Consolas",10);
        log.Text="Комплект предназначен для личных Windows 10/11 x64.\r\nУстановка не перезаписывает чужую службу и не меняет DNS.\r\nПолный тест не регистрирует службы и задания.\r\n";
        status.Dock=DockStyle.Fill;status.Text="Готов к работе";status.TextAlign=ContentAlignment.MiddleLeft;
        outer.Controls.Add(heading,0,0);outer.Controls.Add(buttons,0,1);outer.Controls.Add(log,0,2);outer.Controls.Add(status,0,3);Controls.Add(outer);
        FormClosing+=delegate(object o,FormClosingEventArgs e){if(running){e.Cancel=true;MessageBox.Show("Дождитесь завершения текущей операции, чтобы не прерывать транзакцию.");}};
        if(autoMode!=null)Shown+=delegate{RunMode(autoMode);};
    }
    void AddButton(string label,string mode) {
        var b=new Button{Text=label,AutoSize=true,Height=30,Margin=new Padding(2),Cursor=Cursors.Hand};
        if(mode=="Install"){b.BackColor=Color.FromArgb(0,87,184);b.ForeColor=Color.White;b.FlatStyle=FlatStyle.Flat;}
        b.Click+=delegate{if(mode=="Remove" && MessageBox.Show("Остановить и удалить только службу и задания этой установки? Файлы и отчёты будут сохранены.","Удаление",MessageBoxButtons.YesNo,MessageBoxIcon.Warning)!=DialogResult.Yes)return;RunMode(mode);};
        buttons.Controls.Add(b);
    }
    void Line(string s){if(IsDisposed||string.IsNullOrEmpty(s))return;if(InvokeRequired){BeginInvoke(new Action<string>(Line),s);return;}log.AppendText(s+Environment.NewLine);log.SelectionStart=log.TextLength;log.ScrollToCaret();}
    async void RunMode(string mode) {
        if(running)return;running=true;buttons.Enabled=false;status.Text="Выполняется: "+mode;
        try {
            int code=await Task.Run(()=>{
                string ps=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),"System32","WindowsPowerShell","v1.0","powershell.exe");
                var si=new ProcessStartInfo(ps,"-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File \""+Path.Combine(source,"Install.ps1")+"\" -Mode "+mode);
                si.UseShellExecute=false;si.CreateNoWindow=true;si.WorkingDirectory=source;si.RedirectStandardOutput=true;si.RedirectStandardError=true;
                si.StandardOutputEncoding=Encoding.UTF8;si.StandardErrorEncoding=Encoding.UTF8;
                using(var p=new Process{StartInfo=si}){p.OutputDataReceived+=(o,e)=>Line(e.Data);p.ErrorDataReceived+=(o,e)=>Line(e.Data);if(!p.Start())throw new InvalidOperationException("Не удалось запустить PowerShell.");p.BeginOutputReadLine();p.BeginErrorReadLine();p.WaitForExit();return p.ExitCode;}
            });
            status.Text=code==0?"Операция завершена. Проверьте RESULT в журнале.":"Операция остановлена с ошибкой. Код "+code;
        }catch(Exception e){Line(e.Message);status.Text="Ошибка запуска";}
        finally{running=false;buttons.Enabled=true;}
    }
}