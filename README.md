# am-lyrics

为 [AM++](https://github.com/Zennmn/AM-plus-plus) 准备的 Apple Music TTML 歌词收藏仓库，支持 Apple Music ID 精确匹配与歌名/歌手名回退匹配。新版 AM++ 通过 `main` 分支上的 `index-v2.json` 消费本仓库，旧版兼容使用自动派生的 `index.json`。

其他播放器或工具可参考[第三方接入文档](接入文档.md)。

## 目录结构

- `index-v2.json` — 仓库唯一主索引：每首歌一条，包含 `appleMusicIds`（正整数数组，无 Apple Music ID 时为 `[]`）、`titles`、`artists`、（可选）`album`、`path`、`sizeBytes` 和 `sha256`。同一录音在不同地区 ID 不同时全部收录在同一条目的 `appleMusicIds` 中；同歌手、同歌名但专辑不同或时间轴不同的版本各自建立独立条目。
- `index.json` — 由脚本从 `index-v2.json` 自动派生的只读兼容索引（仅含已有 Apple Music ID 的条目），供旧版 AM++ 使用。
- `am-lyrics/` — TTML 文件，有 ID 时命名为 `歌手 - 歌名 - AppleMusicID.ttml`，无 ID 时命名为 `歌手 - 歌名.ttml`（重名不同版本自动追加序号后缀）。
- `ttml格式.md` — Apple Music TTML 格式参考，供投稿者参考。
- `tools/validate_ttml.py` — TTML 格式校验脚本，检查格式错误和零时长歌词单元，默认扫描 `am-lyrics/` 下的 TTML 文件。

## AM++ 如何使用本仓库

新版 AM++ 读取 `https://raw.githubusercontent.com/Zennmn/am-lyrics/main/index-v2.json`，优先按 `appleMusicIds` 精确匹配，未命中时再按 `titles` 和 `artists` 回退匹配，并下载索引 `path` 指向的 TTML。旧版 AM++ 继续读取 `index.json`，仅消费已有 Apple Music ID 的条目。
