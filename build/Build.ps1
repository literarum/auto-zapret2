# Собирает Launcher.exe и PackageManifest.json. Работает в Windows (csc из .NET Framework)
# и в Linux/macOS (mcs из Mono). -Zip дополнительно создаёт архив для раздачи.
param([string]$Zip,[switch]$SkipLauncher,[string]$LauncherOut)
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot;$pkg=Join-Path $repo 'package'
# Windows PowerShell 5.1 читает кириллицу в сценарии только при наличии BOM.
foreach($f in @('Install.ps1','Adaptive/Engine.ps1','Adaptive/Controller.ps1','README_RU.txt')){
    $p=Join-Path $pkg $f;$t=[IO.File]::ReadAllText($p) -replace "`r?`n","`r`n"
    [IO.File]::WriteAllText($p,$t,[Text.UTF8Encoding]::new($true))
}
if(!$SkipLauncher){
    . (Join-Path $pkg 'Adaptive/Engine.ps1');. (Join-Path $PSScriptRoot 'Resources.ps1')
    $csc=if($env:WINDIR){Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'}else{'mcs'}
    $out=if($LauncherOut){$LauncherOut}else{Join-Path $pkg 'Launcher.exe'}
    $res=Join-Path ([IO.Path]::GetTempPath()) ('launcher-'+[guid]::NewGuid().ToString('N')+'.res')
    New-LauncherResources (Join-Path $repo 'src/Launcher.manifest') (Join-Path $repo 'src/Launcher.ico') $SuiteVersion $res
    $langversion=@(if(!$env:WINDIR){'-langversion:5'})
    & $csc -nologo -target:winexe -platform:x64 -optimize+ @langversion "-out:$out" "-win32res:$res" -r:System.dll -r:System.Core.dll -r:System.Drawing.dll -r:System.Windows.Forms.dll (Join-Path $repo 'src/Launcher.cs')
    Remove-Item -LiteralPath $res
    if($LASTEXITCODE){throw 'Launcher compile failed'}
    # Без этого ресурса окно не запросит права администратора и не сможет ничего установить.
    if(![Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($out)).Contains('requireAdministrator')){throw 'Launcher has no manifest'}
    if($LauncherOut){return}
}
$prefix=(Resolve-Path $pkg).Path.Length+1
$files=@(Get-ChildItem -LiteralPath $pkg -Recurse -File -Force|Where-Object {$_.Name -notin @('PackageManifest.json','.DS_Store','Thumbs.db','desktop.ini')}|ForEach-Object {
    [pscustomobject]@{Path=$_.FullName.Substring($prefix).Replace('/','\');Hash=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash;Bytes=$_.Length}
}|Sort-Object Path)
. (Join-Path $pkg 'Adaptive/Engine.ps1')
$m=[ordered]@{Schema=1;Product=$SuiteProduct;Version=$SuiteVersion;BundleVersion=([IO.File]::ReadAllText((Join-Path $pkg 'Zapret2/.service/version.txt'))).Trim();CreatedUtc=[DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss')+' UTC';Files=$files}
[IO.File]::WriteAllText((Join-Path $pkg 'PackageManifest.json'),(ConvertTo-Json $m -Depth 4),[Text.UTF8Encoding]::new($false))
Write-Output ('files='+$files.Count)
if($Zip){
    Add-Type -AssemblyName System.IO.Compression
    if(Test-Path $Zip){Remove-Item $Zip}
    $fs=[IO.File]::Create($Zip);$z=[IO.Compression.ZipArchive]::new($fs,[IO.Compression.ZipArchiveMode]::Create)
    try{
        foreach($rel in @($files.Path)+@('PackageManifest.json')){
            $e=$z.CreateEntry('Zapret2 Adaptive Suite/'+$rel.Replace('\','/'),[IO.Compression.CompressionLevel]::Optimal)
            $s=$e.Open();$b=[IO.File]::ReadAllBytes((Join-Path $pkg $rel.Replace('\',[IO.Path]::DirectorySeparatorChar)));$s.Write($b,0,$b.Length);$s.Dispose()
        }
    }finally{$z.Dispose();$fs.Dispose()}
}
