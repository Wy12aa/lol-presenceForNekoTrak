#requires -version 5.1
# NekoTrak 自定义状态项: 手机当前在做什么(ADB 无线调试)
# 输出示例: "📱 抖音 · 🔋82%";  对局中/锁屏/没有手机时输出空
param(
    [switch]$Dbg,
    [switch]$Gbk,
    [switch]$NoMain
)

$ErrorActionPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls
[Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }
[Net.WebRequest]::DefaultWebProxy = $null

$Core       = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$Root       = Split-Path $Core -Parent
$Data       = Join-Path $Root 'data'
if (-not (Test-Path $Data)) { $null = New-Item -ItemType Directory -Path $Data -Force }
$AdbPath    = Join-Path $Root 'tools\platform-tools\adb.exe'
$PhoneFile  = Join-Path $Data 'phone.txt'
$PhoneCache = Join-Path $Data 'phone.cache'
$LcuCache   = Join-Path $Data 'lcu.cache'
$PLogPath   = Join-Path $Data 'phone.log'
$ShowPhone  = $true

$Script:Enc = if ($Gbk) { [Text.Encoding]::GetEncoding(936) } else { [Text.Encoding]::UTF8 }

function Write-PLog([string]$m) {
    if (-not $Dbg) { return }
    Add-Content -Path $PLogPath -Value ('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $m) -Encoding UTF8
}

function Out-PText([string]$s) {
    if ([string]::IsNullOrEmpty($s)) { return }
    $bytes  = $Script:Enc.GetBytes($s)
    $stdout = [Console]::OpenStandardOutput()
    $stdout.Write($bytes, 0, $bytes.Length)
    $stdout.Flush()
}

function Test-PPort([int]$port, [int]$timeoutMs = 120) {
    $c = New-Object Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect('127.0.0.1', $port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne($timeoutMs)) { return $false }
        $c.EndConnect($ar)
        return $true
    } catch {
        return $false
    } finally {
        $c.Close()
    }
}

function Get-PJson([string]$url, [string]$auth, [int]$timeoutMs = 700) {
    if ($url -match ':(\d+)(/|$)') {
        if (-not (Test-PPort ([int]$matches[1]) 120)) { throw 'port closed' }
    }
    $req = [Net.HttpWebRequest]::Create($url)
    $req.Method = 'GET'
    $req.Proxy = $null
    $req.Timeout = $timeoutMs
    $req.ReadWriteTimeout = $timeoutMs
    $req.KeepAlive = $true
    if ($auth) { $req.Headers.Add('Authorization', $auth) }
    $resp = $req.GetResponse()
    $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
    $txt = $sr.ReadToEnd()
    $sr.Close(); $resp.Close()
    return ($txt | ConvertFrom-Json)
}

# 在对局/选人/排队时让位给 LOL 状态
function Test-InLol {
    if (Test-PPort 2999 120) { return $true }
    if (-not (Test-Path $LcuCache)) { return $false }
    $raw = [IO.File]::ReadAllText($LcuCache)
    if ($raw -notmatch '^(\d+)\|(\S+)') { return $false }
    $port = [int]$matches[1]
    if ($port -le 0) { return $false }
    $auth = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes('riot:' + $matches[2]))
    try {
        $phase = [string](Get-PJson ('https://127.0.0.1:' + $port + '/lol-gameflow/v1/phase') $auth 600)
    } catch {
        return $false
    }
    return ($phase -in @('ChampSelect', 'Matchmaking', 'ReadyCheck', 'InProgress'))
}

# ---------- 应用名映射与 ADB 读取 ----------

