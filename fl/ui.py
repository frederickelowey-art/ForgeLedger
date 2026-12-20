"""Dark, gold-accented widgets in the style of the in-game BiS addon UI."""
from __future__ import annotations

import tkinter as tk
import tkinter.font as tkfont
from tkinter import ttk

# ---------------------------------------------------------------- palette
BG = "#0e0e10"          # window
PANEL = "#16161a"       # panels
PANEL_2 = "#1d1d22"     # tiles, inputs
STRIPE = "#1a1a1e"
HOVER = "#24242a"
BORDER = "#2b2b31"
SEL = "#3a3018"         # selected row (warm gold tint)
TEXT = "#e6e6e6"
MUTED = "#8b8b93"
DIM = "#5c5c63"
GOLD = "#f5c400"
GOLD_SOFT = "#e8b64c"
TITLE = "#f3e2b3"
GOOD = "#4cd964"
BAD = "#ff5a5a"

CHIP = {  # filter chip accent squares
    "Alchemy": "#9b59f0",
    "Blacksmithing": "#f08c00",
    "Enchanting": "#c77dff",
    "Engineering": "#a0a0a0",
    "Leatherworking": "#b07040",
    "Tailoring": "#ff7eb6",
    "Mining": "#22b8cf",
    "Cooking": "#e0c040",
    "First Aid": "#e05050",
    "grind": "#22b8cf",
    "known": "#3fbf5f",
    "skill": "#3b82f6",
    "profit": "#f5c400",
    "selling": "#e0457b",
}
QUALITY = {"POOR": "#9d9d9d", "COMMON": "#ffffff", "UNCOMMON": "#1eff00", "RARE": "#3d9bff",
           "EPIC": "#b660ff", "LEGENDARY": "#ff8000", None: "#ffffff"}


class Fonts:
    def __init__(self, root):
        fams = set(tkfont.families(root))
        base = next((f for f in ("Segoe UI", "Inter", "DejaVu Sans") if f in fams), "TkDefaultFont")
        semi = next((f for f in ("Segoe UI Semibold", base) if f in fams), base)
        self.base = base
        self.body = tkfont.Font(root, family=base, size=10)
        self.small = tkfont.Font(root, family=base, size=9)
        self.bold = tkfont.Font(root, family=semi, size=10, weight="bold")
        self.head = tkfont.Font(root, family=semi, size=11, weight="bold")
        self.title = tkfont.Font(root, family=semi, size=15, weight="bold")
        self.big = tkfont.Font(root, family=semi, size=15, weight="bold")
        self.icon = tkfont.Font(root, family=base, size=17)


def style(root):
    s = ttk.Style(root)
    if "clam" in s.theme_names():
        s.theme_use("clam")
    root.configure(bg=BG)
    s.configure(".", background=PANEL, foreground=TEXT, fieldbackground=PANEL_2,
                bordercolor=BORDER, lightcolor=PANEL_2, darkcolor=PANEL_2, troughcolor=PANEL,
                selectbackground=SEL, selectforeground=TEXT, insertcolor=TEXT)
    s.configure("TFrame", background=PANEL)
    s.configure("Bg.TFrame", background=BG)
    s.configure("TLabel", background=PANEL, foreground=TEXT)
    s.configure("Muted.TLabel", background=PANEL, foreground=MUTED)
    s.configure("TEntry", fieldbackground=PANEL_2, foreground=TEXT, bordercolor=BORDER,
                lightcolor=BORDER, darkcolor=BORDER, padding=5)
    s.map("TEntry", bordercolor=[("focus", GOLD_SOFT)], lightcolor=[("focus", GOLD_SOFT)])
    s.configure("TSpinbox", fieldbackground=PANEL_2, foreground=TEXT, arrowcolor=MUTED,
                bordercolor=BORDER, background=PANEL_2, padding=4)
    s.configure("TCombobox", fieldbackground=PANEL_2, foreground=TEXT, arrowcolor=MUTED,
                background=PANEL_2, bordercolor=BORDER, padding=4)
    s.map("TCombobox", fieldbackground=[("readonly", PANEL_2)], foreground=[("readonly", TEXT)],
          selectbackground=[("readonly", PANEL_2)])
    root.option_add("*TCombobox*Listbox.background", PANEL_2)
    root.option_add("*TCombobox*Listbox.foreground", TEXT)
    root.option_add("*TCombobox*Listbox.selectBackground", SEL)
    s.configure("TRadiobutton", background=PANEL, foreground=TEXT, indicatorbackground=PANEL_2,
                indicatorforeground=GOLD, upperbordercolor=BORDER, lowerbordercolor=BORDER)
    s.map("TRadiobutton", background=[("active", PANEL)],
          indicatorbackground=[("pressed", PANEL_2), ("selected", PANEL_2)])
    s.configure("Vertical.TScrollbar", background=PANEL_2, troughcolor=PANEL, bordercolor=PANEL,
                arrowcolor=MUTED, lightcolor=PANEL_2, darkcolor=PANEL_2, gripcount=0)
    s.map("Vertical.TScrollbar", background=[("active", BORDER)])


