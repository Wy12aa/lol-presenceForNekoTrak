#requires -version 5.1
# 常驻守护进程: 每 ~1.8 秒计算一次 LoL / 手机状态, 写进两个文本文件
# NekoTrak 那边只管 type 文件, 不再每条都启动 PowerShell
param(
    [int]$IntervalMs = 1800,
    [int]$GameIntervalMs = 2500,
    [switch]$Once
)

$ErrorActionPreference = 'SilentlyContinue'

# 降到低于正常优先级, 打游戏时尽量不抢 CPU
try { (Get-Process -Id $PID).PriorityClass = 'BelowNormal' } catch { }

$Core = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$Root = Split-Path $Core -Parent
$Data = Join-Path $Root 'data'
if (-not (Test-Path $Data)) { $null = New-Item -ItemType Directory -Path $Data -Force }

$OutLol    = Join-Path $Data 'out-lol.txt'
$OutPhone  = Join-Path $Data 'out-phone.txt'
$Heartbeat = Join-Path $Data 'daemon-heartbeat.txt'
$LogPath   = Join-Path $Data 'daemon.log'
$Utf8NoBom = New-Object Text.UTF8Encoding($false)

if (-not (Test-Path $LogPath)) {
    try { [IO.File]::WriteAllText($LogPath, '', $Utf8NoBom) } catch { }
}

