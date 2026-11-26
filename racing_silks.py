"""Real jockey silks for The Edge, from racing.com.

Form King (the ratings/data feed) carries no silks, so this supplements the card
with the registered silk image per runner, taken from racing.com's GraphQL
(`getRace { runners { silksIcon } }`). Runners are matched to our Form King field
by meeting_date + horse name (a horse runs once a day), so no track-name mapping
is needed. The silk URL is stored on public.edge_runners.silk_url; the website
shows it and falls back to the generated colour marker when it's missing.

Config (env or Streamlit secrets): RACING_API_KEY, RACING_API_URL
(default https://graphql.api.racing.com/). Postgres only (the live site DB).

Run:  python racing_silks.py                 # today (Melbourne)
      python racing_silks.py --date 2026-11-25
      python racing_silks.py --from 2026-11-01 --to 2026-11-25
"""

import argparse
import datetime
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request
from zoneinfo import ZoneInfo

MELBOURNE = ZoneInfo("Australia/Melbourne")


def _cfg(name, default=None):
    if os.environ.get(name):
        return os.environ[name]
    try:
        import streamlit as st
        if name in st.secrets:
            return st.secrets[name]
    except Exception:
        pass
    return default


def _api_url():
    return (_cfg("RACING_API_URL", "https://graphql.api.racing.com/") or "").strip()


def _gql(query, tries=3):
    url = _api_url() + "?query=" + urllib.parse.quote(query)
    key = _cfg("RACING_API_KEY")
    if not key:
        raise RuntimeError("RACING_API_KEY is not set")
    last = None
    for t in range(tries):
        try:
            req = urllib.request.Request(url, headers={"x-api-key": key})
            with urllib.request.urlopen(req, timeout=30) as r:
                return json.load(r)
        except Exception as exc:
            last = exc
            time.sleep(1.0 + t)
    raise last


def _norm(name):
    """Normalise a horse name for matching: drop any (country) suffix and all
    non-alphanumerics, upper-case. Mirrors the SQL match expression below."""
    return re.sub(r"[^A-Za-z0-9]", "", re.sub(r"\([^)]*\)", "", name or "")).upper()


def _vic_meetings_for_month(year, month):
    q = ("query{getCalendarItems(year:%d,month:%d){race_meet_id location_name "
         "event_type event_start_time state}}" % (year, month))
    items = (_gql(q).get("data") or {}).get("getCalendarItems") or []
    return [i for i in items if i.get("event_type") == "Racing" and i.get("state") == "VIC"]


def silks_for_date(date_iso):
    """{normalised_horse_name: silk_url} for every VIC runner racing on date_iso."""
    y, m, _ = (int(x) for x in date_iso.split("-"))
    meets = [i for i in _vic_meetings_for_month(y, m)
             if (i.get("event_start_time") or "")[:10] == date_iso]
    out = {}
    for mt in meets:
        mc = mt.get("race_meet_id")
        empties = 0
        for rn in range(1, 13):
            q = ("query{getRace(meetCode:%s raceNumber:%d){runners{horseDisplayName silksIcon}}}"
                 % (mc, rn))
            runners = ((_gql(q).get("data") or {}).get("getRace") or {}).get("runners") or []
            if not runners:
                empties += 1
                if rn > 6 and empties >= 2:
                    break
                continue
            for x in runners:
                url = x.get("silksIcon")
                h = _norm(x.get("horseDisplayName"))
                if url and h:
                    out[h] = url
    return out


# Matches a runner to a silk by meeting_date + normalised horse name. The regexp
# chain mirrors _norm(): strip (…) then non-alphanumerics, upper-case.
_UPDATE = (
    "UPDATE public.edge_runners rn SET silk_url = %s "
    "FROM public.edge_races er "
    "WHERE er.race_id = rn.race_id AND er.meeting_date = %s "
    "AND upper(regexp_replace(regexp_replace(rn.horse_name,'\\([^)]*\\)','','g'),"
    "'[^A-Za-z0-9]','','g')) = %s "
    "AND rn.silk_url IS DISTINCT FROM %s"
)


def store_silks(db, dates):
    """Fetch silks for each date and write silk_url on matching runners.
    Postgres only; returns the number of runner rows updated."""
    if db.kind != "postgres":
        print("racing_silks: skipped (not Postgres)")
        return 0
    total = 0
    cur = db.conn.cursor()
    for date_iso in dates:
        try:
            silks = silks_for_date(date_iso)
        except Exception as exc:
            print("racing_silks: {} fetch failed: {}".format(date_iso, exc), file=sys.stderr)
            continue
        n = 0
        for h, url in silks.items():
            cur.execute(_UPDATE, (url, date_iso, h, url))
            n += cur.rowcount or 0
        db.commit()
        print("racing_silks: {} -> {} silks fetched, {} runners updated".format(date_iso, len(silks), n))
        total += n
    return total


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--date", help="Melbourne date YYYY-MM-DD (default: today)")
    ap.add_argument("--from", dest="dfrom", help="backfill window start YYYY-MM-DD")
    ap.add_argument("--to", dest="dto", help="backfill window end YYYY-MM-DD")
    args = ap.parse_args(argv)

    import history_db
    db = history_db.HistoryDB()
    db.ensure_schema()
    try:
        if args.dfrom and args.dto:
            d0 = datetime.date.fromisoformat(args.dfrom)
            d1 = datetime.date.fromisoformat(args.dto)
            dates = [(d0 + datetime.timedelta(days=i)).isoformat() for i in range((d1 - d0).days + 1)]
        else:
            dates = [args.date or datetime.datetime.now(MELBOURNE).date().isoformat()]
        print("racing_silks: {} date(s)".format(len(dates)))
        print("TOTAL runners updated:", store_silks(db, dates))
    finally:
        db.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