# ---------------------------------------------------------------- small widgets
class Button(tk.Label):
    """Flat dark button with a gold hover, like the addon's toolbar buttons."""

    def __init__(self, parent, text, command, fonts, accent=False, **kw):
        bg = "#3a2f10" if accent else PANEL_2
        fg = GOLD if accent else TEXT
        super().__init__(parent, text=text, bg=bg, fg=fg, font=fonts.bold, padx=12, pady=6,
                         cursor="hand2", highlightthickness=1, highlightbackground=BORDER, **kw)
        self._bg, self.command = bg, command
        self.bind("<Enter>", lambda e: self.configure(bg=HOVER if not accent else "#4a3c14",
                                                      highlightbackground=GOLD_SOFT))
        self.bind("<Leave>", lambda e: self.configure(bg=self._bg, highlightbackground=BORDER))
        self.bind("<Button-1>", lambda e: self.command() if self.command and
                  str(self.cget("state")) != "disabled" else None)


class Chip(tk.Frame):
    """Toggle chip with a coloured square, like the Quest / Dungeon / Raid filters."""

    def __init__(self, parent, text, color, variable, fonts, command=None):
        super().__init__(parent, bg=PANEL_2, highlightthickness=1, highlightbackground=BORDER,
                         cursor="hand2")
        self.var, self.color, self.command = variable, color, command
        self.sq = tk.Canvas(self, width=10, height=10, bg=PANEL_2, highlightthickness=0)
        self.sq.pack(side="left", padx=(10, 6), pady=7)
        self.lbl = tk.Label(self, text=text, bg=PANEL_2, fg=TEXT, font=fonts.bold)
        self.lbl.pack(side="left", padx=(0, 12))
        for w in (self, self.sq, self.lbl):
            w.bind("<Button-1>", self.toggle)
        variable.trace_add("write", lambda *_: self.draw())
        self.draw()

    def toggle(self, _=None):
        self.var.set(not self.var.get())
        if self.command:
            self.command()

    def draw(self):
        on = bool(self.var.get())
        bg = "#24211a" if on else PANEL_2
        for w in (self, self.sq, self.lbl):
            w.configure(bg=bg)
        self.configure(highlightbackground=self.color if on else BORDER)
        self.lbl.configure(fg=TEXT if on else MUTED)
        self.sq.delete("all")
        self.sq.create_rectangle(1, 1, 9, 9, fill=self.color if on else DIM, outline="")


class Tile(tk.Frame):
    """Stat tile: big value, small label (like '205 +93 / Strength')."""

    def __init__(self, parent, label, fonts, width=150):
        super().__init__(parent, bg=PANEL_2, highlightthickness=1, highlightbackground=BORDER)
        self.v = tk.Label(self, text="—", bg=PANEL_2, fg=TEXT, font=fonts.big, anchor="w")
        self.v.pack(fill="x", padx=10, pady=(7, 0))
        self.l = tk.Label(self, text=label, bg=PANEL_2, fg=MUTED, font=fonts.small, anchor="w")
        self.l.pack(fill="x", padx=10, pady=(0, 7))

    def set(self, value, color=TEXT, label=None):
        self.v.configure(text=value, fg=color)
        if label is not None:
            self.l.configure(text=label)


