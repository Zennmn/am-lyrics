param(
    [Parameter(Mandatory = $true)][long]$AppleMusicId,
    [Parameter(Mandatory = $true)][string]$Artist,
    [Parameter(Mandatory = $true)][string]$Title,
    [Parameter(Mandatory = $true)][string]$TtmlPath,
    [string]$Album,
    [Parameter(Mandatory = $false)][long[]]$AlternateIds,
    [switch]$SkipNextSteps,
    [string[]]$Titles,
    [string[]]$Artists
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lyrics-metadata.ps1')

$repoRoot = Split-Path -Parent $PSScriptRoot
$indexPath = Join-Path $repoRoot 'index.json'
$lyricsDir = Join-Path $repoRoot 'am-lyrics'
if ($null -eq $AlternateIds) { $AlternateIds = @() }
if ($AppleMusicId -le 0) { throw "Apple Music ID 必须为正整数: $AppleMusicId" }
if ([string]::IsNullOrWhiteSpace($Artist) -or [string]::IsNullOrWhiteSpace($Title)) {
    throw '歌手和歌名不能为空'
}

if (-not (Test-Path -LiteralPath $TtmlPath -PathType Leaf)) {
    throw "TTML 文件不存在: $TtmlPath"
}
$sourcePath = (Resolve-Path -LiteralPath $TtmlPath).ProviderPath
$bytes = [System.IO.File]::ReadAllBytes($sourcePath)
if ($bytes.Length -gt 512 * 1024) {
    throw "TTML 超过 512 KiB 上限（当前 $($bytes.Length) bytes）"
}

$text = [System.Text.Encoding]::UTF8.GetString($bytes)
foreach ($marker in @('<tt', '<body')) {
    if (-not $text.Contains($marker)) {
        throw "TTML 缺少必需标记: $marker"
    }
}
if (([regex]::Matches($text, '<p')).Count -gt 4096) {
    throw '<p> 元素超过 4096 上限'
}
if (([regex]::Matches($text, '<span')).Count -gt 65536) {
    throw '<span> 元素超过 65536 上限'
}

$meta = Get-TtmlNames (Read-TtmlXml $sourcePath)
if (-not (Test-Path -LiteralPath $indexPath -PathType Leaf)) {
    throw "index.json 不存在: $indexPath"
}
$index = Get-Content -LiteralPath $indexPath -Raw -Encoding UTF8 | ConvertFrom-Json
$allIds = @($index.entries.appleMusicId)
foreach ($entry in @($index.entries)) {
    if ($entry.alternateIds) { $allIds += @($entry.alternateIds) }
}
if ($allIds -contains $AppleMusicId) {
    throw "Apple Music ID $AppleMusicId 已存在于 index.json（含备用 ID）"
}
foreach ($alt in @($AlternateIds)) {
    if ($alt -le 0) { throw "备用 ID 必须为正整数: $alt" }
    if ($alt -eq $AppleMusicId) { throw "备用 ID 不能与主 ID 相同: $alt" }
    if ($allIds -contains $alt) { throw "备用 ID $alt 已存在于 index.json" }
    $allIds += $alt
}

function Clean-Name([string]$value) {
    return ($value -replace '[\\/:*?"<>|]', '、').TrimEnd(' ', '.')
}

$safeArtist = Clean-Name $Artist
$safeTitle = Clean-Name $Title
$fileName = "$safeArtist - $safeTitle - $AppleMusicId.ttml"
$dest = Join-Path $lyricsDir $fileName
if ((Test-Path -LiteralPath $dest) -and $sourcePath -ne $dest) {
    throw "目标文件已存在: $fileName"
}

if ($sourcePath -ne $dest) {
    Copy-Item -LiteralPath $sourcePath -Destination $dest
}

$finalBytes = [System.IO.File]::ReadAllBytes($dest)
$sha = [System.BitConverter]::ToString(
    [System.Security.Cryptography.SHA256]::HashData([byte[]]$finalBytes)
).Replace('-', '').ToLowerInvariant()

$entry = [ordered]@{
    appleMusicId = $AppleMusicId
    artist       = $Artist
    title        = $Title
    titles       = Merge-LyricNames (@($Title) + $Titles + $meta.Titles)
    artists      = Merge-LyricNames (@($Artist) + $Artists + $meta.Artists)
    displayName  = "$Title - $Artist"
    path         = "am-lyrics/$fileName"
    source       = 'manual'
    enabled      = $true
    sizeBytes    = $finalBytes.Length
    sha256       = $sha
}
if (-not [string]::IsNullOrWhiteSpace($Album)) {
    $entry.album = $Album.Trim()
}
if (@($AlternateIds).Count -gt 0) {
    $entry.alternateIds = @($AlternateIds)
}
$index.entries = @($index.entries) + [pscustomobject]$entry
[System.IO.File]::WriteAllText(
    $indexPath,
    ($index | ConvertTo-Json -Depth 5),
    [System.Text.UTF8Encoding]::new($false)
)

Write-Host "已添加歌词文件: $fileName"
Write-Host "sizeBytes=$($finalBytes.Length)"
Write-Host "sha256=$sha"
if (-not $SkipNextSteps) {
    Write-Host "请运行 git diff 核对后提交推送。"
}
