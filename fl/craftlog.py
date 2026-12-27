"""The Working Overtime tracker (owner's ask, 1.61.0): does the talent work, and does that ever change?

The talent: "4% more chance to gain a skill increase" a point, 5 at most. The addon records every craft (Leveling.lua):
the skill before and after, the character's rank, and since addon 1.46.0 the skill cap and the game build. Every craft
between a recipe's yellow and gray level is scored on two readings, "works" (the chance x1.2 at 5/5) and "none".

Before addon 1.46.0 the skill was read as the next cast started, usually (~80%) before the last craft's point had
arrived, so points sit one craft late in those rows (first crafts of a batch +0 on orange, then a +2 where it caught
up). Scoring them craft by craft said "no effect" even for simulated crafts where the talent works, which is how 1.27.0
got its wrong "no effect (measured)". Here a craft's point may be seen one craft late (LATE), as a hidden state.

Changes: two running sums (CUSUM) of the evidence, one for "works", one for "none", never under 0, so years of old
crafts can't hide a fix. One reaching SETTLED (1000 to 1) sets the state, TURNED (100,000 to 1) turns a settled one over
(simulated: at 1000 to 1 a tenth of 5,000-craft histories had a false change, at 100,000 none, a real one seen in ~165); where that sum last left 0 is when it began.
"""
import math
import time

READINGS = ("works", "none")
PER_POINT = 0.04          # the tooltip's 4% a point
SETTLED = math.log(1000)  # evidence that settles it
TURNED = math.log(100_000)  # evidence that turns a settled answer over
LEANING = math.log(20)    # a settled answer may be changing
SWITCH = math.log(3)      # unsettled: the routes follow the evidence once it's 3 to 1 (not 1:1: that flips to and fro)
LATE_OLD, LATE_NEW = 0.8, 0.05  # how often a craft's point shows only at the next craft's reading
FLOOR = 0.02              # no single craft is impossible: recipe levels and readings can be off a little
BATCH = 60                # seconds between crafts of one batch


def chance(reading: str, skill: int, yellow: int, gray: int, overtime: int) -> float:
    """Skill-up chance of one craft under a reading of Working Overtime."""
    if skill >= gray:
        return 0.0
    if skill < yellow or gray <= yellow:
        return 1.0
    base = (gray - skill) / (gray - yellow)
    return min(1.0, base * (1 + PER_POINT * max(0, min(5, overtime)))) if reading == "works" else base


def spells(leveling_recipes: dict) -> dict:
    """leveling.json's recipes -> {spell id: (yellow, gray)}."""
    out = {}
    for rows in (leveling_recipes or {}).values():
        for r in rows:
            if r.get("spell") and r.get("yellow") is not None and r.get("gray") is not None:
                out[int(r["spell"])] = (int(r["yellow"]), int(r["gray"]))
    return out


def batches(crafts: list[dict], levels: dict) -> list[list[dict]]:
    """Usable crafts in unbroken batches: recipe levels and rank known, below the skill cap, one following the other."""
    out = []
    for c in sorted(crafts, key=lambda c: c["t"]):
        if c.get("spell") not in levels or (c.get("overtime") or 0) < 0 or c["before"] >= (c.get("max") or 300) \
                or not 0 <= c["after"] - c["before"] <= 2:
            continue
        last = out[-1][-1] if out else None
        if last and last["line"] == c["line"] and last["overtime"] == c["overtime"] \
                and last.get("char") == c.get("char") and c["t"] - last["t"] <= BATCH and last["after"] == c["before"]:
            out[-1].append(dict(c))
        else:
            # a point that arrived just after the batch before was closed
            if last and last["line"] == c["line"] and last.get("char") == c.get("char") \
                    and c["t"] - last["t"] <= 600 and c["before"] - last["after"] == 1:
                last["after"] += 1
            out.append([dict(c)])
    return out


def _score(batch: list[dict], levels: dict, reading: str) -> list[tuple[float, float]]:
    """Per craft (log-likelihood of what was read, chance expected), following whether a point is still on its way."""
    out, waiting = [], {0: 1.0}
    for i, c in enumerate(batch):
        late = LATE_NEW if c.get("max") or i == len(batch) - 1 else LATE_OLD
        seen, nxt, expect = c["after"] - c["before"], {0: 0.0, 1: 0.0}, 0.0
        for wait, w in waiting.items():
            p = chance(reading, c["before"] + wait, *levels[c["spell"]], c["overtime"])
            expect += w * p
            p = min(max(p, FLOOR), 1 - FLOOR)
            if seen == wait + 1:
                nxt[0] += w * p * (1 - late)
            if seen == wait:
                nxt[0] += w * (1 - p)
                nxt[1] += w * p * late
        total = sum(nxt.values())
        if total <= 0:             # can't happen under this reading of the log: says nothing either way
            out.append((None, expect))
            waiting = {0: 1.0}
            continue
        out.append((math.log(total), expect))
        waiting = {k: v / total for k, v in nxt.items()}
    return out


