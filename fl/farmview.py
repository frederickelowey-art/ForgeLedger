"""The Grind spots Overview (owner's ask, 1.59.0, after a farm tracker they use in another game): total gold over time,
gold an hour / hours / sessions / days farmed, where the gold comes from, how steady each spot is, records and the
most valuable drops. One canvas that scrolls, drawn from grind.overview() and laid out by its width."""

from __future__ import annotations

import datetime as dt
import time
import tkinter as tk
from tkinter import ttk

from . import engine, ui
from .ui import BORDER, DIM, GOLD, GOLD_SOFT, MUTED, PANEL, PANEL_2, TEXT, TITLE

GAP, PAD = 10, 14
SPOTS, DROPS = 10, 24
LEAD = "#5a4614"         # the top row's bar (gold), the others' below
BAR = "#2c2c34"


def mix(a: str, b: str, t: float) -> str:
    x, y = (tuple(int(c[i:i + 2], 16) for i in (1, 3, 5)) for c in (a, b))
    return "#%02x%02x%02x" % tuple(round(p + (q - p) * t) for p, q in zip(x, y))


def ticks(top: float, want: int = 4) -> list[int]:
    """Round amounts of copper from 0 to at or over top."""
    top = max(1, top)
    unit = 1
    while True:
        for m in (1, 2, 5):
            if unit * m * want >= top:
                step = unit * m
                n = 1
                while step * n < top:
                    n += 1
                return [step * i for i in range(n + 1)]
        unit *= 10


def axis_gold(c: float) -> str:
    c = int(c)
    if c == 0:
        return "0"
    if c % 10000 == 0:
        return f"{c // 10000:,}g"
    return engine.gold_short(c) if c >= 10000 else f"{c // 100}s" if c % 100 == 0 else f"{c}c"


def gold_long(copper: float) -> str:
    c = int(round(copper))
    return f"{c // 10000:,}g {c // 100 % 100:02d}s {c % 100:02d}c" if c >= 10000 else engine.gold(c)


def hm(seconds: float) -> str:
    m = int(seconds) // 60
    return f"{m // 60}h {m % 60:02d}m" if m >= 60 else f"{m}m"


def day(n: int) -> str:
    return dt.date.fromordinal(n).strftime("%d %b %Y")


def plural(n: int, word: str) -> str:
    return f"{n:,} {word}{'' if n == 1 else 's'}"


