param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
    [Alias('TtmlPath')]
    [string[]]$TtmlPaths,
    [string]$AppleMusicId,
    [string]$Artist,
    [string]$Title,
    [string]$Album,
    [ValidatePattern('^[0-9]+\z', ErrorMessage = 'Apple Music ID 必须为正整数')]$AlternateIds = @(),
    [ValidatePattern('^[0-9]+\z', ErrorMessage = 'Apple Music ID 必须为正整数')]$TargetAppleMusicId = 0,
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lyrics-metadata.ps1')
# 先验证原始输入，避免 PowerShell 将小数舍入为另一个 ID。
$TargetAppleMusicId = [long]$TargetAppleMusicId
$AlternateIds = [long[]]$AlternateIds
$repoRoot = Split-Path -Parent $PSScriptRoot
$validator = Join-Path $PSScriptRoot 'validate_ttml.py'
$upserter = Join-Path $PSScriptRoot 'upsert-lyrics.ps1'
$lyricsDir = Join-Path $repoRoot 'am-lyrics'
$indexNames = @('index-v2.json', 'index.json')

function Invoke-Git([string[]]$GitArgs) {
    & git -C $repoRoot @GitArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Git 命令失败: git $($GitArgs -join ' ')"
    }
}

function Assert-RepositoryReady {
    $branch = & git -C $repoRoot branch --show-current
    if ($LASTEXITCODE -ne 0 -or $branch -ne 'main') {
        throw '请在本仓库的 main 分支运行上传脚本'
    }

    $changes = @(Invoke-Git -GitArgs (@('status', '--porcelain', '--') + $indexNames + 'am-lyrics'))
    if ($changes.Count) { throw 'index-v2.json、index.json 或 am-lyrics 已有未提交修改，请先处理' }

    $staged = @(& git -C $repoRoot diff --cached --name-only)
    if ($LASTEXITCODE -ne 0) { throw '无法检查暂存区' }
    if ($staged.Count -gt 0) { throw '暂存区已有其他文件，请先提交或取消暂存' }
}