def track(crafts: list[dict], leveling_recipes: dict) -> dict:
    """-> {"state": "works" / "none" / None (not settled), "changes": [{"state", "since", "t"}], "up", "down": the
    running evidence for each, "llr": all of it together (+ = works), "n": crafts where the readings differ, "crafts",
    "points", "works", "none" (points expected), "need": about how many more yellow / green crafts at 5/5 settle it,
    "days": rows newest first, "plain": the same without the talent (checks the base chance), "last": time, "use": count the talent in the
    routes (owner's ask, 1.62.0: whatever the evidence points to)}."""
    levels = spells(leveling_recipes)
    state, changes, use = None, [], False
    up = down = llr = info = 0.0
    up_from = down_from = None
    n = 0
    days: dict[tuple, dict] = {}
    plain = {"crafts": 0, "points": 0, "none": 0.0}
    for batch in batches(crafts, levels):
        works, none = _score(batch, levels, "works"), _score(batch, levels, "none")
        for c, (lw, ew), (ln, en) in zip(batch, works, none):
            points = c["after"] - c["before"]
            if c["overtime"] == 0:
                if c["before"] < levels[c["spell"]][1]:
                    plain["crafts"] += 1
                    plain["points"] += points
                    plain["none"] += en
                continue
            key = (time.strftime("%Y-%m-%d", time.localtime(c["t"])), c.get("build") or "")
            d = days.setdefault(key, {"day": key[0], "build": key[1], "t": c["t"], "crafts": 0, "n": 0, "points": 0,
                                      "works": 0.0, "none": 0.0, "llr": 0.0})
            step = lw - ln if lw is not None and ln is not None else 0.0
            differ = ew - en > 1e-9
            for k, v in (("crafts", 1), ("n", differ), ("points", points), ("works", ew), ("none", en), ("llr", step)):
                d[k] += v
            if differ:
                n += 1
                a, b = min(max(ew, FLOOR), 1 - FLOOR), min(max(en, FLOOR), 1 - FLOOR)
                info += a * math.log(a / b) + (1 - a) * math.log((1 - a) / (1 - b))
            llr += step
            if up <= 0:
                up_from = c["t"]
            if down <= 0:
                down_from = c["t"]
            up, down = max(0.0, up + step), max(0.0, down - step)
            for name, sum_, since in (("works", up, up_from), ("none", down, down_from)):
                if sum_ >= (TURNED if state else SETTLED) and state != name:
                    state = name
                    changes.append({"state": name, "since": since, "t": c["t"]})
                    up = down = 0.0
            if state:
                use = state == "works"
            elif abs(llr) >= SWITCH:
                use = llr > 0
            # evidence for what's already settled isn't needed, and mustn't pile up
            up, down = (0.0 if state == "works" else up), (0.0 if state == "none" else down)
    rows = sorted(days.values(), key=lambda d: d["t"], reverse=True)
    lead = up if state == "none" else down if state == "works" else max(up, down)
    each = info / n if info > 0 else 0.035
    return {"state": state, "use": use, "changes": changes, "up": up, "down": down, "llr": llr, "n": n,
            **{k: sum(d[k] for d in rows) for k in ("crafts", "points", "works", "none")},
            "need": math.ceil(max(0.0, (TURNED if state else SETTLED) - lead) / each), "days": rows, "plain": plain,
            "last": rows[0]["t"] if rows else None}


def lean(t: dict) -> str | None:
    """Which way unsettled evidence points: "works", "none" or None."""
    if t["state"]:
        other = "works" if t["state"] == "none" else "none"
        return other if (t["up"] if other == "works" else t["down"]) >= LEANING else None
    if abs(t["llr"]) < SWITCH:        # not up / down: each is the best stretch, so it flatters its side
        return None
    return "works" if t["llr"] > 0 else "none"


def fixed(t: dict) -> bool:
    """Settled as doing nothing, and working since."""
    return t["state"] == "works" and any(c["state"] == "none" for c in t["changes"])


def short(t: dict) -> str:
    """A few words: the Leveling tab's button and the in-game window."""
    if fixed(t):
        return "fixed, works now"
    side = lean(t)
    if t["state"] == "works":
        return "works" + (", may have stopped" if side else "")
    if t["state"] == "none":
        return "no effect" + (", may be fixed" if side else "")
    if not t["n"]:
        return "not measured yet"
    return {"works": "looks like it works", "none": "looks like no effect"}.get(side, "not settled yet")