class Flow(tk.Frame):
    """Lays its widgets out left to right, wrapping onto new lines when the row is full."""

    def __init__(self, parent, gap=6, bg=PANEL):
        super().__init__(parent, bg=bg, height=1)
        self.items, self.gap = [], gap
        self.bind("<Configure>", self._flow)

    def add(self, widget):
        self.items.append(widget)
        self.after_idle(self._flow)
        return widget

    def _flow(self, _=None):
        if not self.items:
            return
        width = max(self.winfo_width(), 200)
        h = max(w.winfo_reqheight() for w in self.items) + self.gap
        x = y = 0
        for w in self.items:
            ww = w.winfo_reqwidth() + self.gap
            if x and x + ww > width:
                x, y = 0, y + h
            w.place(x=x, y=y)
            x += ww
        if int(self.cget("height")) != y + h:
            self.configure(height=y + h)


class Section(tk.Frame):
    """Header with a gold accent bar: 'Quest  top 10 of 34 usable'."""

    def __init__(self, parent, title, fonts, sub="", color=GOLD, bg=PANEL):
        super().__init__(parent, bg=bg)
        tk.Frame(self, bg=color, width=3).pack(side="left", fill="y", padx=(0, 8))
        self.t = tk.Label(self, text=title, bg=bg, fg=TEXT, font=fonts.head)
        self.t.pack(side="left")
        self.s = tk.Label(self, text=sub, bg=bg, fg=MUTED, font=fonts.body)
        self.s.pack(side="left", padx=8)


class NavButton(tk.Frame):
    def __init__(self, parent, icon, text, fonts, command):
        super().__init__(parent, bg=BG, cursor="hand2")
        self.command = command
        self.i = tk.Label(self, text=icon, bg=BG, fg=MUTED, font=fonts.icon)
        self.i.pack(pady=(10, 0))
        self.t = tk.Label(self, text=text, bg=BG, fg=MUTED, font=fonts.bold)
        self.t.pack(pady=(0, 10))
        for w in (self, self.i, self.t):
            w.bind("<Button-1>", lambda e: self.command())

    def active(self, on):
        bg = "#1a1710" if on else BG
        for w in (self, self.i, self.t):
            w.configure(bg=bg)
        self.i.configure(fg=GOLD if on else MUTED)
        self.t.configure(fg=TEXT if on else MUTED)