function Get-TtmlUploadInfo {
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [string]$ArtistOverride,
        [string]$TitleOverride,
        [string]$AlbumOverride,
        [string]$AppleMusicIdOverride,
        [bool]$Interactive
    )

    $xml = Read-TtmlXml $SourcePath
    $names = Get-TtmlNames $xml
    # 沿用原先最后一个非空值作为默认显示名，同时保留全部名称。
    $metaArtist = $names.Artists[-1]
    $metaTitle = $names.Titles[-1]
    $metaAlbum = ''
    $metaIds = @()
    $ns = [System.Xml.XmlNamespaceManager]::new($xml.NameTable)
    $ns.AddNamespace('tt', 'http://www.w3.org/ns/ttml')
    $ns.AddNamespace('ttm', 'http://www.w3.org/ns/ttml#metadata')
    $head = $xml.SelectSingleNode('/tt:tt/tt:head', $ns)
    if ($head) {
        foreach ($meta in $head.SelectNodes('.//*[local-name()="meta"]')) {
            $value = $meta.GetAttribute('value').Trim()
            if (-not $value) { continue }
            switch ($meta.GetAttribute('key')) {
                'album'     { $metaAlbum = $value }
                'appleMusicId' {
                    if ($metaIds -notcontains $value) { $metaIds += $value }
                }
            }
        }
        if (-not $metaTitle) {
            $titleNode = $head.SelectSingleNode('.//ttm:title', $ns)
            if ($titleNode) { $metaTitle = $titleNode.InnerText.Trim() }
        }
        if (-not $metaArtist) {
            $agentNames = @(
                foreach ($agent in $head.SelectNodes('.//ttm:agent', $ns)) {
                    if ($agent.GetAttribute('type') -notin @('person', 'group')) { continue }
                    $nameNode = $agent.SelectSingleNode('ttm:name[@type="full"]', $ns)
                    if (-not $nameNode) { $nameNode = $agent.SelectSingleNode('ttm:name', $ns) }
                    if ($nameNode -and -not [string]::IsNullOrWhiteSpace($nameNode.InnerText)) {
                        $nameNode.InnerText.Trim()
                    }
                }
            )
            $agentNames = @($agentNames | Select-Object -Unique)
            if ($agentNames.Count -eq 1) { $metaArtist = $agentNames[0] }
        }
    }
    $metaId = if ($metaIds.Count -gt 0) { $metaIds[-1] } else { '' }

    $fileArtist = ''
    $fileTitle = ''
    $fileId = ''
    $parts = [IO.Path]::GetFileNameWithoutExtension($SourcePath) -split ' - '
    if ($parts.Count -eq 3 -and $parts[2] -match '^[1-9][0-9]*$') {
        $fileArtist, $fileTitle, $fileId = $parts
    } elseif ($parts.Count -eq 2) {
        $fileArtist, $fileTitle = $parts
    }
    if ($fileArtist -and $metaArtist -and $fileArtist -ne $metaArtist -and $fileArtist -notin $names.Artists) {
        Write-Warning "文件名歌手「$fileArtist」与 TTML 内「$metaArtist」不同，请核对。"
    }
    if ($fileTitle -and $metaTitle -and $fileTitle -ne $metaTitle -and $fileTitle -notin $names.Titles) {
        Write-Warning "文件名歌名「$fileTitle」与 TTML 内「$metaTitle」不同，请核对。"
    }
    if ($fileId -and $metaIds.Count -gt 0 -and $metaIds -notcontains $fileId) {
        Write-Warning "文件名 ID「$fileId」与 TTML 内「$metaId」不同，请核对。"
    }

    # Without an explicit or filename ID, embedded IDs may refer to an existing
    # primary or alternate record. Never choose between different owners silently.
    $matchedEntry = $null
    if (-not $AppleMusicIdOverride -and -not $fileId -and $metaIds.Count -gt 0) {
        $index = Read-LyricIndex
        $owners = @($index.entries | Where-Object {
            @($_.appleMusicIds | Where-Object { $metaIds -contains [string]$_ }).Count -gt 0
        })
        if ($owners.Count -gt 1) {
            throw "TTML 内的 ID 属于多条索引记录，请核对后指定 Apple Music ID：$([IO.Path]::GetFileName($SourcePath))"
        }
        if ($owners.Count -eq 1) { $matchedEntry = $owners[0] }
    }

    $artistName = $ArtistOverride
    $songTitle = $TitleOverride
    $albumName = $AlbumOverride
    $albumFromMetadata = $false
    if ([string]::IsNullOrWhiteSpace($albumName)) {
        if ($matchedEntry -and $matchedEntry.album) { $albumName = [string]$matchedEntry.album }
        elseif ($metaAlbum) { $albumName = $metaAlbum; $albumFromMetadata = $true }
    }
    $appleMusicId = $AppleMusicIdOverride
    $fromMetadata = @()
    if ([string]::IsNullOrWhiteSpace($artistName)) {
        if ($fileArtist) { $artistName = $fileArtist }
        elseif ($matchedEntry) { $artistName = [string]$matchedEntry.artists[0]; $fromMetadata += '索引歌手' }
        elseif ($metaArtist) { $artistName = $metaArtist; $fromMetadata += '歌手' }
    }
    if ([string]::IsNullOrWhiteSpace($songTitle)) {
        if ($fileTitle) { $songTitle = $fileTitle }
        elseif ($metaTitle) { $songTitle = $metaTitle; $fromMetadata += '歌名' }
    }
    if ([string]::IsNullOrWhiteSpace($appleMusicId)) {
        if ($fileId) { $appleMusicId = $fileId }
        elseif ($matchedEntry) { $appleMusicId = [string]$matchedEntry.appleMusicIds[0]; $fromMetadata += '索引 Apple Music ID' }
        elseif ($metaId) { $appleMusicId = $metaId; $fromMetadata += 'Apple Music ID' }
    }
    if ($albumFromMetadata) {
        $fromMetadata += '专辑'
    }
    if ($fromMetadata.Count -gt 0) {
        Write-Host "$([IO.Path]::GetFileName($SourcePath))：已从 TTML 读取$($fromMetadata -join '、')"
    }

    if ([string]::IsNullOrWhiteSpace($artistName)) {
        if (-not $Interactive) { throw "文件缺少歌手元数据: $SourcePath" }
        $artistName = Read-Host "歌手（$([IO.Path]::GetFileName($SourcePath))）"
    }
    if ([string]::IsNullOrWhiteSpace($songTitle)) {
        if (-not $Interactive) { throw "文件缺少歌名元数据: $SourcePath" }
        $songTitle = Read-Host "歌名（$([IO.Path]::GetFileName($SourcePath))）"
    }
    if ($Interactive -and [string]::IsNullOrWhiteSpace($appleMusicId)) {
        $appleMusicId = Read-Host "Apple Music ID（可选，直接回车表示无 ID）（$([IO.Path]::GetFileName($SourcePath))）"
    }

    $artistName = $artistName.Trim()
    $songTitle = $songTitle.Trim()
    $appleMusicId = ([string]$appleMusicId).Trim()
    if (-not $artistName -or -not $songTitle) { throw "歌手和歌名不能为空: $SourcePath" }

    [long]$id = 0
    if ($appleMusicId -and (-not [long]::TryParse($appleMusicId, [ref]$id) -or $id -le 0)) {
        throw "Apple Music ID 必须为正整数（文件: $SourcePath）: $appleMusicId"
    }

    $embeddedAltIds = @()
    foreach ($value in $metaIds) {
        [long]$embeddedId = 0
        if (-not [long]::TryParse($value, [ref]$embeddedId) -or $embeddedId -le 0) {
            throw "TTML 内嵌的 Apple Music ID 非法（文件: $SourcePath）: $value"
        }
        if ($embeddedId -ne $id -and $embeddedAltIds -notcontains $embeddedId) {
            $embeddedAltIds += $embeddedId
        }
    }

    return [pscustomobject]@{
        Path = $SourcePath
        Artist = $artistName
        Title = $songTitle
        Titles = Merge-LyricNames (@($songTitle) + $names.Titles)
        Artists = Merge-LyricNames (@($artistName) + $names.Artists)
        Album = $albumName
        IdLabel = if ($id) { $id } else { 'no-id' }
        AppleMusicId = $id
        AlternateIds = @($embeddedAltIds)
    }
}

