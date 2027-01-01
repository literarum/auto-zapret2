# Собирает Launcher.exe и PackageManifest.json. Работает в Windows (csc из .NET Framework)
# и в Linux/macOS (mcs из Mono). -Zip создаёт архив для раздачи: внутри один Zapret2.exe.
param([string]$Zip,[switch]$SkipLauncher,[string]$LauncherOut)
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot;$pkg=Join-Path $repo 'package'
# Windows PowerShell 5.1 читает кириллицу в сценарии только при наличии BOM.
foreach($f in @('Install.ps1','Adaptive/Engine.ps1','Adaptive/Controller.ps1','README_RU.txt')){
    $p=Join-Path $pkg $f;$t=[IO.File]::ReadAllText($p) -replace "`r?`n","`r`n"
    [IO.File]::WriteAllText($p,$t,[Text.UTF8Encoding]::new($true))
}
. (Join-Path $pkg 'Adaptive/Engine.ps1');. (Join-Path $PSScriptRoot 'Resources.ps1')
# С комплектом внутри ($Payload) то же окно становится установщиком Zapret2.exe.
function Build-Launcher([string]$Out,[string]$Payload){
    $csc=if($env:WINDIR){Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'}else{'mcs'}
    $res=Join-Path ([IO.Path]::GetTempPath()) ('launcher-'+[guid]::NewGuid().ToString('N')+'.res')
    New-LauncherResources (Join-Path $repo 'src/Launcher.manifest') (Join-Path $repo 'src/Launcher.ico') $SuiteVersion $res
    $more=@(if(!$env:WINDIR){'-langversion:5'};if($Payload){"-resource:$Payload,package"})
    & $csc -nologo -target:winexe -platform:x64 -optimize+ @more "-out:$Out" "-win32res:$res" -r:System.dll -r:System.Core.dll -r:System.Drawing.dll -r:System.Windows.Forms.dll -r:System.IO.Compression.dll (Join-Path $repo 'src/Launcher.cs')
    Remove-Item -LiteralPath $res
    if($LASTEXITCODE){throw 'Launcher compile failed'}
    # Без этого ресурса окно не запросит права администратора и не сможет ничего установить.
    if(![Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($Out)).Contains('requireAdministrator')){throw 'Launcher has no manifest'}
}
function Write-Zip([string]$Path,$Entries){
    Add-Type -AssemblyName System.IO.Compression
    $fs=[IO.File]::Create($Path);$z=[IO.Compression.ZipArchive]::new($fs,[IO.Compression.ZipArchiveMode]::Create)
    try{foreach($x in $Entries){$s=$z.CreateEntry($x[0],[IO.Compression.CompressionLevel]::Optimal).Open();$b=[IO.File]::ReadAllBytes($x[1]);$s.Write($b,0,$b.Length);$s.Dispose()}}
    finally{$z.Dispose();$fs.Dispose()}
}
if(!$SkipLauncher){
    $out=if($LauncherOut){$LauncherOut}else{Join-Path $pkg 'Launcher.exe'}
    Build-Launcher $out
    if($LauncherOut){return}
}
$prefix=(Resolve-Path $pkg).Path.Length+1
$files=@(Get-ChildItem -LiteralPath $pkg -Recurse -File -Force|Where-Object {$_.Name -notin @('PackageManifest.json','.DS_Store','Thumbs.db','desktop.ini')}|ForEach-Object {
    [pscustomobject]@{Path=$_.FullName.Substring($prefix).Replace('/','\');Hash=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash;Bytes=$_.Length}
}|Sort-Object Path)
$m=[ordered]@{Schema=1;Product=$SuiteProduct;Version=$SuiteVersion;BundleVersion=([IO.File]::ReadAllText((Join-Path $pkg 'Zapret2/.service/version.txt'))).Trim();CreatedUtc=[DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss')+' UTC';Files=$files}
[IO.File]::WriteAllText((Join-Path $pkg 'PackageManifest.json'),(ConvertTo-Json $m -Depth 4),[Text.UTF8Encoding]::new($false))
Write-Output ('files='+$files.Count)
if($Zip){
    $tmp=Join-Path ([IO.Path]::GetTempPath()) ('setup-'+[guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($tmp)
    try{
        $inner=Join-Path $tmp 'package.zip';$exe=Join-Path $tmp 'Zapret2.exe'
        Write-Zip $inner @(@($files.Path)+@('PackageManifest.json')|ForEach-Object {,@($_.Replace('\','/'),(Join-Path $pkg $_.Replace('\',[IO.Path]::DirectorySeparatorChar)))})
        Build-Launcher $exe $inner
        Write-Zip $Zip @(,@('Zapret2.exe',$exe))
    }finally{Remove-Item -LiteralPath $tmp -Recurse -Force}
}
