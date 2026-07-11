# snapname

**Rename screenshots by what's actually in them.**

`Screenshot 2026-07-11 at 3.42.11 PM.png` → `台灣電力公司-電費繳費通知.png`

snapname reads the text inside your screenshots using macOS's built-in Vision OCR (no cloud, no API key, fully offline) and renames the files to something you can actually search for.

```
$ snapname --dry-run ~/Desktop
→ Screenshot 2026-07-11 at 3.42.11 PM.png  ⇒  台灣電力公司-電費繳費通知.png  (dry run)
→ Screenshot 2026-07-11 at 3.45.02 PM.png  ⇒  Quarterly-Revenue-Report.png  (dry run)
```

## Features

- 🔍 **On-device OCR** — uses Apple's Vision framework; nothing leaves your Mac
- 🎮 **Game detection** — keyword rules turn game screenshots into `明日方舟_<scene>.png`; fully user-configurable
- 🖥️ **App context** (watch mode) — non-game screenshots get the frontmost app as prefix, e.g. `Safari_<page-title>.png`, so you know what you were doing
- 🌏 **Multilingual** — Chinese (Traditional/Simplified), Japanese, English out of the box; add more with `--lang`
- 🧠 **Title detection** — picks the largest, most heading-like text, not just the first line
- 👀 **Watch mode** — `snapname --watch ~/Desktop` renames every new screenshot automatically
- 📅 **Date prefix** — `--date` prepends the file's creation date (`2026-07-11_...`)
- 🛟 **Safe** — `--dry-run` previews everything; name collisions get `-2`, `-3` suffixes; nothing is ever overwritten

## Install

Requires macOS 13+ and Xcode Command Line Tools.

```sh
git clone https://github.com/wei3360/snapname.git
cd snapname
swift build -c release
sudo cp .build/release/snapname /usr/local/bin/
```

## Usage

```
snapname [options] <file-or-folder> ...
snapname --watch <folder>

  -n, --dry-run        Preview new names without renaming
  -d, --date           Prefix names with the file's creation date (yyyy-MM-dd)
  -w, --watch          Watch a folder and rename new screenshots automatically
  -m, --max-length N   Maximum name length (default: 40)
  -l, --lang codes     OCR languages, comma separated (default: zh-Hant,zh-Hans,ja,en-US)
```

### Examples

```sh
# Preview what would happen to everything on your Desktop
snapname --dry-run ~/Desktop

# Rename one file
snapname ~/Desktop/Screenshot.png

# Rename all screenshots in a folder, prefixed with their date
snapname --date ~/Desktop

# Set it and forget it: auto-rename every new screenshot
snapname --watch ~/Desktop
```

Tip: to run watch mode at login, add it as a Login Item or a `launchd` agent.

## Game rules

Create `~/.config/snapname/games.txt`, one game per line:

```
# name=keyword1,keyword2,...
明日方舟=博士,源石,理智,羅德島,幹員
Stardew Valley=Pelican Town,Junimo,Stardrop
```

If any keyword appears in a screenshot's OCR text, the file is named
`<game>_<scene text>.png`. Game match takes priority over the frontmost-app prefix.

## Naming priority

1. **Game keyword match** → `明日方舟_費爾南-怎麼還沒有到運輸口.png`
2. **Frontmost app** (watch mode only) → `Brave-Browser_User-Signups.png`
3. **OCR title only** (manual runs) → `User-Signups.png`

## How it works

1. The image is decoded and passed to `VNRecognizeTextRequest` (accurate mode, language correction on).
2. Recognized lines are ranked by text height — the tallest lines are usually the title or heading.
3. The top lines are re-ordered top-to-bottom, joined, sanitized into a filesystem-safe name, and truncated.
4. The file is renamed in place; collisions get a numeric suffix.

Screenshots with no readable text are skipped, never renamed blindly.

---

## 中文說明

snapname 用 macOS 內建的 Vision OCR 讀取截圖裡的文字,把 `Screenshot 2026-07-11 at 3.42.11 PM.png` 這種檔名自動改成有意義的名字,例如 `台電電費繳費通知.png`。完全離線、不需要 API key。

常用指令:

```sh
snapname --dry-run ~/Desktop   # 先預覽,不會真的改名
snapname --date ~/Desktop      # 整個資料夾改名,加上日期前綴
snapname --watch ~/Desktop     # 監控模式:新截圖自動改名
```

## License

[MIT](LICENSE)