function Get-LyricSnapshot {
    $snapshot = @{}
    foreach ($name in $indexNames) {
        $path = Join-Path $repoRoot $name
        $snapshot[$path] = [IO.File]::ReadAllBytes($path)
    }
    foreach ($file in Get-ChildItem -LiteralPath $lyricsDir -File -Recurse -Force) {
        $snapshot[$file.FullName] = [IO.File]::ReadAllBytes($file.FullName)
    }
    return $snapshot
}

function Restore-LyricSnapshot($Snapshot) {
    foreach ($file in Get-ChildItem -LiteralPath $lyricsDir -File -Recurse -Force) {
        if (-not $Snapshot.ContainsKey($file.FullName)) {
            Remove-Item -LiteralPath $file.FullName -Force
        }
    }
    foreach ($path in $Snapshot.Keys) {
        if (-not [IO.File]::Exists($path) -or
            -not [Linq.Enumerable]::SequenceEqual($Snapshot[$path], [IO.File]::ReadAllBytes($path))) {
            [IO.File]::WriteAllBytes($path, $Snapshot[$path])
        }
    }
}

function Split-TtmlPathInput {
    param([Parameter(Mandatory = $true)][string]$InputText)

    # Read-Host returns one string, even when several files were dragged into
    # the console. Split on whitespace outside quotes so paths with spaces stay
    # intact, matching the format emitted by Windows Explorer.
    $paths = [System.Collections.Generic.List[string]]::new()
    $token = [System.Text.StringBuilder]::new()
    $insideQuotes = $false
    $tokenStarted = $false

    foreach ($character in $InputText.ToCharArray()) {
        if ($character -eq '"') {
            $insideQuotes = -not $insideQuotes
            $tokenStarted = $true
            continue
        }

        if ([char]::IsWhiteSpace($character) -and -not $insideQuotes) {
            if ($tokenStarted) {
                $paths.Add($token.ToString())
                [void]$token.Clear()
                $tokenStarted = $false
            }
            continue
        }

        [void]$token.Append($character)
        $tokenStarted = $true
    }

    if ($insideQuotes) {
        throw '路径输入中的双引号没有配对；请重新粘贴或拖入文件。'
    }
    if ($tokenStarted) { $paths.Add($token.ToString()) }

    return $paths.ToArray()
}

$inputPaths = @()
if ($null -ne $TtmlPaths) { $inputPaths = @($TtmlPaths) }
if ($inputPaths.Count -eq 0) {
    $rawPathInput = Read-Host 'TTML 文件路径（可一次拖入多个文件）'
    $inputPaths = @(Split-TtmlPathInput -InputText $rawPathInput)
}

$sourcePaths = @()
$seenPaths = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($inputPath in $inputPaths) {
    $path = ([string]$inputPath).Trim().Trim('"')
    if ([string]::IsNullOrWhiteSpace($path)) { continue }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "TTML 文件不存在: $path"
    }
    $resolvedPath = (Resolve-Path -LiteralPath $path).ProviderPath
    if ([IO.Path]::GetExtension($resolvedPath) -ine '.ttml') {
        throw "请选择 .ttml 文件: $resolvedPath"
    }
    if ($seenPaths.Add($resolvedPath)) { $sourcePaths += $resolvedPath }
}
if ($sourcePaths.Count -eq 0) { throw '没有收到 TTML 文件' }