# 单实例: 用独占文件锁, 避免两个守护进程抢着写
$LockPath = Join-Path $Data 'daemon.lock'
$lockStream = $null
if (-not $Once) {
    try {
        $lockStream = [IO.File]::Open($LockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    } catch {
        exit
    }
}

function Log([string]$m) {
    try {
        $line = '{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $m
        [IO.File]::AppendAllText($LogPath, $line + [Environment]::NewLine, $Utf8NoBom)
        $fi = New-Object IO.FileInfo($LogPath)
        if ($fi.Length -gt 60000) {
            $lines = [IO.File]::ReadAllLines($LogPath)
            if ($lines.Count -gt 400) {
                $keep = $lines[($lines.Count - 400)..($lines.Count - 1)]
                [IO.File]::WriteAllLines($LogPath, $keep, $Utf8NoBom)
            }
        }
    } catch { }
}

# 只加载函数, 不执行两个脚本的主流程
$LolScript   = Join-Path $Core 'lol-status.ps1'
$PhoneScript = Join-Path $Core 'phone-status.ps1'
. $LolScript -NoMain
. $PhoneScript -NoMain
$lolStamp   = (Get-Item $LolScript).LastWriteTime
$phoneStamp = (Get-Item $PhoneScript).LastWriteTime

function Save-Text([string]$path, [string]$text) {
    try { [IO.File]::WriteAllText($path, $text, $Utf8NoBom) } catch { }
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
Log ('daemon start admin=' + $isAdmin)

try {
    $lastPhone = ''
    $phoneAge = 99
    $prevPhase = ''

    while ($true) {
        # 管理器(可能不是管理员)通过停止标记文件来优雅退出
        if (Test-Path (Join-Path $Data 'daemon.stop')) {
            try { [IO.File]::Delete((Join-Path $Data 'daemon.stop')) } catch { }
            Log 'stop requested'
            break
        }

        $sw = [Diagnostics.Stopwatch]::StartNew()

        # 设置被管理器改过就重新加载, 不用重启守护进程
        $t = (Get-Item $LolScript).LastWriteTime
        if ($t -ne $lolStamp) { . $LolScript -NoMain; $lolStamp = $t; Log 'reload lol settings' }
        $t = (Get-Item $PhoneScript).LastWriteTime
        if ($t -ne $phoneStamp) { . $PhoneScript -NoMain; $phoneStamp = $t; Log 'reload phone settings' }

        $lol = ''
        $phone = ''
        try { $lol = Invoke-LolStatus } catch { }
        try {
            if (-not $lol) {
                # 手机状态查询要 spawn adb + 跑 dumpsys, 单次 300ms 左右,
                # 空闲时限频到约 5 秒一次, 中间复用上次结果
                if ($phoneAge -ge 3 -or -not $lastPhone) {
                    $lastPhone = Invoke-PhoneStatus
                    $phoneAge = 0
                }
                $phoneAge++
                $phone = $lastPhone
            } else {
                # 游戏内不需要手机状态; 回到空闲后立刻重新查一次
                $lastPhone = ''
                $phoneAge = 99
            }
        } catch { }

        # 一局刚结束 -> 标记今日统计需要刷新(只在这一刻查一次)
        $ph = [string]$Script:LastPhase
        if ($prevPhase -eq 'InProgress' -and $ph -ne 'InProgress') { $Script:TodayDirty = $true }
        if ($ph -eq 'EndOfGame' -or $ph -eq 'PreEndOfGame') { $Script:TodayDirty = $true }
        $prevPhase = $ph

        if ($lol -ne $Script:LastOutLol) { Save-Text $OutLol $lol; $Script:LastOutLol = $lol }
        if ($phone -ne $Script:LastOutPhone) { Save-Text $OutPhone $phone; $Script:LastOutPhone = $phone }
        Save-Text $Heartbeat ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))
        Log ('lol=[' + $lol + '] phone=[' + $phone + '] phase=' + $Script:LastPhase + ' lcu=' + $Script:HasSession + ' ' + [int]$sw.ElapsedMilliseconds + 'ms')

        if ($Once) { break }

        # 第一轮拿不到客户端接口时, 打一次诊断(只有一次)
        if (-not $Script:HasSession -and -not $Script:DiagDone) {
            $Script:DiagDone = $true
            try {
                $info = @()
                foreach ($n in 'LeagueClient', 'LeagueClientUx', 'LeagueClientUxRender') {
                    $ps = Get-CimInstance Win32_Process -Filter ("Name='" + $n + ".exe'") -ErrorAction SilentlyContinue
                    foreach ($x in @($ps)) {
                        $cl = [string]$x.CommandLine
                        $tok = $cl.Contains('remoting-auth-token')
                        if ($tok) {
                            $masked = [regex]::Replace($cl, '(remoting-auth-token=)[^\s"]+', '$1***')
                            Log ('cmdline: ' + $masked)
                        }
                        $info += ('{0}[len={1},tok={2}]' -f $n, $cl.Length, $tok)
                    }
                }
                if ($info.Count -eq 0) { Log 'diag: 没有英雄联盟进程' } else { Log ('diag: ' + ($info -join ' ')) }

                # 探一下各接口的真实返回码
                $auth = Get-CachedAuth
                if ($auth -and $auth.port -gt 0) {
                    $paths = '/lol-gameflow/v1/gameflow-phase', '/lol-gameflow/v1/session', '/lol-summoner/v1/current-summoner', '/lol-login/v1/session'
                    foreach ($pa in $paths) {
                        $code = 'ERR'
                        try {
                            $req = [Net.HttpWebRequest]::Create('https://127.0.0.1:' + $auth.port + $pa)
                            $req.Proxy = $null; $req.Timeout = 800; $req.KeepAlive = $false
                            [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }
                            $req.Headers.Add('Authorization', 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes('riot:' + $auth.token)))
                            $resp = $req.GetResponse()
                            $code = [int]$resp.StatusCode
                            $resp.Close()
                        } catch [Net.WebException] {
                            if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode } else { $code = $_.Exception.Message }
                        } catch { $code = 'X' }
                        Log ('probe ' + $pa + ' => ' + $code)
                    }
                }
            } catch { Log ('diag failed: ' + $_.Exception.Message) }
        }

        $wait = $IntervalMs - [int]$sw.ElapsedMilliseconds
        # 对局内放慢到 2.5 秒: NekoTrak 那边本来就是几秒读一次文件,
        # 而每次轮询都要让游戏进程序列化一遍数据, 拉得越勤越容易抢帧。
        if ($lol -and $Script:LastPhase -eq 'InProgress') {
            $wait = $GameIntervalMs - [int]$sw.ElapsedMilliseconds
        }
        if ($wait -lt 200) { $wait = 200 }
        Start-Sleep -Milliseconds $wait
    }
} finally {
    if (-not $Once) {
        Save-Text $OutLol ''
        Save-Text $OutPhone ''
        Log 'daemon stop'
        if ($lockStream) { $lockStream.Dispose() }
    }
}
