$ErrorActionPreference = 'Continue'
$log = 'C:\Temp\np-customsdb-diag.txt'
$exe = 'E:\Code\NexusPad\src-tauri\target\debug\deps\lifecycle_reset-c49af3138f1e3927.exe'
function Test-Exe {
    $p = Start-Process -FilePath $exe -ArgumentList '--list' -PassThru -WindowStyle Hidden
    if (-not $p.WaitForExit(10000)) { $p.Kill(); return -999 }
    return $p.ExitCode
}
"=== custom SDB diagnosis $(Get-Date) ===" | Out-File $log
$dir = 'C:\Windows\AppPatch\CustomSDB'
$sdbs = @(
    '{08274920-8908-45c2-9258-8ad67ff77b09}.sdb',
    '{ad846bae-d44b-4722-abad-f7420e08bcd9}.sdb'
)
$base = Test-Exe
"baseline exit=$base" | Out-File $log -Append
foreach ($s in $sdbs) {
    $p = Join-Path $dir $s
    if (-not (Test-Path $p)) { "skip missing $s" | Out-File $log -Append; continue }
    try {
        Rename-Item $p "$s.bak" -Force
        $r = Test-Exe
        "renamed $s -> exit=$r" | Out-File $log -Append
    } finally {
        if (Test-Path "$p.bak") {
            Rename-Item "$p.bak" $s -Force
            "restored $s" | Out-File $log -Append
        }
    }
}
# 若单个改名未命中，试两个同时改名
try {
    foreach ($s in $sdbs) {
        $p = Join-Path $dir $s
        if (Test-Path $p) { Rename-Item $p "$s.bak" -Force }
    }
    $r = Test-Exe
    "both renamed -> exit=$r" | Out-File $log -Append
} finally {
    foreach ($s in $sdbs) {
        $p = Join-Path $dir $s
        if (Test-Path "$p.bak") {
            Rename-Item "$p.bak" $s -Force
            "restored $s" | Out-File $log -Append
        }
    }
}
"=== done ===" | Out-File $log -Append