$AppZh = @{
    'com.tencent.mm'                  = '微信'
    'com.tencent.mobileqq'            = 'QQ'
    'com.tencent.tim'                 = 'TIM'
    'com.ss.android.ugc.aweme'        = '抖音'
    'com.ss.android.ugc.aweme.lite'   = '抖音极速版'
    'com.smile.gifmaker'              = '快手'
    'com.kuaishou.nebula'             = '快手极速版'
    'com.xingin.xhs'                  = '小红书'
    'tv.danmaku.bili'                 = '哔哩哔哩'
    'com.bilibili.app.in'             = '哔哩哔哩'
    'com.sina.weibo'                  = '微博'
    'com.eg.android.AlipayGphone'     = '支付宝'
    'com.taobao.taobao'               = '淘宝'
    'com.tmall.wireless'              = '天猫'
    'com.jingdong.app.mall'           = '京东'
    'com.xunmeng.pinduoduo'           = '拼多多'
    'com.taobao.idlefish'             = '闲鱼'
    'com.sankuai.meituan'             = '美团'
    'me.ele'                          = '饿了么'
    'com.autonavi.minimap'            = '高德地图'
    'com.baidu.BaiduMap'              = '百度地图'
    'com.netease.cloudmusic'          = '网易云音乐'
    'com.tencent.qqmusic'             = 'QQ音乐'
    'com.kugou.android'               = '酷狗音乐'
    'cn.kuwo.player'                  = '酷我音乐'
    'com.tencent.wework'              = '企业微信'
    'com.alibaba.android.rimet'       = '钉钉'
    'com.ss.android.lark'             = '飞书'
    'com.tencent.wemeet.app'          = '腾讯会议'
    'us.zoom.videomeetings'           = 'Zoom'
    'com.zhihu.android'               = '知乎'
    'com.douban.frodo'                = '豆瓣'
    'com.tencent.qqlive'              = '腾讯视频'
    'com.qiyi.video'                  = '爱奇艺'
    'com.youku.phone'                 = '优酷'
    'com.hunantv.imgo.activity'       = '芒果TV'
    'com.UCMobile'                    = 'UC浏览器'
    'com.tencent.mtt'                 = 'QQ浏览器'
    'com.android.chrome'              = 'Chrome'
    'com.microsoft.emmx'              = 'Edge'
    'com.tencent.tmgp.sgame'          = '王者荣耀'
    'com.tencent.tmgp.pubgmhd'        = '和平精英'
    'com.miHoYo.Yuanshen'             = '原神'
    'com.miHoYo.hkrpg'                = '崩坏星穹铁道'
    'com.miHoYo.bh3'                  = '崩坏3'
    'com.netease.party'               = '蛋仔派对'
    'com.tencent.lolm'                = '英雄联盟手游'
    'com.tencent.jkchess'             = '金铲铲之战'
    'org.telegram.messenger'          = 'Telegram'
    'com.twitter.android'             = 'X'
    'com.instagram.android'           = 'Instagram'
    'com.google.android.youtube'      = 'YouTube'
    'com.dragon.read'                 = '番茄小说'
    'com.qidian.QDReader'             = '起点读书'
    'com.keep.app'                    = 'Keep'
    'com.hexin.plat.android'          = '同花顺'
}

$LauncherPkgs = @('com.miui.home','com.huawei.android.launcher','com.hihonor.android.launcher',
    'com.oppo.launcher','com.coloros.launcher','com.vivo.launcher','com.bbk.launcher2',
    'com.android.launcher3','com.android.launcher','com.google.android.apps.nexuslauncher',
    'com.sec.android.app.launcher','com.realme.launcher')

function Invoke-PAdb([string]$argLine, [int]$timeoutMs = 1200) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName               = $AdbPath
    $psi.Arguments              = $argLine
    $psi.UseShellExecute        = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    $psi.CreateNoWindow         = $true
    try {
        $proc = [Diagnostics.Process]::Start($psi)
    } catch {
        return $null
    }
    if (-not $proc.WaitForExit($timeoutMs)) {
        try { $proc.Kill() } catch { }
        return $null
    }
    return $proc.StandardOutput.ReadToEnd()
}

