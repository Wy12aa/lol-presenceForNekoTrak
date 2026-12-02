#requires -version 5.1
# NekoTrak 自定义状态项用的英雄联盟状态读取脚本
# 输出示例:  "海克斯大乱斗 · 03:41"   不在对局时不输出任何内容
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
$LLogPath   = Join-Path $Data 'lol-status.log'
$CachePath  = Join-Path $Data 'lcu.cache'
$QueuesPath = Join-Path $Core 'queues.json'
$ChampPath  = Join-Path $Core 'champ-zh.json'
$TodayPath  = Join-Path $Data 'today.json'
$EogPath    = Join-Path $Data 'eog.cache'
$Script:PlayerList = $null
$Script:PlayerListAt = $null
$Script:MyIdent = $null
$Script:IdentFailAt = $null
$Script:SessionPhase = ''
$Script:SessionQueueId = 0
$Script:SessionMode = $null
$Script:SessionGameId = [long]0
$Script:QueueMap = $null
$Script:QueueMapLoaded = $false
$Script:TodayDirty = $true
$Script:ChampMap = $null

# 测试用: 可用环境变量替换地址
$LiveBase = if ($env:LOLPRESENCE_LIVE_BASE) { $env:LOLPRESENCE_LIVE_BASE } else { 'https://127.0.0.1:2999' }
$LcuBase  = $env:LOLPRESENCE_LCU_BASE

# ======== 想显示什么, 改这里 ========
$ShowChampion = $true    # 英雄名
$ShowKda      = $true   # 战绩 3/1/5
$ShowLevel    = $true   # 等级 Lv.12
$ShowCs       = $false   # 补刀
$ShowAlive    = $true    # 双方存活人数
$ShowRespawn  = $true    # 阵亡倒计时
$ShowQueue    = $true    # 排队时长
$ShowToday    = $true    # 今日统计(不在对局时显示)
$ShowResult   = $true    # 结算战绩(对局结束后 3 分钟)
$CountPractice = $false  # 今日统计是否包含训练/自定义/新手模式
$AliveStyle   = 'full'   # full=队友 4/5 · 敌方 3/5 ;  short=4v5
$ShowSpin     = $false    # 心跳点(每 5 秒换一个, 让 5 秒一帧看起来是活的)
# ====================================

# 结算阶段的诊断: 不管 Dbg 开没开都写(频率很低), 出问题时能直接看到
function Write-Diag([string]$m) {
    $line = '{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $m
    try {
        if ((Test-Path $LLogPath) -and ((Get-Item $LLogPath).Length -gt 512000)) {
            [IO.File]::WriteAllText($LLogPath, '', (New-Object Text.UTF8Encoding($false)))
        }
        Add-Content -Path $LLogPath -Value $line -Encoding UTF8
    } catch { }
}

function Write-Log([string]$m) {
    if (-not $Dbg) { return }
    $line = '{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $m
    Add-Content -Path $LLogPath -Value $line -Encoding UTF8
}

$Script:Enc = if ($Gbk) { [Text.Encoding]::GetEncoding(936) } else { [Text.Encoding]::UTF8 }

function Out-Text([string]$s) {
    if ([string]::IsNullOrEmpty($s)) { return }
    $bytes  = $Script:Enc.GetBytes($s)
    $stdout = [Console]::OpenStandardOutput()
    $stdout.Write($bytes, 0, $bytes.Length)
    $stdout.Flush()
}

