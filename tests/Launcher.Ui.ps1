# Снимок окна в CI: проверяет, что Launcher.exe запускается и получает состояние.
param([Parameter(Mandatory)][string]$Package)
$p=Start-Process "$Package\Launcher.exe" -PassThru;Start-Sleep 15
$p.Refresh();$ok=!$p.HasExited -and $p.MainWindowTitle -eq 'Zapret2'
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
if($ok){
    $w=[Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle)
    $names=@($w.FindAll('Descendants',[Windows.Automation.Condition]::TrueCondition)|ForEach-Object {$_.Current.Name})
    Write-Host ($names -join ' | ');$ok=($names -contains 'Установить') -and ($names -contains 'Не установлено')
}
if(!$p.HasExited){$p.Kill()};if(!$ok){Write-Host '::error::Launcher UI';exit 1};Write-Host 'ok launcher ui'
