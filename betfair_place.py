"""Load Betfair's own results (win and PLACE starting prices) into public.edge_bf_results.

Form King gives us win prices only. Betfair's data-science team publishes every
ANZ thoroughbred runner's win SP and place SP free, one file per month, about
two weeks after the month ends:
    https://betfair-datascientists.github.io/data/assets/ANZ_Thoroughbreds_YYYY_MM.csv
(past years come as one zip). This keeps the Victorian rows so the website can
grade place bets at the real Betfair place SP. No Form King credits.

    python betfair_place.py                 # the last 3 months (safe to re-run)
    python betfair_place.py --from 2025-01  # backfill from a month

Needs DATABASE_URL (Supabase). Rows are upserted, so re-running is harmless.
"""
import argparse
import csv
import io
import re
import sys
import time
import urllib.request
import zipfile
from datetime import date

from history_db import HistoryDB

BF_BASE = "https://betfair-datascientists.github.io/data/assets/"
STATE = "VIC"

# Same key as model_v3.hkey and the edge.hkey() SQL function: lower case,
# anything in brackets (country suffix) dropped, letters and digits only.
hkey = lambda s: re.sub(r"[^a-z0-9]", "", re.sub(r"\(.*?\)", "", str(s or "").lower()))


def _get(url, tries=3):
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "the-edge"})
            return urllib.request.urlopen(req, timeout=180).read()
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                return None                      # month not published yet
            err = exc
        except Exception as exc:                 # network blip: retry
            err = exc
        time.sleep(3 * (i + 1))
    print("  could not fetch {}: {}".format(url, err), file=sys.stderr)
    return None


def _num(v):
    try:
        x = float(v)
        return x if x == x else None
    except (TypeError, ValueError):
        return None


def _int(v):
    x = _num(v)
    return int(x) if x is not None else None


def _date(v):
    """Betfair's files mix 2025-04-13, 13/04/2025 and either with a time on the end."""
    s = (v or "").strip().split(" ")[0].split("T")[0]
    m = re.match(r"^(\d{4})-(\d{1,2})-(\d{1,2})$", s)
    if m:
        y, mo, d = m.groups()
    else:
        m = re.match(r"^(\d{1,2})/(\d{1,2})/(\d{2,4})$", s)
        if not m:
            return None
        d, mo, y = m.groups()
        y = "20" + y if len(y) == 2 else y
    try:
        return date(int(y), int(mo), int(d)).isoformat()
    except ValueError:
        return None


def _rows(text):
    """Victorian runners from one month's CSV text."""
    out = []
    for r in csv.DictReader(io.StringIO(text)):
        if (r.get("STATE_CODE") or "").upper() != STATE or not r.get("WIN_MARKET_ID"):
            continue
        k, day = hkey(r.get("SELECTION_NAME")), _date(r.get("LOCAL_MEETING_DATE"))
        if not k or not day:
            continue
        out.append((
            r["WIN_MARKET_ID"], r.get("PLACE_MARKET_ID") or None, day,
            r.get("TRACK"), _int(r.get("RACE_NO")), _int(r.get("TAB_NUMBER")), r.get("SELECTION_NAME"), k,
            int((r.get("WIN_RESULT") or "").upper() == "WINNER"),
            int((r.get("PLACE_RESULT") or "").upper() == "WINNER"),
            _num(r.get("WIN_BSP")), _num(r.get("PLACE_BSP")),
            _num(r.get("PLACE_WEIGHTED_AVERAGE_PRICE_TAKEN")), _num(r.get("PLACE_PREPLAY_VOLUME")),
        ))
    return out


def _decode(raw):
    return raw.decode("utf-8-sig", errors="replace")


def months_between(first, last):
    y, m = first
    while (y, m) <= last:
        yield y, m
        y, m = (y + 1, 1) if m == 12 else (y, m + 1)


def fetch(first, last):
    """Yield (label, rows) for each month in range; past years read from the yearly zip."""
    zipped = {}
    for y, m in months_between(first, last):
        raw = _get("{}ANZ_Thoroughbreds_{}_{:02d}.csv".format(BF_BASE, y, m), tries=2)
        if raw is not None:
            yield "{}-{:02d}".format(y, m), _rows(_decode(raw))
            continue
        if y < date.today().year:                # older months live in the year's zip
            if y not in zipped:
                z = _get("{}ANZ_Thoroughbreds_{}.zip".format(BF_BASE, y))
                zipped[y] = zipfile.ZipFile(io.BytesIO(z)) if z else None
            zf = zipped[y]
            if zf:
                want = "_{}_{:02d}".format(y, m)
                for info in zf.infolist():
                    if info.filename.lower().endswith(".csv") and want in info.filename:
                        yield "{}-{:02d}".format(y, m), _rows(_decode(zf.read(info.filename)))
                        break
                else:                            # one CSV for the whole year: take this month
                    for info in zf.infolist():
                        if info.filename.lower().endswith(".csv"):
                            prefix = "{}-{:02d}".format(y, m)
                            rows = [r for r in _rows(_decode(zf.read(info.filename))) if r[2].startswith(prefix)]
                            if rows:
                                yield prefix, rows
                continue
        print("  {}-{:02d}: not published yet".format(y, m))


UPSERT = """
INSERT INTO public.edge_bf_results (market_id, place_market_id, meeting_date, track, race_no, tab, horse, hkey,
                             win, placed, bsp, place_bsp, place_wap, place_vol)
VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
ON CONFLICT (market_id, hkey) DO UPDATE SET
  place_market_id = EXCLUDED.place_market_id, meeting_date = EXCLUDED.meeting_date, track = EXCLUDED.track,
  race_no = EXCLUDED.race_no, tab = EXCLUDED.tab, horse = EXCLUDED.horse, win = EXCLUDED.win,
  placed = EXCLUDED.placed, bsp = EXCLUDED.bsp, place_bsp = EXCLUDED.place_bsp,
  place_wap = EXCLUDED.place_wap, place_vol = EXCLUDED.place_vol, loaded_at = now()
"""


def _ym(s):
    y, m = s.split("-")[:2]
    return int(y), int(m)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--from", dest="first", help="first month YYYY-MM (default: 3 months back)")
    ap.add_argument("--to", dest="last", help="last month YYYY-MM (default: this month)")
    a = ap.parse_args()
    today = date.today()
    last = _ym(a.last) if a.last else (today.year, today.month)
    if a.first:
        first = _ym(a.first)
    else:
        y, m = last
        for _ in range(3):
            y, m = (y - 1, 12) if m == 1 else (y, m - 1)
        first = (y, m)

    db = HistoryDB()
    if db.kind != "postgres":
        sys.exit("DATABASE_URL is not set: public.edge_bf_results lives in Supabase.")
    total = 0
    for label, rows in fetch(first, last):
        with db.conn.cursor() as cur:
            cur.executemany(UPSERT, rows)
        db.conn.commit()
        total += len(rows)
        priced = sum(1 for r in rows if r[11])
        print("  {}: {:,} Victorian runners ({:,} with a place SP)".format(label, len(rows), priced))
    print("Done: {:,} rows upserted.".format(total))


if __name__ == "__main__":
    main()