function Test-Port([int]$port, [int]$timeoutMs = 300) {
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

function Get-Raw([string]$url, [string]$auth, [int]$timeoutMs = 800) {
    if ($url -match ':(\d+)(/|$)') {
        if (-not (Test-Port ([int]$matches[1]) 120)) { throw 'port closed' }
    }
    $req = [Net.HttpWebRequest]::Create($url)
    $req.Method             = 'GET'
    $req.Proxy              = $null
    $req.Timeout            = $timeoutMs
    $req.ReadWriteTimeout   = $timeoutMs
    $req.KeepAlive          = $true
    $req.UserAgent          = 'NekoTrak-LoL'
    if ($auth) { $req.Headers.Add('Authorization', $auth) }
    $resp = $req.GetResponse()
    $sr   = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
    $txt  = $sr.ReadToEnd()
    $sr.Close()
    $resp.Close()
    return $txt
}

function Get-Json([string]$url, [string]$auth, [int]$timeoutMs = 800) {
    $txt = Get-Raw $url $auth $timeoutMs
    if (-not $txt) { return $null }
    return ($txt | ConvertFrom-Json)
}

# ---------- LCU(客户端接口)鉴权 ----------

function Get-CachedAuth {
    if (-not (Test-Path $CachePath)) { return $null }
    $raw = Get-Content -Path $CachePath -Raw
    if ($raw -match '^(\d+)\|(\S+)') {
        $port = [int]$matches[1]
        if ($port -le 0) {
            # 上次查找失败的标记, 8 秒内不重复查找(客户端刚起来时命令行可能还读不到)
            if (((Get-Date) - (Get-Item $CachePath).LastWriteTime).TotalSeconds -lt 8) {
                return @{ port = 0 }
            }
            return $null
        }
        return @{ port = $port; token = $matches[2] }
    }
    return $null
}

function Find-LcuAuth {
    # 客户端在跑才值得去查命令行
    if (-not (Get-Process LeagueClientUx -ErrorAction SilentlyContinue)) {
        Write-Log 'client not running'
        return $null
    }
    $procs = Get-CimInstance Win32_Process -Filter "Name='LeagueClientUx.exe' OR Name='LeagueClient.exe'"
    foreach ($p in $procs) {
        $cmd = [string]$p.CommandLine
        if ($cmd -match '--app-port=(\d+)') {
            $port = $matches[1]
            if ($cmd -match '--remoting-auth-token=([A-Za-z0-9_\-]+)') {
                $token = $matches[1]
                "$port|$token" | Set-Content -Path $CachePath -Encoding ASCII -NoNewline
                Write-Log "found lcu port=$port"
                return @{ port = [int]$port; token = $token }
            }
            Write-Log "port but no token in cmdline ($($cmd.Length) chars)"
        }
    }
    "0|0" | Set-Content -Path $CachePath -Encoding ASCII -NoNewline
    Write-Log 'lcu auth not found'
    return $null
}

function Get-LcuJson([string]$path) {
    if ($LcuBase) {
        return (Get-Json ($LcuBase + $path) '' 700)
    }
    $a = Get-CachedAuth
    if ($null -eq $a) { $a = Find-LcuAuth }
    if ($null -eq $a -or -not $a.port) { return $null }
    $auth = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes('riot:' + $a.token))
    try {
        return (Get-Json ('https://127.0.0.1:' + $a.port + $path) $auth 700)
    } catch {
        $code = 0
        try {
            if ($_.Exception -is [Net.WebException] -and $_.Exception.Response) {
                $code = [int]$_.Exception.Response.StatusCode
            }
        } catch { }
        Write-Log "lcu $path failed ($code): $($_.Exception.Message)"
        # 401=令牌失效, 0=连不上(客户端重启换端口): 都让缓存作废; 404 是接口本身不可用, 保留
        if ($code -eq 401 -or $code -eq 0) { try { [IO.File]::Delete($CachePath) } catch { } }
        return $null
    }
}

# ---------- 模式名 ----------

$ModeZh = @{
    'CLASSIC'         = '经典模式'
    'ARAM'            = '极地大乱斗'
    'CHERRY'          = '斗魂竞技场'
    'BRAWL'           = '极地大乱斗'
    'KIWI'            = '海克斯大乱斗'
    'JADE'            = '海克斯大乱斗'
    'ARSR'            = '随机召唤师峡谷'
    'URF'             = '无限火力'
    'ARURF'           = '随机无限火力'
    'SNOWURF'         = '随机无限火力'
    'SWIFTPLAY'       = '快速模式'
    'ONEFORALL'       = '克隆大作战'
    'NEXUSBLITZ'      = '极限闪击'
    'GAMEMODEX'       = '极限闪击'
    'SIEGE'           = '攻城模式'
    'ULTBOOK'         = '终极魔典'
    'DOOMBOTSTEEMO'   = '末日人机'
    'KINGPORO'        = '魄罗大乱斗'
    'ASCENSION'       = '飞升模式'
    'ASSASSINATE'     = '血月杀'
    'FIRSTBLOOD'      = '极限闪击(决斗)'
    'PRACTICETOOL'    = '训练模式'
    'TUTORIAL'        = '新手教程'
    'TUTORIAL_MODULE_1' = '新手教程'
    'TUTORIAL_MODULE_2' = '新手教程'
    'TUTORIAL_MODULE_3' = '新手教程'
    'TFT'             = '云顶之弈'
    'STRAWBERRY'      = '魔斗'
    'ODYSSEY'         = '奥德赛'
    'PROJECT'         = '源计划'
    'STARGUARDIAN'    = '星之守护者'
    'DARKSTAR'        = '暗星'
}

