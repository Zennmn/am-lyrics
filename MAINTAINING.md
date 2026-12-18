# 维护者指南（审核后上传歌词）

本仓库通过 Issue 接收歌词投稿。投稿者在 Issue 中填写 Apple Music ID（可选）、歌手、歌名、TTML 和版权声明，由维护者审核通过后上传。本文档说明审核要点和上传流程。

## 一、审核要点

收到歌词投稿 Issue 后，逐项检查：

1. **Apple Music ID** 可留空。有 ID 时核对正整数及其在 `index-v2.json` 中的归属，同一 ID 只能属于一条记录。其他地区 ID 仅在同专辑、同时间轴时合并。
2. **歌手 / 歌名**：填写是否清晰，与投稿文件内容一致。
3. **TTML 内容**：
   - 是 Apple Music Word-TTML，包含 `<tt>`、`<body>`、逐词 `<span>` 时间轴。
   - 不超过 512 KiB，`<p>` 不超过 4096、`<span>` 不超过 65536。
   - 抽查时间轴起点是否对齐，歌词文本无明显乱码或错行。
4. **版权声明**：两个复选框必须勾选。对明显未经授权、整段照搬他人的歌词应拒绝合并。
5. **附件/粘贴内容**：如果 TTML 是附件，下载后解压或读取；如果是粘贴文本，保存为 `.ttml` 文件（UTF-8，LF 行尾）。

审核通过后在 Issue 回复"已通过，正在上传"；不通过则回复原因（ID 重复、TTML 无效、缺少版权声明等），可关闭 Issue。

## 二、自己快速上传（推荐）

把多个 TTML 文件一起拖到仓库根目录的 `upload-lyrics.cmd` 上，即可批量上传；单文件拖拽仍可照常使用。也可以只上传一个文件，在仓库根目录运行：

```powershell
.\upload-lyrics.cmd "C:\歌词\歌手 - 歌名 - 123456789.ttml"
```

脚本会从规范文件名或 TTML 内的 AMLL 元数据自动识别歌手、歌名和 Apple Music ID，缺少时再询问；冲突时提示并默认使用文件名。批量上传会先逐首完成整批 TTML 校验和变更汇总；任一文件未通过校验，整批停止且不会改动仓库。全部通过后只需确认一次，随后统一更新歌词与索引，有实际改动时只创建一个提交并推送。要求 PowerShell 7、Python 3、Git 和推送权限。上传前请保持两个索引、`am-lyrics/` 和暂存区干净。批次失败时脚本会尝试恢复同步远端后的本地快照。推送时连接中断，请先核实远端状态。

无 ID 文件可直接命名为 `歌手 - 歌名.ttml`。未从文件名或 TTML 读到 ID 时，交互提示可直接回车，`-Yes` 自动按无 ID 处理。无 ID 歌曲可与有 ID 歌曲混合上传，不能指定 `-AlternateIds` 或 `-TargetAppleMusicId`。

同一 Apple Music ID 不能重复出现在本批多个文件的主 ID 或备用 ID 中；遇到重复时，脚本会提示并停止。

批量和单文件上传都沿用同一套规则。上传前，汇总会列出本次投稿的其他歌名和歌手名，请一并核对。

- 遇到新 ID，投稿和索引条目至少要有一个共同歌名、一个共同歌手名，才会继续比对专辑和时间轴。只有两者都能确认相同，才会将 ID 追加到 `appleMusicIds`，否则单独收录。旧条目缺少 `album` 时会回读 TTML。仍有多个候选时，可用 `-TargetAppleMusicId` 指定其中一个主 ID。
- 命中已有主 ID 或备用 ID 时，歌词文件有变化就覆盖并重算大小和哈希。修改时间轴不会拆分已有备用 ID。同一条目的 ID 共用一份歌词。
- 无 ID 上传沿用相同的名称、专辑和时间轴条件。命中无 ID 条目时可更新正文，命中有 ID 条目时仅合并元数据。专辑或时间轴不同或缺失时另存，重名时依次添加 ` (2)`、` (3)`。日后补 ID 时用 `upsert-lyrics.ps1` 指定 `-AppleMusicId`，匹配后保留原路径和正文，自动进入 v1。
- 多条候选中只有一条 SHA-256 相同时自动选中，否则交互按序号选择路径，非交互模式下未指定目标会报错。
- 合并都会保留原有首选歌手、歌名、`displayName` 和文件名，把新名称追加到 `titles`、`artists`。即使歌词文件没有变化，也会保存新增的名称。

