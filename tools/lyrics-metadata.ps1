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
