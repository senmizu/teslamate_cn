<#
  teslamate_cn 维护工具（Windows PowerShell 5.1 / PowerShell 7）
  官方引用目录 teslamate/（git submodule，固定在某个 release tag）+ patches/ + grafana-map/
  用法: .\tm.cmd <命令> [参数]
#>
param(
  [Parameter(Position = 0)][string]$Command = 'help',
  [Parameter(Position = 1)][string]$Arg = 'latest'
)

$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$OutputEncoding = [Text.Encoding]::UTF8
Set-Location -LiteralPath $PSScriptRoot

$ROOT     = $PSScriptRoot
$SUB      = 'teslamate'
$URL      = if ($env:UPSTREAM_URL) { $env:UPSTREAM_URL } else { 'https://github.com/teslamate-org/teslamate.git' }
$PATCHSET = (Get-Content -LiteralPath 'PATCHSET' -Raw).Trim()
$GIT_ID   = @('-c', 'user.name=teslamate_cn', '-c', 'user.email=teslamate_cn@users.noreply.github.com')
$NO_CRLF  = @('-c', 'core.autocrlf=false', '-c', 'core.eol=lf')   # 官方源码保持 LF，避免补丁错位和容器脚本损坏
$UTF8     = New-Object System.Text.UTF8Encoding($false)
$script:rc = 0

function Die([string]$Msg) { Write-Host "!! $Msg" -ForegroundColor Red; exit 1 }

# 执行 git，失败即退出
function GitRun([string[]]$A) {
  & git @A
  if ($LASTEXITCODE -ne 0) { Die "git $($A -join ' ') 失败" }
}

# 执行 git 并返回输出（不判定失败，退出码存于 $script:rc）
function GitOut([string[]]$A) {
  $r = & git @A 2>$null
  $script:rc = $LASTEXITCODE
  return $r
}

# 主仓库记录的引用 commit
function Pinned {
  $l = GitOut @('ls-files', '-s', $SUB) | Select-Object -First 1
  if ($l) { return ($l -split '\s+')[1] }
  return $null
}

function Sort-Tags($Tags) {
  $Tags | Where-Object { $_ -match '^v\d+\.\d+\.\d+$' } |
    Sort-Object { [version]$_.Substring(1) } | Select-Object -Last 1
}

function Latest {
  $lines = GitOut @('ls-remote', '--tags', '--refs', $URL, 'v*')
  if ($script:rc -ne 0) { Die "无法访问 $URL" }
  $t = Sort-Tags ($lines | ForEach-Object { ($_ -split "`t")[1] -replace '^refs/tags/', '' })
  if (-not $t) { Die '未找到官方 release tag' }
  return $t
}

# 引用 commit 对应的官方 tag
function Ref {
  $sha = Pinned
  if (-not $sha) { Die '尚未初始化引用目录，请先 .\tm.cmd sync latest' }
  $lines = GitOut @('ls-remote', '--tags', $URL)
  $tags = foreach ($l in $lines) {
    $p = $l -split "`t"
    if ($p[0] -eq $sha) { $p[1] -replace '^refs/tags/', '' -replace '\^\{\}$', '' }
  }
  $t = Sort-Tags $tags
  if (-not $t) { Die "引用 $sha 不是官方 release tag" }
  return $t
}

function InAm {
  if (-not (Test-Path -LiteralPath (Join-Path $SUB '.git'))) { return $false }
  $p = "$(GitOut @('-C', $SUB, 'rev-parse', '--git-path', 'rebase-apply'))"
  if (-not $p) { return $false }
  if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path $SUB $p }
  return (Test-Path -LiteralPath $p -PathType Container)
}

function Get-Patches {
  if (-not (Test-Path -LiteralPath 'patches')) { return @() }
  return @(Get-ChildItem -LiteralPath 'patches' -Filter '*.patch' -File | Sort-Object Name)
}

