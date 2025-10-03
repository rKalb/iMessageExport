#!/usr/bin/env bash
# iMessage/SMS extractor — court/child-readable output
# - Always writes CLEAN TSV (decoded attributedBody + junk stripped)
# - Optional Markdown with --markdown / -m
# - Optional PDF with --pdf (no external deps)
# Requirements: sqlite3, python3
set -euo pipefail

CHAT_EXACT=""
SEARCH_TERM=""
OUT_BASE="thread"

WRITE_MD=0
WRITE_PDF=0
DEBUG=0

while (( "$#" )); do
  case "$1" in
    --chat-exact) CHAT_EXACT="${2-}"; shift 2 ;;
    --search)     SEARCH_TERM="${2-}"; shift 2 ;;
    --out-base)   OUT_BASE="${2-}"; shift 2 ;;
    --markdown|-m) WRITE_MD=1; shift ;;
    --pdf)        WRITE_PDF=1; shift ;;
    --debug)      DEBUG=1; shift ;;
    -h|--help)
      cat <<USAGE
Usage:
  $0 --chat-exact "<chat_identifier>" [--out-base NAME] [--markdown] [--pdf] [--debug]
  $0 --search "<handle term>"        [--out-base NAME] [--markdown] [--pdf] [--debug]

Outputs:
  NAME.tsv    (always, cleaned)
  NAME.md     (if --markdown)
  NAME.pdf    (if --pdf; implies --markdown)

Notes:
- TSV is fully cleaned (no @+, no iI*, no bplist blobs). Simple, readable text.
- Markdown groups by day and adds short labels like [Tapback], [Calendar Info].
- PDF is generated without extra tools; layout is simple and court-friendly.
USAGE
      exit 0 ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

# PDF implies markdown (keep one copy, here is fine)
if [[ "$WRITE_PDF" -eq 1 ]]; then
  WRITE_MD=1
fi

# Require at least one selector
if [[ -z "$CHAT_EXACT" && -z "$SEARCH_TERM" ]]; then
  echo 'Provide either --chat-exact "<chat_identifier>" or --search "<handle term>".' >&2
  exit 2
fi

# --- Auto-set output base from search/chat if not explicitly set ---
if [[ -z "${OUT_BASE:-}" || "$OUT_BASE" == "thread" ]]; then
  if [[ -n "$SEARCH_TERM" ]]; then
    RAW_NAME="$SEARCH_TERM"
  elif [[ -n "$CHAT_EXACT" ]]; then
    RAW_NAME="$CHAT_EXACT"
  else
    RAW_NAME="chat"
  fi

  # Strip non-alphanumerics for a clean filename
  CLEAN_NAME=$(printf "%s" "$RAW_NAME" | tr -cd '[:alnum:]')
  [ -z "$CLEAN_NAME" ] && CLEAN_NAME="chat"

  # Use YYYYMMDD_HHMM, as you requested (e.g., 5305758759_20251003_1432)
  TIMESTAMP=$(date +"%Y%m%d_%H%M")
  OUT_BASE="${CLEAN_NAME}_${TIMESTAMP}"
fi


SRC_DB="$HOME/Library/Messages/chat.db"
[[ -r "$SRC_DB" ]] || { echo "Cannot read $SRC_DB. Grant Full Disk Access to Terminal."; exit 3; }

# Consistent backup (handles WAL/locks)
TMP_DB="/tmp/chat.$RANDOM.$RANDOM.backup.db"
sqlite3 "$SRC_DB" ".backup '$TMP_DB'"
trap 'rm -f "$TMP_DB" "$TMP_ROWS"' EXIT

# Build selection
sqlite3 "$TMP_DB" <<'SQL'
DROP TABLE IF EXISTS __tmp_chats;
DROP TABLE IF EXISTS __tmp_handles;
CREATE TABLE __tmp_chats(chat_id INTEGER PRIMARY KEY);
CREATE TABLE __tmp_handles(rowid INTEGER PRIMARY KEY);
SQL

if [[ -n "$CHAT_EXACT" ]]; then
  Q_CHAT=$(printf "%s" "$CHAT_EXACT" | sed "s/'/''/g")
  sqlite3 "$TMP_DB" "INSERT OR IGNORE INTO __tmp_chats
    SELECT ROWID FROM chat WHERE chat_identifier = '$Q_CHAT' LIMIT 1;"
