param(
    [ValidatePattern('^[0-9]+\z', ErrorMessage = 'Apple Music ID 必须为正整数')]$AppleMusicId = 0,
    [Parameter(Mandatory = $true)][string]$Artist,
    [Parameter(Mandatory = $true)][string]$Title,
    [Parameter(Mandatory = $true)][string]$TtmlPath,
    [string]$Album,
    [ValidatePattern('^[0-9]+\z', ErrorMessage = 'Apple Music ID 必须为正整数')]$AlternateIds = @(),
    [switch]$SkipNextSteps,
    [string[]]$Titles,
    [string[]]$Artists
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lyrics-metadata.ps1')
# 先验证原始输入，避免 PowerShell 将小数舍入为另一个 ID。
$AppleMusicId = [long]$AppleMusicId
$AlternateIds = [long[]]$AlternateIds

$repoRoot = Split-Path -Parent $PSScriptRoot
$lyricsDir = Join-Path $repoRoot 'am-lyrics'
if ($AppleMusicId -eq 0 -and $PSBoundParameters.ContainsKey('AlternateIds')) {
    throw '无 Apple Music ID 时不能指定 -AlternateIds'
}
$Artist = $Artist.Trim()
$Title = $Title.Trim()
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
$index = Read-LyricIndex
$ids = @()
if ($AppleMusicId) { $ids = @($AppleMusicId) + $AlternateIds }
foreach ($id in $ids) {
    if ($id -le 0) { throw "Apple Music ID 必须为正整数: $id" }
    foreach ($existing in $index.entries) {
        if ($existing.appleMusicIds -contains $id) { throw "Apple Music ID $id 已存在于 $($existing.path)" }
    }
}

function Clean-Name([string]$value) {
    return ($value -replace '[\\/:*?"<>|]', '、').TrimEnd(' ', '.')
}

$safeArtist = Clean-Name $Artist
$safeTitle = Clean-Name $Title
if (-not $safeArtist -or -not $safeTitle) { throw '歌手或歌名无法用于文件名' }
$baseName = "$safeArtist - $safeTitle"
$suffix = if ($AppleMusicId) { " - $AppleMusicId" } else { '' }
$number = 1
while ($true) {
    $fileName = "$baseName$suffix.ttml"
    $dest = Join-Path $lyricsDir $fileName
    if ($index.entries.path -notcontains "am-lyrics/$fileName" -and
        ($sourcePath -eq $dest -or -not (Test-Path -LiteralPath $dest))) { break }
    if ($AppleMusicId) { throw "目标文件已存在: $fileName" }
    $number++
    $suffix = " ($number)"
}

if ($sourcePath -ne $dest) {
    Copy-Item -LiteralPath $sourcePath -Destination $dest
}

$finalBytes = [System.IO.File]::ReadAllBytes($dest)
$sha = [System.BitConverter]::ToString(
    [System.Security.Cryptography.SHA256]::HashData([byte[]]$finalBytes)
).Replace('-', '').ToLowerInvariant()

$entry = [ordered]@{
    appleMusicIds = $ids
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
$entry = [pscustomobject]$entry
$index.entries += $entry
Write-LyricIndex $index

Write-Host "已添加歌词文件: $fileName"
Write-Host "sizeBytes=$($finalBytes.Length)"
Write-Host "sha256=$sha"
if (-not $SkipNextSteps) {
    Write-Host "请运行 git diff 核对后提交推送。"
}
return $entry
