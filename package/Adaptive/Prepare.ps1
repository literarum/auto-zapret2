param()
$ErrorActionPreference='Stop'
$root=Join-Path (Split-Path -Parent $PSScriptRoot) 'Zapret2'
$homeDir=$PSScriptRoot
$exe=Join-Path $root 'bin\winws2.exe'
$dest=Join-Path $homeDir 'Profiles'
$manifestPath=Join-Path $homeDir 'Manifest.json'
function Hash($path){(Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash}
function SafePath($path){
    $item=Get-Item -LiteralPath $path -Force -ErrorAction Stop
    if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw "Linked path: $path"}
}
function FilesUnder($path){
    SafePath $path
    foreach($i in Get-ChildItem -LiteralPath $path -Force -ErrorAction Stop){
        if($i.Attributes -band [IO.FileAttributes]::ReparsePoint){throw "Linked path: $($i.FullName)"}
        if($i.PSIsContainer){FilesUnder $i.FullName}else{$i.FullName}
    }
}
function ValidateConfig($path){
    $p=$null
    try{
        $s=New-Object Diagnostics.ProcessStartInfo
        $s.FileName=$exe;$s.Arguments='@"'+$path+'"';$s.WorkingDirectory=(Split-Path -Parent $exe)
        $s.UseShellExecute=$false;$s.CreateNoWindow=$true;$s.RedirectStandardOutput=$true;$s.RedirectStandardError=$true
        $p=[Diagnostics.Process]::Start($s);$out=$p.StandardOutput.ReadToEndAsync();$err=$p.StandardError.ReadToEndAsync()
        if(!$p.WaitForExit(25000)){ $p.Kill(); throw 'Dry run timeout' }
        if(!$out.Wait(1000) -or !$err.Wait(1000)){throw 'Dry run output timeout'}
        if($p.ExitCode -ne 0 -or $out.Result -notmatch '(?m)^command line parameters verified\s*$'){throw "Dry run failed (exit $($p.ExitCode))"}
    }finally{if($p){if(!$p.HasExited){try{$p.Kill()}catch{}};$p.Dispose()}}
}
$gate=$null
try{
    if(![Environment]::Is64BitOperatingSystem -or $PSVersionTable.PSVersion.Major -ne 5){throw 'Windows x64 / Windows PowerShell 5.1 required'}
    if(!( [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))){throw 'Administrator required'}
    if(Test-Path -LiteralPath $manifestPath){throw 'Manifest already exists; do not overwrite active release'}
    foreach($p in @($homeDir,$root,$dest)){SafePath $p}
    if((Hash $exe) -ne 'EB9807972C15F05A00416B0549D766A71C9186F8101D406E3CC6C16278164D9E'){throw 'Unexpected engine hash'}
    foreach($p in @($root,(Split-Path -Parent $root),(Split-Path -Parent (Split-Path -Parent $root)),$homeDir,$dest)){SafePath $p}
    $sha=[Security.Cryptography.SHA256]::Create()
    try{$key=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($root.ToUpperInvariant()))).Replace('-','')}finally{$sha.Dispose()}
    $gate=[Threading.Mutex]::new($false,'Global\Zapret2Next-Bundle-'+$key)
    $taken=$false
    try{$taken=$gate.WaitOne(0)}catch [Threading.AbandonedMutexException]{$taken=$true}
    if(!$taken){throw 'Bundle is busy'}
    $version=(Get-Content -LiteralPath (Join-Path $root '.service\version.txt') -Raw).Trim()
    $profiles=@(Get-ChildItem -LiteralPath (Join-Path $root 'presets') -File -Filter '*.txt.in'|ForEach-Object {$_.Name -replace '\.txt\.in$',''}|Where-Object {$_ -match '^[A-Za-z0-9 _-]+$' -and $_ -notin @('_base','_profiles','NEXT AGGRESSIVE','VOICE')}|Sort-Object)
    if($profiles.Count -ne 24){throw "Unexpected public preset count: $($profiles.Count)"}
    $targetSource=Get-Content -LiteralPath (Join-Path $root 'utils\compatibility-targets.json') -Raw -Encoding UTF8|ConvertFrom-Json
    $targets=@($targetSource|ForEach-Object {
        $uri=[Uri]$_.url
        if($uri.Scheme -ne 'https' -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or $_.name -notmatch '^[A-Za-z0-9]+$'){throw 'Invalid target'}
        [pscustomobject]@{Name=$_.name;Url=$uri.AbsoluteUri;Mandatory=[bool]$_.mandatory;Control=$false;Strict=($_.name -in @('DiscordMain','YouTubeWeb'))}
    })
    $targets+=@([pscustomobject]@{Name='Microsoft';Url='https://www.microsoft.com/';Mandatory=$false;Control=$true;Strict=$true},[pscustomobject]@{Name='Example';Url='https://example.com/';Mandatory=$false;Control=$true;Strict=$true})
    if($targets.Count -ne 10 -or @($targets|Where-Object Mandatory).Count -ne 4 -or @($targets.Name|Sort-Object -Unique).Count -ne 10){throw 'Unexpected target catalogue'}
    $ipset=(Get-Content -LiteralPath (Join-Path $root 'utils\ipset_filter.mode') -Raw).Trim()
    if($ipset -notin @('loaded','none')){throw 'Unsupported current IPSet mode'}
    $rows=@();$index=0
    foreach($name in $profiles){
        $index++;$file=('{0:D2}.txt' -f $index);$out=Join-Path $dest $file;$dry=$out+'.dry'
        if((Test-Path -LiteralPath $out) -or (Test-Path -LiteralPath $dry)){throw 'Output exists'}
        try{
            & (Join-Path $root 'utils\render-config.ps1') -Preset $name -Output $out -ValidationOutput $dry -IPSetMode $ipset | Out-Null
            if(!(Test-Path -LiteralPath $out -PathType Leaf) -or !(Test-Path -LiteralPath $dry -PathType Leaf)){throw 'Renderer did not create both files'}
            ValidateConfig $dry
            $rows+= [pscustomobject]@{Name=$name;File=$file;Hash=(Hash $out)}
            Write-Output ("PRESET_VALIDATED={0}/{1} {2}" -f $index,$profiles.Count,$name)
        }finally{if(Test-Path -LiteralPath $dry){Remove-Item -LiteralPath $dry -Force}}
    }
    $sourceFiles=@()
    foreach($name in @('presets','lua','lists','bin\fake','bin\windivert.filter')){$sourceFiles+=@(FilesUnder (Join-Path $root $name))}
    $sourceFiles+=@(Get-ChildItem -LiteralPath (Join-Path $root 'utils') -File|Where-Object {$_.Extension -in @('.mode','.ports','.ps1') -or $_.Name -eq 'compatibility-targets.json'}|Select-Object -ExpandProperty FullName)
    $sourceFiles+=@('bin\winws2.exe','bin\cygwin1.dll','bin\WinDivert.dll','bin\WinDivert64.sys','ENGINE_VERSION','.service\version.txt'|ForEach-Object {Join-Path $root $_})
    $fingerprint=@(foreach($path in ($sourceFiles|Sort-Object -Unique)){SafePath $path;[pscustomobject]@{Relative=$path.Substring($root.Length+1);Hash=(Hash $path)}})
    $manifest=[pscustomobject]@{Schema=1;Root=$root;BundleVersion=$version;EngineHash=(Hash $exe);CreatedUtc=[DateTime]::UtcNow.ToString('o');Profiles=$rows;Targets=$targets;Inputs=$fingerprint}
    [IO.File]::WriteAllText($manifestPath,($manifest|ConvertTo-Json -Depth 6),[Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $homeDir 'Manifest.sha256'),(Hash $manifestPath),[Text.Encoding]::ASCII)
    Write-Output ('MANIFEST_SHA='+ (Hash $manifestPath))
    Write-Output ('VALIDATED_PROFILES='+$rows.Count)
    Write-Output ('PINNED_INPUTS='+$fingerprint.Count)
    Write-Output 'PREPARE_SUCCESS'
}finally{
    if($gate){if($taken){$gate.ReleaseMutex()};$gate.Dispose()}
    Write-Output 'MEGASCRIPT_COMPLETE'
}