else
  SEARCH_NORM="$(printf "%s" "$SEARCH_TERM" | tr -cd '[:alnum:]+@._')"
  [[ -n "$SEARCH_NORM" ]] || { echo "Search term normalized to empty."; exit 4; }
  PATS=("$SEARCH_NORM" "$(printf "%s" "$SEARCH_NORM" | sed 's/^+//')")
  DIGITS="$(printf "%s" "$SEARCH_NORM" | sed 's/[^0-9]//g')"
  if [[ -n "$DIGITS" ]]; then
    LAST7="$(printf "%s" "$DIGITS" | sed -E 's/.*([0-9]{7})$/\1/')"
    [[ -n "$LAST7" ]] && PATS+=("%$LAST7%")
  fi
  WHERE=$(printf "h.id LIKE '%s' OR " "${PATS[@]}"); WHERE="${WHERE% OR }"
  sqlite3 "$TMP_DB" "INSERT INTO __tmp_handles SELECT h.ROWID FROM handle h WHERE $WHERE;"
  sqlite3 "$TMP_DB" "INSERT OR IGNORE INTO __tmp_chats
                     SELECT DISTINCT chj.chat_id FROM chat_handle_join chj
                     WHERE chj.handle_id IN (SELECT rowid FROM __tmp_handles);"
  sqlite3 "$TMP_DB" "INSERT OR IGNORE INTO __tmp_chats
                     SELECT DISTINCT cmj.chat_id FROM chat_message_join cmj
                     JOIN message m ON m.ROWID=cmj.message_id
                     WHERE m.handle_id IN (SELECT rowid FROM __tmp_handles);"
fi

CHAT_COUNT="$(sqlite3 "$TMP_DB" 'SELECT COUNT(*) FROM __tmp_chats;')"
[[ "$CHAT_COUNT" -gt 0 ]] || { echo "No chats matched."; exit 5; }

# Dump rows (SQL converts Apple epoch to local time)
TMP_ROWS="/tmp/imsg_rows.$$.tsv"
sqlite3 "$TMP_DB" -separator $'\t' "
WITH sel AS (SELECT chat_id FROM __tmp_chats)
SELECT
  strftime(
    '%Y-%m-%d %H:%M:%S',
    CASE
      WHEN m.date > 1000000000000 THEN (m.date/1000000000.0) + 978307200
      WHEN m.date > 1000000000     THEN (m.date/1000000.0)   + 978307200
      WHEN m.date > 1000000        THEN (m.date/1000.0)      + 978307200
      ELSE m.date + 978307200
    END, 'unixepoch','localtime'
  ) AS ts,
  CASE m.is_from_me WHEN 1 THEN 'ME' ELSE 'THEM' END AS direction,
  IFNULL(h.id,'') AS peer,
  REPLACE(REPLACE(REPLACE(IFNULL(m.text,''), char(13),' '), char(10),' '), char(9),' ') AS text_body,
  IFNULL(HEX(m.attributedBody),'') AS ab_hex
FROM chat_message_join j
JOIN message m ON m.ROWID = j.message_id
LEFT JOIN handle h ON h.ROWID = m.handle_id
WHERE j.chat_id IN (SELECT chat_id FROM sel)
ORDER BY m.date ASC, m.ROWID ASC;
" > "$TMP_ROWS"

# Decode + CLEAN -> TSV (always), Markdown (optional), PDF (optional)
python3 - "$TMP_ROWS" "$OUT_BASE" "$WRITE_MD" "$WRITE_PDF" <<'PY'
import sys, csv, binascii, plistlib, re, math
from collections import defaultdict
from plistlib import UID

inp, out_base, write_md, write_pdf = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])

# ---------- Robust decode of attributedBody ----------
def _resolve_uid(obj, objects):
    if isinstance(obj, UID):
        i = obj.data
        return objects[i] if 0 <= i < len(objects) else obj
    return obj

def _deep(o, objects):
    if isinstance(o, UID):
        return _deep(_resolve_uid(o, objects), objects)
    if isinstance(o, dict):
        return {k: _deep(v, objects) for k, v in o.items()}
    if isinstance(o, list):
        return [_deep(v, objects) for v in o]
    return o