只想更新工作区、不自动提交推送时，继续使用底层脚本：

```powershell
# 在本仓库根目录执行
.\tools\upsert-lyrics.ps1 -Artist "歌手名" -Title "歌名" -Album "专辑名" -TtmlPath "C:\歌词\歌手名 - 歌名.ttml"
.\tools\add-lyrics.ps1 -AppleMusicId 123456789 -Artist "歌手名" -Title "歌名" -Album "专辑名" -TtmlPath "C:\path\to\投稿的.ttml" -AlternateIds 987654321,555555555
```

脚本会自动：校验 TTML 和 ID 重复（含备用 ID）、按 `歌手 - 歌名 - AppleMusicID.ttml` 或 `歌手 - 歌名.ttml` 命名、复制文件、计算 `sizeBytes`/`sha256` 并追加到 `index-v2.json`，同步生成只读的 `index.json`。`-Album` 可选；使用 `upload-lyrics.ps1` 时，专辑会从 TTML 的 AMLL 元数据读取，也可通过 `-Album` 覆盖。可选 `-AlternateIds` 收录其他地区 ID，逗号分隔。

`add-lyrics.ps1` 只新增条目。需要自动匹配已有条目时，使用 `upsert-lyrics.ps1`。两者都只修改工作区，都会读取 TTML 中全部 `amll:meta` 的 `musicName` 和 `artists`，也可以用 `-Titles @("其他歌名", "译名") -Artists @("其他歌手名")` 补充名称。

## 三、手动维护主索引

`index-v2.json` 是唯一主索引，顶层为 `version: 2` 和平级数组 `entries`。`index.json` 是脚本单向派生的 v1 兼容视图，仅收录有 ID 的歌曲，供旧版 AM++ 使用。请勿手改 v1。

1. 按有无 ID 选择文件名，避免覆盖已有文件。

```text
am-lyrics/歌手 - 歌名 - AppleMusicID.ttml
am-lyrics/歌手 - 歌名.ttml
```

2. 在 `index-v2.json` 的 `entries` 末尾追加一条：

```json
{
  "appleMusicIds": [123456789, 987654321],
  "titles": ["歌名", "其他歌名"],
  "artists": ["歌手名"],
  "album": "专辑名",
  "displayName": "歌名 - 歌手名",
  "path": "am-lyrics/歌手名 - 歌名 - 123456789.ttml",
  "source": "manual",
  "enabled": true,
  "sizeBytes": 12345,
  "sha256": "（该文件 UTF-8 内容的 SHA-256 小写十六进制）"
}
```

| 条目字段 | 类型 | 维护规则 |
| --- | --- | --- |
| `appleMusicIds` | 正整数数组 | 首项为主 ID，其余为备用 ID，保序去重，跨条目唯一。无 ID 时用 `[]` |
| `titles` | 非空字符串数组 | 首项对应 v1 的 `title`，收录所有平级歌名，包括各地区投稿和 TTML 的 `musicName` |
| `artists` | 非空字符串数组 | 首项对应 v1 的 `artist`，收录所有平级歌手名，包括各地区投稿和 TTML 的 `artists` |

每个名称去掉首尾空白，跳过空串，按首次出现的顺序去重。只有一个名称也要写成数组，例如 `["歌手名"]`。保留以前投稿带来的名称，即使当前 TTML 中没有这些名称。

可选字段 `album` 仅在非空时写入。v1 的 `alternateIds` 仅在有备用 ID 时生成，始终为数组。