if ($sourcePaths.Count -gt 1) {
    $singleFileOptionNames = @('AppleMusicId', 'Artist', 'Title', 'Album', 'AlternateIds', 'TargetAppleMusicId')
    $singleFileOptions = @($singleFileOptionNames | Where-Object {
        $PSBoundParameters.ContainsKey($_)
    })
    if ($singleFileOptions.Count -gt 0) {
        throw "批量上传不能共用单曲参数：$($singleFileOptions -join ', ')。请将这些参数用于单文件上传。"
    }
}

$python = Get-Command python -ErrorAction SilentlyContinue
$py = Get-Command py -ErrorAction SilentlyContinue
$validatorArgs = @($validator) + $sourcePaths
if ($python) {
    & $python.Source @validatorArgs
} elseif ($py) {
    $validatorArgs = @('-3', $validator) + $sourcePaths
    & $py.Source @validatorArgs
} else {
    throw '未找到 Python 3，无法运行 TTML 格式校验'
}
if ($LASTEXITCODE -ne 0) { throw 'TTML 格式校验未通过，整批均未上传' }

$records = @()
foreach ($sourcePath in $sourcePaths) {
    $artistOverride = if ($sourcePaths.Count -eq 1) { $Artist } else { '' }
    $titleOverride = if ($sourcePaths.Count -eq 1) { $Title } else { '' }
    $albumOverride = if ($sourcePaths.Count -eq 1) { $Album } else { '' }
    $idOverride = if ($sourcePaths.Count -eq 1) { $AppleMusicId } else { '' }
    $record = Get-TtmlUploadInfo -SourcePath $sourcePath `
        -ArtistOverride $artistOverride -TitleOverride $titleOverride -AlbumOverride $albumOverride `
        -AppleMusicIdOverride $idOverride -Interactive (-not $Yes)

    if (-not $record.AppleMusicId -and ($PSBoundParameters.ContainsKey('AlternateIds') -or
        $PSBoundParameters.ContainsKey('TargetAppleMusicId'))) {
        throw '无 Apple Music ID 时不能指定 -AlternateIds 或 -TargetAppleMusicId'
    }
    $recordAlternates = @($record.AlternateIds)
    if ($sourcePaths.Count -eq 1 -and $AlternateIds.Count -gt 0) {
        $recordAlternates += $AlternateIds
    }
    $recordAlternates = @($recordAlternates | Select-Object -Unique)
    foreach ($alt in $recordAlternates) {
        if ($alt -le 0) { throw "备用 ID 必须为正整数（文件: $sourcePath）: $alt" }
        if ($alt -eq $record.AppleMusicId) { throw "备用 ID 不能与主 ID 相同（文件: $sourcePath）: $alt" }
    }
    $record.AlternateIds = @($recordAlternates)
    $records += $record
}

$batchIds = @{}
foreach ($record in $records) {
    if (-not $record.AppleMusicId) { continue }
    foreach ($batchId in @([long]$record.AppleMusicId) + @($record.AlternateIds)) {
        $key = [string]$batchId
        if ($batchIds.ContainsKey($key)) {
            throw "本批文件重复包含 ID $key：`n  $($batchIds[$key])`n  $($record.Path)`n请每个 ID 只保留一个 TTML 文件后再上传。"
        }
        $batchIds[$key] = $record.Path
    }
}

Assert-RepositoryReady

Write-Host "`n本批准备上传 $($records.Count) 个文件："
foreach ($record in $records) {
    Write-Host "  $($record.Artist) - $($record.Title) ($($record.IdLabel))"
    if ($record.Titles.Count -gt 1) {
        Write-Host "    其他歌名：$(($record.Titles | Select-Object -Skip 1) -join '、')"
    }
    if ($record.Artists.Count -gt 1) {
        Write-Host "    其他歌手名：$(($record.Artists | Select-Object -Skip 1) -join '、')"
    }
    if ($record.Album) { Write-Host "    专辑：$($record.Album)" }
    Write-Host "    $($record.Path)"
    if ($record.AlternateIds.Count -gt 0) {
        Write-Host "    备用 ID：$($record.AlternateIds -join ', ')"
    }
}
if (-not $Yes) {
    $answer = Read-Host '确认整批提交并推送到 origin/main？输入 y 继续'
    if ($answer -notin @('y', 'Y', '是')) {
        Write-Host '已取消，仓库没有改动。'
        exit 0
    }
}

