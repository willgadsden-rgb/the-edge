"""High-percentage plays, fades and form tags for a published runner.

Pure functions (no database, no network) so they can be unit-tested and the
rules read in one place. A "play" is a rule-based shortlist, not a proven edge:
every play is written to the paper-bet ledger the first time it is flagged and
graded against the result and the Betfair SP, so the rules earn (or lose) their
place on evidence.
"""

import re

EXCUSE_RE = re.compile(r"(held up|checked|blocked|crowded|bumped|hampered|steadied|shoe|slow(ly)? (away|to begin)|"
                       r"missed the start|without cover|no clear run|clipped heels|eased|awkwardly)", re.I)

PLAY_MIN_CHANCE = 0.25           # our chance of winning
PLAY_MIN_PRICE = 1.60
FADE_RATIO = 1.2                 # model chance at least 20% below the market's
FADE_BAND = (2.2, 18.0)
GOOD_ZONES = ("Leader", "Leader's Back / Box Seat", "Handy", "Midfield")
BAD_TAGS = ("3WNC", "Pocketed", "Contested Duel")

BAND_KEYS = {"Good": ("good", "dead", "fast", "firm"), "Soft": ("slow", "soft"), "Heavy": ("heavy",), "Synthetic": ("synthetic",)}


def going_band(going):
    w = str(going or "").split(" ")[0].lower()
    if w in ("firm", "good", "dead", "fast"):
        return "Good"
    if w in ("soft", "slow"):
        return "Soft"
    if w == "heavy":
        return "Heavy"
    if w.startswith("synth"):
        return "Synthetic"
    return None


def _rec(text):
    m = re.match(r"^(\d+):(\d+)-(\d+)-(\d+)", str(text or ""))
    return tuple(int(x) for x in m.groups()) if m else None


def going_verdict(going_form, band):
    """'suited' | 'fair' | 'poor' | 'unraced' on today's going band, from Form King's
    own going records (same thresholds as the site's track-condition tag)."""
    if not band or band not in BAND_KEYS:
        return "fair"
    g = {str(k).lower(): v for k, v in (going_form or {}).items()}
    n = w = p = 0
    for k in BAND_KEYS[band]:
        r = _rec(g.get(k))
        if r:
            n += r[0]; w += r[1]; p += r[1] + r[2] + r[3]
    if n == 0:
        return "unraced"
    if w / n >= 0.25 or (n >= 2 and p / n >= 0.5):
        return "suited"
    if n >= 3 and w == 0 and p / n < 0.25:
        return "poor"
    return "fair"


def last_start_tags(last_runs, distance):
    """Simple facts about the last start that the Pattern Lab tests."""
    tags = []
    last = (last_runs or [None])[0]
    if not last:
        return tags
    if last.get("pos") == 1:
        tags.append("won_last")
    if last.get("comment") and EXCUSE_RE.search(last["comment"]):
        tags.append("excuse_last")
    m = last.get("margin")
    if last.get("pos") and last["pos"] > 1 and m is not None and abs(m) <= 1.0:
        tags.append("close_last")
    if distance and last.get("dist"):
        if distance - last["dist"] >= 200:
            tags.append("up_trip")
        if last["dist"] - distance >= 200:
            tags.append("down_trip")
    return tags


def class_move(par_today, par_last, threshold=1.5):
    """'up' / 'down' / None from the winning par of today's class vs last start's."""
    if par_today is None or par_last is None:
        return None, None
    d = par_today - par_last
    return ("up" if d >= threshold else "down" if d <= -threshold else None), round(d, 1)


def is_fade(p, p_market, price, fades_proven):
    return bool(fades_proven and p and p_market and price and p <= p_market / FADE_RATIO
                and FADE_BAND[0] <= price <= FADE_BAND[1])


# ---------------------------------------------------------------- place bets
# Place chance: Harville with Benter's discount for 2nd and 3rd (q = p^0.81,
# s = p^0.65, normalised). Calibrated on our resulted races; same maths as
# web/chances.js and the public.edge_tier_runners view.
PLACE_MIN_CHANCE = 0.45          # place chance worth a paper place bet
PLACE_BUFFER = 1.10              # take price = fair place price x 1.10
# On every Victorian race of 2025-26 (Betfair win SP -> place chance, against
# the place SP) runners with a 45%+ place chance placed 8% more often than the
# place market priced only when its SP was 10%+ over fair: about +3.5% after
# commission in each year. Fair to +10% broke even.


