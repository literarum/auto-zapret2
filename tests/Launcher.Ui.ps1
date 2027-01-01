# Окно в CI: запускается, получает состояние, содержит запрос прав администратора. Снимок печатается в журнал.
param([Parameter(Mandatory)][string]$Package,[string]$Expect='Не установлено',[switch]$Dark)
$exe="$Package\Launcher.exe"
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,System.Drawing
Add-Type -Namespace Z -Name W -MemberDefinition '[DllImport("kernel32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr LoadLibraryEx(string f,IntPtr r,uint n);
[DllImport("kernel32.dll")] public static extern IntPtr FindResource(IntPtr m,IntPtr n,IntPtr t);
[DllImport("kernel32.dll")] public static extern IntPtr LoadResource(IntPtr m,IntPtr r);
[DllImport("kernel32.dll")] public static extern int SizeofResource(IntPtr m,IntPtr r);
[DllImport("kernel32.dll")] public static extern bool FreeLibrary(IntPtr m);
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint f,uint x,uint y,uint d,IntPtr e);'
$bad=0;function Ui([string]$Name,$Ok){if($Ok){Write-Host "ok   ui: $Name"}else{$script:bad++;Write-Host "::error::FAIL ui: $Name"}}
# Манифест читает сама Windows. CI работает под администратором и его отсутствия иначе не заметит.
$lib=[Z.W]::LoadLibraryEx($exe,[IntPtr]::Zero,2);$res=[Z.W]::FindResource($lib,[IntPtr]1,[IntPtr]24);$text=''
if($res -ne [IntPtr]::Zero){$b=New-Object byte[] ([Z.W]::SizeofResource($lib,$res));[Runtime.InteropServices.Marshal]::Copy([Z.W]::LoadResource($lib,$res),$b,0,$b.Length);$text=[Text.Encoding]::UTF8.GetString($b)}
$null=[Z.W]::FreeLibrary($lib)   # иначе файл останется занят этим процессом
Ui 'asks for administrator' ($text -match 'level="requireAdministrator"')
$v=(Get-Item $exe).VersionInfo;Ui "file version $($v.FileVersion)" ($v.FileVersion -match '^\d+\.\d+\.\d+$' -and $v.ProductName -eq 'Zapret2 Adaptive Suite')
$theme='HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
if($Dark){if(!(Test-Path $theme)){$null=New-Item $theme -Force};Set-ItemProperty $theme AppsUseLightTheme 0 -Type DWord}
$p=Start-Process $exe -PassThru;$names=@()
for($i=0;$i -lt 40;$i++){
    Start-Sleep 1;$p.Refresh();if($p.HasExited){break};if($p.MainWindowHandle -eq [IntPtr]::Zero){continue}
    $w=[Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle)
    $names=@($w.FindAll('Descendants',[Windows.Automation.Condition]::TrueCondition)|ForEach-Object {$_.Current.Name});if($names -contains $Expect){break}
}
Write-Host ($names -join ' | ');Ui "shows $Expect" ($names -contains $Expect)
if(!$p.HasExited){
    try{
        $null=[Z.W]::SetProcessDPIAware();$null=[Z.W]::SetForegroundWindow($p.MainWindowHandle);Start-Sleep 1
        $menu=@($w.FindAll('Descendants',[Windows.Automation.Condition]::TrueCondition)|Where-Object {$_.Current.Name -like 'Ещё*'})
        if($menu.Count){$b=$menu[0].Current.BoundingRectangle;$null=[Z.W]::SetCursorPos([int]($b.X+$b.Width/2),[int]($b.Y+$b.Height/2));[Z.W]::mouse_event(2,0,0,0,[IntPtr]::Zero);[Z.W]::mouse_event(4,0,0,0,[IntPtr]::Zero);Start-Sleep 2}
        $r=$w.Current.BoundingRectangle;$bmp=New-Object Drawing.Bitmap ([int]$r.Width),([int]$r.Height+$(if($menu.Count){230}else{0}));$g=[Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen([int]$r.X,[int]$r.Y,0,0,$bmp.Size);$ms=New-Object IO.MemoryStream;$bmp.Save($ms,[Drawing.Imaging.ImageFormat]::Png)
        Write-Host ('PNG:'+[Convert]::ToBase64String($ms.ToArray()))
    }catch{Write-Host "no screenshot: $($_.Exception.Message)"}
    $p.Kill()
}
if($bad){exit 1};exit 0