3. 计算实际大小和哈希：

```powershell
$bytes = [System.IO.File]::ReadAllBytes("am-lyrics\歌手名 - 歌名 - 123456789.ttml")
$sha = [System.BitConverter]::ToString([System.Security.Cryptography.SHA256]::HashData([byte[]]$bytes)).Replace('-','').ToLowerInvariant()
"sizeBytes=$($bytes.Length) sha256=$sha"
```

4. 手动编辑主索引后（包括下架和删除），在仓库根目录重新派生兼容视图。

```powershell
. ./tools/lyrics-metadata.ps1
Write-LyricIndex (Read-LyricIndex)
```

## 四、上传前校验（每次必做）

```powershell
# 1. 确认所有条目与文件一致（无失配、无孤儿文件）
. ./tools/lyrics-metadata.ps1
$index = Read-LyricIndex
$errors = @()
foreach ($entry in @($index.entries)) {
    $file = Join-Path (Get-Location) ([string]$entry.path)
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { $errors += "缺失:$($entry.path)"; continue }
    $bytes = [System.IO.File]::ReadAllBytes($file)
    $sha = [System.BitConverter]::ToString([System.Security.Cryptography.SHA256]::HashData([byte[]]$bytes)).Replace('-','').ToLowerInvariant()
    if ($bytes.Length -ne [int64]$entry.sizeBytes -or $sha -ne [string]$entry.sha256) { $errors += "失配:$($entry.path)" }
}
foreach ($file in Get-ChildItem -LiteralPath am-lyrics -File -Recurse -Filter *.ttml) {
    $path = [IO.Path]::GetRelativePath($PWD.Path, $file.FullName).Replace('\', '/')
    if ($index.entries.path -notcontains $path) { $errors += "未收录 $path" }
}
if ($errors.Count) { throw ($errors -join [Environment]::NewLine) }
"文件全部一致，共 $($index.entries.Count) 条"

# 2. Read-LyricIndex 已检查全局 ID、路径唯一性和名称数组。核对 v1 派生结果。
$expected = ConvertTo-Json -InputObject (ConvertTo-LegacyIndex $index) -Depth 6
if ($expected.ReplaceLineEndings() -cne (Get-Content index.json -Raw).ReplaceLineEndings()) {
    throw '请按第三节重新派生 index.json'
}

# 3. 查看本次改动
git diff
```

## 五、提交并推送

```powershell
git add am-lyrics/ index-v2.json index.json
git diff --cached --check
git commit -m "lyrics: add 歌手 - 歌名 (AppleMusicID)"
git push origin main
```

有 ID 歌曲提交后 `index.json` 变化会立刻被 AM++ 读取到；投稿者在 AM++ 设置页重新导入该 ID 即可生效。

## 六、关闭 Issue

无 ID 歌曲请说明仅在 v2 收录。有 ID 歌曲推送成功后，在对应 Issue 回复并关闭：

> 已审核通过并上传。请在 AM++ 设置页重新导入该 Apple Music ID；如果导入时提示"GitHub 未找到可用 TTML"，通常是网络无法访问 raw.githubusercontent.com，可稍后重试。

## 七、下架与删除

- **临时下架**：把该条目 `enabled` 改为 `false`，提交推送；文件保留。
- **彻底删除**：删除对应 TTML 文件和 `index-v2.json` 条目，提交推送。
- 如果收到版权下架请求：优先彻底删除，并在 README 版权段落说明。

## 八、注意事项

- **不要用网页编辑器整行替换 TTML**：GitHub 网页编辑会把文件重写为 LF，导致该条目的 `sizeBytes`/`sha256` 与文件失配；如需修正请重新计算后更新 `index-v2.json`（见第四节）。
- 每次合并前运行第四节校验，确保 `index-v2.json` 与实际文件一致。
- 多个投稿可合并成一次提交，但务必逐条校验。
- 保持 `index.json` 的 `version` 和 `layout` 字段不变。
