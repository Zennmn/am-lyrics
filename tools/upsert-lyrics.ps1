param(
    [ValidatePattern('^[0-9]+\z', ErrorMessage = 'Apple Music ID 必须为正整数')]$AppleMusicId = 0,
    [Parameter(Mandatory = $true)][string]$Artist,
    [Parameter(Mandatory = $true)][string]$Title,
    [Parameter(Mandatory = $true)][string]$TtmlPath,
    [string]$Album,
    [ValidatePattern('^[0-9]+\z', ErrorMessage = 'Apple Music ID 必须为正整数')]$AlternateIds = @(),
    [ValidatePattern('^[0-9]+\z', ErrorMessage = 'Apple Music ID 必须为正整数')]$TargetAppleMusicId = 0,
    [switch]$Interactive,
    [string[]]$Titles,
    [string[]]$Artists
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lyrics-metadata.ps1')
# 先验证原始输入，避免 PowerShell 将小数舍入为另一个 ID。
$AppleMusicId = [long]$AppleMusicId
$TargetAppleMusicId = [long]$TargetAppleMusicId
$AlternateIds = [long[]]$AlternateIds
$repoRoot = Split-Path -Parent $PSScriptRoot
$lyricsDir = Join-Path $repoRoot 'am-lyrics'
$adder = Join-Path $PSScriptRoot 'add-lyrics.ps1'
if (-not $AppleMusicId -and ($PSBoundParameters.ContainsKey('AlternateIds') -or
    $PSBoundParameters.ContainsKey('TargetAppleMusicId'))) {
    throw '无 Apple Music ID 时不能指定 -AlternateIds 或 -TargetAppleMusicId'
}
if ([string]::IsNullOrWhiteSpace($Artist) -or [string]::IsNullOrWhiteSpace($Title)) {
    throw '歌手和歌名不能为空'
}
if (-not (Test-Path -LiteralPath $TtmlPath -PathType Leaf)) { throw "TTML 文件不存在: $TtmlPath" }
$sourcePath = (Resolve-Path -LiteralPath $TtmlPath).ProviderPath
$sourceBytes = [IO.File]::ReadAllBytes($sourcePath)
if ($sourceBytes.Length -gt 512 * 1024) { throw 'TTML 超过 512 KiB 上限' }

function Get-Sha256([byte[]]$content) {
    return [BitConverter]::ToString(
        [Security.Cryptography.SHA256]::HashData($content)
    ).Replace('-', '').ToLowerInvariant()
}

function Convert-TtmlTime([string]$Value) {
    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    $value = $Value.Trim()
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $styles = [Globalization.NumberStyles]::AllowDecimalPoint
    $parts = $value -split ':'
    [decimal]$total = 0
    if ($parts.Count -ge 2 -and $parts.Count -le 3) {
        foreach ($part in $parts) {
            [decimal]$number = 0
            if (-not [decimal]::TryParse($part, $styles, $culture, [ref]$number)) {
                return "raw:$value"
            }
            $total = $total * 60 + $number
        }
    } elseif ($value -match '^(\d+(?:\.\d+)?)(ms|h|m|s)?$') {
        $number = [decimal]::Parse($Matches[1], $styles, $culture)
        $total = switch ($Matches[2]) {
            'h'  { $number * 3600 }
            'm'  { $number * 60 }
            'ms' { $number / 1000 }
            default { $number }
        }
    } else {
        return "raw:$value"
    }
    return $total.ToString('0.############################', $culture)
}

function Get-TimingSignature([string]$TtmlPath) {
    $xml = Read-TtmlXml $TtmlPath
    $body = $xml.SelectSingleNode('//*[local-name()="body"]')
    if (-not $body) { return $null }

    # Compare lyric timestamps, independent of container lengths, paragraph
    # grouping and equivalent representations such as 0.323 and 0:00.323.
    $segments = [System.Collections.Generic.List[string]]::new()
    foreach ($node in $body.SelectNodes('.//*[local-name()="p" or local-name()="span"][@begin or @end or @dur]')) {
        $begin = Convert-TtmlTime ($node.GetAttribute('begin'))
        $end = Convert-TtmlTime ($node.GetAttribute('end'))
        $dur = Convert-TtmlTime ($node.GetAttribute('dur'))
        if (-not ($begin -or $end -or $dur)) { continue }
        $segments.Add("$($node.LocalName)|$begin|$end|$dur")
    }
    if ($segments.Count -eq 0) { return $null }

    $signature = [Text.Encoding]::UTF8.GetBytes([string]::Join("`n", $segments))
    return Get-Sha256 $signature
}

function Get-TtmlAlbum([xml]$xml) {
    foreach ($meta in $xml.SelectNodes('//*[local-name()="meta"]')) {
        if ($meta.GetAttribute('key') -eq 'album') {
            $value = $meta.GetAttribute('value').Trim()
            if ($value) { return $value }
        }
    }
    return ''
}

function Get-LyricContentSignature([string]$TtmlPath) {
    $xml = Read-TtmlXml $TtmlPath
    $body = $xml.SelectSingleNode('//*[local-name()="body"]')
    if (-not $body) { return $null }
    $parts = [System.Collections.Generic.List[string]]::new()
    $parts.Add("body|$($body.OuterXml)")
    foreach ($translation in $xml.SelectNodes('//*[local-name()="translation"]')) {
        $language = $translation.GetAttribute('lang', 'http://www.w3.org/XML/1998/namespace')
        $type = $translation.GetAttribute('type')
        $parts.Add("translation|$language|$type")
        foreach ($textNode in $translation.SelectNodes('.//*[local-name()="text"]')) {
            $line = $textNode.GetAttribute('for')
            $parts.Add("text|$line|$($textNode.InnerText)")
        }
    }

    $content = [Text.Encoding]::UTF8.GetBytes([string]::Join("`n", $parts))
    return Get-Sha256 $content
}

function Test-NameOverlap([string[]]$Existing, [string[]]$Incoming) {
    foreach ($name in $Existing) {
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $normalized = $name.Trim().Normalize()
        foreach ($candidate in $Incoming) {
            if ($normalized -eq $candidate.Normalize()) { return $true }
        }
    }
    return $false
}

function Same-Song($entry, [string[]]$artistNames, [string[]]$songTitles) {
    return (Test-NameOverlap $entry.titles $songTitles) -and
           (Test-NameOverlap $entry.artists $artistNames)
}

function Get-LyricPath($entry) {
    $fullPath = [IO.Path]::GetFullPath((Join-Path $repoRoot ([string]$entry.path)))
    $prefix = [IO.Path]::GetFullPath($lyricsDir).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if (-not $fullPath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -or
        [IO.Path]::GetExtension($fullPath) -ine '.ttml') {
        throw "索引路径不在 am-lyrics 目录内: $($entry.path)"
    }
    return $fullPath
}

function Get-EntryAlbum($entry) {
    $albumName = ([string]$entry.album).Trim()
    if ($albumName) { return $albumName }

    $entryPath = Get-LyricPath $entry
    if (Test-Path -LiteralPath $entryPath -PathType Leaf) {
        return Get-TtmlAlbum (Read-TtmlXml $entryPath)
    }
    return ''
}

function Same-Album([string]$left, [string]$right) {
    if ([string]::IsNullOrWhiteSpace($left) -or [string]::IsNullOrWhiteSpace($right)) {
        return $false
    }
    $form = [Text.NormalizationForm]::FormC
    $normalizedLeft = $left.Trim().Normalize($form)
    $normalizedRight = $right.Trim().Normalize($form)
    return [string]::Equals($normalizedLeft, $normalizedRight, [StringComparison]::OrdinalIgnoreCase)
}

$sourceSha = Get-Sha256 $sourceBytes
$sourceTimingSignature = Get-TimingSignature $sourcePath
$sourceXml = Read-TtmlXml $sourcePath
$meta = Get-TtmlNames $sourceXml
$Titles = Merge-LyricNames (@($Title) + $Titles + $meta.Titles)
$Artists = Merge-LyricNames (@($Artist) + $Artists + $meta.Artists)
$Album = if ([string]::IsNullOrWhiteSpace($Album)) { Get-TtmlAlbum $sourceXml } else { $Album.Trim() }
$index = Read-LyricIndex
$idOwners = @($index.entries | Where-Object { $_.appleMusicIds -contains $AppleMusicId })
$idMatched = $idOwners.Count -eq 1
# An existing primary or alternate ID always identifies its existing record.
# Timing edits are updates, and must not silently split an alternate ID off.
$target = $null
$separateVersion = $false

if ($idMatched) {
    $target = $idOwners[0]
    if ($TargetAppleMusicId -gt 0 -and $TargetAppleMusicId -ne [long]$target.appleMusicIds[0]) {
        throw "ID $AppleMusicId 已属于主 ID $($target.appleMusicIds[0])，不能指定到 $TargetAppleMusicId"
    }
    if (-not (Same-Song $target $Artists $Titles)) {
        Write-Warning "ID $AppleMusicId 已属于「$($target.artists[0]) - $($target.titles[0])」；沿用索引中的歌手和歌名，继续更新歌词。"
    }
} else {
    $sameNames = @($index.entries | Where-Object { Same-Song $_ $Artists $Titles })
    if ($sameNames.Count -gt 0) {
        # 指定主 ID 也只能在专辑和时间轴均匹配的候选中选择。
        $sameNames = @($sameNames | Where-Object {
            $Album -and $sourceTimingSignature -and
            (Same-Album (Get-EntryAlbum $_) $Album) -and
            (Get-TimingSignature (Get-LyricPath $_)) -eq $sourceTimingSignature
        })
        $separateVersion = $sameNames.Count -eq 0
    }
    if ($TargetAppleMusicId -gt 0) {
        $sameNames = @($sameNames | Where-Object { $_.appleMusicIds[0] -eq $TargetAppleMusicId })
        if (-not $sameNames.Count) { throw "未找到歌手、歌名、专辑和时间轴均匹配的主 ID $TargetAppleMusicId" }
    }
    if ($sameNames.Count -eq 1) {
        $target = $sameNames[0]
    } elseif ($sameNames.Count -gt 1) {
        $sameContent = @($sameNames | Where-Object { $_.sha256 -eq $sourceSha })
        if ($sameContent.Count -eq 1) {
            $target = $sameContent[0]
        } elseif ($Interactive) {
            Write-Host '找到多条匹配的歌词，请按序号选择目标文件：'
            for ($i = 0; $i -lt $sameNames.Count; $i++) {
                Write-Host "  $($i + 1)  $($sameNames[$i].path)"
            }
            $answer = Read-Host '输入序号'
            [int]$choice = 0
            if (-not [int]::TryParse($answer, [ref]$choice) -or $choice -lt 1 -or $choice -gt $sameNames.Count) {
                throw '无效序号，未修改仓库'
            }
            $target = $sameNames[$choice - 1]
        } else {
            $hint = if ($AppleMusicId) { '，也可用 -TargetAppleMusicId 指定已有主 ID' } else { '' }
            throw "找到多条匹配的歌词，请使用交互模式选择文件$hint"
        }
    }
}

if (-not $target) {
    $argsForAdd = @{
        AppleMusicId = $AppleMusicId; Artist = $Artist; Title = $Title
        Titles = $Titles; Artists = $Artists
        TtmlPath = $sourcePath; SkipNextSteps = $true
    }
    if ($Album) { $argsForAdd.Album = $Album }
    if ($AlternateIds.Count -gt 0) { $argsForAdd.AlternateIds = $AlternateIds }

    $newEntry = & $adder @argsForAdd
    if ($separateVersion) {
        Write-Host '同歌手、同歌名的专辑或时间轴不同或缺失，已作为独立版本添加。'
    }
    return [pscustomobject]@{
        Action = if ($separateVersion) { 'added-version' } else { 'added' }
        Changed = $true; Path = [string]$newEntry.path
        PrimaryId = $AppleMusicId; Artist = [string]$newEntry.artists[0]
        Title = [string]$newEntry.titles[0]; AddedIds = @($AlternateIds)
    }
}

$dest = Get-LyricPath $target
if (-not (Test-Path -LiteralPath $dest -PathType Leaf)) {
    throw "索引指向的歌词文件不存在: $($target.path)"
}
$existingBytes = [IO.File]::ReadAllBytes($dest)
$existingSha = Get-Sha256 $existingBytes
$lyricContentMatches = $false
if ($sourceSha -ne $existingSha) {
    $sourceContentSignature = Get-LyricContentSignature $sourcePath
    $existingContentSignature = Get-LyricContentSignature $dest
    $lyricContentMatches = [bool](
        $sourceContentSignature -and
        $sourceContentSignature -eq $existingContentSignature
    )
}
$albumUpdated = $false
if ($Album -and [string]$target.album -ne $Album) {
    if ($target.PSObject.Properties['album']) {
        $target.album = $Album
    } else {
        $target | Add-Member -NotePropertyName album -NotePropertyValue $Album
    }
    $albumUpdated = $true
}

$upgrade = $AppleMusicId -gt 0 -and $target.appleMusicIds.Count -eq 0
$requestedIds = @($AlternateIds)
if ($AppleMusicId -and -not $idMatched) { $requestedIds = @($AppleMusicId) + $requestedIds }
$addedIds = @()
foreach ($id in $requestedIds) {
    if ($id -le 0) { throw "备用 ID 必须为正整数: $id" }
    if ($target.appleMusicIds -contains $id) { continue }
    if ($index.entries | Where-Object { $_.appleMusicIds -contains $id }) {
        throw "ID $id 已属于其他索引记录"
    }
    $target.appleMusicIds += $id
    $addedIds += $id
}

$existingMeta = Get-TtmlNames (Read-TtmlXml $dest)
$mergedNames = [ordered]@{
    titles  = Merge-LyricNames ($target.titles + $existingMeta.Titles + $Titles)
    artists = Merge-LyricNames ($target.artists + $existingMeta.Artists + $Artists)
}
$namesUpdated = $false
foreach ($field in $mergedNames.Keys) {
    if ($target.$field -is [array] -and
        [Linq.Enumerable]::SequenceEqual([string[]]$target.$field, $mergedNames[$field])) {
        continue
    }
    $target.$field = $mergedNames[$field]
    $namesUpdated = $true
}

$contentUpdated = $false
if ($idMatched -or $target.appleMusicIds.Count -eq 0) {
    if ($sourceSha -ne $existingSha -or $sourceSha -ne [string]$target.sha256 -or
        $sourceBytes.Length -ne [long]$target.sizeBytes) {
        if ($sourcePath -ne $dest) { Copy-Item -LiteralPath $sourcePath -Destination $dest -Force }
        $target.sizeBytes = $sourceBytes.Length
        $target.sha256 = $sourceSha
        $contentUpdated = $true
    }
} elseif ($sourceSha -ne $existingSha -and -not $lyricContentMatches) {
    Write-Warning "同专辑、同时间轴的歌词内容不同，未命中已有 ID，保留原文件：$($target.path)"
}

if (-not $contentUpdated -and $addedIds.Count -eq 0 -and -not $albumUpdated -and -not $namesUpdated) {
    Write-Host "索引和原文件均无变更，无需上传：$($target.path)"
    return [pscustomobject]@{
        Action = 'unchanged'; Changed = $false; Path = [string]$target.path
        PrimaryId = [long]$target.appleMusicIds[0]; Artist = [string]$target.artists[0]
        Title = [string]$target.titles[0]; AddedIds = @()
    }
}

Write-LyricIndex $index

$action = if ($upgrade) { 'upgraded' }
          elseif ($contentUpdated -and $addedIds.Count -gt 0) { 'updated-and-alternate' }
          elseif ($contentUpdated) { 'updated' }
          elseif ($addedIds.Count -gt 0) { 'alternate' }
          else { 'metadata-updated' }
switch ($action) {
    'upgraded'              { Write-Host "已给 $($target.path) 补充 Apple Music ID: $($addedIds -join ', ')" }
    'alternate'             { Write-Host "已给 $($target.path) 追加备用 ID: $($addedIds -join ', ')" }
    'updated'               { Write-Host "已覆盖歌词并更新大小和哈希: $($target.path)" }
    'updated-and-alternate' { Write-Host "已覆盖歌词并追加备用 ID: $($target.path)" }
    'metadata-updated'      { Write-Host "已更新索引中的歌曲元数据: $($target.path)" }
}
return [pscustomobject]@{
    Action = $action; Changed = $true; Path = [string]$target.path
    PrimaryId = [long]$target.appleMusicIds[0]; Artist = [string]$target.artists[0]
    Title = [string]$target.titles[0]; AddedIds = @($addedIds)
}