def _extract_string(o):
    if isinstance(o, str):
        return o
    if isinstance(o, dict):
        for k in ("NS.string","_NS.string","NSString","_NSString"):
            v = o.get(k)
            if isinstance(v, str): return v
            if isinstance(v, (dict, list)):
                s = _extract_string(v)
                if s: return s
        keys = o.get("NS.keys") or o.get("NSKeys")
        vals = o.get("NS.objects") or o.get("NSObjects")
        if isinstance(keys, list) and isinstance(vals, list):
            for k, v in zip(keys, vals):
                if isinstance(k, str) and k in ("NS.string","_NS.string","NSString"):
                    s = _extract_string(v)
                    if s: return s
        for v in o.values():
            s = _extract_string(v)
            if s: return s
    if isinstance(o, list):
        for v in o:
            s = _extract_string(v)
            if s: return s
    if isinstance(o, (bytes, bytearray)):
        try:
            return o.decode("utf-8","ignore")
        except Exception:
            return ""
    return ""

def decode_ab(hex_in: str) -> str:
    if not hex_in: return ""
    try:
        raw = binascii.unhexlify(hex_in)
    except Exception:
        return ""
    try:
        p = plistlib.loads(raw)
        objects = p.get("$objects"); top = p.get("$top")
        if isinstance(objects, list) and isinstance(top, dict):
            root = top.get("root") or top.get("NS.root")
            root = _deep(root, objects)
            s = _extract_string(root)
            if s: return s
        s = _extract_string(p)
        if s: return s
    except Exception:
        pass
    try:
        return raw.decode("utf-8","ignore")
    except Exception:
        return ""

# ---------- Court/child-friendly cleaner ----------
# Strip ALL control chars, including the previous exceptions, so no weird prefix/suffix remains.
CTRL_RE = re.compile(r'[\x00-\x1F\x7F]')

# Remove NS*/NSMutable* noise, even when concatenated
NOISE_CAMEL = r'(?:NS[A-Za-z]+|NSMutable[A-Za-z]+)'
NOISE_KNOWN = r'(?:NSDictionary|NSNumber|NSValue|NSKeys?|NSObjects?|__kIMMessagePartAttributeName|streamtyped)'
NOISE_RE = re.compile(f'(?:{NOISE_CAMEL}|{NOISE_KNOWN})')

# Calendar signatures
CALENDAR_SIG = re.compile(r'__kIMCalendarEventAttributeName|bplist00', re.IGNORECASE)

# Tapback handling (+count removal too)
TAPBACK_VERBS = r'(Liked|Loved|Disliked|Emphasized|Questioned|Laughed at|Hearted)'
TAPBACK_PREFIX = re.compile(r'\+\d+\s*(?=(?:' + TAPBACK_VERBS + r')\b)')

# Leading garbage like @+, @+" , @+! , @+3 , etc.
LEAD_GARBAGE_RE = re.compile(r'^\s*@\+[^A-Za-z0-9“"()]*')
# Also strip a bare @+token prefix (like "@+Z", "@+c", "@+3")
LEAD_AT_PLUS_TOKEN = re.compile(r'^\s*@\+[A-Za-z0-9]?\s*')

# Trailing garbage like iI* / iI0* / iI(#)* etc., and stray asterisks
TRAIL_IICODE_RE = re.compile(r'\s*iI[0-9()#-]*\*?\s*$')
TRAIL_STARS_RE  = re.compile(r'\s*\*+\s*$')

# Normalize paired quotes spacing
def tighten_quotes(s: str) -> str:
    s = re.sub(r'\s+([“”"’\'])', r'\1', s)
    s = re.sub(r'([“”"’\'])\s+', r'\1', s)
    return s

def clean_text_and_labels(raw: str):
    """
    Returns (text, labels_set) with NO leading/trailing special chars.
    Labels: Tapback, Calendar Info.
    """
    labels = set()
    if not raw:
        return "", labels

    # Calendar: cut off blob, keep label
    mcal = CALENDAR_SIG.search(raw)
    if mcal:
        raw = raw[:mcal.start()]
        labels.add("Calendar Info")

    s = raw

    # Remove +N before tapback verbs
    s = TAPBACK_PREFIX.sub('', s)

    # Strip controls early
    s = CTRL_RE.sub('', s)

    # Kill NS/NSMutable noise iteratively
    prev = None
    while prev != s:
        prev = s
        s = NOISE_RE.sub('', s)

    # Strip leading @+ garbage (all variants)
    s = LEAD_GARBAGE_RE.sub('', s)
    s = LEAD_AT_PLUS_TOKEN.sub('', s)

    # Strip trailing iI-code and stray stars
    s = TRAIL_IICODE_RE.sub('', s)
    s = TRAIL_STARS_RE.sub('', s)

    # Trim outer repeated quotes @"..." or "..."
    s = s.strip().strip('"').strip()

    # Collapse extra spaces and tighten quotes
    s = re.sub(r'[ \t]+', ' ', s).strip()
    s = tighten_quotes(s)

    # Label tapback if verb present or if it's a lone quoted text right after a reaction
    if re.search(r'\b' + TAPBACK_VERBS + r'\b', s):
        labels.add("Tapback")
    # Infer tapback if text is just a quoted sentence (common in your samples)
    elif re.fullmatch(r'[“"][^”"]+[”"]', s or ''):
        labels.add("Tapback")

    return s, labels