# dumpsys 原始输出 -> 状态文本(拆开便于单独测试)
function Convert-PDump([string]$dump) {
    if (-not $dump) { return '' }
    $pkg = $null
    if ($dump -match 'topResumedActivity=[^\r\n]*?\s([A-Za-z0-9_.]+)/') { $pkg = $matches[1] }
    if (-not $pkg -and ($dump -match 'mCurrentFocus=[^\r\n]*?\s([A-Za-z0-9_.]+)/')) { $pkg = $matches[1] }
    if (-not $pkg) { return '' }
    if ($dump -match 'mWakefulness=' -and $dump -notmatch 'mWakefulness=Awake') { return '' }
    if ($dump -match 'Display Power: state=OFF') { return '' }

    $name = $null
    $isLauncher = $false
    foreach ($l in $LauncherPkgs) { if ($pkg -eq $l) { $isLauncher = $true } }
    if ($isLauncher) { $name = '桌面' }
    elseif ($AppZh.ContainsKey($pkg)) { $name = $AppZh[$pkg] }
    elseif ($pkg -match 'systemui|\.launcher') { $name = '桌面' }
    else { $name = ($pkg -split '\.')[-1] }

    $batt = ''
    if ($dump -match 'level:[ ]*([0-9]+)') {
        $lvl = $matches[1]
        $batt = ' · 🔋' + $lvl + '%'
        if ($dump -match 'status:[ ]*(2|5)') { $batt += '⚡' }
    }
    return ('📱 ' + $name + $batt)
}

function Get-PDevices {
    $out = Invoke-PAdb 'devices' 700
    $list = @()
    if (-not $out) { return $list }
    foreach ($line in ($out -split "`r?`n")) {
        if ($line -match '^\s*(\S+)\s+device\s*$') { $list += $matches[1] }
    }
    return $list
}

function Get-PhoneStatus {
    if (-not $ShowPhone) { return '' }
    if (-not (Test-Path $AdbPath) -or -not (Test-Path $PhoneFile)) { return '' }
    $serial = ([IO.File]::ReadAllText($PhoneFile)).Trim()
    if (-not $serial) { return '' }

    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    if (Test-Path $PhoneCache) {
        try {
            $c = [IO.File]::ReadAllText($PhoneCache, [Text.Encoding]::UTF8)
            if ($c -match '^(\d+)\|([\s\S]*)$') {
                $ttl = $(if ($matches[2]) { 8 } else { 30 })
                if (($now - [long]$matches[1]) -lt $ttl) { return $matches[2] }
            }
        } catch { }
    }

    # 合并同类 dumpsys: 6 次 -> 4 次; 保留 mCurrentFocus 作为兜底
    # 注意: grep 的正则只能用单引号。整条命令后面会被 adb 的 shell "..." 再包一层
    # 双引号, 里面再出现双引号会被 Windows 的命令行解析提前截断 —— battery 那段
    # 就会被当成一条独立命令, 结果是状态里只有应用名没有电量。
    $cmd = "dumpsys activity activities|grep -m1 topResumedActivity;dumpsys window|grep -m1 mCurrentFocus;dumpsys power|grep -E 'mWakefulness|Display Power';dumpsys battery|grep -E 'level|status'"

    # 先试 phone.txt 里的序列号; 失效(端口变了/重启)就从 adb devices 现取
    $cands = @($serial)
    $cands += (Get-PDevices)

    $dump = $null
    foreach ($s in ($cands | Select-Object -Unique)) {
        if (-not $s) { continue }
        $got = Invoke-PAdb ('-s ' + $s + ' shell "' + $cmd + '"') 800
        if ($got -and ($got -match 'topResumedActivity|mCurrentFocus|level:')) {
            $dump = $got
            if ($s -ne $serial) {
                try { [IO.File]::WriteAllText($PhoneFile, $s) } catch { }
                Write-PLog ('serial updated -> ' + $s)
            }
            break
        }
    }
    if (-not $dump) {
        # 手机不在线/睡死: 放弃并写 30 秒冷却, 避免顶到 NekoTrak 的 2000ms 上限
        Write-PLog 'adb no data'
        try { [IO.File]::WriteAllText($PhoneCache, ($now.ToString() + '|'), (New-Object Text.UTF8Encoding($false))) } catch { }
        return ''
    }
    $text = Convert-PDump $dump
    try {
        [IO.File]::WriteAllText($PhoneCache, ($now.ToString() + '|' + $text), (New-Object Text.UTF8Encoding($false)))
    } catch { }
    return $text
}

# ---------- 主流程 ----------

function Invoke-PhoneStatus {
    if (Test-InLol) {
        Write-PLog 'in lol, skip'
        return ''
    }
    $text = Get-PhoneStatus
    Write-PLog ('out=[' + $text + ']')
    return $text
}

if (-not $NoMain) {
    Out-PText (Invoke-PhoneStatus)
}
