param(
    [ValidateRange(1, 1000)]
    [int]$Cycles = 3
)

$ErrorActionPreference = 'Stop'

$expectedCommit = 'b66d02d57e32cc8595369c53418b843e958649b4'
$probeRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = (Resolve-Path (Join-Path $probeRoot '..\..')).Path
$sdkRoot = Join-Path $repoRoot 'src-tauri\vendor\vigem-client'
$source = Join-Path $probeRoot 'probe.cpp'
$outDir = Join-Path $env:LOCALAPPDATA 'NexusPad\debug\vigem-rumble-probe'
$exe = Join-Path $outDir 'vigem-rumble-probe.exe'

$upstream = Get-Content -Raw -LiteralPath (Join-Path $sdkRoot 'UPSTREAM.txt')
$actualCommit = ([regex]::Match($upstream, '(?m)^Commit:\s*([0-9a-f]{40})$')).Groups[1].Value
if ($actualCommit -ne $expectedCommit) {
    throw "ViGEmClient source mismatch. Expected $expectedCommit, got $actualCommit."
}

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$installPath = $null
if (Test-Path -LiteralPath $vswhere) {
    $installPath = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath | Select-Object -First 1)
}
if (-not $installPath -and (Test-Path -LiteralPath 'D:\BuildTools')) {
    $installPath = 'D:\BuildTools'
}
if (-not $installPath) {
    throw 'Visual Studio C++ Build Tools were not found.'
}

$vcvars = Join-Path $installPath 'VC\Auxiliary\Build\vcvars64.bat'
if (-not (Test-Path -LiteralPath $vcvars)) {
    throw "vcvars64.bat was not found at $vcvars"
}

$environment = & cmd.exe /d /s /c "`"$vcvars`" >nul && set"
foreach ($line in $environment) {
    if ($line -cmatch '^PATH=(.*)$') {
        Set-Item -Path 'Env:Path' -Value $matches[1]
    } elseif ($line -cnotmatch '^Path=' -and $line -match '^([^=]+)=(.*)$') {
        Set-Item -Path "Env:$($matches[1])" -Value $matches[2]
    }
}

New-Item -ItemType Directory -Path $outDir -Force | Out-Null

$sdkInclude = Join-Path $sdkRoot 'include'
$sdkSourceDir = Join-Path $sdkRoot 'src'
$sdkSource = Join-Path $sdkSourceDir 'ViGEmClient.cpp'
$cl = Join-Path $env:VCToolsInstallDir 'bin\Hostx64\x64\cl.exe'
if (-not (Test-Path -LiteralPath $cl)) {
    throw "MSVC compiler was not found at $cl"
}
$compileArgs = @(
    '/nologo',
    '/std:c++17',
    '/EHsc',
    '/O2',
    '/MT',
    '/DUNICODE',
    '/D_UNICODE',
    "/I$sdkInclude",
    "/I$sdkSourceDir",
    $source,
    $sdkSource,
    "/Fe:$exe",
    '/link',
    'setupapi.lib',
    'hid.lib',
    'xinput.lib'
)

& $cl @compileArgs
if ($LASTEXITCODE -ne 0) {
    throw "Probe compilation failed with exit code $LASTEXITCODE."
}

$timestamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$log = Join-Path $outDir "probe_${timestamp}_${Cycles}cycles.log"
$driver = Get-Item -LiteralPath 'C:\Windows\System32\drivers\ViGEmBus.sys'
$applicationVersion = (Get-Content -Raw -LiteralPath (Join-Path $repoRoot 'src-tauri\tauri.conf.json') | ConvertFrom-Json).version

"DRIVER_FILE_VERSION=$($driver.VersionInfo.FileVersion)" | Tee-Object -FilePath $log
"DRIVER_PRODUCT_VERSION=$($driver.VersionInfo.ProductVersion)" | Tee-Object -FilePath $log -Append
"SDK_COMMIT=$actualCommit" | Tee-Object -FilePath $log -Append
"APPLICATION_VERSION=$applicationVersion" | Tee-Object -FilePath $log -Append
"ARCHITECTURE=$env:VSCMD_ARG_TGT_ARCH" | Tee-Object -FilePath $log -Append

$probeOutput = & $exe --cycles $Cycles 2>&1
$exitCode = $LASTEXITCODE
$probeOutput | Tee-Object -FilePath $log -Append
"PROBE_EXIT_CODE=$exitCode" | Tee-Object -FilePath $log -Append
"PROBE_LOG=$log"

exit $exitCode