# 先同步远端，避免在旧索引上增加条目。
Invoke-Git -GitArgs @('pull', '--ff-only', 'origin', 'main')
Assert-RepositoryReady

# 保留提交前快照；若批次中某个 ID/索引操作失败，撤销这一批已写入的文件。
$baseCommit = Invoke-Git -GitArgs @('rev-parse', 'HEAD')
$staging = $false
$batchCommit = $null
$lyricSnapshot = Get-LyricSnapshot
$results = @()
$changedLyricPaths = @()
try {
    foreach ($record in $records) {
        Write-Host "`n处理：$($record.Artist) - $($record.Title) ($($record.IdLabel))"
        $upsertArgs = @{
            AppleMusicId = [long]$record.AppleMusicId
            Artist = [string]$record.Artist
            Title = [string]$record.Title
            Titles = $record.Titles
            Artists = $record.Artists
            TtmlPath = [string]$record.Path
            Interactive = -not $Yes
        }
        if ($record.Album) { $upsertArgs.Album = [string]$record.Album }
        if ($record.AlternateIds.Count -gt 0) {
            $upsertArgs.AlternateIds = @($record.AlternateIds)
        }
        if ($sourcePaths.Count -eq 1 -and $TargetAppleMusicId -gt 0) {
            $upsertArgs.TargetAppleMusicId = $TargetAppleMusicId
        }
        $result = & $upserter @upsertArgs
        $results += $result
        if ($result.Changed -and $result.Action -in @('added', 'added-version', 'updated', 'updated-and-alternate')) {
            if ($changedLyricPaths -notcontains [string]$result.Path) {
                $changedLyricPaths += [string]$result.Path
            }
        }
    }

    $changedResults = @($results | Where-Object { $_.Changed })
    if ($changedResults.Count -eq 0) {
        Write-Host "`n整批文件均已是最新，无需提交。"
        exit 0
    }

    $stagePaths = $indexNames + $changedLyricPaths
    $staging = $true
    Invoke-Git -GitArgs (@('add', '--') + $stagePaths)
    Invoke-Git -GitArgs @('diff', '--cached', '--check')

    if ($records.Count -eq 1) {
        $result = $changedResults[0]
        $label = if ($result.PrimaryId) { $result.PrimaryId } else { 'no-id' }
        $commitMessage = switch ($result.Action) {
            'added'                 { "lyrics: add $($result.Artist) - $($result.Title) ($label)" }
            'added-version'         { "lyrics: add version $($result.Artist) - $($result.Title) ($label)" }
            'upgraded'              { "lyrics: assign ID $label to $($result.Artist) - $($result.Title)" }
            'alternate'             { "lyrics: add alternate ID $($result.AddedIds -join ', ') for $($result.PrimaryId)" }
            'updated'               { "lyrics: update $($result.Artist) - $($result.Title) ($label)" }
            'updated-and-alternate' { "lyrics: update $($result.Artist) - $($result.Title) ($label)" }
            'metadata-updated'      { "lyrics: update metadata for $($result.Artist) - $($result.Title) ($label)" }
            default                 { throw "未知上传操作: $($result.Action)" }
        }
    } else {
        $commitMessage = "lyrics: batch upload $($records.Count) files"
    }

    Invoke-Git -GitArgs @('commit', '-m', $commitMessage)
    $batchCommit = Invoke-Git -GitArgs @('rev-parse', 'HEAD')
    Invoke-Git -GitArgs @('push', 'origin', 'main')
} catch {
    $failure = $_.Exception.Message
    try {
        # 只回退本批生成的提交；分支已被他人推进时拒绝覆盖。
        if ($batchCommit) {
            Invoke-Git -GitArgs @('update-ref', 'refs/heads/main', $baseCommit, $batchCommit)
        }
        Restore-LyricSnapshot $lyricSnapshot
        if ($staging) {
            Invoke-Git -GitArgs (@('restore', '--staged', '--') + $indexNames + 'am-lyrics')
        }
    } catch {
        throw "批量处理失败：$failure；自动恢复也失败：$($_.Exception.Message)"
    }
    throw "批量处理失败，本批本地改动已撤销：$failure"
}

Write-Host "`n批量上传完成：$($changedResults.Count)/$($records.Count) 个文件有索引或歌词改动。"
foreach ($result in $changedResults) {
    Write-Host "  $($result.Path) [$($result.Action)]"
}