# 更新引用目录到指定 tag
function Cmd-Sync([string]$Tag) {
  if ($Tag -eq 'latest') { $Tag = Latest }
  if (-not (Pinned)) {
    & git @NO_CRLF submodule add $URL $SUB
    if ($LASTEXITCODE -ne 0) { GitRun ($NO_CRLF + @('submodule', 'update', '--init', $SUB)) }
  } else {
    GitRun ($NO_CRLF + @('submodule', 'update', '--init', $SUB))
  }
  GitRun @('-C', $SUB, 'config', 'core.autocrlf', 'false')
  GitRun @('-C', $SUB, 'config', 'core.eol', 'lf')
  if (InAm) { GitRun @('-C', $SUB, 'am', '--abort') }
  $fetch = @('-C', $SUB, 'fetch', '-q')
  if ("$(GitOut @('-C', $SUB, 'rev-parse', '--is-shallow-repository'))" -eq 'true') { $fetch += '--depth=1' }
  GitRun ($fetch + @('origin', "+refs/tags/${Tag}:refs/tags/${Tag}"))
  GitRun @('-C', $SUB, '-c', 'advice.detachedHead=false', 'checkout', '-q', '--detach', "refs/tags/${Tag}")
  GitRun @('add', $SUB)
  Write-Host ">> 引用目录 $SUB → ${Tag}（已暂存，记得提交）" -ForegroundColor Green
}

# 在引用目录建 cn 分支并按序应用补丁
function Cmd-Apply {
  $base = Pinned
  if (-not $base) { Die '尚未初始化引用目录，请先 .\tm.cmd sync latest' }
  if (InAm) { GitRun @('-C', $SUB, 'am', '--abort') }
  GitRun @('-C', $SUB, 'checkout', '-q', '-B', 'cn', $base)
  $p = @(Get-Patches | ForEach-Object { $_.FullName })
  if ($p.Count -eq 0) { Write-Host '>> 无补丁'; return }
  & git @GIT_ID -C $SUB am -q --3way @p
  if ($LASTEXITCODE -ne 0) {
    $subj = GitOut @('-C', $SUB, 'am', '--show-current-patch=raw') |
      Where-Object { $_ -like 'Subject: *' } | Select-Object -First 1
    Write-Host "!! 补丁冲突：$($subj -replace '^Subject: ', '')" -ForegroundColor Red
    Write-Host "   在 $SUB\ 中解决冲突 → git add <文件> → .\tm.cmd continue"
    exit 1
  }
  Write-Host ">> 已在 $SUB 分支 cn 应用 $($p.Count) 个补丁（基于 $(Ref)）" -ForegroundColor Green
}

function Cmd-Continue {
  & git @GIT_ID -C $SUB am --continue
  if ($LASTEXITCODE -ne 0) { Die '仍有冲突未解决（解决后 git add，再执行 .\tm.cmd continue）' }
  Write-Host '>> 全部补丁已应用' -ForegroundColor Green
}

# cn 分支提交 → patches/，引用目录复位
function Cmd-Export {
  if (InAm) { Die '补丁尚未应用完成，请先 .\tm.cmd continue' }
  if (GitOut @('-C', $SUB, 'status', '--porcelain')) { Die "$SUB 有未提交改动，请先在 cn 分支 commit" }
  $base = Pinned
  if (-not (Test-Path -LiteralPath 'patches')) { New-Item -ItemType Directory 'patches' | Out-Null }
  Get-Patches | Remove-Item -Force
  $dest = (Resolve-Path -LiteralPath 'patches').Path
  GitRun @('-C', $SUB, 'format-patch', '-q', "${base}..cn", '-o', $dest, '-N', '--zero-commit', '--no-signature', '--no-stat')
  GitRun @('-C', $SUB, '-c', 'advice.detachedHead=false', 'checkout', '-q', '--detach', $base)
  GitRun @('add', '-A', 'patches', $SUB)
  Write-Host ">> 已导出 $((Get-Patches).Count) 个补丁；继续开发: git -C $SUB checkout cn" -ForegroundColor Green
  Write-Host ">> 发布前请递增 PATCHSET（当前 ${PATCHSET}），然后 commit & push"
}

