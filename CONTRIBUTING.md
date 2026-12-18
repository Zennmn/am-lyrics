# Contributing lyrics

Thank you for helping grow the collection. This repository is consumed by the
AM++ module, which fetches `index-v2.json` on the `main` branch (matching by
Apple Music IDs first, then falling back to title + artist) and downloads TTML
files from `am-lyrics/`. A derived `index.json` is also generated automatically
for older AM++ versions.

## How to submit lyrics

1. Open the **Lyrics submission** issue form.
2. Provide the artist, title, TTML content, and (if available on Apple Music)
   the numeric Apple Music ID(s). Leave the ID blank for tracks not on Apple
   Music.
3. Confirm the rights declaration checkboxes.
4. A maintainer reviews the submission and uploads it after approval.

You do not need write access to submit. Please do not open pull requests with
manual edits to `index-v2.json` or `index.json` unless asked.

## TTML requirements

- Apple Music Word-TTML: contains `<tt>`, `<body>`, and word-level `<span>`
  timing; `itunes:timing="Word"` is preferred.
- Within AM++ limits: UTF-8 under 512 KiB, fewer than 4096 `<p>` and 65536
  `<span>` elements.
- Lyric files live under `am-lyrics/`: `<artist> - <title> - <appleMusicId>.ttml`
  when an Apple Music ID is present, or `<artist> - <title>.ttml` (with a
  numbered suffix on collisions) when no Apple Music ID exists.
- Each Apple Music ID must be unique across `index-v2.json`.
- The same recording can have different Apple Music IDs across regions/storefronts.
  If you know additional IDs for the song, list them in the submission; the
  maintainer records all of them in `appleMusicIds` on the entry (and
  automatically mirrors entries with IDs into legacy `index.json`).

## Review expectations

- Content and word timing are checked by a human; CI cannot verify how the
  native Apple Music parser renders the file.
- Merged entries are publicly visible and can be viewed, forked, and copied.
- Lyric and translation rights belong to the original right holders. If you
  did not create the lyric and lack permission to redistribute it, do not
  submit it.
