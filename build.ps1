#requires -version 5.1
# 从源码构建：管理器 -> 卸载器 -> 打包载荷 -> 安装包
param([switch]$SkipInstaller)

$ErrorActionPreference = 'Stop'
$Root = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
Set-Location $Root

Write-Host ''
Write-Host '  LolPresence · 构建' -ForegroundColor Cyan
Write-Host '  ------------------------------------' -ForegroundColor DarkGray

# 1) 管理器
Write-Host '  [1/4] 编译管理器...'
dotnet build 'manager\NekoTrakStatus.csproj' -c Release -v q --nologo | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host '  编译失败' -ForegroundColor Red; exit 1 }
Copy-Item 'manager\bin\Release\net48\NekoTrakStatus.exe' $Root -Force
Write-Host '        NekoTrakStatus.exe 就绪' -ForegroundColor Green

# 2) 卸载器
Write-Host '  [2/4] 编译卸载器...'
dotnet build 'uninstaller\LolPresenceUninstall.csproj' -c Release -v q --nologo | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host '  编译失败' -ForegroundColor Red; exit 1 }
Copy-Item 'uninstaller\bin\Release\net48\LolPresenceUninstall.exe' $Root -Force
Write-Host '        LolPresenceUninstall.exe 就绪' -ForegroundColor Green

if ($SkipInstaller) { exit 0 }

# 3) 打包载荷（安装包内嵌的就是这些，按 根目录 / core 两层组织）
Write-Host '  [3/4] 打包载荷...'
$stage = Join-Path $Root 'installer\stage'
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
$null = New-Item -ItemType Directory -Path (Join-Path $stage 'core') -Force

Copy-Item 'NekoTrakStatus.exe', 'LolPresenceUninstall.exe', 'install.ps1', 'README.md', 'LICENSE' -Destination $stage -Force
Copy-Item 'core\lol-status.ps1', 'core\phone-status.ps1', 'core\presence-daemon.ps1',
          'core\champ-zh.json', 'core\queues.json',
          'core\start-daemon.bat', 'core\start-daemon-silent.vbs', 'core\phone-setup.bat' `
          -Destination (Join-Path $stage 'core') -Force

# 把 adb 打进安装包（只带 adb.exe + 两个 DLL + 许可证，不整包 18MB）
$adbStage = Join-Path $stage 'tools\platform-tools'
$null = New-Item -ItemType Directory -Path $adbStage -Force
$adbFiles = 'adb.exe', 'AdbWinApi.dll', 'AdbWinUsbApi.dll', 'NOTICE.txt'
foreach ($f in $adbFiles) {
    $src = Join-Path 'tools\platform-tools' $f
    if (Test-Path $src) { Copy-Item $src -Destination $adbStage -Force }
    else { Write-Host ("        [警告] 缺少 " + $f + "，安装包将不带 adb") -ForegroundColor Yellow }
}

$zip = Join-Path $Root 'installer\payload.zip'
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip -CompressionLevel Optimal
Remove-Item $stage -Recurse -Force
Write-Host ('        payload.zip ' + [int]((Get-Item $zip).Length / 1KB) + ' KB') -ForegroundColor Green

# 4) 安装包
Write-Host '  [4/4] 编译安装包...'
dotnet build 'installer\LolPresenceSetup.csproj' -c Release -v q --nologo | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host '  编译失败' -ForegroundColor Red; exit 1 }
Copy-Item 'installer\bin\Release\net48\LolPresenceSetup.exe' $Root -Force
Write-Host ('        LolPresenceSetup.exe ' + [int]((Get-Item (Join-Path $Root 'LolPresenceSetup.exe')).Length / 1KB) + ' KB') -ForegroundColor Green

Write-Host ''
Write-Host '  完成。发布时把 LolPresenceSetup.exe 上传到 Release 附件即可。' -ForegroundColor Cyan
Write-Host ''