# 构建前：按 grafana-map/ 改写地图面板（提交到 cn-build 分支）
function Cmd-Map {
  if (-not (Get-Command jq -ErrorAction SilentlyContinue)) { Die '需要 jq：winget install jqlang.jq（安装后重开终端）' }
  if (-not (GitOut @('-C', $SUB, 'rev-parse', '-q', '--verify', 'cn'))) { Die '请先 .\tm.cmd apply' }
  if (GitOut @('-C', $SUB, 'status', '--porcelain')) { Die "$SUB 有未提交改动，请先在 cn 分支 commit" }
  GitRun @('-C', $SUB, 'checkout', '-q', '-B', 'cn-build', 'cn')
  $cfg = Join-Path $ROOT 'grafana-map\layers.json'
  $jqf = Join-Path $ROOT 'grafana-map\apply.jq'
  $n = 0
  foreach ($f in Get-ChildItem -LiteralPath (Join-Path $ROOT "$SUB\grafana\dashboards") -Recurse -Filter '*.json' -File) {
    $out = & jq --slurpfile m $cfg -f $jqf $f.FullName
    if ($LASTEXITCODE -ne 0) { Die "jq 处理失败：$($f.FullName)" }
    [IO.File]::WriteAllText($f.FullName, (($out -join "`n") + "`n"), $UTF8)
    $c = & jq --arg t geomap '[..|objects|select(.type==$t)]|length' $f.FullName
    $n += [int]"$c"
  }
  if ($n -eq 0) { Die '未找到任何 geomap 面板，请检查官方仪表盘结构' }
  Copy-Item -LiteralPath (Join-Path $ROOT 'grafana-map\cn-entrypoint.sh') -Destination (Join-Path $ROOT "$SUB\grafana\cn-entrypoint.sh") -Force
  $append = [IO.File]::ReadAllText((Join-Path $ROOT 'grafana-map\Dockerfile.append')).Replace("`r`n", "`n")
  [IO.File]::AppendAllText((Join-Path $ROOT "$SUB\grafana\Dockerfile"), $append, $UTF8)
  GitRun @('-C', $SUB, 'add', '-A', 'grafana')
  GitRun ($GIT_ID + @('-C', $SUB, 'commit', '-q', '-m', 'cn-build: grafana map layers'))
  Write-Host ">> 已改写 $n 个地图面板（$SUB 分支 cn-build）" -ForegroundColor Green
}

# 本地构建验证（cn 分支 + 地图改写）
function Cmd-Build {
  if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { Die '未找到 docker，请先安装并启动 Docker Desktop' }
  $v = "$(Ref)-$PATCHSET-local"
  Cmd-Map
  $ok = $true
  & docker build -t "teslamate_cn:$v" $SUB
  if ($LASTEXITCODE -ne 0) { $ok = $false }
  if ($ok) {
    & docker build -t "teslamate_cn/grafana:$v" -f (Join-Path $SUB 'grafana\Dockerfile') $SUB
    if ($LASTEXITCODE -ne 0) { $ok = $false }
  }
  GitRun @('-C', $SUB, 'checkout', '-q', 'cn')
  if (-not $ok) { Die '镜像构建失败' }
  Write-Host ">> 本地镜像 teslamate_cn:$v / teslamate_cn/grafana:${v}（grafana 运行时需设置 TIANDITU_TK）" -ForegroundColor Green
}

function Cmd-Status {
  Write-Host "引用: $(Ref)  官方最新: $(Latest)  补丁集: $PATCHSET  补丁: $((Get-Patches).Count)"
  $head = GitOut @('-C', $SUB, 'rev-parse', '--abbrev-ref', 'HEAD')
  Write-Host "$SUB 当前: $head$(if (InAm) { '（补丁应用中）' })"
}

switch ($Command) {
  'sync'     { Cmd-Sync $Arg }
  'apply'    { Cmd-Apply }
  'continue' { Cmd-Continue }
  'export'   { Cmd-Export }
  'map'      { Cmd-Map }
  'build'    { Cmd-Build }
  'status'   { Cmd-Status }
  'ref'      { Ref }
  'latest'   { Latest }
  'version'  { "$(Ref)-$PATCHSET" }
  default {
@'
用法: .\tm.cmd <命令>
  sync [tag|latest]  更新引用目录 teslamate\ 到指定官方 tag（默认最新 release）
  apply              在 teslamate\ 建 cn 分支并应用 patches\
  continue           解决冲突后继续应用补丁
  map                构建前改写 grafana 地图面板（build 会自动调用，需 jq）
  build              本地构建镜像验证（需 Docker Desktop，改动需先 commit）
  export             把 cn 分支提交导出为 patches\，引用目录复位到 tag
  status | ref | latest | version
'@
  }
}
