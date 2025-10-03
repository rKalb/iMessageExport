# iMessage Extractor for macOS

A clean and court-ready tool for exporting iMessage and SMS conversations from your Mac’s `chat.db`.

It generates readable, time-grouped message logs in:
- 📄 `.tsv` (tab-separated values)
- 📝 `.md` (Markdown)
- 🧾 `.pdf` (with headers and page numbers)

---

## Features ✅

- **Super clean output** — no NSAttributed gibberish or metadata strings
- **Court-friendly formatting** — designed for legal or official use
- **Tapback and Calendar messages** — shown as labeled text
- **Grouped Markdown/PDF** — messages organized by date
- **PDF** — header and footer with page numbers

---

## Requirements 🔧

- macOS (tested on Ventura & Sonoma)
- Pre-installed tools:
  - `sqlite3`
  - `python3` (used for PDF and Markdown export)

> ⚠️ **Grant Full Disk Access to Terminal**  
> *(System Settings → Privacy & Security → Full Disk Access)*

---

## Installation 📥

```bash
git clone https://github.com/<your-username>/imessage-extract.git
cd imessage-extract
chmod +x imessage_extract.sh
```

---

## Usage 🚀

You must specify one of the following:

- `--search` (e.g. phone number, partial number, or email)
- `--chat-exact` (e.g. exact number or handle like `+15551234567`)

### Basic TSV export (always generated):

```bash
./imessage_extract.sh --chat-exact "+13207617146"
```

### Markdown output:

```bash
./imessage_extract.sh --search "1320761" --markdown
```

### Markdown + PDF output:

```bash
./imessage_extract.sh --chat-exact "+13207617146" --markdown --pdf
```

### Example output:

```
Wrote TSV to 13207617146_20251003_1432.tsv
Wrote Markdown to 13207617146_20251003_1432.md
Wrote PDF to 13207617146_20251003_1432.pdf
```

---

## Output Formats 📂

### TSV (.tsv)

Tab-separated values with 4 columns:

| TIMESTAMP           | DIRECTION | PEER          | TEXT                              |
|---------------------|-----------|---------------|-----------------------------------|
| 2022-02-03 09:32:44 | Me        |               | Ryan Kalb                         |
| 2022-02-03 09:35:56 | +1320...  |               | [Tapback] Liked “Ryan Kalb”       |

---

### Markdown (.md)

Messages grouped by date:

```markdown
## 2022-02-03

- **09:32:44 — Me:** Ryan Kalb  
- **09:35:56 — +13207617146:** [Tapback] Liked “Ryan Kalb”  
- **16:21:11 — +13207617146:** Hey Ryan. Are you free right now?  
```

---

### PDF (.pdf)

- 📌 Header: `iMessage Export – <search_term>`
- 📄 Footer: `Page 1`, `Page 2`, etc.
- 📅 Grouped just like Markdown

---

## Advanced Usage 🧠

### Search by partial number or email:

```bash
./imessage_extract.sh --search "6076171"
./imessage_extract.sh --search "someone@gmail.com"
```

### Find chat identifiers manually:

```bash
sqlite3 ~/Library/Messages/chat.db "SELECT ROWID, chat_identifier FROM chat LIMIT 20;"
```

---

## Privacy & Data Use 🔒

This script reads your local iMessage database at:

```
~/Library/Messages/chat.db
```

- Makes a `.backup` using SQLite
- Read-only usage
- ✅ Recommended: Close the Messages app before large exports

---

## License ⚖️

MIT License — free to use, modify, and redistribute. No warranties.

---

## Author 👋

Built with care by **Ryan Kalb** and friends.  
Pull requests and improvements welcome!