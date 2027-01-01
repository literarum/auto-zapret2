# Собирает Win32-ресурсы окна (.res): манифест с запросом прав администратора, значок и версию.
# Делаем это сами: компилятор mcs параметр -win32manifest молча игнорирует.
function New-LauncherResources([string]$Manifest,[string]$Icon,[string]$Version,[string]$Out){
    $ms=[IO.MemoryStream]::new();$w=[IO.BinaryWriter]::new($ms)
    function Add-Resource([int]$Type,[int]$Id,[byte[]]$Data){
        $w.Write([uint32]$Data.Length);$w.Write([uint32]32)
        $w.Write([uint16]0xFFFF);$w.Write([uint16]$Type);$w.Write([uint16]0xFFFF);$w.Write([uint16]$Id)
        $w.Write([uint32]0);$w.Write([uint16]0x1030);$w.Write([uint16]0);$w.Write([uint32]0);$w.Write([uint32]0)
        $w.Write($Data);while($ms.Length%4){$w.Write([byte]0)}
    }
    # Узел VERSIONINFO: длина, длина значения, тип, ключ, значение, дети; всё по границе 4 байт.
    function New-Node([string]$Key,[byte[]]$Value,[int]$Text,[object[]]$Children){
        $n=[IO.MemoryStream]::new();$b=[IO.BinaryWriter]::new($n)
        $b.Write([uint16]0);$b.Write([uint16]$(if($Text){$Value.Length/2}else{$Value.Length}));$b.Write([uint16]$Text)
        $b.Write([Text.Encoding]::Unicode.GetBytes($Key+"`0"));while($n.Length%4){$b.Write([byte]0)}
        $b.Write($Value)
        foreach($c in $Children){while($n.Length%4){$b.Write([byte]0)};$b.Write([byte[]]$c)}
        $r=$n.ToArray();[BitConverter]::GetBytes([uint16]$r.Length).CopyTo($r,0);,$r
    }
    Add-Resource 0 0 ([byte[]]@())
    $ico=[IO.File]::ReadAllBytes($Icon);$count=[BitConverter]::ToUInt16($ico,4)
    $group=[IO.MemoryStream]::new();$group.Write($ico,0,6)
    for($i=0;$i -lt $count;$i++){
        $e=6+16*$i;$size=[BitConverter]::ToInt32($ico,$e+8);$at=[BitConverter]::ToInt32($ico,$e+12)
        $d=New-Object byte[] $size;[Array]::Copy($ico,$at,$d,0,$size);Add-Resource 3 ($i+1) $d
        $group.Write($ico,$e,12);$group.Write([BitConverter]::GetBytes([uint16]($i+1)),0,2)
    }
    Add-Resource 14 32512 $group.ToArray()
    $v=[version]$Version;$hi=([uint32]$v.Major*65536)+$v.Minor;$lo=[uint32]([Math]::Max(0,$v.Build)*65536)
    $fixed=[IO.MemoryStream]::new();$f=[IO.BinaryWriter]::new($fixed)
    foreach($x in @([uint32]4277077181,65536,$hi,$lo,$hi,$lo,63,0,4,1,0,0,0)){$f.Write([uint32]$x)}
    $strings=@(foreach($p in @(@('FileDescription','Zapret2'),@('ProductName','Zapret2 Adaptive Suite'),@('FileVersion',$Version),@('ProductVersion',$Version),@('OriginalFilename','Launcher.exe'),@('InternalName','Launcher'))){
        ,(New-Node $p[0] ([Text.Encoding]::Unicode.GetBytes($p[1]+"`0")) 1 @())
    })
    $none=[byte[]]@()
    $table=New-Node '041904B0' $none 1 $strings
    $sfi=New-Node 'StringFileInfo' $none 1 @(,$table)
    $var=New-Node 'Translation' ([byte[]](0x19,0x04,0xB0,0x04)) 0 @()
    $vfi=New-Node 'VarFileInfo' $none 1 @(,$var)
    Add-Resource 16 1 (New-Node 'VS_VERSION_INFO' $fixed.ToArray() 0 @($sfi,$vfi))
    Add-Resource 24 1 ([IO.File]::ReadAllBytes($Manifest))
    [IO.File]::WriteAllBytes($Out,$ms.ToArray())
}