def places_paid(n):
    """Australian rule: 8+ starters pay 3 places, 5-7 pay 2, 4 or fewer none."""
    return 3 if n >= 8 else 2 if n >= 5 else 0


def place_probs(win_p):
    """{name: win chance} -> {name: chance of running in the paid places}.

    Empty when the field pays no places. The chances add up to the number of
    places paid."""
    names = [n for n, p in win_p.items() if p and p > 0]
    paid = places_paid(len(names))
    if not paid:
        return {}
    tot = sum(win_p[n] for n in names)
    p = [win_p[n] / tot for n in names]

    def norm(k):
        v = [x ** k for x in p]
        s = sum(v)
        return [x / s for x in v]

    q, s = norm(0.81), norm(0.65)
    out = {}
    for i, name in enumerate(names):
        p2 = p3 = 0.0
        for j in range(len(names)):
            if j == i:
                continue
            p2 += p[j] * q[i] / (1 - q[j])
            if paid == 3:
                for k in range(len(names)):
                    if k in (i, j):
                        continue
                    d = 1 - s[j] - s[k]
                    if d > 1e-9:
                        p3 += p[j] * (q[k] / (1 - q[j])) * (s[i] / d)
        out[name] = min(1.0, p[i] + p2 + p3)
    return out


def place_take(place_p):
    """Lowest place price worth taking (a Betfair place 'limit on close' price)."""
    return round(PLACE_BUFFER / place_p, 2) if place_p and place_p > 0 else None


def play_check(r):
    """r: p, p_market, price, fair, map_zone, map_tag, form_rank, form_conf, going, tags, fade.
    Returns (is_play, reasons, misses)."""
    reasons, misses = [], []

    def need(ok, yes, no):
        (reasons if ok else misses).append(yes if ok else no)

    p, price, fair = r.get("p") or 0, r.get("price") or 0, r.get("fair") or 0
    need(p >= PLAY_MIN_CHANCE, "our chance {:.0f}%".format(p * 100), "chance under {:.0f}%".format(PLAY_MIN_CHANCE * 100))
    need(price >= PLAY_MIN_PRICE, "price ${:.2f}".format(price), "price under ${:.2f}".format(PLAY_MIN_PRICE))
    need(bool(fair) and price >= fair, "price at or above ours (${:.2f})".format(fair), "price shorter than ours")
    need(not r.get("fade"), "not a fade", "model fade")
    need(r.get("map_zone") in GOOD_ZONES and r.get("map_tag") not in BAD_TAGS,
         "maps well ({})".format(r.get("map_zone")), "map against it")
    fr = r.get("form_rank")
    need(fr is not None and fr <= 2 and r.get("form_conf") != "Low", "top-2 form in the race", "form not top-2 or thin")
    need(r.get("going") != "poor", "going {}".format(r.get("going") or "ok"), "poor on the going")
    tags = r.get("tags") or []
    need("excuse_last" not in tags and "down_trip" not in tags, "no fade angle", "carries a fade angle")
    return (not misses), reasons, misses


TRIAL_WIN_MARGIN = 2.0


def trial_note(trials, prep_run, days_since=None):
    """A line about the latest jump-out when it is worth knowing: a horse
    first-up that won or ran close in a recent trial is doing something the
    form guide cannot show. Returns None when the trials say nothing useful.
    """
    t = (trials or [None])[0]
    if not t or not t.get("pos"):
        return None
    first_up = (prep_run or 1) <= 1
    pos, margin = t.get("pos"), t.get("margin")
    close = margin is not None and abs(margin) <= TRIAL_WIN_MARGIN
    where = " ".join(str(x) for x in (t.get("track") or "", (str(t.get("dist")) + "m") if t.get("dist") else "") if x).strip()
    if pos == 1:
        note = "won its latest jump-out" + (" at " + where if where else "")
    elif pos <= 3 and close:
        note = "ran {} in its latest jump-out, beaten {:.1f}L".format(pos, abs(margin))
    else:
        return None
    if first_up:
        note += ", and it is first-up"
    return note
