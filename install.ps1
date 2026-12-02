#requires -version 5.1
# 一键安装：检查文件、下载 ADB、启动守护进程、提示后续步骤
# 进度同时写进 data\install.log（UTF-8），安装器靠读这个文件显示，避免控制台编码问题
$ErrorActionPreference = 'Stop'
$Root = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
Set-Location $Root

$core = Join-Path $Root 'core'
$data = Join-Path $Root 'data'
$tools = Join-Path $Root 'tools'
foreach ($d in @($core, $data, $tools)) {
    if (-not (Test-Path $d)) { $null = New-Item -ItemType Directory -Path $d -Force }
}

$InstallLog = Join-Path $data 'install.log'
$Utf8 = New-Object Text.UTF8Encoding($false)
try { [IO.File]::WriteAllText($InstallLog, '', $Utf8) } catch { }

function Say([string]$m) {
    try { [IO.File]::AppendAllText($InstallLog, $m + [Environment]::NewLine, $Utf8) } catch { }
    Write-Output $m
}

Say ''
Say '  LolPresence · NekoTrak 状态插件'
Say '  ------------------------------------'
Say "  安装目录: $Root"
Say ''

# 1) 检查文件齐全
$need = @(
    (Join-Path $Root 'NekoTrakStatus.exe'),
    (Join-Path $core 'lol-status.ps1'),
    (Join-Path $core 'phone-status.ps1'),
    (Join-Path $core 'presence-daemon.ps1')
)
foreach ($f in $need) {
    if (-not (Test-Path $f)) {
        Say ("  缺少文件: " + $f)
        exit 1
    }
}
Say '  [1/3] 文件齐全'

# 2) 检查 / 下载 platform-tools
$adb = Join-Path $tools 'platform-tools\adb.exe'
if (-not (Test-Path $adb)) {
    Say '  [2/3] 没找到 adb，正在下载 platform-tools（约 8MB，只有手机状态需要）...'
    $zip = Join-Path $env:TEMP 'platform-tools.zip'
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip' -OutFile $zip -UseBasicParsing
        Expand-Archive -Path $zip -DestinationPath $tools -Force
        Remove-Item $zip -Force -ErrorAction SilentlyContinue
        if (Test-Path $adb) { Say '        adb 就绪' }
        else { Say '        解压后仍找不到 adb，请手动下载 platform-tools 放到 tools 目录' }
    } catch {
        Say ('        下载失败：' + $_.Exception.Message)
        Say '        跳过即可，只影响手机状态；LoL 状态不需要 adb'
    }
} else {
    Say '  [2/3] adb 已存在'
}

# 3) 守护进程: 一律重启一次
#    presence-daemon.ps1 是进程启动时加载的, 热重载只对 lol-status.ps1 生效;
#    覆盖升级时不重启, 主循环的改动就永远装不进去。
$lockPath = Join-Path $data 'daemon.lock'
$stopPath = Join-Path $data 'daemon.stop'
$running = $false
try {
    $fs = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    $fs.Close()
} catch {
    $running = $true
}

if ($running) {
    Say '  [3/3] 先停止已在运行的守护进程...'
    try { [IO.File]::WriteAllText($stopPath, '', $Utf8) } catch { }
    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep -Milliseconds 200
        try {
            $fs = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
            $fs.Close()
            break
        } catch { }
    }
}
# 万一上一个进程没来得及删, 留着会让新进程一启动就退出
if (Test-Path $stopPath) { Remove-Item $stopPath -Force -ErrorAction SilentlyContinue }

Say '  [3/3] 启动守护进程...'
Start-Process 'powershell.exe' -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $core 'presence-daemon.ps1') -WindowStyle Hidden
Start-Sleep -Seconds 2
Say '        已启动'

Say ''
Say '  接下来：'
Say '    1. 打开桌面上的「NekoTrak 状态管家」'
Say '    2. 点「安装开机自启」，UAC 点“是”'
Say '    3. 点「复制 LoL 那行」/「复制 手机 那行」，粘到 NekoTrak 的同步列表'
Say '    4. 手机要用的话，点「配对向导」'
Say ''
Say '  装完这个窗口可以关掉，管理器也可以关掉，开机自动运行。'
Say ''