# ---------------------------------------------------------------- table
class Table(tk.Frame):
    """Fast, virtualised dark table with per-cell colours and section header rows.

    columns: [(key, title, width, anchor 'w'|'e', stretch bool)]
    rows:    {"iid":..., "cells": [(text, color), ...]}  or
             {"section": title, "sub": text, "color": bar colour}
    """

    ROW_H = 28

    def __init__(self, parent, columns, fonts, on_select=None, on_double=None, on_sort=None):
        super().__init__(parent, bg=PANEL)
        self.cols, self.f = columns, fonts
        self.on_select, self.on_double, self.on_sort = on_select, on_double, on_sort
        self.rows, self.sel, self.hover = [], None, None
        self.sort_key, self.sort_desc = None, False
        self.head = tk.Canvas(self, height=30, bg=PANEL, highlightthickness=0)
        self.head.pack(fill="x")
        # sideways scrollbar, shown only when the columns are wider than the window
        self.hsb = ttk.Scrollbar(self, orient="horizontal", command=self._xview)
        self.left = 0.0
        body = tk.Frame(self, bg=PANEL)
        body.pack(fill="both", expand=True)
        self._body = body
        self.c = tk.Canvas(body, bg=PANEL, highlightthickness=0)
        self.sb = ttk.Scrollbar(body, orient="vertical", command=self._yview)
        self.sb.pack(side="right", fill="y")
        self.c.pack(side="left", fill="both", expand=True)
        self.top = 0.0
        self.c.bind("<Configure>", lambda e: self.redraw())
        self.c.bind("<Motion>", self._motion)
        self.c.bind("<Leave>", lambda e: self._set_hover(None))
        self.c.bind("<Button-1>", self._click)
        self.c.bind("<Double-1>", self._double)
        for w in (self.c, self.head):
            w.bind("<Shift-MouseWheel>", lambda e: self._hscroll(-60 if e.delta > 0 else 60))
            w.bind("<MouseWheel>", self._wheel)
            w.bind("<Button-4>", lambda e: self._scroll(-3))
            w.bind("<Button-5>", lambda e: self._scroll(3))
        self.head.bind("<Button-1>", self._head_click)

    # layout -----------------------------------------------------------
    def _widths(self):
        total = max(self.c.winfo_width(), 200)
        fixed = sum(w for _, _, w, _, s in self.cols if not s)
        stretch = [c for c in self.cols if c[4]]
        extra = total - fixed - sum(c[2] for c in stretch)  # may be negative on narrow windows
        out = []
        for key, title, w, anchor, s in self.cols:
            out.append(max(110, w + extra // len(stretch)) if s and stretch else w)
        return out

    def _xs(self):
        xs, x = [], -self.left
        for w in self._widths():
            xs.append((x, x + w))
            x += w
        return xs

    # data -------------------------------------------------------------
    def set_rows(self, rows, keep_selection=True):
        self.rows = rows
        if not keep_selection or not any(r.get("iid") == self.sel for r in rows):
            self.sel = None
        self.top = min(self.top, max(0, len(rows) * self.ROW_H - self.c.winfo_height()))
        self.redraw()

    def set_sort(self, key, desc):
        self.sort_key, self.sort_desc = key, desc

    def select(self, iid):
        self.sel = iid
        self.redraw()
        if self.on_select:
            self.on_select(iid)

    # drawing ----------------------------------------------------------
    def _fit_width(self):
        """Show the sideways scrollbar when the columns don't fit, and keep the offset valid."""
        full, seen = sum(self._widths()), max(self.c.winfo_width(), 1)
        if full > seen + 1:
            if not self.hsb.winfo_ismapped():
                self.hsb.pack(side="bottom", fill="x", before=self._body)
            self.left = max(0.0, min(self.left, full - seen))
            self.hsb.set(self.left / full, (self.left + seen) / full)
        else:
            self.left = 0.0
            if self.hsb.winfo_ismapped():
                self.hsb.pack_forget()

    def _hscroll(self, px):
        self.left += px
        self.redraw()

    def _xview(self, *args):
        full = sum(self._widths())
        if args[0] == "moveto":
            self.left = float(args[1]) * full
        elif args[0] == "scroll":
            self.left += int(args[1]) * (self.c.winfo_width() if args[2] == "pages" else 60)
        self.redraw()

    def redraw(self):
        self._fit_width()
        self._draw_head()
        c = self.c
        c.delete("all")
        h = max(c.winfo_height(), 1)
        xs = self._xs()
        first = int(self.top // self.ROW_H)
        last = min(len(self.rows), first + h // self.ROW_H + 2)
        y0 = -(self.top % self.ROW_H)
        right = xs[-1][1] if xs else c.winfo_width()
        for i in range(first, last):
            r = self.rows[i]
            y = y0 + (i - first) * self.ROW_H
            if "section" in r:
                c.create_rectangle(0, y, right, y + self.ROW_H, fill=PANEL, outline="")
                c.create_rectangle(6, y + 7, 9, y + self.ROW_H - 5, fill=r.get("color", GOLD),
                                   outline="")
                tid = c.create_text(16, y + self.ROW_H / 2 + 1, text=r["section"], anchor="w",
                                    fill=TEXT, font=self.f.head)
                x2 = c.bbox(tid)[2] + 10
                c.create_text(x2, y + self.ROW_H / 2 + 1, text=r.get("sub", ""), anchor="w",
                              fill=MUTED, font=self.f.body)
                continue
            bg = SEL if r.get("iid") == self.sel else HOVER if i == self.hover else \
                (r.get("bg") or (STRIPE if r.get("stripe") else PANEL))
            c.create_rectangle(0, y, right, y + self.ROW_H - 1, fill=bg, outline="")
            if r.get("iid") == self.sel:
                c.create_rectangle(0, y, 3, y + self.ROW_H - 1, fill=GOLD, outline="")
            elif r.get("mark"):                           # a colored left edge (e.g. Arbitrage deals)
                c.create_rectangle(0, y, 3, y + self.ROW_H - 1, fill=r["mark"], outline="")
            for (x1, x2), col, (text, color) in zip(xs, self.cols, r["cells"]):
                text = self._fit(str(text), x2 - x1 - 16, self.f.body)
                if col[3] == "e":
                    c.create_text(x2 - 8, y + self.ROW_H / 2, text=text, anchor="e",
                                  fill=color or TEXT, font=self.f.body)
                else:
                    c.create_text(x1 + 8, y + self.ROW_H / 2, text=text, anchor="w",
                                  fill=color or TEXT, font=self.f.body)
        total = max(1, len(self.rows) * self.ROW_H)
        self.sb.set(self.top / total, min(1.0, (self.top + h) / total))

    def _draw_head(self):
        hc = self.head
        hc.delete("all")
        w = max(self.c.winfo_width(), 200)
        hc.create_rectangle(0, 0, w + 30, 30, fill=PANEL, outline="")
        hc.create_line(0, 29, w + 30, 29, fill=BORDER)
        for (x1, x2), (key, title, _, anchor, _) in zip(self._xs(), self.cols):
            if key == self.sort_key:
                title += "  ▼" if self.sort_desc else "  ▲"
            color = GOLD_SOFT if key == self.sort_key else MUTED
            if anchor == "e":
                hc.create_text(x2 - 8, 15, text=title, anchor="e", fill=color, font=self.f.bold)
            else:
                hc.create_text(x1 + 8, 15, text=title, anchor="w", fill=color, font=self.f.bold)

    def _fit(self, text, width, font):
        if width <= 0 or font.measure(text) <= width:
            return text
        while text and font.measure(text + "…") > width:
            text = text[:-1]
        return text + "…"

    # events -----------------------------------------------------------
    def _row_at(self, y):
        i = int((y + self.top) // self.ROW_H)
        return i if 0 <= i < len(self.rows) else None

    def _set_hover(self, i):
        if i != self.hover:
            self.hover = i
            self.redraw()

    def _motion(self, e):
        self._set_hover(self._row_at(e.y))

    def _click(self, e):
        i = self._row_at(e.y)
        if i is not None and "iid" in self.rows[i]:
            self.select(self.rows[i]["iid"])

    def _double(self, e):
        i = self._row_at(e.y)
        if i is not None and "iid" in self.rows[i] and self.on_double:
            self.on_double(self.rows[i]["iid"])

    def _head_click(self, e):
        for (x1, x2), col in zip(self._xs(), self.cols):
            if x1 <= e.x < x2 and self.on_sort:
                self.on_sort(col[0])

    def _scroll(self, rows):
        h = self.c.winfo_height()
        self.top = max(0, min(self.top + rows * self.ROW_H, len(self.rows) * self.ROW_H - h))
        self.top = max(0, self.top)
        self.redraw()

    def _wheel(self, e):
        self._scroll(-3 if e.delta > 0 else 3)

    def _yview(self, *args):
        h = self.c.winfo_height()
        total = len(self.rows) * self.ROW_H
        if args[0] == "moveto":
            self.top = float(args[1]) * total
        elif args[0] == "scroll":
            step = int(args[1]) * (h if args[2] == "pages" else self.ROW_H)
            self.top += step
        self.top = max(0, min(self.top, max(0, total - h)))
        self.redraw()