def labelize(text: str, labels):
    parts = []
    if "Tapback" in labels: parts.append("[Tapback]")
    if "Calendar Info" in labels: parts.append("[Calendar Info]")
    if parts:
        return " ".join(parts) + " " + text if text else " ".join(parts)
    return text

# --------- Read, decode, clean ---------
rows = []
with open(inp, 'r', encoding='utf-8', errors='ignore') as f:
    r = csv.reader(f, delimiter='\t')
    for row in r:
        if len(row) != 5:
            continue
        ts, direction, peer, text_body, ab_hex = row
        msg = (text_body or '').replace('\t',' ').replace('\r',' ').replace('\n',' ')
        if not msg:
            msg = decode_ab(ab_hex)
        clean, labels = clean_text_and_labels(msg)
        rows.append((ts, direction, peer, labelize(clean, labels)))

# --------- Always write CLEAN TSV ---------
tsv_path = f"{out_base}.tsv"
with open(tsv_path, 'w', encoding='utf-8', newline='') as g:
    w = csv.writer(g, delimiter='\t', lineterminator='\n')
    w.writerow(['TIMESTAMP','DIRECTION','PEER','TEXT'])
    for row in rows:
        w.writerow(row)

# --------- Markdown (optional) ---------
md_path = None
if write_md:
    by_date = defaultdict(list)
    for ts, direction, peer, text in rows:
        d = ts.split(' ')[0] if ts else ''
        by_date[d].append((ts, direction, peer, text))

    def esc_md(s: str) -> str:
        return (s or "").replace('\\','\\\\').replace('*','\\*').replace('_','\\_').replace('`','\\`')

    md_path = f"{out_base}.md"
    with open(md_path, 'w', encoding='utf-8') as g:
        g.write("# iMessage Export (Cleaned)\n\n")
        if rows:
            g.write(f"- **Messages:** {len(rows)}\n")
            g.write(f"- **Range:** {rows[0][0]} → {rows[-1][0]}\n\n")
        for day in sorted(k for k in by_date.keys() if k):
            g.write(f"## {day}\n\n")
            for ts, direction, peer, text in by_date[day]:
                tpart = ts.split(' ')[1] if ' ' in ts else ts
                who = "Me" if direction == "ME" else (peer or "Them")
                line = esc_md(text if text else "[Attachment]")
                g.write(f"- **{tpart} — {who}:** {line}\n")
            g.write("\n")