function Get-QueueName([int]$id) {
    if ($id -le 0) { return $null }
    # 队列表不会变, 读一次就够; 之前每轮都重新读文件 + 解析, 白烧 3ms
    if (-not $Script:QueueMapLoaded) {
        $map = $null
        if (Test-Path $QueuesPath) {
            $fresh = ((Get-Date) - (Get-Item $QueuesPath).LastWriteTime).TotalDays -lt 7
            if ($fresh) {
                try { $map = [IO.File]::ReadAllText($QueuesPath, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { $map = $null }
            }
        }
        if ($null -eq $map) {
            try {
                $list = Get-LcuJson '/lol-game-queues/v1/queues'
                if ($list) {
                    $o = @{}
                    foreach ($q in $list) { if ($q.id -gt 0 -and $q.name) { $o[[string]$q.id] = [string]$q.name } }
                    $o | ConvertTo-Json -Compress | Set-Content -Path $QueuesPath -Encoding UTF8
                    $map = $o
                }
            } catch { Write-Log "queues fetch failed" }
        }
        if ($map) { $Script:QueueMap = $map }
        $Script:QueueMapLoaded = $true
    }
    if (-not $Script:QueueMap) { return $null }
    $n = $Script:QueueMap.([string]$id)
    if ($n) { return ([string]$n).Trim() }
    return $null
}

function Format-Clock([double]$seconds) {
    if ($seconds -lt 0) { $seconds = 0 }
    $t = [TimeSpan]::FromSeconds([Math]::Floor($seconds))
    return ('{0:00}:{1:00}' -f [int][Math]::Floor($t.TotalMinutes), $t.Seconds)
}

function Get-ChampZh([string]$alias) {
    if (-not $alias) { return $null }
    if ($null -eq $Script:ChampMap) {
        $Script:ChampMap = @{}
        if (Test-Path $ChampPath) {
            try {
                $o = [IO.File]::ReadAllText($ChampPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
                foreach ($p in $o.PSObject.Properties) { $Script:ChampMap[$p.Name] = [string]$p.Value }
            } catch { Write-Log 'champ map load failed' }
        }
    }
    if ($Script:ChampMap.ContainsKey($alias)) { return $Script:ChampMap[$alias] }
    return $alias
}

# 一局之内「我是谁 / 玩什么英雄 / 在哪一边 / 队友敌人是谁」都不会变,
# 所以这部分整局只解析一次; 每秒在变的分数、等级分别走两个更轻的接口。
#
# playerlist 是游戏内最重的接口(10 个玩家的全部装备/符文/技能/召唤师技能),
# 每轮拉一次会让游戏进程反复序列化上百 KB, 实测掉几十帧。
# 之前是整体 8 秒缓存一次 —— 那等于把 KDA 也一起冻住了, 既不准也不省。
function Reset-PlayerCache {
    $Script:MyIdent      = $null
    $Script:PlayerList   = $null
    $Script:PlayerListAt = $null
    $Script:MyIsDead     = $false
}

# 只有玩家列表(含 isDead)需要周期性取, 给「存活人数 / 阵亡倒计时」用,
# 这两个功能本来也不需要每秒更新, 默认 5 秒一次。
function Get-PlayerList([int]$ttlSec = 5) {
    $now = Get-Date
    if ($Script:PlayerList -and $Script:PlayerListAt -and
        ($now - [datetime]$Script:PlayerListAt).TotalSeconds -lt $ttlSec) {
        return $Script:PlayerList
    }
    $list = $null
    try { $list = Get-Json ($LiveBase + '/liveclientdata/playerlist') '' 700 } catch { }
    if (-not $list) {
        $Script:PlayerList = $null
        $Script:PlayerListAt = $null
        return $null
    }
    $Script:PlayerList = $list
    $Script:PlayerListAt = $now
    return $list
}

# 身份只认一次: 名字 -> 英雄 -> 队伍。之后整局都不再碰 playerlist。
function Get-MyIdent {
    if ($Script:MyIdent) { return $Script:MyIdent }

    # 刚进游戏时 playerlist 可能还没准备好, 失败后 4 秒内不重试, 免得每轮拉大包
    $now = Get-Date
    if ($Script:IdentFailAt -and ($now - [datetime]$Script:IdentFailAt).TotalSeconds -lt 4) { return $null }

    $who = $null
    try { $who = [string](Get-Json ($LiveBase + '/liveclientdata/activeplayername') '' 500) } catch { }
    if (-not $who) {
        try { $who = [string](Get-Json ($LiveBase + '/liveclientdata/activeplayer') '' 500).summonerName } catch { }
    }

    $list = Get-PlayerList 0
    if (-not $list) { $Script:IdentFailAt = $now; return $null }

    $me = $null
    foreach ($p in $list) {
        if ($who -and $p.summonerName -eq $who) { $me = $p; break }
    }
    if (-not $me) {
        foreach ($p in $list) {
            if ($who -and $p.riotIdGameName -and [string]$p.riotIdGameName -eq [string]$who) { $me = $p; break }
        }
    }
    if (-not $me) {
        foreach ($p in $list) {
            if ($who -and $p.riotId -and ([string]$p.riotId).StartsWith($who)) { $me = $p; break }
        }
    }
    if (-not $me) { $Script:IdentFailAt = $now; return $null }

    $Script:MyIdent = [pscustomobject]@{
        Name     = [string]$me.summonerName
        Champion = [string]$me.championName
        Team     = [string]$me.team
    }
    return $Script:MyIdent
}

function Get-MyPlayer {
    $ident = Get-MyIdent
    if (-not $ident) { return $null }

    $me = [pscustomobject]@{
        summonerName = $ident.Name
        championName = $ident.Champion
        team         = $ident.Team
        level        = $null
        isDead       = $false
        respawnTimer = [double]0
        scores       = $null
    }

    # 分数: playerscores 只返回一个人的一份数据, 比 playerlist 小两个数量级
    if ($ShowKda -or $ShowCs) {
        $sc = $null
        $sn = [uri]::EscapeDataString($ident.Name)
        # 新版客户端把参数名从 summonerName 换成了 riotId(用旧名直接 400),
        # 两个都试一下, 免得游戏更新后 KDA 突然整段消失。
        try { $sc = Get-Json ($LiveBase + '/liveclientdata/playerscores?riotId=' + $sn) '' 500 } catch { }
        if (-not $sc) {
            try { $sc = Get-Json ($LiveBase + '/liveclientdata/playerscores?summonerName=' + $sn) '' 500 } catch { }
        }
        if ($sc) {
            $me.scores = [pscustomobject]@{
                kills      = [int]$sc.kills
                deaths     = [int]$sc.deaths
                assists    = [int]$sc.assists
                creepScore = [int]$sc.creepScore
            }
        } elseif ($Script:PlayerList) {
            # 兜底: 玩家列表里本来就带分数, 晚几秒但不会整段消失
            foreach ($p in $Script:PlayerList) {
                if ([string]$p.summonerName -eq $ident.Name -and $p.scores) {
                    $me.scores = $p.scores
                    break
                }
            }
        }
    }

    # 等级 / 存活 / 阵亡倒计时一起从 playerlist 取(玩家列表本来就要拿),
    # 这三项都不需要每秒刷新, 省掉每轮一次的 activeplayer 请求
    # —— 那个接口要序列化整套符文、技能、属性, 是游戏进程里挺重的一次活。
    if ($ShowLevel -or $ShowAlive -or $ShowRespawn) {
        # 活着的时候玩家列表 6 秒刷一次就够了(存活人数本来就没人盯着秒看);
        # 自己死了才需要秒级的复活倒计时, 这时缩短到 2 秒 —— 反正那时候你也没在操作。
        $ttl = 6
        if ($Script:MyIsDead) { $ttl = 2 }
        $list = Get-PlayerList $ttl
        if ($list) {
            foreach ($p in $list) {
                if ([string]$p.summonerName -eq $ident.Name) {
                    if ($ShowLevel -and $p.level) { $me.level = [int]$p.level }
                    $me.isDead = [bool]$p.isDead
                    if ($p.respawnTimer) { $me.respawnTimer = [double]$p.respawnTimer }
                    $Script:MyIsDead = $me.isDead
                    break
                }
            }
        }
    }
    return $me
}

# ---------- 今日统计 / 排队时长 / 结算 ----------

function Format-Mins([double]$seconds) {
    $m = [int][Math]::Floor($seconds / 60)
    if ($m -lt 60) { return ($m.ToString() + ' 分') }
    return ('{0}h{1:00}m' -f [int][Math]::Floor($m / 60), ($m % 60))
}

function Get-TodayData {
    $today = (Get-Date).ToString('yyyy-MM-dd')
    $d = $null
    if (Test-Path $TodayPath) {
        try { $d = [IO.File]::ReadAllText($TodayPath, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { $d = $null }
    }
    if (-not $d -or [string]$d.date -ne $today) {
        $d = [pscustomobject]@{ date = $today; games = 0; seconds = 0; active = $false; start = 0 }
        Save-TodayData $d
    }
    return $d
}

function Save-TodayData($d) {
    try {
        [IO.File]::WriteAllText($TodayPath, ($d | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding($false)))
    } catch { }
}

# 直接读战绩接口: 今天的对局数和总时长(跨守护进程重启也准确)
function Get-TodayStats {
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()

    # 调试用: datetest.txt 里写 yyyy-MM-dd 就按那天统计
    $dayDate = (Get-Date).Date
    $ovPath = Join-Path $Data 'datetest.txt'
    if (Test-Path $ovPath) {
        try {
            $ov = ([IO.File]::ReadAllText($ovPath)).Trim()
            if ($ov) { $dayDate = [datetime]::ParseExact($ov, 'yyyy-MM-dd', $null) }
        } catch { }
    }
    $today = $dayDate.ToString('yyyy-MM-dd')

    # 只有守护进程置脏(一局刚结束)时才真正去查, 其余时间直接返回上次结果
    if ($Script:TodayCache -and -not $Script:TodayDirty -and [string]$Script:TodayCache.date -eq $today) {
        return $Script:TodayCache
    }

    # 30 秒缓存(只是避免每 2 秒都请求一次, 不累加任何数据)
    if (Test-Path $TodayPath) {
        try {
            $d = [IO.File]::ReadAllText($TodayPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($d -and [string]$d.date -eq $today -and $d.fetchedAt -and (($now - [long]$d.fetchedAt) -lt 30)) {
                return [pscustomobject]@{ date = $today; games = [int]$d.games; seconds = [long]$d.seconds; truncated = [bool]$d.truncated }
            }
        } catch { }
    }

    $prod = Get-LcuJson '/lol-match-history/v1/products/lol/current-summoner/matches?begIndex=0&endIndex=50'
    if (-not ($prod -and $prod.games -and $prod.games.games)) { return $null }

    $dayEnd = $dayDate.AddDays(1)
    $skip = @('PRACTICETOOL', 'CUSTOM', 'TUTORIAL')
    $games = 0
    $secs = 0
    foreach ($g in $prod.games.games) {
        $cts = 0
        try { $cts = [long]$g.gameCreation } catch { }
        if ($cts -le 0) { continue }
        $ct = [DateTimeOffset]::FromUnixTimeMilliseconds($cts).LocalDateTime
        if ($ct -lt $dayDate -or $ct -ge $dayEnd) { continue }
        if ([double]$g.gameDuration -lt 60) { continue }
        if (-not $CountPractice -and ($skip -contains [string]$g.gameMode)) { continue }
        $games++
        $secs += [double]$g.gameDuration
    }

    # 列表被 31 局窗口填满, 且最旧的一条仍然是今天 -> 可能还有更早的今天对局没被返回
    $truncated = $false
    $list = @($prod.games.games)
    if ($list.Count -ge 31) {
        $last = $list[$list.Count - 1]
        $lc = 0
        try { $lc = [long]$last.gameCreation } catch { }
        if ($lc -gt 0) {
            $ld = [DateTimeOffset]::FromUnixTimeMilliseconds($lc).LocalDateTime
            if ($ld -ge $dayDate) { $truncated = $true }
        }
    }

    $out = [pscustomobject]@{ date = $today; games = $games; seconds = [long]$secs; fetchedAt = $now; truncated = $truncated }
    try {
        [IO.File]::WriteAllText($TodayPath, ($out | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding($false)))
    } catch { }
    $Script:TodayCache = [pscustomobject]@{ date = $today; games = $games; seconds = [long]$secs; truncated = $truncated }
    $Script:TodayDirty = $false
    return $Script:TodayCache
}

function Get-QueueElapsed {
    if (-not $ShowQueue) { return 0 }
    $r = Get-LcuJson '/lol-matchmaking/v1/search'
    if ($r -and $null -ne $r.timeInQueue) { return [double]$r.timeInQueue }
    return 0
}

function Test-ForegroundIsLol {
    try {
        if (-not ('NkFg' -as [type])) {
            Add-Type -Namespace NkFg -Name Api -ErrorAction Stop -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow(); [System.Runtime.InteropServices.DllImport("user32.dll")] public static extern int GetWindowThreadProcessId(System.IntPtr hWnd, out int lpdwProcessId);'
        }
        $h = [NkFg.Api]::GetForegroundWindow()
        $fgPid = 0
        [void][NkFg.Api]::GetWindowThreadProcessId($h, [ref]$fgPid)
        if ($fgPid -le 0) { return $false }
        $pr = Get-Process -Id $fgPid -ErrorAction SilentlyContinue
        if (-not $pr) { return $false }
        return ($pr.ProcessName -eq 'LeagueClientUx' -or $pr.ProcessName -eq 'LeagueClient' -or $pr.ProcessName -eq 'League of Legends')
    } catch {
        # 拿不到前台窗口时退回"进程在不在"
        return [bool](Get-Process LeagueClientUx -ErrorAction SilentlyContinue)
    }
}

function Get-LcuRaw([string]$path) {
    if ($LcuBase) { return (Get-Raw ($LcuBase + $path) '' 900) }
    $a = Get-CachedAuth
    if ($null -eq $a) { $a = Find-LcuAuth }
    if ($null -eq $a -or -not $a.port) { return $null }
    $auth = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes('riot:' + $a.token))
    try {
        return (Get-Raw ('https://127.0.0.1:' + $a.port + $path) $auth 900)
    } catch {
        Write-Log "lcu raw $path failed: $($_.Exception.Message)"
        return $null
    }
}

# 结算接口里有 ASSISTS/assists 这种大小写重复的键, ConvertFrom-Json 会报错,
# 所以这里从原文里抠 gameId 和 gameLength —— 它们才是"刚刚打完的那局"的权威标识
function Get-EogInfo {
    $info = @{ id = [long]0; len = 0 }
    $raw = Get-LcuRaw '/lol-end-of-game/v1/eog-stats-block'
    if ($raw) {
        if ($raw -match '"gameId"\s*:\s*(\d+)') { $info.id = [long]$matches[1] }
        if ($raw -match '"gameLength"\s*:\s*(\d+)') { $info.len = [int]$matches[1] }
    }
    return $info
}

function Get-EogSummary([long]$gameId) {
    if (-not $ShowResult) { return $null }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()

    # 结算接口最权威: 它知道你刚打完哪一局、打了多久
    $info = Get-EogInfo
    $gid = $info.id
    if ($gid -le 0) { $gid = $gameId }
    Write-Diag ("eog: target gameId=" + $gid + " length=" + $info.len)

    if ($gid -gt 0 -and (Test-Path $EogPath)) {
        try {
            $c = [IO.File]::ReadAllText($EogPath, [Text.Encoding]::UTF8)
            if ($c -match '^(\d+)\|(-?\d+)\|([\s\S]*)$') {
                $ts = [long]$matches[1]
                $cg = [long]$matches[2]
                if (($now - $ts) -lt 120 -and $cg -eq $gid) { return $matches[3] }
            }
        } catch { }
    }

    $result = $null
    try {
        $sum = Get-LcuJson '/lol-summoner/v1/current-summoner'
        $me = $null
        $puuid = $null
        if ($sum) {
            if ($sum.displayName) { $me = [string]$sum.displayName }
            elseif ($sum.gameName) { $me = [string]$sum.gameName }
            if ($sum.puuid) { $puuid = [string]$sum.puuid }
        }

        $prod = Get-LcuJson '/lol-match-history/v1/products/lol/current-summoner/matches?begIndex=0&endIndex=50'
        $g = $null
        if ($prod -and $prod.games -and $prod.games.games) {
            $list = @($prod.games.games)

            if ($gid -gt 0) {
                foreach ($it in $list) {
                    if ([string]$it.gameId -eq [string]$gid) { $g = $it; break }
                }
            }

            # 关键校验: 时长必须和结算接口对得上, 否则说明抓错了对局
            if ($g -and $info.len -gt 0) {
                $diff = [Math]::Abs([double]$g.gameDuration - [double]$info.len)
                if ($diff -gt 10) {
                    Write-Diag ("eog: 时长不符(战绩 " + [int]$g.gameDuration + "s vs 结算 " + $info.len + "s), 丢弃")
                    $g = $null
                }
            }

            # 还没写完历史时, 按"时长 + 最近 30 分钟"再兜一次
            if (-not $g -and $info.len -gt 0) {
                foreach ($it in $list) {
                    $cts = 0
                    try { $cts = [long]$it.gameCreation } catch { }
                    if ($cts -le 0) { continue }
                    $ct = [DateTimeOffset]::FromUnixTimeMilliseconds($cts).LocalDateTime
                    if ((Get-Date).Subtract($ct).TotalMinutes -gt 30) { continue }
                    if ([Math]::Abs([double]$it.gameDuration - [double]$info.len) -le 10) { $g = $it; break }
                }
            }
        }

        if (-not $g) {
            # 战绩还没刷新出来, 这一轮先不猜, 也绝不写缓存
            Write-Diag 'eog: 战绩里还没有这一局'
            return '对局结束'
        }

        $myPid = 0
        foreach ($it in $g.participantIdentities) {
            $nm = [string]$it.player.summonerName
            $gn = [string]$it.player.gameName
            $pu = [string]$it.player.puuid
            if ($puuid -and $pu -eq $puuid) { $myPid = [int]$it.participantId }
            elseif ($me -and ($nm -eq $me -or $gn -eq $me)) { $myPid = [int]$it.participantId }
        }
        $mine = $null
        foreach ($pp in $g.participants) {
            if ([int]$pp.participantId -eq $myPid) { $mine = $pp }
        }
        if ($mine) {
            $win = [bool]$mine.stats.win
            $dur = [double]$g.gameDuration
            $head = if ($win) { '胜利' } else { '失败' }
            $champ = ''
            if ($mine.championId) {
                $cz = Get-ChampZh ([string]$mine.championId)
                if ($cz) { $champ = ' · ' + $cz }
            }
            if ($ShowKda) {
                $result = '{0}{1} · {2}/{3}/{4} · {5}' -f $head, $champ, $mine.stats.kills, $mine.stats.deaths, $mine.stats.assists, (Format-Clock $dur)
            } else {
                $result = '{0}{1} · {2}' -f $head, $champ, (Format-Clock $dur)
            }
            if ([long]$g.gameId -gt 0) { $gid = [long]$g.gameId }
        }
    } catch {
        Write-Diag ('eog failed: ' + $_.Exception.Message)
    }

    if (-not $result) { $result = '对局结束' }
    try {
        [IO.File]::WriteAllText($EogPath, ($now.ToString() + '|' + $gid + '|' + $result), (New-Object Text.UTF8Encoding($false)))
    } catch { }
    return $result
}

function Invoke-LolStatus {

$sw = [Diagnostics.Stopwatch]::StartNew()

# 1) 对局内: live client data (无需鉴权)
$game = $null
try {
    $game = Get-Json ($LiveBase + '/liveclientdata/gamestats') '' 700
    Write-Log "[t=$($sw.ElapsedMilliseconds)ms] live ok: mode=$($game.gameMode) time=$($game.gameTime) map=$($game.mapName)"
} catch {
    Write-Log "[t=$($sw.ElapsedMilliseconds)ms] live not available (not in game)"
}

# 不在对局里就把整局缓存清掉, 保证下一局重新识别身份(两个连着的对局玩家不同)
if (-not $game) { Reset-PlayerCache }

# 2) 客户端状态
Write-Log "[t=$($sw.ElapsedMilliseconds)ms] before lcu"
$phase = $null
$raw = Get-LcuJson '/lol-gameflow/v1/gameflow-phase'
if ($raw) { $phase = ([string]$raw).Trim('"') }

$session  = $null
$queueId  = 0
$gameMode = $null
$gameId   = [long]0
if ($phase) {
    # 进游戏之后 session 里的东西(队列 / 模式 / 对局 ID)就不再变了,
    # 每轮重复拉等于让客户端白做一次序列化。同一个 phase 内只拉一次,
    # 换阶段(选人 -> 游戏中 -> 结算)才重新取。
    if ($Script:SessionPhase -eq $phase -and $Script:SessionQueueId -gt 0) {
        $queueId  = [int]$Script:SessionQueueId
        $gameMode = [string]$Script:SessionMode
        $gameId   = [long]$Script:SessionGameId
    } else {
        $session = Get-LcuJson '/lol-gameflow/v1/session'
        if ($session -and $session.gameData) {
            if ($session.gameData.queue) { $queueId = [int]$session.gameData.queue.id }
            $gameMode = [string]$session.gameData.gameMode
            if ($session.gameData.gameId) { $gameId = [long]$session.gameData.gameId }
        }
        if ($queueId -gt 0) {
            $Script:SessionPhase   = $phase
            $Script:SessionQueueId = $queueId
            $Script:SessionMode    = $gameMode
            $Script:SessionGameId  = $gameId
        }
    }
    Write-Log "lcu ok: phase=$phase queueId=$queueId mode=$gameMode"
} else {
    $Script:SessionPhase   = ''
    $Script:SessionQueueId = 0
}
$Script:LastPhase = $phase
$Script:HasSession = [bool]$phase

$name = Get-QueueName $queueId
if (-not $name) {
    $code = if ($game -and $game.gameMode) { [string]$game.gameMode } else { $gameMode }
    if ($code -and $ModeZh.ContainsKey($code)) { $name = $ModeZh[$code] }
}

$today = Get-TodayStats

$text = $null
if ($game) {
    if (-not $name) { $name = '英雄联盟' }
    $parts = @($name)
    if ($ShowChampion -or $ShowKda -or $ShowLevel -or $ShowCs -or $ShowRespawn -or $ShowAlive) {
        $me = Get-MyPlayer
        if ($me) {
            if ($ShowChampion) { $parts += (Get-ChampZh ([string]$me.championName)) }
            if ($ShowKda -and $me.scores) {
                $parts += ('{0}/{1}/{2}' -f $me.scores.kills, $me.scores.deaths, $me.scores.assists)
            }
            if ($ShowRespawn -and $me.isDead) {
                $rt = 0
                if ($me.respawnTimer) { $rt = [int][Math]::Ceiling([double]$me.respawnTimer) }
                if ($rt -gt 0) { $parts += ('阵亡 ' + $rt + 's') } else { $parts += '阵亡' }
            }
            if ($ShowLevel -and $me.level) { $parts += ('Lv.' + $me.level) }
            if ($ShowCs -and $me.scores) { $parts += ($me.scores.creepScore.ToString() + '刀') }
            if ($ShowAlive -and $Script:PlayerList) {
                $myTeam = [string]$me.team
                $aMine = 0; $tMine = 0; $aFoe = 0; $tFoe = 0
                foreach ($p in $Script:PlayerList) {
                    if ([string]$p.team -eq $myTeam) { $tMine++; if (-not $p.isDead) { $aMine++ } }
                    else { $tFoe++; if (-not $p.isDead) { $aFoe++ } }
                }
                if ($AliveStyle -eq 'short') {
                    $parts += ('{0}v{1}' -f $aMine, $aFoe)
                } else {
                    $parts += ('友 {0}/{1}' -f $aMine, $tMine)
                    $parts += ('敌 {0}/{1}' -f $aFoe, $tFoe)
                }
            }
        }
    }
    $parts += (Format-Clock $game.gameTime)
    $text = (@($parts) | Where-Object { $_ }) -join ' · '
    if ($ShowSpin) {
        $spin = '⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
        $idx = [int]([math]::Floor(((Get-Date).ToUniversalTime() - [datetime]'1970-01-01').TotalSeconds / 5)) % $spin.Length
        $text = $text + ' ' + [string]$spin[$idx]
    }
} elseif ($phase -eq 'ChampSelect') {
    if ($name) { $text = '{0} · 选人中' -f $name }
} elseif ($phase -eq 'Matchmaking' -or $phase -eq 'ReadyCheck') {
    if ($name) {
        $q = Get-QueueElapsed
        if ($q -gt 0) { $text = '{0} · 匹配中 {1}' -f $name, (Format-Clock $q) }
        else { $text = '{0} · 匹配中' -f $name }
    }
} elseif ($phase -eq 'InProgress') {
    if ($name) { $text = '{0} · 载入中' -f $name }
} elseif ($phase -eq 'EndOfGame' -or $phase -eq 'PreEndOfGame') {
    $text = Get-EogSummary $gameId
}

if (-not $text -and $ShowToday -and $today -and (Test-ForegroundIsLol)) {
    if ([int]$today.games -gt 0) {
        $cnt = [string]$today.games
        if ($today.truncated) { $cnt = $cnt + '+' }
        $text = '🎮 今日 {0} 局 · {1}' -f $cnt, (Format-Mins ([double]$today.seconds))
    } else {
        $text = '🎮 今日还没打'
    }
}

if (-not $NoMain) {
try {
    $stamp = '{0}  out=[{1}]  {2}ms  phase={3} queueId={4} mode={5}' -f (Get-Date -Format 'HH:mm:ss'), $text, [int]$sw.ElapsedMilliseconds, $phase, $queueId, $gameMode
    [IO.File]::WriteAllText((Join-Path $Data 'last-run.txt'), $stamp, [Text.Encoding]::UTF8)
    # 记录每一次被调用的时刻, 用于测量 NekoTrak 的真实节拍
    $tickPath = Join-Path $Data 'ticks.log'
    Add-Content -Path $tickPath -Value ((Get-Date).ToString('HH:mm:ss.fff')) -Encoding ASCII
    if ((Get-Item $tickPath).Length -gt 12000) {
        $lines = [IO.File]::ReadAllLines($tickPath)
        [IO.File]::WriteAllLines($tickPath, $lines[([Math]::Max(0, $lines.Count - 300))..($lines.Count - 1)])
    }
} catch { }
}

Write-Log ('result=' + $text + '  elapsed=' + [int]$sw.ElapsedMilliseconds + 'ms')
return $text
}

if (-not $NoMain) {
    Out-Text (Invoke-LolStatus)
}