class Overview(tk.Frame):
    def __init__(self, parent, fonts, icon, name, color, on_open):
        """icon(item id, size) -> PhotoImage or None; name(drop row); color(item id); on_open(spot key, session id)."""
        super().__init__(parent, bg=PANEL)
        self.f, self.icon, self.name, self.color, self.on_open = fonts, icon, name, color, on_open
        self.data, self.empty, self.spots_at = None, "", []
        self.sb = ttk.Scrollbar(self, orient="vertical")
        self.sb.pack(side="right", fill="y")
        self.c = tk.Canvas(self, bg=PANEL, highlightthickness=0, yscrollcommand=self.sb.set, yscrollincrement=1)
        self.c.pack(side="left", fill="both", expand=True, padx=(12, 6), pady=(8, 8))
        self.sb.configure(command=self._yview)
        self.big = ui.tkfont.Font(self, family=fonts.title.cget("family"), size=22, weight="bold")
        self.tip = ui.Tip(self, fonts)
        self.was = 0
        self.c.bind("<Configure>", self._resized)
        self.c.bind("<Motion>", self._motion)
        self.c.bind("<Leave>", lambda e: self._hover(None))
        self.c.bind("<Button-1>", self._click)
        self.c.bind("<MouseWheel>", self._wheel)
        self.bind("<Unmap>", lambda e: self.tip.hide())

    def set(self, data, empty=""):
        self.data, self.empty = data, empty
        self.draw()

    # events
    def _resized(self, e):
        if e.width != self.was:
            self.was = e.width
            self.draw()

    def _yview(self, *a):
        self._hover(None)
        self.c.yview(*a)

    def _wheel(self, e):
        if self.full > self.c.winfo_height():
            self._hover(None)
            self.c.yview_scroll(-90 if e.delta > 0 else 90, "units")

    def _at(self, e):
        x, y = self.c.canvasx(e.x), self.c.canvasy(e.y)
        for z in self.spots_at:
            if z["box"][0] <= x < z["box"][2] and z["box"][1] <= y < z["box"][3]:
                return z, x
        return None, x

    def _hover(self, z):
        self.c.delete("hover")
        self.c.configure(cursor="hand2" if z and z.get("open") else "")
        if not z:
            self.tip.hide()

    def _motion(self, e):
        z, x = self._at(e)
        self._hover(z)
        if not z:
            return
        if z.get("at"):                       # the line: what it stood at there
            key, title, color, lines = z["at"](x)
        else:
            key, title, color, lines = z["key"], z["title"], z.get("color", TITLE), z["lines"]
            x0, y0, x1, y1 = z["box"]
            self.c.create_rectangle(x0, y0, x1 - 1, y1 - 1, outline=GOLD_SOFT if z.get("open") else DIM, tags="hover")
        self.tip.show(key, e.x_root, e.y_root, title, color, lines)

    def _click(self, e):
        z, _ = self._at(e)
        if z and z.get("open"):
            self._hover(None)
            self.on_open(*z["open"])

    # drawing
    def fit(self, s, width, font):
        if font.measure(s) <= width:
            return s
        while s and font.measure(s + "…") > width:
            s = s[:-1]
        return s.rstrip() + "…"

    def text(self, x, y, s, font=None, fill=TEXT, anchor="w", width=None):
        font = font or self.f.body
        if width is not None:
            s = self.fit(s, width, font)
        self.c.create_text(x, y, text=s, font=font, fill=fill, anchor=anchor)

    def box(self, x, y, w, h, fill=PANEL_2):
        self.c.create_rectangle(x, y, x + w - 1, y + h - 1, fill=fill, outline=BORDER)

    def panel(self, x, y, w, h, title, sub):
        self.box(x, y, w, h)
        self.c.create_rectangle(x, y + 12, x + 3, y + 30, fill=GOLD, outline="")
        self.text(x + PAD, y + 21, title, self.f.head, TITLE)
        self.text(x + PAD, y + 41, sub, self.f.small, MUTED, width=w - 2 * PAD)

    def bar(self, x, y, w, h, share, lead):
        """A row's background, filled to its share of the biggest one, fading in, with a line at the end."""
        self.c.create_rectangle(x, y, x + w, y + h, fill=PANEL, outline="")
        full = max(3, w * share)
        n = max(1, min(40, int(full // 4)))
        for i in range(n):
            self.c.create_rectangle(x + full * i / n, y, x + full * (i + 1) / n, y + h, outline="",
                                    fill=mix(PANEL, LEAD if lead else BAR, (i + 1) / n))
        self.c.create_rectangle(x + full - 2, y, x + full, y + h, fill=GOLD if lead else MUTED, outline="")

    def draw(self):
        c = self.c
        self.tip.hide()
        top = c.canvasy(0)
        c.delete("all")
        self.spots_at, self.full = [], 0
        w = c.winfo_width()
        if w < 60:
            return
        d = self.data
        if not d:
            self.text(w / 2, 90, self.empty, fill=MUTED, anchor="center")
            c.configure(scrollregion=(0, 0, w, 180))
            return
        wide = w >= 900
        # totals
        y, h = 0, 250
        left = int(w * 0.6) if wide else w
        self._total(0, y, left, h)
        cx, cy, cw = (left + GAP, y, w - left - GAP) if wide else (0, y + h + GAP, w)
        self._cards(cx, cy, cw, h if wide else 200)
        y = h + GAP + (0 if wide else 200 + GAP)
        # spots and how steady they are
        n = min(SPOTS, len(d["spots"]))
        h = 62 + max(n, 3) * 34 + (24 if len(d["spots"]) > n else 0) + 34
        left = int(w * 0.57) if wide else w
        self._spots(0, y, left, h, n)
        if not wide:
            y += h + GAP
        self._steady(left + GAP if wide else 0, y, w - left - GAP if wide else w, h, n)
        y += h + GAP
        y = self._records(y, w) + GAP
        self.full = self._drops(y, w) + 4
        c.configure(scrollregion=(0, 0, w, self.full))
        c.yview_moveto(max(0, min(top, self.full - c.winfo_height())) / self.full)

    def _total(self, x, y, w, h):
        d, c = self.data, self.c
        self.box(x, y, w, h)
        self.text(x + PAD, y + 20, "TOTAL GOLD", self.f.small, MUTED)
        self.text(x + PAD, y + 48, gold_long(d["total"]), self.big, GOLD_SOFT)
        if d["spent"]:
            self.text(x + PAD + self.big.measure(gold_long(d["total"])) + 14, y + 52,
                      f"after {engine.gold_short(d['spent'])} of consumables", self.f.small, MUTED,
                      width=w - 2 * PAD - self.big.measure(gold_long(d["total"])) - 14)
        line, now = d["line"], max(time.time(), d["line"][-1][0])
        marks = ticks(d["total"], 3)
        x0 = x + PAD + max(self.f.small.measure(axis_gold(m)) for m in marks) + 10
        x1, y0, y1 = x + w - PAD, y + 84, y + h - 32
        t0, span = line[0][0], max(60, now - line[0][0])

        def px(t):
            return x0 + (x1 - x0) * (t - t0) / span

        def py(v):
            return y1 - (y1 - y0) * max(0, v) / marks[-1]
        pts = [(px(t), py(v)) for t, v in line] + [(x1, py(d["total"]))]
        c.create_polygon([p for q in [(x0, y1)] + pts + [(x1, y1)] for p in q], fill="#241f12", outline="")
        for m in marks:
            c.create_line(x0, py(m), x1, py(m), fill=BORDER)
            self.text(x0 - 8, py(m), axis_gold(m), self.f.small, MUTED, "e")
        c.create_line([p for q in pts for p in q], fill=GOLD, width=2)
        fmt = "%H:%M" if span < 86400 else "%d %b %H:%M" if span < 3 * 86400 else "%d %b" if span < 300 * 86400 else "%b %Y"
        n = max(2, min(8, int((x1 - x0) // 110)))
        for i in range(n):
            t = t0 + span * i / (n - 1)
            self.text(px(t), y1 + 16, time.strftime(fmt, time.localtime(t)), self.f.small, MUTED,
                      "w" if i == 0 else "e" if i == n - 1 else "center")

        def at(mx):
            t = t0 + span * (min(max(mx, x0), x1) - x0) / (x1 - x0)
            i = max(i for i, p in enumerate(line) if p[0] <= t)
            v = line[i][1]
            c.create_line(px(t), y0, px(t), y1, fill=DIM, tags="hover")
            c.create_oval(px(t) - 4, py(v) - 4, px(t) + 4, py(v) + 4, fill=GOLD, outline=PANEL_2, tags="hover")
            return (("line", int(mx)), time.strftime("%d %b %Y %H:%M", time.localtime(t)), TITLE,
                    [("Gold so far", engine.gold_short(v), GOLD_SOFT), ("Sessions so far", f"{i:,}", TEXT)])
        self.spots_at.append({"box": (x0, y0 - 8, x1, y1), "at": at})

    def _cards(self, x, y, w, h):
        d = self.data
        cards = [("Gold per hour", engine.gold_short(d["gph"]) if d["gph"] else "—", "gph", engine.gold_short),
                 ("Hours farmed", f"{d['dur'] / 3600:,.1f}", "dur", hm),
                 ("Sessions", f"{d['sessions']:,}", "sessions", lambda n: plural(n, "session")),
                 ("Active days", f"{d['days']:,}", "days", lambda n: plural(n, "day"))]
        cw, ch = (w - GAP) / 2, (h - GAP) / 2
        for i, (label, value, key, show) in enumerate(cards):
            bx, by = x + (i % 2) * (cw + GAP), y + (i // 2) * (ch + GAP)
            self.box(bx, by, cw, ch)
            self.text(bx + PAD, by + 18, label, self.f.small, MUTED)
            self.text(bx + PAD, by + 40, value, self.f.big, TEXT)
            bars = d["bars"]
            top = max(1, max(b[key] for b in bars))
            x0, base, tall = bx + PAD, by + ch - 8, ch - 70
            step = (cw - 2 * PAD) / len(bars)
            for n, b in enumerate(bars):
                bx0 = x0 + n * step
                tall_b = max(2, tall * b[key] / top) if b[key] else 1
                self.c.create_rectangle(bx0, base - tall_b, bx0 + max(1, step - 2), base, outline="",
                                        fill=GOLD_SOFT if b[key] else BORDER)
                if b["sessions"]:
                    title = day(b["from"]) if b["from"] == b["to"] else f"{day(b['from'])} to {day(b['to'])}"
                    self.spots_at.append({"box": (bx0, base - tall, bx0 + step, base + 1), "key": (key, n),
                                          "title": title, "lines": [(label, show(b[key]), GOLD_SOFT)]})

    def _spot_lines(self, r):
        return [("Gold", engine.gold_short(r["now"]), GOLD_SOFT), ("Of all your gold", f"{r['share'] * 100:.1f}%", TEXT),
                ("Gold per hour", engine.gold_short(r["gph"]) if r["gph"] else "—", TEXT), ("Time", hm(r["dur"]), TEXT),
                ("Sessions", f"{r['sessions']:,}", TEXT), "Click to open this spot."]

    @staticmethod
    def _sub(r):
        return " · ".join(v for v in (r["target"], r["kind"] if r["kind"] != "Dungeon" else "") if v)

    def _spots(self, x, y, w, h, n):
        d = self.data
        self.panel(x, y, w, h, "Where your gold comes from", "Your spots, ranked by the gold they made you.")
        rows, most = d["spots"], max(1, d["spots"][0]["now"])
        ry = y + 58
        for i, r in enumerate(rows[:n]):
            bx, bw = x + PAD, w - 2 * PAD
            self.bar(bx, ry, bw, 30, r["now"] / most, i == 0)
            img = self.icon(r["icon"], 22) if r["icon"] else self.icon("coin", 22)
            if img:
                self.c.create_image(bx + 6, ry + 4, image=img, anchor="nw")
            room = bw - 36 - 150
            name = self.fit(r["spot"], room, self.f.body)
            self.text(bx + 36, ry + 15, name)
            used = self.f.body.measure(name) + 10
            if self._sub(r) and room - used > 50:
                self.text(bx + 36 + used, ry + 15, self._sub(r), self.f.small, MUTED, width=room - used)
            self.text(bx + bw - 58, ry + 15, engine.gold_short(r["now"]), self.f.bold, GOLD_SOFT if i == 0 else TEXT, "e")
            self.text(bx + bw - 8, ry + 15, f"{r['share'] * 100:.0f}%" if r["share"] >= .1 else f"{r['share'] * 100:.1f}%",
                      self.f.small, MUTED, "e")
            self.spots_at.append({"box": (bx, ry, bx + bw, ry + 31), "key": ("spot", r["key"]), "title": r["spot"],
                                  "lines": self._spot_lines(r), "open": (r["key"], None)})
            ry += 34
        if len(rows) > n:
            rest = rows[n:]
            self.text(x + PAD + 6, ry + 10, f"+{plural(len(rest), 'more spot')} · "
                                            f"{engine.gold_short(sum(r['now'] for r in rest))}", self.f.small, MUTED)

    def _steady(self, x, y, w, h, n):
        d, c = self.data, self.c
        self.panel(x, y, w, h, "Consistency", "Gold per hour by session: box = middle half, dot = median.")
        rows = [r for r in d["spots"][:n]]
        have = [r["box"] for r in rows if r["box"]]
        if not have:
            self.text(x + w / 2, y + h / 2 + 20, "Shows spots with a session of 10 minutes or more.", fill=MUTED,
                      anchor="center", width=w - 2 * PAD)
            return
        marks = ticks(max(b["hi"] for b in have), 4)
        x0 = x + PAD + min(130, w * 0.3)
        x1, y0, y1 = x + w - PAD - 16, y + 58, y + h - 34

        def px(v):
            return x0 + (x1 - x0) * max(0, v) / marks[-1]
        every = 1
        while (x1 - x0) * every / (len(marks) - 1) < 56:
            every += 1
        for i, m in enumerate(marks):
            c.create_line(px(m), y0, px(m), y1, fill=BORDER)
            if i % every == 0:
                self.text(px(m), y1 + 16, axis_gold(m), self.f.small, MUTED, "center")
        for i, r in enumerate(rows):
            my, b = y0 + i * 34 + 15, r["box"]
            on = GOLD if i == 0 else "#a9a9b2"
            self.text(x0 - 10, my, r["spot"], self.f.small, TEXT, "e", width=x0 - x - PAD - 10)
            lines = [("Sessions of 10+ min", f"{b['n']:,}" if b else "0", TEXT)]
            if b:
                lines += [("Best", engine.gold_short(b["hi"]) + "/h", TEXT), ("Median", engine.gold_short(b["mid"]) + "/h",
                          GOLD_SOFT), ("Worst", engine.gold_short(b["lo"]) + "/h", TEXT)]
                if b["n"] >= 4:
                    lines.insert(3, ("Middle half", f"{engine.gold_short(b['q1'])} to {engine.gold_short(b['q3'])}", TEXT))
                    c.create_line(px(b["lo"]), my, px(b["hi"]), my, fill=MUTED)
                    for v in (b["lo"], b["hi"]):
                        c.create_line(px(v), my - 9, px(v), my + 9, fill=MUTED)
                    c.create_rectangle(px(b["q1"]), my - 9, px(b["q3"]), my + 9, outline=on if i == 0 else MUTED,
                                       fill=LEAD if i == 0 else BAR)
                    c.create_line(px(b["mid"]), my - 9, px(b["mid"]), my + 9, fill=on)
                else:                                    # too few for a box: every session as a ring
                    if b["n"] > 1:
                        c.create_line(px(b["lo"]), my, px(b["hi"]), my, fill=MUTED)
                    for v in b["values"]:
                        c.create_oval(px(v) - 4, my - 4, px(v) + 4, my + 4, outline=MUTED, fill=PANEL_2)
                    lines.append("The box shows from 4 sessions on; until then each ring is a session.")
                c.create_oval(px(b["mid"]) - 4, my - 4, px(b["mid"]) + 4, my + 4, fill=on, outline="")
            else:
                self.text(x0 + 8, my, "no session of 10 minutes or more yet", self.f.small, DIM, width=x1 - x0)
            self.spots_at.append({"box": (x + PAD, my - 15, x + w - PAD, my + 16), "key": ("box", r["key"]),
                                  "title": r["spot"], "lines": lines, "open": (r["key"], None)})

    def _records(self, y, w):
        r = self.data["records"]

        def when(t):
            return time.strftime("%d %b %Y", time.localtime(t))
        cards = [("Best session", engine.gold_short(r["session"]["now"]), r["session"]),
                 ("Best gold per hour", engine.gold_short(r["gph"]["gph"]) if r["gph"] else "—", r["gph"]),
                 ("Longest session", hm(r["long"]["dur"]), r["long"]),
                 ("Best day", engine.gold_short(r["day"]["now"]), None),
                 ("Longest streak", plural(r["streak"], "day"), None)]
        cols = ui.TileGrid.columns(w - 2 * PAD + GAP, 5, 190 + GAP)
        rows, ch = -(-5 // cols), 108
        h = 58 + rows * (ch + GAP) + 4
        self.panel(0, y, w, h, "Records", "Your personal bests in this period.")
        cw = (w - 2 * PAD - (cols - 1) * GAP) / cols
        for i, (label, value, o) in enumerate(cards):
            bx, by = PAD + (i % cols) * (cw + GAP), y + 58 + (i // cols) * (ch + GAP)
            self.box(bx, by, cw, ch, PANEL)
            self.text(bx + 12, by + 18, label, self.f.small, MUTED)
            self.text(bx + 12, by + 42, value, self.f.big, TEXT)
            if o:
                img = self.icon(o["icon"], 22) if o["icon"] else None
                if img:
                    self.c.create_image(bx + 12, by + 58, image=img, anchor="nw")
                self.text(bx + (40 if img else 12), by + 69, o["spot"], width=cw - 52)
                self.text(bx + 12, by + 92, when(o["t0"]), self.f.small, MUTED)
                self.spots_at.append({"box": (bx, by, bx + cw, by + ch), "key": ("rec", i), "title": label, "lines": [
                    ("Spot", o["spot"], TEXT), ("Gold", engine.gold_short(o["now"]), GOLD_SOFT), ("Time", hm(o["dur"]), TEXT),
                    ("Gold per hour", engine.gold_short(o["gph"]) if o["gph"] else "—", TEXT), "Click to open this session."],
                    "open": (o["key"], o["id"])})
            elif i == 3:
                self.text(bx + 12, by + 69, f"{plural(r['day']['sessions'], 'session')}, {hm(r['day']['dur'])}", fill=MUTED,
                          width=cw - 24)
                self.text(bx + 12, by + 92, day(r["day"]["day"]), self.f.small, MUTED)
            elif i == 4:
                self.text(bx + 12, by + 92, f"Current streak: {plural(r['current'], 'day')}", self.f.small, MUTED)
            else:
                self.text(bx + 12, by + 92, "needs a session of 10+ minutes", self.f.small, MUTED, width=cw - 24)
        return y + h

    def _drops(self, y, w):
        d = self.data
        drops = d["drops"][:DROPS]
        cols = max(1, min(3, int((w - 2 * PAD + GAP) // 290)))
        rows = max(1, -(-len(drops) // cols))
        h = 58 + rows * 54 + 8
        self.panel(0, y, w, h, "Top drops", "Your most valuable loot, at today's prices before the auction house's cut.")
        if not drops:
            self.text(w / 2, y + 80, "No drops worth gold yet.", fill=MUTED, anchor="center")
            return y + h
        cw = (w - 2 * PAD - (cols - 1) * GAP) / cols
        hours = d["dur"] / 3600
        for i, r in enumerate(drops):
            bx, by = PAD + (i % cols) * (cw + GAP), y + 58 + (i // cols) * 54
            self.bar(bx, by, cw, 48, r["now"] / drops[0]["now"], i == 0)
            self.text(bx + 18, by + 24, str(i + 1), self.f.small, MUTED, "center")
            img, color, name = self.icon(r["id"], 36), self.color(r["id"]), self.name(r)
            if img:
                self.c.create_image(bx + 37, by + 6, image=img, anchor="nw")
            self.c.create_rectangle(bx + 36, by + 5, bx + 73, by + 42, outline=color, fill="" if img else PANEL_2)
            gold = engine.gold_short(r["now"])
            self.text(bx + 84, by + 16, name, fill=color, width=cw - 84 - self.f.bold.measure(gold) - 24)
            self.text(bx + 84, by + 34, f"×{r['n']:,}", self.f.small, MUTED)
            self.text(bx + cw - 10, by + 24, gold, self.f.bold, GOLD_SOFT if i == 0 else TEXT, "e")
            self.spots_at.append({"box": (bx, by, bx + cw, by + 49), "key": ("drop", r["id"]), "title": name, "color": color,
                                  "lines": [("Worth now", gold, GOLD_SOFT), ("Each now", engine.gold_short(r["each_now"]), TEXT),
                                            ("Looted", f"{r['n']:,}", TEXT),
                                            ("Per hour farmed", f"{r['n'] / hours:,.1f}" if hours else "—", TEXT),
                                            ("Of all your gold", f"{r['share'] * 100:.1f}%", TEXT)]
                                  + ([] if r["listed"] else ["Not on the auction house now: the vendor's price."])})
        return y + h


class SpotCards(tk.Canvas):
    """The picked spot's name, time and sessions, and three cards (total gold, gold an hour, pace) with a line over its
    sessions (owner's ask, 1.59.0). Hovering shows a session, clicking picks it."""

    HEIGHT, TOP = 132, 34

    def __init__(self, parent, fonts, on_pick):
        super().__init__(parent, bg=PANEL, highlightthickness=0, height=self.HEIGHT)
        self.f, self.on_pick = fonts, on_pick
        self.title, self.t, self.sel, self.cards = "", None, None, []
        self.tip = ui.Tip(self, fonts)
        self.bind("<Configure>", lambda e: self.draw())
        self.bind("<Motion>", self._motion)
        self.bind("<Leave>", lambda e: self._clear())
        self.bind("<Button-1>", self._click)
        self.bind("<Unmap>", lambda e: self.tip.hide())

    def set(self, title, trend, sel=None):
        self.title, self.t, self.sel = title, trend, sel
        self.draw()

    def _clear(self):
        self.delete("hover")
        self.tip.hide()

    def draw(self):
        self.tip.hide()
        self.delete("all")
        self.cards = []
        w, t = self.winfo_width(), self.t
        if not t or w < 60:
            return
        x = 2
        self.create_text(x, 15, text=self.title, font=self.f.head, fill=TITLE, anchor="w")
        x += self.f.head.measure(self.title) + 14
        for icon, s in (("◷", hm(t["dur"])), ("☰", plural(t["sessions"], "session"))):
            s = f"{icon}  {s}"
            bw = self.f.bold.measure(s) + 20
            self.create_rectangle(x, 3, x + bw, 27, fill=PANEL_2, outline=BORDER)
            self.create_text(x + 10, 15, text=s, font=self.f.bold, fill=TEXT, anchor="w")
            x += bw + 8
        cw = (w - 2 * GAP) / 3
        for i, (label, value, key, show) in enumerate((
                ("Total gold earned", gold_long(t["now"]), "now", engine.gold_short),
                ("Average gold an hour", gold_long(t["gph"]) if t["gph"] else "—", "gph", engine.gold_short),
                (f"{t['pace_of']} an hour", f"{t['pace']:,.0f}" if t["pace"] else "—", "pace", lambda v: f"{v:,.0f}"))):
            self._card(i * (cw + GAP), cw, label, value, key, show)

    def _card(self, x, w, label, value, key, show):
        y, h = self.TOP, self.HEIGHT - self.TOP
        self.create_rectangle(x, y, x + w - 1, y + h - 1, fill=PANEL_2, outline=BORDER)
        pts = self.t["points"]
        vals = [p[key] or 0 for p in pts]
        top, tall, base = max(1, max(vals)), 34, y + h - 2
        x0, x1 = x + 1, x + w - 2
        at = [(x0 + (x1 - x0) * (i / (len(vals) - 1) if len(vals) > 1 else 0.5), base - 4 - (tall - 4) * max(0, v) / top)
              for i, v in enumerate(vals)]
        # eased between the sessions, so the line passes through each one
        curve = [(x0, at[0][1])]
        for (ax, ay), (bx, by) in zip(at, at[1:]):
            n = max(2, int((bx - ax) // 4))
            curve += [(ax + (bx - ax) * k / n, ay + (by - ay) * (3 * (k / n) ** 2 - 2 * (k / n) ** 3))
                      for k in range(1, n + 1)]
        curve.append((x1, at[-1][1]))
        self.create_polygon([v for p in [(x0, base)] + curve + [(x1, base)] for v in p], fill="#33290f", outline="")
        self.create_line([v for p in curve for v in p], fill=GOLD, width=2)
        if key == "now" and self.t["spent"]:
            room = w - 24 - self.f.big.measure(value) - 10
            note = next((s for s in (f"after {engine.gold_short(self.t['spent'])} of consumables",
                                     f"-{engine.gold_short(self.t['spent'])} used") if self.f.small.measure(s) <= room), "")
            self.create_text(x + w - 12, y + 42, text=note, font=self.f.small, fill=MUTED, anchor="e")
        self.create_text(x + 12, y + 16, text=label, font=self.f.small, fill=MUTED, anchor="w")
        self.create_text(x + 12, y + 40, text=value, font=self.f.big, fill=TEXT, anchor="w")
        for p, (px, py) in zip(pts, at):
            if p["id"] == self.sel or len(pts) == 1:
                self._dot(px, py)
        self.cards.append({"x": x, "w": w, "key": key, "label": label, "show": show, "at": at})

    def _dot(self, x, y, tag=""):
        self.create_oval(x - 4, y - 4, x + 4, y + 4, fill=GOLD, outline=PANEL_2, tags=tag)

    def _near(self, e):
        for c in self.cards:
            if c["x"] <= e.x < c["x"] + c["w"] and e.y >= self.TOP:
                return c, min(range(len(c["at"])), key=lambda i: abs(c["at"][i][0] - e.x))
        return None, None

    def _motion(self, e):
        c, i = self._near(e)
        self.delete("hover")
        self.configure(cursor="hand2" if c else "")
        if not c:
            self.tip.hide()
            return
        p = self.t["points"][i]
        self._dot(*c["at"][i], tag="hover")
        v = p[c["key"]]
        self.tip.show((c["key"], i), e.x_root, e.y_root, time.strftime("%d %b %Y %H:%M", time.localtime(p["t0"])), TITLE,
                      [({"now": "Gold", "gph": "Gold an hour"}.get(c["key"], c["label"]), c["show"](v) if v else "—",
                        GOLD_SOFT), ("Time", hm(p["dur"]), TEXT), "Click to see only this session."])

    def _click(self, e):
        c, i = self._near(e)
        if c:
            self._clear()
            self.on_pick(self.t["points"][i]["id"])