# --------- PDF (optional, no external deps) ---------
# simple PDF writer: Helvetica, 10pt, 1-inch margins, basic wrapping
if write_pdf:
    pdf_path = f"{out_base}.pdf"
    # If md_path not generated yet, make a quick plaintext view from rows
    # but we'll use the same MD lines for consistency if available
    if md_path:
        with open(md_path, 'r', encoding='utf-8') as f:
            md_lines = f.read().splitlines()
    else:
        md_lines = []
        md_lines.append("# iMessage Export (Cleaned)")
        md_lines.append("")
        if rows:
            md_lines.append(f"- **Messages:** {len(rows)}")
            md_lines.append(f"- **Range:** {rows[0][0]} → {rows[-1][0]}")
            md_lines.append("")
        cur_day = None
        for ts, direction, peer, text in rows:
            day = ts.split(' ')[0] if ts else ''
            if day != cur_day:
                md_lines.append(f"## {day}")
                md_lines.append("")
                cur_day = day
            tpart = ts.split(' ')[1] if ' ' in ts else ts
            who = "Me" if direction == "ME" else (peer or "Them")
            md_lines.append(f"- {tpart} — {who}: {text if text else '[Attachment]'}")

    # very light markdown -> plain text
    plain = []
    for line in md_lines:
        line = re.sub(r'^\s*#\s*', '', line)          # # heading
        line = re.sub(r'^\s*##\s*', '', line)         # ## heading
        line = re.sub(r'\*\*(.+?)\*\*', r'\1', line)  # **bold**
        line = re.sub(r'`(.+?)`', r'\1', line)        # `code`
        line = re.sub(r'^\s*-\s*', '• ', line)        # bullets
        plain.append(line)

    # minimal PDF generator
    def write_simple_pdf(path, lines, title="iMessage Export (Cleaned)"):
        # PDF constants
        page_w, page_h = 595.28, 841.89          # A4 points
        margin = 72.0                             # 1 inch
        usable_w = page_w - 2*margin
        usable_h = page_h - 2*margin
        leading = 14.0
        font_size = 10.0
        # basic text wrapping
        def wrap(text, max_chars=95):
            # simple hard wrap; PDF font is monospaced-ish enough for court use
            res = []
            for para in text.split('\n'):
                while len(para) > max_chars:
                    # break at last space before max_chars
                    cut = para.rfind(' ', 0, max_chars)
                    if cut == -1: cut = max_chars
                    res.append(para[:cut])
                    para = para[cut:].lstrip()
                res.append(para)
            return res

        # Build objects
        out = []
        xref = []
        def w(s):
            out.append(s.encode('latin-1', 'ignore') if isinstance(s, str) else s)

        w("%PDF-1.4\n")
        objects = []

        def add_object(data):
            obj_num = len(objects) + 1
            objects.append((obj_num, data))
            return obj_num

        font_obj = add_object("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        pages = []
        buf_lines = []
        cur_y = margin + usable_h

        def flush_page():
            nonlocal buf_lines, cur_y
            if not buf_lines:
                return
            # content stream
            content = ["BT\n", f"/F1 {font_size} Tf\n"]
            y = margin + usable_h
            for ln in buf_lines:
                content.append(f"1 0 0 1 {margin} {y} Tm\n")
                # escape parentheses in text
                ln = ln.replace("(", "\\(").replace(")", "\\)")
                content.append(f"({ln}) Tj\n")
                y -= leading
            content.append("ET\n")
            content_str = "".join(content)
            stream = f"<< /Length {len(content_str)} >>\nstream\n{content_str}\nendstream"
            cobj = add_object(stream)
            # page obj
            pobj = add_object(f"<< /Type /Page /Parent 0 0 R /MediaBox [0 0 {page_w} {page_h}] /Contents {cobj} 0 R /Resources << /Font << /F1 {font_obj} 0 R >> >> >>")
            pages.append(pobj)
            buf_lines = []
            cur_y = margin + usable_h

        # wrap lines and paginate
        for line in lines:
            for ln in wrap(line):
                if cur_y - leading < margin:
                    flush_page()
                buf_lines.append(ln)
                cur_y -= leading
        flush_page()

        # pages tree
        kids = " ".join(f"{p} 0 R" for p in pages)
        pages_obj = add_object(f"<< /Type /Pages /Kids [ {kids} ] /Count {len(pages)} >>")

        # fix parent refs in page objects (replace /Parent 0 0 R)
        new_objects = []
        for num, data in objects:
            if "/Type /Page" in data and "/Parent 0 0 R" in data:
                data = data.replace("/Parent 0 0 R", f"/Parent {pages_obj} 0 R")
            new_objects.append((num, data))
        objects = new_objects

        # catalog
        catalog = add_object(f"<< /Type /Catalog /Pages {pages_obj} 0 R >>")

        # write xref
        offset = 0
        w("%PDF-1.4\n")
        xref_positions = [0]
        for num, data in objects:
            xref_positions.append(offset := sum(len(b) for b in out))
            w(f"{num} 0 obj\n{data}\nendobj\n")
        xref_start = sum(len(b) for b in out)
        w(f"xref\n0 {len(objects)+1}\n")
        w("0000000000 65535 f \n")
        for pos in xref_positions[1:]:
            w(f"{pos:010d} 00000 n \n")
        w(f"trailer << /Size {len(objects)+1} /Root {catalog} 0 R >>\nstartxref\n{xref_start}\n%%EOF")
        with open(path, "wb") as f:
            f.write(b"".join(out))

    write_simple_pdf(pdf_path, plain)

print(f"Wrote TSV to {tsv_path}")
if write_md:  print(f"Wrote Markdown to {md_path}")
if write_pdf: print(f"Wrote PDF to {out_base}.pdf")
PY

echo "Done."