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

    def __init__(self, parent, label, fonts, width=150, name=None):
        """name: a heading that stays above the value (the label below it then changes freely)."""
        super().__init__(parent, bg=PANEL_2, highlightthickness=1, highlightbackground=BORDER)
        if name:
            tk.Label(self, text=name, bg=PANEL_2, fg=GOLD_SOFT, font=fonts.small, anchor="w").pack(
                fill="x", padx=10, pady=(6, 0))
        self.v = tk.Label(self, text="—", bg=PANEL_2, fg=TEXT, font=fonts.big, anchor="w")
        self.v.pack(fill="x", padx=10, pady=(7, 0))
        self.l = tk.Label(self, text=label, bg=PANEL_2, fg=MUTED, font=fonts.small, anchor="w")
        self.l.pack(fill="x", padx=10, pady=(0, 7))

    def set(self, value, color=TEXT, label=None):
        self.v.configure(text=value, fg=color)
        if label is not None:
            self.l.configure(text=label)


class TileGrid(tk.Frame):
    """Tiles in equal columns: as many a row as fit without cutting a value off, the rest on further rows, evenly
    (8 tiles: 8, 4 + 4 or 3 + 3 + 2). Long labels under the values wrap."""

    def __init__(self, parent, least=130, gap=8, bg=PANEL):
        super().__init__(parent, bg=bg)
        self.tiles, self.least, self.gap, self.was = [], least, gap, None
        self.bind("<Configure>", lambda e: self.arrange())

    def add(self, tile):
        self.tiles.append(tile)
        return tile

    @staticmethod
    def columns(width, count, need):
        """How many columns: what fits, then evened out over the rows that takes."""
        fit = max(1, min(count, int(width // need)))
        rows = -(-count // fit)
        return -(-count // rows)

    def arrange(self):
        width = self.winfo_width()
        if not self.tiles or width < 50:
            return
        need = max([self.least] + [t.v.winfo_reqwidth() + 24 for t in self.tiles]) + self.gap
        n = self.columns(width + self.gap, len(self.tiles), need)
        each = (width + self.gap) // n - self.gap
        if (n, each) == self.was:
            return
        self.was = (n, each)
        for i in range(len(self.tiles)):
            self.columnconfigure(i, weight=1 if i < n else 0, uniform="t" if i < n else "")
        for i, t in enumerate(self.tiles):
            t.l.configure(wraplength=max(60, each - 24), justify="left")
            t.grid(row=i // n, column=i % n, sticky="nsew", padx=(0 if i % n == 0 else self.gap, 0),
                   pady=(0 if i < n else self.gap, 0))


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
    A row may also have "icon", "bold", "indent" (pixels before the first column) and "note" (grey text after the
    first column's).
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
                img = r.get("icon")
                if img:
                    c.create_image(16, y + 3, image=img, anchor="nw")
                tid = c.create_text(44 if img else 16, y + self.ROW_H / 2 + 1, text=r["section"], anchor="w",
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
            indent, font = r.get("indent", 0), self.f.bold if r.get("bold") else self.f.body
            icon = r.get("icon")                          # a small picture before the first column's text
            if icon:
                c.create_image(xs[0][0] + 8 + indent, y + 3, image=icon, anchor="nw")
            for n, ((x1, x2), col, (text, color)) in enumerate(zip(xs, self.cols, r["cells"])):
                if n == 0:
                    x1 += indent + (28 if icon else 0)
                text = self._fit(str(text), x2 - x1 - 16, font)
                if n == 0 and r.get("note"):
                    x3 = x1 + 18 + font.measure(text)
                    c.create_text(x3, y + self.ROW_H / 2, anchor="w", fill=MUTED, font=self.f.body,
                                  text=self._fit(r["note"], x2 - x3 - 8, self.f.body))
                if col[3] == "e":
                    c.create_text(x2 - 8, y + self.ROW_H / 2, text=text, anchor="e",
                                  fill=color or TEXT, font=font)
                else:
                    c.create_text(x1 + 8, y + self.ROW_H / 2, text=text, anchor="w",
                                  fill=color or TEXT, font=font)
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


class Tip:
    """A small pop-up beside the mouse: a title and "label ... value" lines, in the panel style."""

    def __init__(self, parent, fonts):
        self.parent, self.f, self.w, self.key = parent, fonts, None, None

    def show(self, key, x, y, title, color, lines):
        """key: what it's about; the window is only rebuilt when that changes. lines: (label, value, color) or
        a plain string (a note)."""
        if key != self.key or not self.w:
            self.hide()
            self.key = key
            w = self.w = tk.Toplevel(self.parent)
            w.wm_overrideredirect(True)
            w.attributes("-topmost", True)
            w.configure(bg=BORDER)
            box = tk.Frame(w, bg=PANEL_2)
            box.pack(padx=1, pady=1)
            tk.Label(box, text=title, bg=PANEL_2, fg=color, font=self.f.head, anchor="w").grid(
                row=0, column=0, columnspan=2, sticky="w", padx=10, pady=(8, 4))
            for i, ln in enumerate(lines, 1):
                if isinstance(ln, str):
                    tk.Label(box, text=ln, bg=PANEL_2, fg=DIM, font=self.f.small, anchor="w", justify="left",
                             wraplength=300).grid(row=i, column=0, columnspan=2, sticky="w", padx=10, pady=(4, 0))
                    continue
                tk.Label(box, text=ln[0], bg=PANEL_2, fg=MUTED, font=self.f.body, anchor="w").grid(
                    row=i, column=0, sticky="w", padx=(10, 24))
                tk.Label(box, text=ln[1], bg=PANEL_2, fg=ln[2], font=self.f.body, anchor="e").grid(
                    row=i, column=1, sticky="e", padx=(0, 10))
            tk.Frame(box, bg=PANEL_2, height=8).grid(row=len(lines) + 1, column=0)
            w.update_idletasks()
        w = self.w
        tw, th = w.winfo_reqwidth(), w.winfo_reqheight()
        root = self.parent.winfo_toplevel()
        right = root.winfo_rootx() + root.winfo_width()
        bottom = root.winfo_rooty() + root.winfo_height()
        x = x + 16 if x + 16 + tw <= right else x - tw - 12
        y = y + 18 if y + 18 + th <= bottom else max(0, y - th - 12)
        w.geometry(f"+{int(x)}+{int(y)}")

    def hide(self):
        if self.w:
            self.w.destroy()
        self.w, self.key = None, None


class RunTable(tk.Frame):
    """One row per run and a column per item, headed by the item's icon (owner's ask, 1.56.0). The text columns
    at the left stay put, the icon columns scroll sideways under them; the average row stays on top.

    left:  [(key, title, width)]
    icons: [{"key", "img" (PhotoImage or None), "label" (short text without a picture), "color" (its border)}]
    rows, avg: {"iid", "left": [(text, color)], "cells": {icon key: (text, color)}}
    on_tip(column key, iid or None, "avg" for the average) -> (title, color, lines) or None."""

    ROW_H, HEAD_H, COL_W, ICON = 32, 46, 48, 36

    def __init__(self, parent, left, fonts, on_select=None, on_sort=None, on_tip=None):
        super().__init__(parent, bg=PANEL)
        self.leftcols, self.f = left, fonts
        self.on_select, self.on_sort, self.on_tip = on_select, on_sort, on_tip
        self.icons, self.rows, self.avg = [], [], None
        self.sel, self.hover, self.col = None, None, None
        self.sort_key, self.sort_desc = None, True
        self.x, self.top = 0.0, 0.0
        self.fixed = sum(c[2] for c in left)
        self.hsb = ttk.Scrollbar(self, orient="horizontal", command=self._xview)
        self.head = tk.Canvas(self, height=self.HEAD_H + self.ROW_H + 3, bg=PANEL, highlightthickness=0)
        self.head.pack(fill="x", side="top")
        body = self._body = tk.Frame(self, bg=PANEL)
        body.pack(fill="both", expand=True, side="top")
        self.sb = ttk.Scrollbar(body, orient="vertical", command=self._yview)
        self.sb.pack(side="right", fill="y")
        self.c = tk.Canvas(body, bg=PANEL, highlightthickness=0)
        self.c.pack(side="left", fill="both", expand=True)
        self.tip = Tip(self, fonts)
        self.c.bind("<Configure>", lambda e: self.redraw())
        self.c.bind("<Button-1>", self._click)
        self.head.bind("<Button-1>", self._head_click)
        for w in (self.c, self.head):
            w.bind("<Motion>", self._motion)
            w.bind("<Leave>", self._leave)
            w.bind("<Shift-MouseWheel>", lambda e: self._side(-self.COL_W if e.delta > 0 else self.COL_W))
            w.bind("<MouseWheel>", self._wheel)
        self.bind("<Unmap>", lambda e: self.tip.hide())

    def set(self, icons, rows, avg, sort_key, desc, sel=None, left=None):
        if left and left != self.leftcols:
            self.leftcols, self.fixed = left, sum(c[2] for c in left)
        self.icons, self.rows, self.avg = icons, rows, avg
        self.sort_key, self.sort_desc, self.sel = sort_key, desc, sel
        self.tip.hide()
        self.redraw()

    # drawing
    def redraw(self):
        full, seen = len(self.icons) * self.COL_W, max(1, self.c.winfo_width() - self.fixed)
        self.x = max(0.0, min(self.x, full - seen))
        if full > seen:
            if not self.hsb.winfo_ismapped():
                self.hsb.pack(side="bottom", fill="x", before=self.head)
            self.hsb.set(self.x / full, min(1.0, (self.x + seen) / full))
        elif self.hsb.winfo_ismapped():
            self.hsb.pack_forget()
        h = max(1, self.c.winfo_height())
        total = len(self.rows) * self.ROW_H
        self.top = max(0, min(self.top, total - h))
        self.sb.set(self.top / max(1, total), min(1.0, (self.top + h) / max(1, total)))
        self._draw_head()
        c = self.c
        c.delete("all")
        first = int(self.top // self.ROW_H)
        for i in range(first, min(len(self.rows), first + h // self.ROW_H + 2)):
            r = self.rows[i]
            bg = SEL if r["iid"] == self.sel else HOVER if i == self.hover else STRIPE if i % 2 else PANEL
            self._row(c, i * self.ROW_H - self.top, r, bg, r["iid"] == self.sel, self.f.body)

    def _row(self, c, y, r, bg, mark, font):
        w = max(c.winfo_width(), 200)
        mid = y + self.ROW_H / 2
        c.create_rectangle(0, y, w, y + self.ROW_H - 1, fill=bg, outline="")
        for n, ic in enumerate(self.icons):
            x = self.fixed + n * self.COL_W - self.x
            if x + self.COL_W <= self.fixed or x > w:
                continue
            text, color = r["cells"].get(ic["key"]) or ("—", DIM)
            c.create_text(x + self.COL_W / 2, mid, text=text, fill=color, font=font)
        c.create_rectangle(0, y, self.fixed, y + self.ROW_H - 1, fill=bg, outline="")
        if mark:
            c.create_rectangle(0, y, 3, y + self.ROW_H - 1, fill=GOLD, outline="")
        x = 0
        for n, ((_, _, cw), (text, color)) in enumerate(zip(self.leftcols, r["left"])):
            if n == 0:
                c.create_text(x + 10, mid, text=text, fill=color, font=font, anchor="w")
            else:
                c.create_text(x + cw - 10, mid, text=text, fill=color, font=font, anchor="e")
            x += cw

    def _draw_head(self):
        c = self.head
        c.delete("all")
        w = max(c.winfo_width(), 200)
        for n, ic in enumerate(self.icons):
            x = self.fixed + n * self.COL_W - self.x
            if x + self.COL_W <= self.fixed or x > w:
                continue
            x0, y0 = x + (self.COL_W - self.ICON) / 2, 4
            if ic.get("img"):
                c.create_image(x0, y0, image=ic["img"], anchor="nw")
            else:
                c.create_rectangle(x0, y0, x0 + self.ICON, y0 + self.ICON, fill=PANEL_2, outline="")
                c.create_text(x0 + self.ICON / 2, y0 + self.ICON / 2, text=ic.get("label", "?"), fill=MUTED,
                              font=self.f.small)
            on = ic["key"] in (self.sort_key, self.col)
            c.create_rectangle(x0 - 1, y0 - 1, x0 + self.ICON, y0 + self.ICON, width=2 if on else 1,
                               outline=GOLD if on else ic.get("color") or BORDER)
        c.create_rectangle(0, 0, self.fixed, self.HEAD_H, fill=PANEL, outline="")
        x = 0
        for n, (key, title, cw) in enumerate(self.leftcols):
            on = key == self.sort_key
            title += ("  ▼" if self.sort_desc else "  ▲") if on else ""
            c.create_text(x + 10 if n == 0 else x + cw - 10, self.HEAD_H / 2, text=title, font=self.f.bold,
                          fill=GOLD_SOFT if on else MUTED, anchor="w" if n == 0 else "e")
            x += cw
        if self.avg:
            self._row(c, self.HEAD_H, self.avg, "#26231a", False, self.f.bold)
        c.create_line(0, self.HEAD_H + self.ROW_H, w, self.HEAD_H + self.ROW_H, fill=GOLD_SOFT)

    # events
    def _left_at(self, x):
        for key, _, cw in self.leftcols:
            if 0 <= x < cw:
                return key
            x -= cw
        return None

    def _icon_at(self, x):
        if x < self.fixed:
            return None
        n = int((x - self.fixed + self.x) // self.COL_W)
        return self.icons[n]["key"] if 0 <= n < len(self.icons) else None

    def _motion(self, e):
        body = e.widget is self.c
        i = int((e.y + self.top) // self.ROW_H) if body else None
        i = i if i is not None and 0 <= i < len(self.rows) else None
        col = self._icon_at(e.x) or self._left_at(e.x)
        if (i, col) != (self.hover, self.col):
            self.hover, self.col = i, col
            self.redraw()
        which = self.rows[i]["iid"] if i is not None else None
        tip = self.on_tip(col, which) if (col and self.on_tip and (i is not None or not body)) else None
        if tip:
            self.tip.show((col, which), e.x_root, e.y_root, *tip)
        else:
            self.tip.hide()

    def _leave(self, _e):
        self.tip.hide()
        self.hover = self.col = None
        self.redraw()

    def _click(self, e):
        i = int((e.y + self.top) // self.ROW_H)
        if 0 <= i < len(self.rows) and self.on_select:
            self.on_select(self.rows[i]["iid"])

    def _head_click(self, e):
        if e.y > self.HEAD_H:
            if self.avg and self.on_select:
                self.on_select(None)
            return
        key = self._icon_at(e.x) or self._left_at(e.x)
        if key and self.on_sort:
            self.on_sort(key)

    def _side(self, px):
        self.tip.hide()
        self.x += px
        self.redraw()

    def _wheel(self, e):
        self.tip.hide()
        if len(self.rows) * self.ROW_H <= self.c.winfo_height():     # nothing to scroll down to: go sideways
            self._side(-self.COL_W if e.delta > 0 else self.COL_W)
            return
        self.top += -2 * self.ROW_H if e.delta > 0 else 2 * self.ROW_H
        self.redraw()

    def _xview(self, *args):
        full, seen = len(self.icons) * self.COL_W, max(1, self.c.winfo_width() - self.fixed)
        if args[0] == "moveto":
            self.x = float(args[1]) * full
        else:
            self.x += int(args[1]) * (seen if args[2] == "pages" else self.COL_W)
        self.redraw()

    def _yview(self, *args):
        if args[0] == "moveto":
            self.top = float(args[1]) * len(self.rows) * self.ROW_H
        else:
            self.top += int(args[1]) * (self.c.winfo_height() if args[2] == "pages" else self.ROW_H)
        self.redraw()
