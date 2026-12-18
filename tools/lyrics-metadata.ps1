function Read-TtmlXml([string]$Path) {
    # 用流读取，避免把文件名中的百分号转义当作 URI 解析。
    $xml = [System.Xml.XmlDocument]::new()
    $xml.XmlResolver = $null
    $stream = [IO.File]::OpenRead($Path)
    try {
        $xml.Load($stream)
    } finally {
        $stream.Dispose()
    }
    return $xml
}

function Get-TtmlNames([xml]$Xml) {
    $ns = [System.Xml.XmlNamespaceManager]::new($Xml.NameTable)
    $ns.AddNamespace('amll', 'http://www.example.com/ns/amll')
    $titles = @()
    $artists = @()
    foreach ($meta in $Xml.SelectNodes('//amll:meta', $ns)) {
        $value = $meta.GetAttribute('value').Trim()
        if (-not $value) { continue }
        switch ($meta.GetAttribute('key')) {
            'musicName' { $titles += $value }
            'artists'   { $artists += $value }
        }
    }
    return [pscustomobject]@{ Titles = $titles; Artists = $artists }
}

function Merge-LyricNames([string[]]$Names) {
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $result = [Collections.Generic.List[string]]::new()
    foreach ($name in $Names) {
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $value = $name.Trim()
        if ($seen.Add($value)) { $result.Add($value) }
    }
    # 禁止管道展开单元素数组，确保 ConvertTo-Json 始终写入字符串数组。
    return ,$result.ToArray()
}

function Test-LyricInteger($Value) {
    return $Value -is [long] -or $Value -is [int]
}

function Assert-LyricIndex($Index) {
    if (-not (Test-LyricInteger $Index.version) -or $Index.version -ne 2 -or $Index.entries -isnot [array]) {
        throw '主索引必须包含 version: 2 和 entries 数组'
    }
    $ids = [Collections.Generic.HashSet[long]]::new()
    $paths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $Index.entries) {
        $path = $entry.path
        if ($path -isnot [string] -or $path -cnotmatch '^am-lyrics/[^\\:*?"<>|\x00-\x1f]+\.ttml\z' -or
            $path -match '//|[. ]/' -or -not $paths.Add($path)) {
            throw "不安全或重复的歌词路径: $path"
        }
        if ($entry.appleMusicIds -isnot [array]) { throw "$path 的 appleMusicIds 必须是数组" }
        $localIds = [Collections.Generic.HashSet[long]]::new()
        $entry.appleMusicIds = @(
            foreach ($id in $entry.appleMusicIds) {
                if (-not (Test-LyricInteger $id) -or $id -le 0) { throw "$path 的 ID 必须为正整数: $id" }
                if (-not $localIds.Add($id)) { continue }
                if (-not $ids.Add($id)) { throw "Apple Music ID $id 已属于其他条目: $path" }
                $id
            }
        )
        foreach ($field in 'titles', 'artists') {
            if ($entry.$field -isnot [array]) { throw "$path 的 $field 必须是数组" }
            foreach ($name in $entry.$field) {
                if ($name -isnot [string]) { throw "$path 的 $field 只能包含字符串" }
            }
            $entry.$field = Merge-LyricNames $entry.$field
            if (-not $entry.$field.Count) { throw "$path 的 $field 不能为空" }
        }
        if ($entry.displayName -isnot [string] -or [string]::IsNullOrWhiteSpace($entry.displayName) -or
            $entry.source -isnot [string] -or $entry.enabled -isnot [bool] -or
            -not (Test-LyricInteger $entry.sizeBytes) -or $entry.sizeBytes -lt 1 -or $entry.sizeBytes -gt 524288 -or
            $entry.sha256 -isnot [string] -or $entry.sha256 -cnotmatch '^[0-9a-f]{64}\z') {
            throw "索引元数据、大小或 SHA-256 无效: $path"
        }
        if ($entry.PSObject.Properties['album']) {
            if ($entry.album -isnot [string]) { throw "$path 的 album 必须是字符串" }
            if ([string]::IsNullOrWhiteSpace($entry.album)) { $entry.PSObject.Properties.Remove('album') }
        }
    }
}

function Read-LyricIndex {
    $path = Join-Path $PSScriptRoot '../index-v2.json'
    $options = @{}
    if ($PSVersionTable.PSVersion -ge [version]'7.5') { $options.DateKind = 'String' }
    $index = [IO.File]::ReadAllText($path) | ConvertFrom-Json @options
    Assert-LyricIndex $index
    return $index
}

function ConvertTo-LegacyIndex($Index) {
    $entries = @(
        foreach ($entry in $Index.entries) {
            $ids = $entry.appleMusicIds
            if ($ids.Count -eq 0) { continue }
            $legacy = [ordered]@{
                appleMusicId = $ids[0]
                artist = $entry.artists[0]
                title = $entry.titles[0]
                titles = $entry.titles
                artists = $entry.artists
                displayName = $entry.displayName
                path = $entry.path
                source = $entry.source
                enabled = $entry.enabled
                sizeBytes = $entry.sizeBytes
                sha256 = $entry.sha256
            }
            if ($entry.album) { $legacy.album = $entry.album }
            if ($ids.Count -gt 1) { $legacy.alternateIds = @($ids[1..($ids.Count - 1)]) }
            $legacy
        }
    )
    return [ordered]@{ version = 1; layout = 'artist-title-id'; entries = $entries }
}

function Write-LyricIndex($Index) {
    Assert-LyricIndex $Index
    $main = ConvertTo-Json -InputObject $Index -Depth 6
    $legacy = ConvertTo-Json -InputObject (ConvertTo-LegacyIndex $Index) -Depth 6
    $encoding = [Text.UTF8Encoding]::new($false)
    [IO.File]::WriteAllText((Join-Path $PSScriptRoot '../index-v2.json'), $main.Replace("`r`n", "`n"), $encoding)
    [IO.File]::WriteAllText((Join-Path $PSScriptRoot '../index.json'), $legacy.Replace("`r`n", "`n"), $encoding)
}
