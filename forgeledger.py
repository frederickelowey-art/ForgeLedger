"""ForgeLedger: which crafts make money on your WoW Forever auction house.

Run:  python forgeledger.py   (or double-click "Start ForgeLedger.bat" on Windows)
Needs Python 3.10+ (tkinter comes with the python.org installer on Windows).
"""
from __future__ import annotations

import csv
import math
import queue
import re
import threading
import time
import tkinter as tk
import traceback
import webbrowser
from pathlib import Path
from tkinter import filedialog, messagebox, ttk

import os
import sys

from fl import addon as addon_mod
from fl import craftlog, engine, gathering, leveling, shortcut, store, ui, updater, whatstraining
from fl import arbitrage
from fl import flips as flips_mod
from fl import grind as grind_mod
from fl import farmview
from fl import icons as icons_mod
from fl import ledger as ledger_mod
from fl import rares
from fl import everlook, orespots, terrain as terrain_mod, tkgg
from fl import umbral as umbral_mod
from fl import zephras as zephras_mod
from fl.ui import (BAD, BG, BORDER, DIM, GOLD, GOLD_SOFT, GOOD, MUTED, PANEL, PANEL_2, QUALITY,
                   TEXT, TITLE)

APP = "ForgeLedger"
STEADY = 1.25
# Arbitrage highlighting (1.50.0): (row tint, accent) for a deal and a big deal (arbitrage.deal)
DEAL_COLORS = {1: ("#1b2419", "#7fd67f"), 2: ("#262a14", "#ffd84a")}   # Arbitrage: a selling price within 25% of its 7-day median daily low counts as steady (= arbitrage.SPIKE)
QUICK_HOURS = 6    # "Quick sale": the next sale at market price comes within this many hours
QUICK_RATE = 0.6   # ...and at least this share of listings sell (TSM)
SOURCE_ROWS = 5    # vendors/quests/drops listed per kind under "Where to get it"
SKILL_ORANGE, SKILL_YELLOW, SKILL_GREEN, SKILL_GRAY = "#ff8040", "#ffff00", "#40c040", "#808080"
DETAIL_WRAP = 296  # text width in the detail panel, leaving room for its scrollbar
ADDON_POLL_MS = 10_000  # how often the app looks for scans the in-game addon saved
UPDATE_CHECK_MINUTES = 10  # GitHub allows 60 unauthenticated checks an hour; this uses 6


# ------------------------------------------------------------------ helpers
def parse_money(text: str):
    """'1g 20s 5c', '1g20s', '35s', '120' (copper) -> copper."""
    t = text.strip().lower().replace(" ", "")
    if not t:
        return None
    if re.fullmatch(r"\d+", t):
        return int(t)
    m = re.fullmatch(r"(?:(\d+(?:\.\d+)?)g)?(?:(\d+)s)?(?:(\d+)c)?", t)
    if not m or not any(m.groups()):
        return None
    g, s, c = m.groups()
    return int(round(float(g or 0) * 10000)) + int(s or 0) * 100 + int(c or 0)


def ago(ts):
    if not ts:
        return "never"
    mins = int((time.time() - ts) / 60)
    if mins < 1:
        return "just now"
    if mins < 120:
        return f"{mins} min ago"
    return f"{mins // 60} h ago" if mins < 2880 else f"{mins // 1440} days ago"


PROF_SHORT = {"Alchemy": "Alch", "Blacksmithing": "BS", "Enchanting": "Ench",
              "Engineering": "Eng", "Leatherworking": "LW", "Tailoring": "Tail",
              "Mining": "Mine", "Cooking": "Cook", "First Aid": "FA"}


def hms(secs):
    """Seconds -> "1 h 20 m 24 s" (zero parts left out; "0 s" for nothing)."""
    secs = int(round(secs or 0))
    h, rest = divmod(secs, 3600)
    m, s = divmod(rest, 60)
    parts = [f"{h} h" if h else "", f"{m} m" if m else "", f"{s} s" if s or not (h or m) else ""]
    return " ".join(p for p in parts if p)


def req_text(rec):
    req = rec.get("required_skill")
    if req is None:
        return "?"
    return f"~{req}" if rec.get("required_estimated") else str(req)


def startup_text(r):
    if r["startup"]:
        return engine.gold_short(r["startup"])
    if r["plan_owned"]:
        return "owned"
    return "not on AH" if r["recipe"].get("plan_item_id") else ""


def breakeven_text(r):
    if not r["startup"]:
        return ""
    if r["breakeven"]:
        return str(r["breakeven"])
    return "never" if r["profit"] is not None else "—"


def money_color(v):
    if v is None:
        return DIM
    return GOOD if v > 0 else BAD if v < 0 else TEXT


class App(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title(f"{APP} · Forever Crafting")
        self.geometry("1440x860")
        self.minsize(1180, 680)
        ui.style(self)
        self._set_icon()
        self.f = ui.Fonts(self)
        self.settings = store.load_settings()
        self.recipes = store.load_recipes()
        self.prices = store.load_prices()
        self.umbral = store.load_umbral()
        self.rows, self.row_by_id, self.houses = [], {}, []
        self.caps, self.solo, self.session, self.casts_known = {}, {}, {}, 0
        self._source_fetching, self._source_errors = set(), {}
        self.msgs: queue.Queue = queue.Queue()
        self.busy = False
        self.sort = {"crafts": ("profit", True), "recipes": ("req", False), "plan": ("gold", True),
                     "gathering": ("need", False), "ledger": ("revenue", True),
                     "market": ("sold", True), "grind": ("gph_now", True),
                     "grind_items": ("now", True), "grind_src": ("now", True), "grind_runs": ("t0", True), "arb": ("profit", True),
                     "flips": ("t", True), "flips_open": ("t", True)}
        self.selected = None
        self.remote_version = None
        self.current_was, self.level = None, None
        self.wt = whatstraining.load(self.settings)
        self.leveling_data = store.load_leveling()
        self.ores = store.load_ores()
        self.history = {}                     # price history, see compute
        self.item_index = store.load_item_index().get("items") or {}
        self.ledger_names = (ledger_mod.load() or {}).get("names") or {}

        self._build_header()
        main = tk.Frame(self, bg=BG)
        main.pack(fill="both", expand=True, padx=8, pady=(0, 8))
        self.nav = tk.Frame(main, bg=BG, width=96)
        self.nav.pack(side="right", fill="y", padx=(8, 0))
        self.detail = tk.Frame(main, bg=PANEL, width=350, highlightthickness=1,
                               highlightbackground=BORDER)
        self.detail.pack(side="left", fill="y", padx=(0, 8))
        self.detail.pack_propagate(False)
        self.center = tk.Frame(main, bg=PANEL, highlightthickness=1, highlightbackground=BORDER)
        self.center.pack(side="left", fill="both", expand=True)

        self.pages = {}
        self.pages["crafts"] = self._build_crafts(self.center)
        self.pages["plan"] = self._build_plan(self.center)
        self.pages["leveling"] = self._build_leveling(self.center)
        self.pages["gathering"] = self._build_gathering(self.center)
        self.pages["market"] = self._build_market(self.center)
        self.pages["arbitrage"] = self._build_arbitrage(self.center)
        self.pages["flips"] = self._build_flips(self.center)
        self.pages["grind"] = self._build_grind(self.center)
        self.pages["ledger"] = self._build_ledger(self.center)
        self.pages["recipes"] = self._build_recipes(self.center)
        self.pages["settings"] = self._build_settings(self.center)
        self.nav_buttons = {
            "crafts": ui.NavButton(self.nav, "⚒", "Crafts", self.f, lambda: self.show("crafts")),
            "plan": ui.NavButton(self.nav, "⏱", "Plan", self.f, lambda: self.show("plan")),
            "leveling": ui.NavButton(self.nav, "⇧", "Leveling", self.f,
                                     lambda: self.show("leveling")),
            "gathering": ui.NavButton(self.nav, "⛏", "Gathering", self.f,
                                      lambda: self.show("gathering")),
            "market": ui.NavButton(self.nav, "⌕", "Market", self.f, lambda: self.show("market")),
            "arbitrage": ui.NavButton(self.nav, "⇄", "Arbitrage", self.f, lambda: self.show("arbitrage")),
            "flips": ui.NavButton(self.nav, "⇅", "Flips", self.f, lambda: self.show("flips")),
            "grind": ui.NavButton(self.nav, "⚔", "Grind spots", self.f, lambda: self.show("grind")),
            "ledger": ui.NavButton(self.nav, "⚖", "Ledger", self.f, lambda: self.show("ledger")),
            "recipes": ui.NavButton(self.nav, "☰", "Recipes", self.f, lambda: self.show("recipes")),
            "settings": ui.NavButton(self.nav, "⚙", "Settings", self.f, lambda: self.show("settings")),
        }
        for b in self.nav_buttons.values():
            b.pack(fill="x")

        self.refresh_all()
        self.show("settings" if not self.settings["client_id"] else "crafts")
        self.after(150, self._poll)
        self.after(60_000, self._auto_refresh)
        self.after(1500, self._periodic_update_check)
        self.after(2500, self._offer_shortcut)
        self.after(3500, self._umbral_if_due)
        self.after(8000, self._new_professions_if_due)
        self.after(4000, self._addon_start)
        self.after(12000, self._item_index_if_due)

    # ================================================================== in-game addon
    def _addon_start(self):
        """Install or update the companion addon in the Forever folder, then keep watching for
        scans it saved (the game writes them on logout or /reload)."""
        def work():
            try:
                dirs = addon_mod.install(self.settings)
            except Exception:
                store.log_error("Installing the in-game addon", traceback.format_exc())
                dirs = None
            self.msgs.put(("call", lambda: self._addon_installed(dirs)))
        threading.Thread(target=work, daemon=True).start()
        self.after(ADDON_POLL_MS, self._addon_poll)

    def _addon_installed(self, dirs):
        self.addon_dirs = dirs
        self._addon_text()
        self._export_addon_data()

    def _export_addon_data(self):
        """Write the addon's Data.lua (the in-game Leveling window: routes from every skill to
        each rank cap, at today's prices) when prices or the leveling settings changed."""
        if not getattr(self, "addon_dirs", None) or not getattr(self, "priced", None):
            return
        rows_by_prof = self.leveling_data.get("recipes") or {}
        if not rows_by_prof:
            return
        works, ranks = self._overtime()["use"], self._talent_ranks()
        ot_ranks = {5, *(rank for rank, _ in ranks.values())}
        trainer_only = bool(self.settings.get("level_trainer_only"))
        key = (self.prices.get("updated"), self.leveling_data.get("updated"), works, tuple(sorted(ot_ranks)),
               trainer_only, len(self.settings.get("known", [])),
               addon_mod.addon_version(), getattr(self, "_rows_gen", 0), self._neutral_mtime(),
               terrain_mod.stamp(addon_mod.wow_dirs(self.settings)), self.ores.get("updated"))
        if key == getattr(self, "_addon_export_key", None):
            return
        try:
            items = self.recipes.get("items", {})
            recs = self.recipes.get("recipes", [])
            vendor = store.vendor_prices(self.settings, items)
            skills = self._skills()
            by_item = leveling.craft_recipes(rows_by_prof, recs)

            def can_craft(r):
                return bool(skills) and (skills.get(r["profession"]) or 0) >= \
                    (r.get("required_skill") or 0)
            pricer = engine.Pricer(self.priced, by_item, vendor,
                                   self.settings.get("price_field", "smart"), can_craft)
            known_names = self.settings.get("known_names") or {}
            known = set(self.settings.get("known", []))
            cds = frozenset(r["item_id"] for r in recs if r.get("cooldown"))
            faction = self.settings.get("faction", "Horde")
            profs, levels = [], []
            for prof, rows in rows_by_prof.items():
                if prof not in store.PROFESSIONS:
                    continue
                names = set(known_names.get(prof, []))
                cands, skipped = leveling.candidates(
                    prof, rows, self.wt, pricer, items, self.priced, known, names, faction,
                    trainer_only, cds)
                levels += [r for r, _ in skipped] + cands
                profs.append({"name": prof, "line": store.PROFESSIONS[prof], "recipes": cands,
                              "ranks": self.wt.get("ranks", {}).get(store.PROFESSIONS[prof], []),
                              "left": len(skipped)})
            names = {int(k): v.get("name") for k, v in items.items() if v.get("name")}
            text = addon_mod.leveling_lua(profs, names, time.time(), self.prices.get("updated"),
                                          0, faction, ot_ranks, works)
            text += addon_mod.crafts_lua(self._addon_craft_rows(), time.time(),
                                         self.prices.get("updated"),
                                         float(self.settings.get("sales_share", 0.5)),
                                         self._sell_hours(), bool(self.tsm))
            text += addon_mod.prices_lua(self._addon_prices(), time.time(),
                                         self.prices.get("updated"),
                                         self.settings.get("price_field", "smart"), bool(self.tsm))
            text += addon_mod.levels_lua(levels)
            text += addon_mod.refine_lua(self._addon_refine_rows())
            text += addon_mod.history_lua(self._addon_history())
            text += addon_mod.names_lua({iid: self.known_name(iid) for iid in (self.priced or {})})
            text += addon_mod.characters_lua(self.settings.get("characters") or [])
            text += self._addon_arb()
            text += terrain_mod.lua(addon_mod.wow_dirs(self.settings))
            text += orespots.lua(self.ores)
            if self.settings.get("use_everlook", True):
                text += everlook.lua(store.load_sold(self.settings.get("house_id")), time.time())
            addon_mod.write_data(text, self.settings)
            self._addon_export_key = key
        except Exception:
            store.log_error("Writing the addon's leveling data", traceback.format_exc())

    @staticmethod
    def _held_items(lg: dict) -> set[int]:
        """Item ids in your characters' bags, bank, mail and auctions."""
        import ast
        ids = set()
        for c in (lg.get("chars") or {}).values():
            for where in ("bags", "bank", "mail", "ah"):
                v = c.get(where)
                if isinstance(v, str):
                    try:
                        v = ast.literal_eval(v)
                    except (ValueError, SyntaxError):
                        v = {}
                for k in (v or {}):
                    ids.add(int(k))
        return ids

    def _save_watch(self, n: dict, opps: list[dict]):
        """The items whose missed hours are worth filling item by item (owner's ask, 1.96.0: only what you craft, hold or
        see in Arbitrage): your house's and the neutral one's, most useful first. store.update_past / update_hour_prices."""
        known = {int(i) for i in self.settings.get("known", [])}
        craft = known | {x[0] for r in self.recipes.get("recipes", []) if r["item_id"] in known for x in r["reagents"]}
        trades = [o["id"] for o in sorted(opps, key=lambda o: -o["profit"])[:200]]
        priced = self.prices.get("items") or {}
        mine = [i for i in dict.fromkeys([*sorted(craft), *trades, *sorted(self._held_items(ledger_mod.load() or {}))])
                if str(i) in priced]
        watch = {self.settings.get("house_id"): mine}
        if n.get("house_id"):
            watch[n["house_id"]] = list(dict.fromkeys(trades))
        store.save_watch(watch)

    def _addon_history(self):
        """21 days of lowest prices for the items you'd sell in game: what your characters hold (bags, bank,
        mail, auctions), what you sold in the last 90 days, and what they can craft (known recipes; every
        recipe would double Data.lua)."""
        lg = ledger_mod.load() or {}
        ids = self._held_items(lg)
        cut = time.time() - 90 * 86400
        for t in ledger_mod.trades(lg.get("sales") or []):
            if t["t"] >= cut:
                ids.add(t["id"])
        ids.update(int(i) for i in self.settings.get("known", []))     # what your characters can craft
        own = self.history
        now = time.time()
        out = {}
        for iid in ids:
            w = self.week.get(str(iid)) if getattr(self, "week", None) else None
            rows = addon_mod.daily_lows(own.get(str(iid), []), (w or {}).get("daily") or [], now)
            if rows:
                out[iid] = rows
        return out

    def _addon_prices(self):
        """Every priced item for the addon's tooltips: the price basis, the cheapest listing,
        sold per day and the average sale, as the Crafts tab works them out."""
        field = self.settings.get("price_field", "smart")
        out = {}
        for iid, p in (self.priced or {}).items():
            fake = {"recipe": {"item_id": iid}}
            out[iid] = {"value": p.get(field) or p.get("market"),
                        "min": None if p.get("unlisted") else p.get("min"),
                        "sold": self._per_day(fake), "avg": self._avg_sold(fake),
                        "recent": p.get("recent") or p.get("market")}
        return out

    def _addon_craft_rows(self):
        """The Crafts tab's rows for the addon's Crafts page, with the same numbers."""
        known = set(self.settings.get("known", []))
        out = []
        for r in self.rows:
            rec = r["recipe"]
            prof = rec["profession"]
            if prof not in store.PROFESSIONS:
                continue
            pd = self._per_day(r)
            out.append({
                "name": rec["name"], "line": store.PROFESSIONS[prof], "item": rec["item_id"],
                "qty": rec.get("qty", 1), "req": rec.get("required_skill"),
                "cost": r["cost"], "sell": r["sell_unit"], "profit": r["profit"],
                "margin": r["margin"], "gph": r.get("gph"), "make": self._make(r) or None,
                "pday": self._profit_day(r), "sold": pd,
                "hours": engine.hours_to_sell(pd), "startup": r["startup"] or None,
                "breakeven": r["breakeven"], "listed": r["listed"],
                "known": rec["item_id"] in known, "quick": self._quick(r),
                "grind": self._grindable(r), "plan_on_ah": r["plan_on_ah"],
                "plan": rec.get("plan_item_id"), "parts": r["parts"]})
        return out

    def _addon_poll(self):
        if not self.busy and addon_mod.pending(self.settings):
            self._collect_addon()
        self.after(ADDON_POLL_MS, self._addon_poll)

    def _collect_addon(self, manual=False):
        def done(got):
            if got.get("ledger"):
                self.fill_ledger()
                self.fill_flips()
            if got.get("sessions"):
                self.fill_grind()
                self.progress.configure(text=f"Farming session{'s' if got['sessions'] > 1 else ''} filed under "
                                             f"Grind spots: {got['sessions']}", fg=GOOD)
                self.after(30_000, lambda: self.progress.configure(text="", fg=GOLD_SOFT))
            if got["scans"]:
                self.prices = store.load_prices()
                self.refresh_all()
                self._header_text()
                when = time.strftime("%H:%M", time.localtime(got["latest"]))
                self.progress.configure(
                    text=f"In-game scan collected: {got['auctions']:,} auctions ({when})",
                    fg=GOOD)
                self.after(30_000, lambda: self.progress.configure(text="", fg=GOLD_SOFT))
            elif got["skipped"]:
                self.progress.configure(text=f"In-game scan not used: {got['skipped'][-1][:110]}",
                                        fg=BAD)
                self.after(60_000, lambda: self.progress.configure(text="", fg=GOLD_SOFT))
            elif manual:
                self.progress.configure(text="No in-game scans waiting.", fg=MUTED)
                self.after(8_000, lambda: self.progress.configure(text="", fg=GOLD_SOFT))
            self._addon_text()
        self.run("Collecting your in-game auction house scan…",
                 lambda progress: addon_mod.collect(self.settings, progress), done, quiet=not manual)

    def _addon_text(self):
        if not hasattr(self, "addon_lbl"):
            return
        dirs = getattr(self, "addon_dirs", None)
        if dirs is None:
            text, color = "Looking for your Forever folder…", MUTED
        elif not dirs:
            text, color = ("Couldn't find your WoW Forever folder (the _forever_ folder with "
                           "Interface and WTF in it).", BAD)
        else:
            state = addon_mod.load_state()
            took = [x for x in state.get("scans", []) if not x.get("skipped")]
            last = took[-1] if took else None
            text = (f"Installed (v{addon_mod.addon_version()}) in {dirs[0]}. "
                    + (f"Last scan: {ago(last['t'])}, {last.get('auctions') or 0:,} auctions; "
                       f"{len(took)} collected." if last else "No scans collected yet."))
            color = TEXT
            skipped = [x for x in state.get("scans", []) if x.get("skipped")]
            if skipped and (not last or skipped[-1]["t"] > last["t"]):
                text += f" Latest not used: {skipped[-1]['skipped']}."
                color = GOLD_SOFT
        self.addon_lbl.configure(text=text, fg=color)

    # ================================================================== icon & shortcut
    def _set_icon(self):
        assets = updater.APP_DIR / "assets"
        try:
            if os.name == "nt" and (assets / "forgeledger.ico").exists():
                self.iconbitmap(default=str(assets / "forgeledger.ico"))
            imgs = [tk.PhotoImage(file=str(assets / n))
                    for n in ("forgeledger.png", "forgeledger_64.png") if (assets / n).exists()]
            if imgs:
                self.iconphoto(True, *imgs)
                self._icon_imgs = imgs  # keep a reference so Tk doesn't drop them
        except tk.TclError:
            pass

    def _offer_shortcut(self):
        if os.name != "nt" or self.settings.get("shortcut_offered") or shortcut.exists():
            return
        self.settings["shortcut_offered"] = True
        store.save_settings(self.settings)
        if messagebox.askyesno(APP, "Add ForgeLedger to your Start menu and desktop with its "
                                    "own icon?\n\nYou can then right-click it and choose "
                                    "\"Pin to taskbar\"."):
            self.make_shortcuts()

    def _collector_text(self):
        from fl import collector
        if os.name != "nt":
            self.bg_btn.configure(text="Background collection (Windows only)", fg=DIM)
            self.bg_btn.command = None
            self.bg_lbl.configure(text="")
            return
        on = collector.is_enabled()
        self.bg_btn.configure(text="Turn off background collection" if on else
                              "Turn on background collection")
        self.bg_lbl.configure(text=f"On · every {collector.EVERY_MINUTES} min" if on else "Off",
                              fg=GOOD if on else MUTED)

    def toggle_collector(self):
        from fl import collector
        self.save_settings(quiet=True)
        try:
            if collector.is_enabled():
                collector.disable()
            else:
                if not (self.settings.get("client_id") and self.settings.get("house_id")):
                    messagebox.showinfo(APP, "Set your Blizzard client and auction house first.")
                    return
                collector.enable()
        except Exception as e:
            messagebox.showerror(APP, str(e))
        self._collector_text()

    def make_shortcuts(self):
        try:
            made = shortcut.create()
        except Exception as e:
            messagebox.showerror(APP, str(e))
            return
        messagebox.showinfo(APP, f"Shortcut added to: {' and '.join(made)}.\n\nTo pin it: "
                                 "right-click the ForgeLedger shortcut (or find ForgeLedger in "
                                 "the Start menu), then choose \"Pin to taskbar\". On Windows 11 "
                                 "it may be under \"Show more options\".")

    # ================================================================== header
    def _build_header(self):
        h = tk.Frame(self, bg=PANEL, highlightthickness=1, highlightbackground=BORDER)
        h.pack(fill="x", padx=8, pady=8)
        icon = updater.APP_DIR / "assets" / "forgeledger_64.png"
        try:
            self._logo = tk.PhotoImage(file=str(icon)).subsample(2, 2)
            tk.Label(h, image=self._logo, bg=PANEL).pack(side="left", padx=(10, 10), pady=8)
        except tk.TclError:
            tk.Label(h, text="⚒", bg="#2a2208", fg=GOLD, font=self.f.head, width=2).pack(
                side="left", padx=(10, 10), pady=8)
        tk.Label(h, text="Forever Crafting", bg=PANEL, fg=TITLE, font=self.f.title).pack(side="left")
        tk.Label(h, text=f"ForgeLedger {updater.current_version()}", bg=PANEL, fg=DIM,
                 font=self.f.small).pack(side="left", padx=10, pady=(6, 0))

        right = tk.Frame(h, bg=PANEL)
        right.pack(side="right", padx=8)
        self.update_btn = ui.Button(right, "⬆  Update available", self.install_github_update,
                                    self.f, accent=True)
        self.house_chip = tk.Label(right, text="", bg=PANEL_2, fg=TEXT, font=self.f.bold,
                                   padx=10, pady=6, highlightthickness=1, highlightbackground=BORDER)
        self.house_chip.pack(side="left", padx=4)
        self.age_chip = tk.Label(right, text="", bg=PANEL_2, fg=MUTED, font=self.f.body,
                                 padx=10, pady=6, highlightthickness=1, highlightbackground=BORDER)
        self.age_chip.pack(side="left", padx=4)
        self.btn_prices = ui.Button(right, "⟳  Prices", self.update_prices, self.f, accent=True)
        self.btn_prices.pack(side="left", padx=4)
        self.btn_recipes = ui.Button(right, "⟳  Recipes", self.update_recipes, self.f)
        self.btn_recipes.pack(side="left", padx=4)
        self.btn_check = ui.Button(right, "⇅  Check for updates", self.manual_update_check, self.f)
        self.btn_check.pack(side="left", padx=4)
        self.progress = tk.Label(h, text="", bg=PANEL, fg=GOLD_SOFT, font=self.f.body)
        self.progress.pack(side="right", padx=12)

    def _header_text(self):
        house = self.settings.get("house_name") or "No auction house picked"
        house = re.sub(r"\s*\(#.*\)$", "", house) if house else house
        hid = self.settings.get("house_id")
        self.house_chip.configure(text=f"{house}" + (f"  #{hid}" if hid else ""),
                                  fg=TEXT if hid else BAD)
        self.age_chip.configure(text=f"Prices {ago(self.prices.get('updated'))}" + (
            " · in-game" if self.prices.get("source") == "addon" else ""))

    def show(self, name):
        for k, page in self.pages.items():
            page.pack_forget()
            self.nav_buttons[k].active(k == name)
        self.pages[name].pack(fill="both", expand=True)
        self.current = name
        if name == "settings":
            self.detail.pack_forget()
        elif not self.detail.winfo_ismapped():
            self.detail.pack(side="left", fill="y", padx=(0, 8), before=self.center)
        if name == "leveling":
            self._level_detail(None)
        elif name == "gathering":
            self._gather_detail(None)
        elif name == "ledger":
            self.fill_ledger()
        elif name == "market":
            self.fill_market()
            self._market_detail(self.mt.sel)
        elif name == "grind":
            self.fill_grind()
            self._grind_detail()
        elif name == "arbitrage":
            self.fill_arbitrage()
            self._arb_detail(self.abt.sel)
        elif name == "flips":
            self.fill_flips()
            self._flip_detail(self.fpt.sel)
        elif self.current_was in ("leveling", "gathering", "ledger", "market", "grind", "arbitrage", "flips"):
            self.show_detail(self.selected)
        self.current_was = name

    # ================================================================== crafts page
    def _prof_chips(self, page, refill):
        """A row of profession chips. Starts with the professions you have a skill in (all of
        them if none is set); your choice is remembered."""
        row = ui.Flow(page)
        row.pack(fill="x", padx=12, pady=(12, 0))
        saved = self.settings.get("show_professions")
        if saved is None:
            mine = [p for p, v in self.settings.get("skills", {}).items() if v is not None]
            saved = mine or list(store.PROFESSIONS)
        out = {}

        def changed():
            self.settings["show_professions"] = [p for p, v in out.items() if v.get()]
            store.save_settings(self.settings)
            refill()
        for prof in store.PROFESSIONS:
            out[prof] = tk.BooleanVar(value=prof in saved)
            row.add(ui.Chip(row, prof, ui.CHIP.get(prof, GOLD), out[prof], self.f, changed))
        return out


    def _build_crafts(self, parent):
        page = tk.Frame(parent, bg=PANEL)
        self.v_prof = self._prof_chips(page, lambda: (self.fill_crafts(), self.fill_plan()))
        bar = tk.Frame(page, bg=PANEL)
        bar.pack(fill="x", padx=12, pady=(0, 8))
        self.v_known = tk.BooleanVar(value=self.settings.get("use_known_recipes", False))
        self.v_skill = tk.BooleanVar(value=True)
        self.v_profit = tk.BooleanVar(value=False)
        self.v_selling = tk.BooleanVar(value=False)
        self.v_quick = tk.BooleanVar(value=False)
        self.v_grind = tk.BooleanVar(value=False)
        self.v_onelist = tk.BooleanVar(value=self.settings.get("crafts_one_list", False))
        self.v_search = tk.StringVar()
        ttk.Entry(bar, textvariable=self.v_search, width=22).pack(side="right")
        tk.Label(bar, text="🔍", bg=PANEL, fg=MUTED, font=self.f.body).pack(side="right", padx=4)
        self.v_search.trace_add("write", lambda *_: self.fill_crafts())
        chip_row = ui.Flow(bar)
        chip_row.pack(side="left", fill="x", expand=True)
        for text, color, var, cmd in (
                ("Known recipes", ui.CHIP["known"], self.v_known, self._known_toggled),
                ("At my skill", ui.CHIP["skill"], self.v_skill, self.fill_crafts),
                ("Profitable", ui.CHIP["profit"], self.v_profit, self.fill_crafts),
                ("Selling", ui.CHIP["selling"], self.v_selling, self.fill_crafts),
                ("Quick sale", ui.CHIP["profit"],
                 self.v_quick, self.fill_crafts),
                ("Grindable", ui.CHIP["grind"], self.v_grind, self.fill_crafts),
                ("One list", GOLD, self.v_onelist, self._onelist_toggled)):
            chip_row.add(ui.Chip(chip_row, text, color, var, self.f, cmd))

        tiles = tk.Frame(page, bg=PANEL)
        tiles.pack(fill="x", padx=12, pady=(0, 10))
        self.t_count = ui.Tile(tiles, "Profitable crafts", self.f)
        self.t_best = ui.Tile(tiles, "Best profit / craft", self.f)
        self.t_known = ui.Tile(tiles, "Sales tracking", self.f)
        self.t_list = ui.Tile(tiles, "Items on the AH", self.f)
        for i, t in enumerate((self.t_count, self.t_best, self.t_known, self.t_list)):
            t.grid(row=0, column=i, sticky="ew", padx=(0 if i == 0 else 6, 0))
            tiles.columnconfigure(i, weight=1)

        cols = [("rank", "#", 34, "e", False), ("item", "Item", 160, "w", True),
                ("req", "Req.", 78, "e", False), ("cost", "Craft cost", 86, "e", False),
                ("sell", "Sells for", 86, "e", False), ("profit", "Profit", 86, "e", False),
                ("gph", "Gold/hr", 80, "e", False), ("make", "Make", 52, "e", False),
                ("pday", "Profit/day", 86, "e", False),
                ("sold", "Sold/day", 70, "e", False), ("sellsin", "Sells in", 62, "e", False),
                ("startup", "Plan", 86, "e", False), ("listed", "Listed", 54, "e", False)]
        self.ct = ui.Table(page, cols, self.f, on_select=self.show_detail,
                           on_sort=lambda k: self._sort_by("crafts", k, self.fill_crafts))
        credit = tk.Label(page, text=f"7-day history and TSM sales: {umbral_mod.CREDIT}  ↗",
                          bg=PANEL, fg=DIM, font=self.f.small, cursor="hand2")
        credit.pack(side="bottom", anchor="e", padx=14, pady=(0, 8))
        credit.bind("<Button-1>", lambda e: webbrowser.open(umbral_mod.HOME))
        self.ct.pack(fill="both", expand=True, padx=12, pady=(0, 6))
        return page

    def compute(self):
        recs = self.recipes.get("recipes", [])
        items = self.recipes.get("items", {})
        vendor = store.vendor_prices(self.settings, items)
        prices = {int(k): dict(v) for k, v in self.prices.get("items", {}).items()}
        now = time.time()
        self.demand = {}
        # our scans, with the hours they missed filled in hour by hour from auctionhouse.tk.gg (owner's ask, 1.94.0)
        self.sales_log = store.with_hourly(self.settings, self.prices, self.settings.get("house_id"))
        followed = store.tracked_items()
        for k in self.sales_log.get("sales", {}):
            self.demand[k] = store.demand_for(self.sales_log, k, now, scanned=int(k) in followed)
        self.own_hours = store.observed_hours(self.prices, now)
        self.track_hours = store.observed_hours(self.sales_log, now)
        self.tsm = self.umbral.get("tsm", {}) if self.umbral.get("house") == \
            self.settings.get("house_id") else {}
        self.week = self.umbral.get("week", {}) if self.tsm or self.umbral.get("house") == \
            self.settings.get("house_id") else {}
        # our readings, with the hours nobody read here from EverlookDB (owner's ask, 1.96.0)
        self.history = own = store.with_hour_prices(self.settings, self.prices.get("history") or {},
                                                    self.settings.get("house_id"))
        self.windows = {}
        for iid, p in prices.items():
            d = self.demand.get(str(iid))
            t = self.tsm.get(str(iid))
            w = self.week.get(str(iid))
            # "sold" = average price items actually sold at: our own scans, else TSM, else market
            p["sold"] = (d["avg_price"] if d and d["avg_price"] else
                         t["avg_sale"] if t and t.get("avg_sale") else p["market"])
            # 1/3/7-day market averages: own scans when they cover the window, else Umbral
            avgs = engine.window_averages(own.get(str(iid), []), w["series"] if w else [], now)
            if avgs:
                self.windows[str(iid)] = avgs
            for days, _ in engine.BLEND:
                p[f"avg{days}"] = avgs[days][0] if days in avgs else p["market"]
            p["recent"] = engine.blend(avgs, p["market"])
            p["smart"] = engine.sell_price(p)   # the smart basis's selling price (stray cheap listings skipped)
        # nothing listed right now: priced at the recent average (1/3/7-day blend) when the last 7 days
        # saw it (owner's ask, 1.32.0), flagged "unlisted" so the tables and tooltips say so
        for key in set(own) | set(self.week):
            try:
                iid = int(key)
            except ValueError:
                continue
            if iid in prices:
                continue
            w = self.week.get(key)
            avgs = engine.window_averages(own.get(key, []), w["series"] if w else [], now)
            avg = engine.blend(avgs, None) if avgs else None
            if not avg:
                continue
            self.windows[key] = avgs
            p = {"min": avg, "market": avg, "qty": 0, "listings": 0, "unlisted": True, "recent": avg,
                 "smart": avg}
            d, t = self.demand.get(key), self.tsm.get(key)
            p["sold"] = (d["avg_price"] if d and d["avg_price"] else
                         t["avg_sale"] if t and t.get("avg_sale") else avg)
            for days, _ in engine.BLEND:
                p[f"avg{days}"] = avgs[days][0] if days in avgs else avg
            prices[iid] = p
        self.priced = prices
        field = self.settings.get("price_field", "smart")
        # smart basis: reagents priced at buying a session's worth (what sells in the trade window)
        crafts = None
        if field == "smart":
            share, hours = float(self.settings.get("sales_share", 0.5)), self._sell_hours()
            crafts = {}
            for rec in recs:
                try:
                    crafts[rec["item_id"]] = engine.craft_cap(
                        self._per_day({"recipe": rec}), share, hours, rec.get("qty", 1), rec.get("cooldown"))
                except Exception:
                    pass
        known = set(self.settings.get("known", [])) if self.v_known.get() else None
        skills = self._skills()
        vendor_sell = {int(k): it["vendor_sell"] for k, it in items.items() if it.get("vendor_sell")}
        sale_rates = {int(k): t["sale_rate"] for k, t in self.tsm.items()
                      if t.get("sale_rate") is not None}
        self.rows = engine.evaluate(recs, prices, vendor, faction=self.settings.get("faction", "Horde"),
                                    skills=skills, known=known,
                                    owned=set(self.settings.get("known", [])),
                                    price_field=field,
                                    vendor_sell=vendor_sell, sale_rates=sale_rates,
                                    listing_hours=int(self.settings.get("listing_hours", 24)),
                                    crafts=crafts)
        self.row_by_id = {str(r["recipe"]["item_id"]): r for r in self.rows}
        self._compute_time(recs, prices, vendor, known, skills)
        self._rows_gen = getattr(self, "_rows_gen", 0) + 1  # the addon's Crafts page follows it

    def _compute_time(self, recs, prices, vendor, known, skills):
        """Crafting-time options per craft, gold/hour, and the 15/30/45/60-minute plans."""
        field = self.settings.get("price_field", "smart")

        def buy_price(iid):
            p = prices.get(iid)
            ah = None
            if p:
                ah = engine.buy_price(p) if field == "smart" else (p.get(field) or p["market"])
            opts = [x for x in (ah, vendor.get(iid)) if x]
            return min(opts) if opts else None

        def can_craft(rec):
            if known is not None:
                return rec["item_id"] in known
            return engine.can_learn(rec, skills.get(rec["profession"]))

        casts = {r["item_id"]: r.get("cast") for r in recs if r.get("cast") is not None}
        planner = engine.TimePlanner({r["item_id"]: r for r in recs}, buy_price, can_craft, casts)
        engine.attach_time_options(self.rows, planner)
        share = float(self.settings.get("sales_share", 0.5))
        hours = self._sell_hours()
        self.caps = {r["recipe"]["item_id"]: engine.craft_cap(
            self._per_day(r), share, hours, r["recipe"].get("qty", 1), r["recipe"].get("cooldown"))
            for r in self.rows}
        pool = [r for r in self.rows if r["options"]]
        # each recipe on its own: the whole window spent crafting only that recipe, stopping at
        # what will sell. Gold/hr is that hour's profit, not the uncapped crafting speed.
        self.solo = {r["recipe"]["item_id"]: {m: engine.plan_window([r], m, self.caps)
                                              for m in engine.WINDOWS} for r in pool}
        # a session: make only what sells in the trade window, the most profitable way (time
        # doesn't bind, so each craft takes its cheapest buy-or-craft option)
        self.session = {iid: engine.plan_window([r], 10 ** 7, self.caps)
                        for iid, r in ((r["recipe"]["item_id"], r) for r in pool)}
        for r in self.rows:
            r["speed"] = r["gph"]  # uncapped: profit per hour if every craft sold
            plans = self.solo.get(r["recipe"]["item_id"])
            r["gph"] = plans[60]["gold"] if plans else None
        self.casts_known = len(casts)

    def _make(self, r):
        """How many to craft this session: what sells in the trade window (as on the Plan page),
        0 if none sell or it doesn't make a profit."""
        plan = self.session.get(r["recipe"]["item_id"])
        if not plan or plan["gold"] <= 0:
            return 0
        return sum(s["n"] for s in plan["steps"])

    def _gph_cell(self, r):
        """Profit from an hour crafting this, stopping at what sells (as on the Plan page)."""
        if r.get("gph") is None:
            return ("no time" if r["revenue"] is not None and r["recipe"].get("cast") is None
                    else "—", DIM)
        if r["gph"] <= 0:
            cap = self.caps.get(r["recipe"]["item_id"], 0)
            if not cap:
                return ("<1 sells" if (self._per_day(r) or 0) > 0 else "no sales", DIM)
            return ("—", DIM)
        return (engine.gold_short(r["gph"]), money_color(r["gph"]))

    def _option_text(self, o, rec):
        """What one buy-or-craft option means, in words."""
        made = [(i, n) for i, n in o["crafts"].items() if int(i) != rec["item_id"]]
        if not made:
            return "buy all reagents"
        parts = []
        for iid, casts in made:
            sub = next((r for r in self.recipes.get("recipes", []) if r["item_id"] == iid), None)
            qty = (sub or {}).get("qty", 1) or 1
            parts.append(f"{casts * qty:g} {self.item_name(iid)}")
        return "make your own " + ", ".join(parts)

    def _known_toggled(self):
        self.settings["use_known_recipes"] = self.v_known.get()
        store.save_settings(self.settings)
        self.compute()
        self.fill_crafts()

    def _onelist_toggled(self):
        self.settings["crafts_one_list"] = self.v_onelist.get()
        store.save_settings(self.settings)
        self.fill_crafts()

    def _sort_by(self, table, key, refill):
        cur, desc = self.sort[table]
        text_cols = ("item", "source", "known", "reagents", "req", "rank", "how", "need", "from",
                     "verdict")
        self.sort[table] = (key, not desc if cur == key else key not in text_cols)
        refill()

    # demand helpers ---------------------------------------------------------
    def _d(self, r):
        return self.demand.get(str(r["recipe"]["item_id"]))

    def _units_sold(self, r):
        d = self._d(r)
        return d["units"] if d else 0

    def _t(self, r):
        return self.tsm.get(str(r["recipe"]["item_id"]))

    def _own_ready(self):
        return self.track_hours >= 24

    def _per_day(self, r):
        """Units sold per day: our own scans (the hours they missed filled in, see compute) once we have a day of them,
        else TSM's figure."""
        d, t = self._d(r), self._t(r)
        if self._own_ready():
            return d["per_day"] if d and d["per_day"] is not None else 0.0
        if t and t.get("sold_per_day") is not None:
            return float(t["sold_per_day"])
        if self.track_hours >= 12:
            return d["per_day"] if d and d["per_day"] is not None else 0.0
        return None

    def _grindable(self, r):
        """Profitable, and an hour of crafting still makes fewer than will sell: only time limits
        it (the Plan page's "time" rows), e.g. bars you can smelt all session."""
        plans = self.solo.get(r["recipe"]["item_id"])
        if not plans or plans[60]["gold"] <= 0:
            return False
        made = sum(s["n"] for s in plans[60]["steps"])
        return made < self.caps.get(r["recipe"]["item_id"], 0)

    def _quick(self, r):
        """Sells within QUICK_HOURS at market price, on at least QUICK_RATE of listings."""
        h = engine.hours_to_sell(self._per_day(r))
        rate = r.get("sale_rate")
        return (h is not None and h <= QUICK_HOURS and rate is not None and rate >= QUICK_RATE
                and (r["profit"] or 0) > 0)

    def _profit_day(self, r):
        """Profit per craft x the sales you can expect a day (sold/day x your share): margin
        weighted by liquidity."""
        pd = self._per_day(r)
        if r["profit"] is None or pd is None:
            return None
        return r["profit"] * pd * float(self.settings.get("sales_share", 0.5))

    def _sells_in_cell(self, r):
        h = engine.hours_to_sell(self._per_day(r))
        if h is None:
            return ("—", DIM)
        text = (f"{h * 60:.0f} m" if h < 1 else f"{h:.0f} h" if h < 48 else f"{h / 24:.0f} d")
        return (text, GOOD if h <= QUICK_HOURS else TEXT if h <= 48 else BAD)

    def _avg_sold(self, r):
        d, t = self._d(r), self._t(r)
        if d and d["avg_price"]:
            return d["avg_price"]
        return t.get("avg_sale") if t else None

    def _sold_cell(self, r):
        if self._per_day(r) is None:
            return ("—", DIM) if self.tsm else ("collecting", DIM)
        pd = self._per_day(r) or 0.0
        if pd == 0:
            return ("0", BAD if r["listed"] else DIM)
        return (f"{pd:.1f}" if pd < 10 else f"{pd:.0f}", GOOD if pd >= 1 else TEXT)

    def quality_color(self, item_id):
        it = self.recipes.get("items", {}).get(str(item_id)) or {}
        q = it.get("quality") or (self.item_index.get(str(item_id)) or [None, None])[1]
        return QUALITY.get(q, TEXT)

    def known_name(self, item_id):
        """An item's name from the recipe data, Blizzard's item index or the addon's scans; None if unknown."""
        k = str(item_id)
        it = self.recipes.get("items", {}).get(k) or {}
        return it.get("name") or (self.item_index.get(k) or [None])[0] or self.ledger_names.get(k)

    def item_name(self, item_id, fallback=""):
        return self.known_name(item_id) or fallback or f"Item {item_id}"

    def fill_crafts(self):
        q = self.v_search.get().strip().lower()
        profs = [p for p, v in self.v_prof.items() if v.get()]
        shown = []
        for r in self.rows:
            rec = r["recipe"]
            if rec["profession"] not in profs:
                continue
            if q and q not in rec["name"].lower() and not any(
                    q in (x[2] if len(x) > 2 else "").lower() for x in rec["reagents"]):
                continue
            if self.v_known.get() and not r["craftable"]:
                continue
            if self.v_skill.get() and not r["can_learn"]:
                continue
            if self.v_profit.get() and not (r["profit"] and r["profit"] > 0):
                continue
            if self.v_selling.get() and not (self._per_day(r) or 0) > 0:
                continue
            if self.v_grind.get() and not self._grindable(r):
                continue
            if self.v_quick.get() and not self._quick(r):
                continue
            shown.append(r)

        key, desc = self.sort["crafts"]
        keyf = {"rank": lambda r: r["profit"], "item": lambda r: r["recipe"]["name"],
                "req": lambda r: r["recipe"].get("required_skill"), "cost": lambda r: r["cost"],
                "sell": lambda r: r["sell_unit"], "profit": lambda r: r["profit"],
                "margin": lambda r: r["margin"], "startup": lambda r: r["startup"] or None,
                "breakeven": lambda r: r["breakeven"], "listed": lambda r: r["listed"],
                "sold": lambda r: self._per_day(r), "avgsold": lambda r: self._avg_sold(r),
                "gph": lambda r: r.get("gph"), "make": lambda r: self._make(r),
                "pday": lambda r: self._profit_day(r),
                # negative, so "high to low" lists the fastest sellers first
                "sellsin": lambda r: (-engine.hours_to_sell(self._per_day(r))
                                      if engine.hours_to_sell(self._per_day(r)) else None)}[key]
        self.ct.set_sort(key, desc)

        table = []
        one = self.v_onelist.get()
        # "One list": every chosen profession sorted together; each row then names its
        # profession (short) in the Req. column, and its rank takes the profession's color
        groups = ([("All professions", None, shown)] if one else
                  [(p, ui.CHIP[p], [r for r in shown if r["recipe"]["profession"] == p])
                   for p in profs])
        for title, color, group in groups:
            have = sorted([r for r in group if keyf(r) is not None], key=keyf, reverse=desc)
            group = have + [r for r in group if keyf(r) is None]
            total = sum(1 for r in self.rows if r["recipe"]["profession"] in
                        (profs if one else (title,)))
            table.append({"section": title, "sub": f"{len(group)} of {total} shown",
                          "color": color or GOLD})
            for n, r in enumerate(group, 1):
                rec = r["recipe"]
                qty = rec.get("qty", 1)
                name = rec["name"] + (f"  ×{qty:g}" if qty != 1 else "")
                req_color = TEXT if r["can_learn"] else BAD
                req = req_text(rec)
                rank_color = DIM
                if one:
                    prof = rec["profession"]
                    req = f"{PROF_SHORT.get(prof, prof[:4])} {req}"
                    rank_color = ui.CHIP.get(prof, DIM)
                table.append({"iid": str(rec["item_id"]), "stripe": n % 2 == 0, "cells": [
                    (f"{n}.", rank_color), (name, self.quality_color(rec["item_id"])),
                    (req, req_color),
                    (engine.gold_short(r["cost"]), TEXT if r["cost"] is not None else DIM),
                    ((engine.gold_short(r["sell_unit"]) + (" avg" if r.get("unlisted") else ""),
                      MUTED if r.get("unlisted") else TEXT) if r["sell_unit"] is not None
                     else ("—", DIM)),
                    (engine.gold_short(r["profit"]), money_color(r["profit"])),
                    self._gph_cell(r),
                    (str(self._make(r)) if self._make(r) else "—",
                     TEXT if self._make(r) else DIM),
                    (engine.gold_short(self._profit_day(r)) if self._profit_day(r) is not None
                     else "—", money_color(self._profit_day(r)) if self._profit_day(r) else DIM),
                    self._sold_cell(r),
                    self._sells_in_cell(r),
                    (startup_text(r), GOLD_SOFT if r["startup"] else DIM),
                    (str(r["listed"]), TEXT if r["listed"] else DIM)]})
        self.ct.set_rows(table)

        prof_rows = [r for r in shown if r["profit"] and r["profit"] > 0]
        self.t_count.set(str(len(prof_rows)), GOOD if prof_rows else TEXT,
                         f"Profitable crafts of {len(shown)} shown")
        best = max(prof_rows, key=lambda r: r["profit"], default=None)
        self.t_best.set(engine.gold_short(best["profit"]) if best else "—", GOOD if best else DIM,
                        f"Best: {best['recipe']['name']}" if best else "Best profit / craft")
        h = self.track_hours
        if self._own_ready():
            self.t_known.set(f"{h:.0f} h", GOOD, "of your own scans (7 days)" if h - self.own_hours < 1 else
                             f"of hourly sales (7 days), {self.own_hours:.0f} h your own scans")
        elif self.tsm:
            self.t_known.set("TSM", GOOD, f"sales data via Umbral · own scans {h:.0f} h")
        else:
            self.t_known.set(f"{h:.0f} h" if h >= 1 else "starting", GOLD_SOFT,
                             "Demand needs a day or two of hourly scans")
        self.t_list.set(f"{len(self.prices.get('items', {})):,}", TEXT,
                        f"Items on the AH · updated {ago(self.prices.get('updated'))}")
        if self.selected:
            self.show_detail(self.selected)

    # ================================================================== plan page
    def _skills(self):
        """Skill per profession for "can I craft it". Once any skill is filled in, a blank one
        means you don't have that profession (0); with none filled in, everything counts."""
        raw = self.settings.get("skills", {})
        if all(v is None for v in raw.values()):
            return {}
        return {p: (v if v is not None else 0) for p, v in raw.items()}

    def _sell_hours(self):
        return float(self.settings.get("sell_hours", 8))

    def _build_plan(self, parent):
        page = tk.Frame(parent, bg=PANEL)
        head = tk.Frame(page, bg=PANEL)
        head.pack(fill="x", padx=16, pady=(14, 6))
        self.plan_title = tk.Label(head, text="", bg=PANEL, fg=TITLE, font=self.f.title,
                                   anchor="w")
        self.plan_title.pack(fill="x")
        self.plan_note = tk.Label(head, text="", bg=PANEL, fg=DIM, font=self.f.small, anchor="w",
                                  justify="left", wraplength=900)
        self.plan_note.pack(fill="x", pady=(2, 0))
        cols = [("rank", "#", 34, "e", False), ("item", "Item", 180, "w", True),
                ("make", "Make", 84, "e", False), ("gold", "Expected profit", 116, "e", False),
                ("each", "Profit each", 86, "e", False), ("time", "Crafting time", 104, "e", False),
                ("sold", "Sold/day", 66, "e", False), ("how", "Reagents", 260, "w", False)]
        self.pt = ui.Table(page, cols, self.f, on_select=self.show_detail,
                           on_sort=lambda k: self._sort_by("plan", k, self.fill_plan))
        credit = tk.Label(page, text=f"{zephras_mod.CREDIT}  ↗", bg=PANEL, fg=DIM,
                          font=self.f.small, cursor="hand2")
        credit.pack(side="bottom", anchor="e", padx=14, pady=(0, 8))
        credit.bind("<Button-1>", lambda e: webbrowser.open(zephras_mod.HOME))
        self.pt.pack(fill="both", expand=True, padx=12, pady=(0, 6))
        return page

    # ================================================================== leveling
    def _build_leveling(self, parent):
        page = tk.Frame(parent, bg=PANEL)
        head = tk.Frame(page, bg=PANEL)
        head.pack(fill="x", padx=16, pady=(14, 4))
        self.lv_title = tk.Label(head, text="Cheapest way to level", bg=PANEL, fg=TITLE,
                                 font=self.f.title, anchor="w")
        self.lv_title.pack(fill="x")
        self.lv_note = tk.Label(head, text="", bg=PANEL, fg=DIM, font=self.f.small, anchor="w",
                                justify="left", wraplength=900)
        self.lv_note.pack(fill="x", pady=(2, 0))
        head.bind("<Configure>", lambda e: self.lv_note.configure(wraplength=max(300, e.width - 10)))

        chips = ui.Flow(page)
        chips.pack(fill="x", padx=12, pady=(8, 0))
        crafting = [p for p in store.PROFESSIONS if p != "Mining"]
        first = self.settings.get("level_profession")
        if first not in crafting:
            first = next((p for p in crafting if self.settings["skills"].get(p) is not None),
                         crafting[0])
        self.lv_prof = {}

        def pick(prof):
            def go():
                for p, v in self.lv_prof.items():
                    v.set(p == prof)
                self.settings["level_profession"] = prof
                self.lv_from.set(str(self._level_start(prof)))
                self.fill_leveling()
            return go
        for prof in crafting:
            self.lv_prof[prof] = tk.BooleanVar(value=prof == first)
            chips.add(ui.Chip(chips, prof, ui.CHIP.get(prof, GOLD), self.lv_prof[prof], self.f,
                              pick(prof)))

        bar = tk.Frame(page, bg=PANEL)
        bar.pack(fill="x", padx=12, pady=(8, 0))
        self.lv_from = tk.StringVar(value=str(self._level_start(first)))
        self.lv_to = tk.StringVar(value=str(self.settings.get("level_target", 300)))
        for text, var in (("From skill", self.lv_from), ("to", self.lv_to)):
            tk.Label(bar, text=text, bg=PANEL, fg=MUTED, font=self.f.body).pack(side="left",
                                                                                 padx=(0, 6))
            sb = ttk.Spinbox(bar, from_=1, to=300, textvariable=var, width=5,
                             command=self.fill_leveling)
            sb.pack(side="left", padx=(0, 12))
            sb.bind("<Return>", lambda e: self.fill_leveling())
            sb.bind("<FocusOut>", lambda e: self.fill_leveling())
        self.ot_open = False       # the Working Overtime tracker in the left panel, in place of the shopping list
        self.ot_btn = ui.Button(bar, "Working Overtime", self._overtime_toggle, self.f)
        self.ot_btn.pack(side="left", padx=(6, 6))
        self.lv_trainer = tk.BooleanVar(value=self.settings.get("level_trainer_only", False))
        ui.Chip(bar, "Trainer recipes only", ui.CHIP.get("known", GOLD), self.lv_trainer, self.f,
                self.fill_leveling).pack(side="left", padx=(6, 0))

        tiles = tk.Frame(page, bg=PANEL)
        tiles.pack(fill="x", padx=12, pady=10)
        self.lv_tiles = [ui.Tile(tiles, l, self.f) for l in
                         ("Total cost", "Reagents", "Training, plans and ranks", "Crafts")]
        for i, t in enumerate(self.lv_tiles):
            t.grid(row=0, column=i, sticky="ew", padx=(0 if i == 0 else 8, 0))
            tiles.columnconfigure(i, weight=1)

        cols = [("skill", "Skill", 74, "w", False), ("item", "Recipe", 200, "w", True),
                ("n", "Crafts", 84, "e", False),
                ("orange", "Or.", 38, "e", False), ("yellow", "Ye.", 38, "e", False),
                ("green", "Gr.", 38, "e", False), ("gray", "Gy.", 38, "e", False),
                ("learn", "Learn from", 190, "w", False), ("cost", "Reagents", 84, "e", False),
                ("sells", "Sells for", 76, "e", False)]
        self.lt = ui.Table(page, cols, self.f, on_select=self._level_detail)
        credit = tk.Label(page, text=f"Skill-up levels: Zephras  ·  {whatstraining.CREDIT}  ↗",
                          bg=PANEL, fg=DIM, font=self.f.small, cursor="hand2")
        credit.pack(side="bottom", anchor="e", padx=14, pady=(0, 8))
        credit.bind("<Button-1>", lambda e: webbrowser.open(zephras_mod.HOME))
        self.lt.pack(fill="both", expand=True, padx=12, pady=(0, 6))
        return page

    # ================================================================== gathering page
    def _build_gathering(self, parent):
        page = tk.Frame(parent, bg=PANEL)
        head = tk.Frame(page, bg=PANEL)
        head.pack(fill="x", padx=16, pady=(14, 4))
        tk.Label(head, text="Refine or sell raw?", bg=PANEL, fg=TITLE, font=self.f.title,
                 anchor="w").pack(fill="x")
        self.ga_note = tk.Label(head, text="", bg=PANEL, fg=DIM, font=self.f.small, anchor="w",
                                justify="left", wraplength=900)
        self.ga_note.pack(fill="x", pady=(2, 0))
        head.bind("<Configure>", lambda e: self.ga_note.configure(wraplength=max(300, e.width - 10)))

        chips = ui.Flow(page)
        chips.pack(fill="x", padx=12, pady=(8, 0))
        shown = self.settings.get("gather_groups") or list(gathering.GROUPS)
        self.ga_groups = {}

        def changed():
            self.settings["gather_groups"] = [g for g, v in self.ga_groups.items() if v.get()]
            self.fill_gathering()
        for g, prof in gathering.GROUPS.items():
            self.ga_groups[g] = tk.BooleanVar(value=g in shown)
            chips.add(ui.Chip(chips, g, ui.CHIP.get(prof, GOLD), self.ga_groups[g], self.f,
                              changed))

        tiles = tk.Frame(page, bg=PANEL)
        tiles.pack(fill="x", padx=12, pady=10)
        self.ga_tiles = [ui.Tile(tiles, l, self.f) for l in
                         ("Worth refining", "Best smelt", "Best leather", "Sell raw")]
        for i, t in enumerate(self.ga_tiles):
            t.grid(row=0, column=i, sticky="ew", padx=(0 if i == 0 else 8, 0))
            tiles.columnconfigure(i, weight=1)

        cols = [("item", "Refined", 150, "w", True), ("need", "Needs", 108, "w", False),
                ("from", "From", 180, "w", False), ("raw", "Raw sells", 76, "e", False),
                ("buy", "Buy", 58, "e", False), ("out", "Refined sells", 88, "e", False),
                ("gain", "Gain / craft", 82, "e", False), ("per", "Per raw", 66, "e", False),
                ("verdict", "Do", 64, "w", False), ("sold", "Sold/day", 96, "e", False),
                ("liq", "Liquidity", 80, "e", False)]
        self.gt = ui.Table(page, cols, self.f, on_select=self._gather_detail,
                           on_sort=lambda k: self._sort_by("gathering", k, self.fill_gathering))
        credit = tk.Label(page, text=f"Sales data: {umbral_mod.CREDIT}  ↗", bg=PANEL, fg=DIM,
                          font=self.f.small, cursor="hand2")
        credit.pack(side="bottom", anchor="e", padx=14, pady=(0, 8))
        credit.bind("<Button-1>", lambda e: webbrowser.open(umbral_mod.HOME))
        self.gt.pack(fill="both", expand=True, padx=12, pady=(0, 6))
        return page

    def _item_per_day(self, iid):
        """Units of an item sold per day, as _per_day; None when unknown."""
        d, t = self.demand.get(str(iid)), self.tsm.get(str(iid))
        if self._own_ready() or not (t and t.get("sold_per_day") is not None):
            return d["per_day"] if d and d.get("per_day") is not None else None
        return float(t["sold_per_day"])

    def _gathering_rows(self):
        """The Gathering tab's rows (refine or sell raw), also written for the addon's tooltips."""
        items = self.recipes.get("items", {})
        vendor_sell = {int(k): it["vendor_sell"] for k, it in items.items()
                       if it.get("vendor_sell")}
        sale_rates = {int(k): t["sale_rate"] for k, t in self.tsm.items()
                      if t.get("sale_rate") is not None}
        return gathering.compare(
            self.recipes.get("recipes", []), self.priced,
            store.vendor_prices(self.settings, items),
            lambda i: (items.get(str(i)) or {}).get("name"),
            faction=self.settings.get("faction", "Horde"),
            price_field=self.settings.get("price_field", "smart"), vendor_sell=vendor_sell,
            sale_rates=sale_rates, listing_hours=int(self.settings.get("listing_hours", 24)),
            skills=self._skills())

    def _addon_refine_rows(self):
        out = []
        for r in self._gathering_rows():
            if r["gain"] is None:
                continue
            liq = gathering.liquidity(r, self._item_per_day)
            out.append({"item": r["recipe"]["item_id"],
                        "name": self.item_name(r["recipe"]["item_id"], r["recipe"].get("name", "")),
                        "qty": r.get("qty") or 1,
                        "gain": r["gain"], "prof": r["recipe"]["profession"],
                        "skill": r["need"][1], "liq": liq.get("ratio"),
                        "raw": [(p["id"], p["n"]) for p in r["parts"] if p["kind"] == "raw"],
                        "bought": r["bought"] or 0})
        return out

    def fill_gathering(self):
        if not hasattr(self, "gt"):
            return
        self.gather = []
        if not getattr(self, "priced", None):
            self.ga_note.configure(text="Waiting for prices…")
            self.gt.set_rows([])
            for t in self.ga_tiles:
                t.set("—", MUTED)
            return
        faction = self.settings.get("faction", "Horde")
        cut = engine.AH_CUT.get(faction, 0.05)
        rows = self._gathering_rows()
        self.gather = rows
        self.ga_note.configure(text=(
            f"Per craft: what the raw materials would sell for on the AH against what the "
            f"refined item sells for, both after the {cut:.0%} cut and the listing deposits "
            f"expected to be lost, minus reagents you have to buy (Coal, Salt, Flux: vendor or "
            f"AH, whichever is cheaper). Mining also lists every craft made only from ore, stone "
            f"or coal, like sharpening stones (Blacksmithing) and blasting powder "
            f"(Engineering), which need that profession. Refining hides and leather uses Leatherworking "
            f"recipes, so it needs a Leatherworker. Sold/day is refined / raw: a gain on an "
            f"item nobody buys won't turn into gold. Liquidity compares one craft's worth: refined "
            f"crafts sold a day ÷ raw crafts sold a day (the slowest raw input), so ▲ 2× means "
            f"the refined item sells twice as fast as the raw it's made from, ▼ 0.5× half as "
            f"fast. Dimmed rows need more skill than your "
            f"characters have. Click a row for the breakdown."))
        groups = [g for g, v in self.ga_groups.items() if v.get()]
        table, i = [], 0
        subs = {"Mining": "smelting, and crafts made only from ore and stone", "Skinning": "curing hides and combining "
                "leather (Leatherworking recipes)"}
        key, desc = self.sort["gathering"]
        # "Do": refine-worthy first, best gain first within each verdict
        verdict_rank = lambda r: None if r["gain"] is None else (r["gain"] <= 0, -r["gain"])
        keyf = {"item": lambda r: self.item_name(r["recipe"]["item_id"],
                                                 r["recipe"].get("name", "")),
                "need": lambda r: (r["recipe"]["profession"] != "Mining", r["need"][0],
                                   r["need"][1]),
                "from": lambda r: " ".join(p["name"] for p in r["parts"]),
                "raw": lambda r: r["raw_net"] if any(p["kind"] == "raw" for p in r["parts"])
                and all(p["value"] is not None for p in r["parts"]) else None,
                "buy": lambda r: r["bought"] or None, "out": lambda r: r["out_net"],
                "gain": lambda r: r["gain"], "per": lambda r: r["per_raw"],
                "verdict": verdict_rank,
                "sold": lambda r: self._item_per_day(r["recipe"]["item_id"]),
                "liq": lambda r: r["liq"]["ratio"]}[key]
        for r in rows:
            r["liq"] = gathering.liquidity(r, self._item_per_day)
        self.gt.set_sort(key, desc)
        for g in groups:
            mine = [r for r in rows if r["group"] == g]
            if not mine:
                continue
            have = sorted([r for r in mine if keyf(r) is not None], key=keyf, reverse=desc)
            mine = have + [r for r in mine if keyf(r) is None]
            table.append({"section": g, "color": GOLD, "sub": subs[g]})
            for r in mine:
                rec = r["recipe"]
                iid = rec["item_id"]
                raw = [p for p in r["parts"] if p["kind"] == "raw"]
                frm = " + ".join(f"{p['n']:g} {self.item_name(p['id'], p['name'])}"
                                 for p in r["parts"])
                if r["qty"] != 1:
                    frm += f"  → {r['qty']:g}"
                gain = r["gain"]
                if gain is None:
                    verdict, vc = "no price", DIM
                elif gain > 0:
                    verdict = ("Smelt" if rec["profession"] == "Mining" else
                               "Craft" if g == "Mining" else "Refine")
                    vc = GOOD
                else:
                    verdict, vc = "Sell raw", BAD
                out_day = self._item_per_day(iid)
                raw_day = self._item_per_day(raw[0]["id"]) if raw else None
                sold = (f"{out_day:,.0f}" if out_day is not None else "—") + " / " + \
                       (f"{raw_day:,.0f}" if raw_day is not None else "—")
                dim = not r["can"]
                table.append({"iid": f"ga:{iid}", "stripe": i % 2 == 1, "cells": [
                    (self.item_name(iid, rec.get("name", "")),
                     MUTED if dim else self.quality_color(iid)),
                    (f"{gathering.SHORT.get(r['need'][0], r['need'][0])} {r['need'][1]}",
                     BAD if dim else MUTED),
                    (frm, MUTED if dim else TEXT),
                    (engine.gold_short(r["raw_net"]) if raw else "—", TEXT),
                    (engine.gold_short(r["bought"]) if r["bought"] else "—", MUTED),
                    (engine.gold_short(r["out_net"]) if r["out_net"] is not None else "—",
                     TEXT),
                    (engine.gold_short(gain) if gain is not None else "—", money_color(gain)),
                    (engine.gold_short(r["per_raw"]) if r["per_raw"] is not None else "—",
                     money_color(r["per_raw"])),
                    (verdict, vc), (sold, MUTED), self._liq_cell(r["liq"]["ratio"])]})
                i += 1
        self.gt.set_rows(table, keep_selection=False)
        shown = [r for r in rows if r["group"] in groups and r["gain"] is not None]
        good = [r for r in shown if r["gain"] > 0]
        self.ga_tiles[0].set(f"{len(good)} of {len(shown)}", GOOD if good else MUTED,
                             "refines that gain gold")
        for t, g in ((self.ga_tiles[1], "Mining"), (self.ga_tiles[2], "Skinning")):
            best = max((r for r in rows if r["group"] == g and r["gain"] is not None),
                       key=lambda r: r["gain"], default=None)
            if best and g in groups:
                t.set(engine.gold_short(best["gain"]), money_color(best["gain"]),
                      f"{self.item_name(best['recipe']['item_id'])} per craft")
            else:
                t.set("—", MUTED)
        worst = min(shown, key=lambda r: r["gain"], default=None)
        if worst and worst["gain"] < 0:
            self.ga_tiles[3].set(engine.gold_short(worst["gain"]), BAD,
                                 f"{self.item_name(worst['recipe']['item_id'])}: sell raw")
        else:
            self.ga_tiles[3].set("—", MUTED)
        if getattr(self, "current", None) == "gathering":
            self._gather_detail(None)

    @staticmethod
    def _liq_cell(ratio):
        """Liquidity ratio as a table cell: ▲ refined sells faster, ▼ slower."""
        if ratio is None:
            return ("—", DIM)
        if ratio == float("inf"):
            return ("▲ raw unsold", GOOD)
        if ratio >= 1.1:
            return (f"▲ {ratio:.1f}×" if ratio < 10 else f"▲ {ratio:.0f}×", GOOD)
        if ratio <= 0.9:
            return (f"▼ {ratio:.2f}×" if round(ratio, 1) < 0.1 else f"▼ {ratio:.1f}×", BAD)
        return (f"≈ {ratio:.1f}×", MUTED)

    def _gather_detail(self, iid):
        """Left panel on the Gathering page: one refine's breakdown."""
        for w in self.detail.winfo_children():
            w.destroy()
        r = next((x for x in getattr(self, "gather", []) or []
                  if iid and f"ga:{x['recipe']['item_id']}" == str(iid)), None)
        if not r:
            tk.Label(self.detail, text="Click a row to see what\nrefining it gains or loses",
                     bg=PANEL, fg=MUTED, font=self.f.body, justify="center").pack(expand=True)
            return
        d = self._scrolling(self.detail)
        rec = r["recipe"]
        top = tk.Frame(d, bg=PANEL)
        top.pack(fill="x", padx=14, pady=(14, 4))
        tk.Label(top, text=self.item_name(rec["item_id"], rec.get("name", "")), bg=PANEL,
                 fg=self.quality_color(rec["item_id"]), font=self.f.title, anchor="w",
                 wraplength=DETAIL_WRAP, justify="left").pack(fill="x")
        need = f"{r['need'][0]} {r['need'][1]}"
        tk.Label(top, text=f"Needs {need}" + ("" if r["can"] else "  ·  above your skill"),
                 bg=PANEL, fg=MUTED if r["can"] else BAD, font=self.f.body,
                 anchor="w").pack(fill="x")
        grid = tk.Frame(d, bg=PANEL)
        grid.pack(fill="x", padx=14, pady=8)
        tiles = [("Raw sells for", engine.gold(r["raw_net"]), TEXT),
                 ("Bought reagents", engine.gold(r["bought"]), TEXT),
                 ("Refined sells for", engine.gold(r["out_net"]), TEXT),
                 ("Gain / craft", engine.gold(r["gain"]), money_color(r["gain"]))]
        for n, (label, value, color) in enumerate(tiles):
            t = ui.Tile(grid, label, self.f)
            t.set(value, color)
            t.grid(row=n // 2, column=n % 2, sticky="ew", padx=(0 if n % 2 == 0 else 6, 0),
                   pady=3)
            grid.columnconfigure(n % 2, weight=1)
        ui.Section(d, "Per craft", self.f, "net of cut and deposits").pack(
            fill="x", padx=14, pady=(8, 4))
        box = tk.Frame(d, bg=PANEL)
        box.pack(fill="x", padx=14)
        lines = [(p["id"], p["name"], p["n"], p["value"],
                  "sell raw" if p["kind"] == "raw" else f"buy · {p['how']}")
                 for p in r["parts"]]
        lines.append((rec["item_id"], rec.get("name", ""), r["qty"], r["out_net"], "refined"))
        for rid, name, qty, value, how in lines:
            row = tk.Frame(box, bg=PANEL_2)
            row.pack(fill="x", pady=1)
            tk.Label(row, text=f"{qty:g}×", bg=PANEL_2, fg=MUTED, font=self.f.bold, width=5,
                     anchor="e").pack(side="left")
            tk.Label(row, text=self.item_name(rid, name), bg=PANEL_2, fg=self.quality_color(rid),
                     font=self.f.body, anchor="w").pack(side="left", padx=4)
            tk.Label(row, text=engine.gold_short(value) if value is not None else "no price",
                     bg=PANEL_2, fg=TEXT if value is not None else BAD,
                     font=self.f.body).pack(side="right", padx=6)
            tk.Label(row, text=how, bg=PANEL_2, fg=DIM, font=self.f.small).pack(side="right",
                                                                                padx=4)
        cut = engine.AH_CUT.get(self.settings.get("faction", "Horde"), 0.05)
        hours = int(self.settings.get("listing_hours", 24))
        ui.Section(d, "Lost deposits", self.f, "already in the sale values above").pack(
            fill="x", padx=14, pady=(10, 4))
        tk.Label(d, text=f"Same math as the Crafts tab: each sale price is after the {cut:.0%} "
                         f"cut and the {hours} h listing deposits expected to expire before it "
                         f"sells, deposit × (1 − p) ÷ p, p = share of listings that sell "
                         f"(TSM; 50% when unknown).",
                 bg=PANEL, fg=DIM, font=self.f.small, anchor="w", justify="left",
                 wraplength=DETAIL_WRAP).pack(fill="x", padx=16, pady=(0, 4))
        dep_lines = [(p["id"], p["name"], p.get("rate"), p.get("dep_loss"))
                     for p in r["parts"] if p["kind"] == "raw"]
        dep_lines.append((rec["item_id"], rec.get("name", ""), r.get("out_rate"),
                          r.get("out_loss")))
        for rid, name, rate, loss in dep_lines:
            row = tk.Frame(d, bg=PANEL_2)
            row.pack(fill="x", padx=14, pady=1)
            tk.Label(row, text=self.item_name(rid, name), bg=PANEL_2,
                     fg=self.quality_color(rid), font=self.f.body, anchor="w").pack(
                side="left", padx=(8, 4))
            tk.Label(row, text=engine.gold_short(loss) if loss is not None else "—",
                     bg=PANEL_2, fg=BAD if loss and loss >= 1 else TEXT,
                     font=self.f.body).pack(side="right", padx=6)
            tk.Label(row, text=(f"{rate:.0%} sell" if rate is not None else "50% assumed"),
                     bg=PANEL_2, fg=DIM, font=self.f.small).pack(side="right", padx=4)
        ui.Section(d, "Demand", self.f, "units sold per day").pack(fill="x", padx=14,
                                                                   pady=(10, 4))
        lq = r.get("liq") or gathering.liquidity(r, self._item_per_day)
        text, color = self._liq_cell(lq["ratio"])
        if lq["ratio"] is not None:
            verdict = ("refining makes it easier to sell" if lq["ratio"] >= 1.1 else
                       "refining makes it harder to sell" if lq["ratio"] <= 0.9 else
                       "about the same either way")
            tk.Label(d, text=f"Liquidity {text}: {verdict}. Per day the AH takes "
                             f"{lq['out_crafts']:,.1f} crafts' worth refined vs "
                             f"{lq['raw_crafts']:,.1f} raw.",
                     bg=PANEL, fg=color, font=self.f.small, anchor="w", justify="left",
                     wraplength=DETAIL_WRAP).pack(fill="x", padx=16, pady=(0, 4))
        for rid, name in [(p["id"], p["name"]) for p in r["parts"] if p["kind"] == "raw"] + \
                [(rec["item_id"], rec.get("name", ""))]:
            per = self._item_per_day(rid)
            tk.Label(d, text=f"{self.item_name(rid, name)}: "
                             f"{f'{per:,.1f}' if per is not None else 'no sales data'}",
                     bg=PANEL, fg=MUTED, font=self.f.small, anchor="w").pack(fill="x", padx=16)
        if r["missing"]:
            tk.Label(d, text="No price for " + ", ".join(r["missing"]), bg=PANEL, fg=BAD,
                     font=self.f.small, anchor="w", wraplength=DETAIL_WRAP,
                     justify="left").pack(fill="x", padx=16, pady=(8, 0))

    # ------------------------------------------------------------ Working Overtime tracker (owner's ask, 1.61.0)
    def _overtime(self):
        """craftlog.track over every recorded craft (kept until a craft is added or the recipes change)."""
        path = store.data_dir() / addon_mod.CRAFTS
        key = (path.stat().st_mtime if path.exists() else 0, self.leveling_data.get("updated"))
        if key != getattr(self, "_ot_key", None):
            try:
                self._ot = craftlog.track(store._load(addon_mod.CRAFTS, []), self.leveling_data.get("recipes"))
            except Exception:
                store.log_error("Working Overtime tracker", traceback.format_exc())
                self._ot = craftlog.track([], {})
            self._ot_key = key
        return self._ot

    def _talent_ranks(self):
        """{profession: (Working Overtime rank, who)}: the rank of your character with the most skill in it, as last
        seen in game; from the last recorded craft while the addon hasn't told (before 1.47.0)."""
        paths = [store.data_dir() / n for n in ("ledger.json", addon_mod.CRAFTS)]
        key = tuple(p.stat().st_mtime if p.exists() else 0 for p in paths)
        if key != getattr(self, "_ranks_key", None):
            crafted = {c["line"]: c["overtime"] for c in store._load(addon_mod.CRAFTS, []) if c["overtime"] >= 0}
            chars = ((ledger_mod.load() or {}).get("chars") or {}).values()
            self._ranks = {}
            for prof, line in store.PROFESSIONS.items():
                has = [c for c in chars if (c.get("profs") or {}).get(str(line)) is not None]
                best = max(has, key=lambda c: c["profs"][str(line)], default=None)
                rank = best.get("ot") if best else None
                name = best["name"] if best else ""
                if best and rank is None and line not in crafted:
                    name += "; points not read yet, log in once with the new addon"
                self._ranks[prof] = (crafted.get(line, 0) if rank is None else rank, name)
            self._ranks_key = key
        return self._ranks

    def _overtime_button(self):
        """The Leveling tab's button; the header says so once when the answer changes."""
        t = self._overtime()
        news = craftlog.fixed(t) or craftlog.lean(t) and t["state"]
        self.ot_btn.configure(text=f"Working Overtime: {craftlog.short(t)}",
                              fg=GOLD if self.ot_open else GOOD if news else TEXT)
        now = [t["state"], t["use"]]
        if t["n"] and now != self.settings.get("overtime_said"):
            self.settings["overtime_said"] = now
            store.save_settings(self.settings)
            self.progress.configure(text=f"Working Overtime: {craftlog.short(t)}; the leveling routes "
                                         f"{'count it' if t['use'] else 'leave it out'}", fg=GOOD)
            self.after(60_000, lambda: self.progress.configure(text="", fg=GOLD_SOFT))

    def _overtime_toggle(self):
        self.ot_open = not self.ot_open
        self._level_detail(None)

    def _overtime_detail(self):
        for w in self.detail.winfo_children():
            w.destroy()
        t = self._overtime()
        side, state = craftlog.lean(t), t["state"]
        d = self._scrolling(self.detail)

        def para(text, color=MUTED, font=None, pady=(0, 4)):
            tk.Label(d, text=text, bg=PANEL, fg=color, font=font or self.f.small, anchor="w", justify="left",
                     wraplength=DETAIL_WRAP).pack(fill="x", padx=14, pady=pady)

        def line(text, right, color=MUTED, right_color=TEXT):
            row = tk.Frame(d, bg=PANEL_2)
            row.pack(fill="x", padx=14, pady=1)
            tk.Label(row, text=text, bg=PANEL_2, fg=color, font=self.f.body, anchor="w").pack(
                side="left", padx=6, pady=2)
            tk.Label(row, text=right, bg=PANEL_2, fg=right_color, font=self.f.body).pack(side="right", padx=6)

        def day(ts):
            return time.strftime("%d %b %Y", time.localtime(ts))
        para("Working Overtime", TITLE, self.f.title, (14, 0))
        short = craftlog.short(t)
        para(short[0].upper() + short[1:], GOOD if "works" in short else BAD if "no effect" in short else GOLD_SOFT,
             self.f.head, (0, 4))
        para("The talent promises 4% more skill-up chance a point (×1.2 at 5/5). Every craft you make is recorded in "
             "game and compared with that.")
        para("The leveling routes " + ("count the bonus" if t["use"] else "leave the bonus out")
             + ", and switch by themselves when the evidence does.", TEXT)
        if not t["crafts"]:
            para("No crafts with the talent recorded yet. Yellow and green crafts on a character with points in it "
                 "are what counts.", GOLD_SOFT)
        else:
            ui.Section(d, "Skill points", self.f, f"{t['crafts']:,} crafts with the talent").pack(
                fill="x", padx=14, pady=(8, 4))
            line("You got", f"{t['points']:,}", TEXT, GOLD_SOFT)
            line("Expected if it works", f"{t['works']:,.0f}")
            line("Expected if it does nothing", f"{t['none']:,.0f}")
            para(f"{t['n']:,} were yellow or green, the only ones the talent can change.", DIM, pady=(3, 0))
            ui.Section(d, "Evidence", self.f).pack(fill="x", padx=14, pady=(10, 4))
            for name, label, sum_ in (("works", "It works", t["up"]), ("none", "No effect", t["down"])):
                if state == name:
                    line(label, "settled", TEXT, GOOD if name == "works" else BAD)
                    continue
                share = min(1.0, sum_ / (craftlog.TURNED if state else craftlog.SETTLED))
                line(label, f"{share:.0%}", TEXT)
                bar = tk.Frame(d, bg=PANEL_2, height=4)
                bar.pack(fill="x", padx=14, pady=(0, 3))
                if share > 0:
                    tk.Frame(bar, bg=GOOD if name == "works" else BAD).place(relwidth=share, relheight=1)
            odds = math.exp(min(20, abs(t["llr"])))
            if odds >= 1.5 and not state:
                para(f"All crafts together fit \"{'works' if t['llr'] > 0 else 'no effect'}\" {odds:,.0f} times better."
                     , pady=(2, 0))
            if state:
                para("Only newer crafts can turn this over, so a change shows even after years of the same.", DIM)
            else:
                para(f"100% is 1,000 to 1. About {t['need']:,} more yellow or green crafts at 5/5 would settle it.",
                     DIM)
            if t["changes"]:
                ui.Section(d, "History", self.f).pack(fill="x", padx=14, pady=(10, 4))
                for c in reversed(t["changes"]):
                    line("Works" if c["state"] == "works" else "No effect", f"from about {day(c['since'])}",
                         GOOD if c["state"] == "works" else BAD)
            ui.Section(d, "By day", self.f, "got · if works / if not").pack(fill="x", padx=14, pady=(10, 4))
            build = None
            for r in t["days"][:40]:
                if r["build"] and r["build"] != build:
                    build = r["build"]
                    para(f"Game build {build}", DIM, pady=(4, 0))
                line(f"{day(r['t'])} · {r['crafts']}", f"{r['points']} · {r['works']:.0f} / {r['none']:.0f}")
        chars = [c for c in ((ledger_mod.load() or {}).get("chars") or {}).values() if c.get("ot") is not None]
        if chars:
            ui.Section(d, "Your characters", self.f, "points in the talent").pack(fill="x", padx=14, pady=(10, 4))
            for c in sorted(chars, key=lambda c: (-c["ot"], c["name"])):
                line(c["name"], f"{c['ot']}/5", TEXT, GOLD_SOFT if c["ot"] else MUTED)
        if t["plain"]["crafts"]:
            p = t["plain"]
            ui.Section(d, "Without the talent", self.f, "checks the usual chance").pack(
                fill="x", padx=14, pady=(10, 4))
            line(f"{p['crafts']:,} crafts", f"{p['points']:,} · expected {p['none']:,.0f}")
        ui.Button(d, "Back to the shopping list", self._overtime_toggle, self.f).pack(anchor="w", padx=14, pady=12)

    def _level_start(self, prof):
        v = self.settings["skills"].get(prof)
        return max(1, int(v)) if v is not None else 1

    def _level_prof(self):
        return next((p for p, v in self.lv_prof.items() if v.get()), None)

    def _spin(self, var, default):
        try:
            return max(1, min(300, int(float(var.get()))))
        except (TypeError, ValueError):
            return default

    def fill_leveling(self):
        if not hasattr(self, "lt"):
            return
        prof = self._level_prof()
        start, target = self._spin(self.lv_from, 1), self._spin(self.lv_to, 300)
        self.settings["level_target"] = target
        self.settings["level_trainer_only"] = self.lv_trainer.get()
        works = self._overtime()["use"]        # the routes follow what the recorded crafts say (owner's ask)
        rank, who = self._talent_ranks().get(prof, (0, ""))
        overtime = rank if works else 0
        self._overtime_button()
        rows = (self.leveling_data.get("recipes") or {}).get(prof)
        self.level = None
        if not rows or not getattr(self, "priced", None):
            self.lv_note.configure(text=(
                "Reading every recipe's skill-up levels from Zephras (once a week, a few "
                "minutes in the background). The route appears here when it's done."
                if not rows else "Waiting for prices…"))
            self.lt.set_rows([])
            for t in self.lv_tiles:
                t.set("—", MUTED)
            return
        if target <= start:
            target = min(300, start + 1)
        items = self.recipes.get("items", {})
        recs = self.recipes.get("recipes", [])
        vendor = store.vendor_prices(self.settings, items)
        skills = self._skills()
        by_item = leveling.craft_recipes(self.leveling_data.get("recipes", {}), recs)

        def can_craft(r):  # make a reagent yourself only with a profession you have
            return bool(skills) and (skills.get(r["profession"]) or 0) >= \
                (r.get("required_skill") or 0)
        pricer = engine.Pricer(self.priced, by_item, vendor,
                               self.settings.get("price_field", "smart"), can_craft)
        names = set((self.settings.get("known_names") or {}).get(prof, []))
        known = set(self.settings.get("known", [])) if (names or self.settings.get("known")) \
            else set()
        cds = frozenset(r["item_id"] for r in recs if r.get("cooldown"))
        self.level = lv = leveling.plan(
            prof, rows, self.wt, pricer, items, self.priced, known, names, start, target,
            faction=self.settings.get("faction", "Horde"), trainer_only=self.lv_trainer.get(),
            cooldown_items=cds, overtime=overtime)
        lv["overtime"] = overtime
        route = lv["route"]
        wt_note = ("Trainer fees, plan items and rank training from your What's Training "
                   "addon." if self.wt.get("path") else
                   "Install the What's Training addon in Forever for trainer fees and rank "
                   "costs (not found, so trainer fees count as 0).")
        self.lv_note.configure(text=(
            f"The cheapest route from {start} to {target} at today's prices: each step crafts "
            f"one recipe for a run of skill points. Orange always gives a point; from yellow "
            f"to gray the chance falls, (gray − skill) ÷ (gray − yellow)"
            f", so Crafts counts the expected misses (+ a few spares for bad luck). Reagents use the cheapest of AH, vendor, or making them "
            f"with a profession you have. Learning a recipe: known ones are free, else "
            f"trainer fee or plan price (AH or vendor; Horde). Cooldown recipes are left out. "
            f"{wt_note} Click a step for its reagents; the left panel shows the shopping list."
            f" Working Overtime: "
            + (f"counted at {rank}/5{f' ({who})' if who else ''}." if works else
               "not counted, your crafts don't show it working.")))
        self.lv_tiles[0].set(engine.gold_short(lv["total"]), GOLD_SOFT,
                             f"{prof} {start}–{route['steps'][-1]['to'] if route['steps'] else start}")
        self.lv_tiles[1].set(engine.gold_short(lv["reagents"]), TEXT,
                             f"{len(lv['shopping'])} kinds of reagent")
        self.lv_tiles[2].set(engine.gold_short(lv["learn"] + lv["rank_fees"]), TEXT,
                             f"recipes {engine.gold_short(lv['learn'])} · ranks "
                             f"{engine.gold_short(lv['rank_fees'])}")
        self.lv_tiles[3].set(f"{lv['crafts']:,}", TEXT,
                             f"{len(route['steps'])} steps · {lv['candidates']} usable recipes")
        table = []
        ranks = list(lv["ranks"])
        for i, st in enumerate(route["steps"]):
            while ranks and st["to"] > ranks[0]["prev_cap"]:  # train it before passing its cap
                table.append(self._rank_row(ranks.pop(0)))
            rec = st["rec"]
            colors = (("orange", SKILL_ORANGE), ("yellow", SKILL_YELLOW),
                      ("green", SKILL_GREEN), ("gray", SKILL_GRAY))
            learn = rec["how"] + (f" · {engine.gold_short(st['learn'])}" if st["learn"] else "")
            sells = None
            if rec.get("item"):
                p = self.priced.get(rec["item"])
                sells = p.get("recent") or p.get("market") if p else None
            table.append({"iid": f"lv:{i}", "stripe": i % 2 == 1, "cells": [
                (f"{st['from']}–{st['to']}", TEXT),
                (rec["name"], self.quality_color(rec["item"]) if rec.get("item") else
                 QUALITY.get("UNCOMMON", TEXT) if rec["name"].startswith("Enchant") else TEXT),
                (f"×{st['n']}" + (f" +{st['spare']}" if st["spare"] else ""), TEXT)] + [
                (str(rec[k]) if rec.get(k) is not None else "—", c) for k, c in colors] + [
                (learn, GOOD if st["learn"] == 0 else MUTED),
                (engine.gold_short(st["reagents_cost"]), TEXT),
                (engine.gold_short(sells) if sells else "—", MUTED)]})
        for r in ranks:
            table.append(self._rank_row(r))
        if route["stuck_at"] is not None:
            table.append({"section": f"Stops at {route['stuck_at']}", "color": BAD,
                          "sub": "no recipe you can get raises the skill further (plans not "
                                 "on the AH or a vendor, or reagents with no price)"})
        self.lt.set_rows(table, keep_selection=False)
        if getattr(self, "current", None) == "leveling":
            self._level_detail(None)

    def _rank_row(self, r):
        fee = engine.gold_short(r["cost"]) if r.get("cost") else \
            ("from a quest" if r.get("how") == "quest" else "fee not listed")
        return {"section": f"{r['rank']}", "color": GOLD,
                "sub": f"train at {r['at']}, raises the cap from {r['prev_cap']} to {r['cap']} "
                       f"· {fee}"}

    def _level_detail(self, iid):
        """Left panel on the Leveling page: a step's reagents, or the whole shopping list."""
        if iid:
            self.ot_open = False
        self._overtime_button()
        if self.ot_open:
            return self._overtime_detail()
        for w in self.detail.winfo_children():
            w.destroy()
        lv = self.level
        if not lv or not lv["route"]["steps"]:
            tk.Label(self.detail, text="The shopping list for the\nroute appears here",
                     bg=PANEL, fg=MUTED, font=self.f.body, justify="center").pack(expand=True)
            return
        d = self._scrolling(self.detail)
        step = None
        if iid and str(iid).startswith("lv:"):
            step = lv["route"]["steps"][int(str(iid)[3:])]
        top = tk.Frame(d, bg=PANEL)
        top.pack(fill="x", padx=14, pady=(14, 4))
        if step:
            rec = step["rec"]
            tk.Label(top, text=rec["name"], bg=PANEL, font=self.f.title, anchor="w",
                     fg=self.quality_color(rec["item"]) if rec.get("item") else TEXT,
                     wraplength=DETAIL_WRAP, justify="left").pack(fill="x")
            tk.Label(top, text=f"Skill {step['from']}–{step['to']}  ·  ×{step['n']} crafts  ·  "
                               f"{rec['how']}", bg=PANEL, fg=MUTED, font=self.f.body,
                     anchor="w", wraplength=DETAIL_WRAP, justify="left").pack(fill="x")
            src = rec.get("source")
            if src and src not in ("-", "Trainer", "With the skill"):
                tk.Label(top, text=f"Zephras: {src}", bg=PANEL, fg=DIM, font=self.f.small,
                         anchor="w", wraplength=DETAIL_WRAP, justify="left").pack(fill="x")
            per = []
            for s in range(step["from"], step["to"]):
                per.append(engine.skillup_chance(s, rec["yellow"], rec["gray"],
                                                  lv.get("overtime", 0)))
            tk.Label(top, text=(f"Skill-up chance {per[0]:.0%} at {step['from']}, "
                                f"{per[-1]:.0%} at {step['to'] - 1}. Expected "
                                f"{step['crafts']:.1f} crafts; buy for {step['n'] + step['spare']}."),
                     bg=PANEL, fg=DIM, font=self.f.small, anchor="w", wraplength=DETAIL_WRAP,
                     justify="left").pack(fill="x", pady=(4, 0))
            lines = [(rid, name, per_ * (step["n"] + step["spare"]), unit, how)
                     for rid, name, per_, unit, how in rec["parts"]]
            title, sub = "Reagents", f"for {step['n'] + step['spare']} crafts"
        else:
            tk.Label(top, text="Shopping list", bg=PANEL, fg=TITLE, font=self.f.title,
                     anchor="w").pack(fill="x")
            tk.Label(top, text=f"Everything for the route · {engine.gold_short(lv['reagents'])}",
                     bg=PANEL, fg=MUTED, font=self.f.body, anchor="w").pack(fill="x")
            lines = [(s["id"], s["name"], s["qty"], s["unit"], s["how"]) for s in lv["shopping"]]
            title, sub = "Reagents", "click a step for its own list"
        ui.Section(d, title, self.f, sub).pack(fill="x", padx=14, pady=(8, 4))
        box = tk.Frame(d, bg=PANEL)
        box.pack(fill="x", padx=14)
        for rid, name, qty, unit, how in lines:
            row = tk.Frame(box, bg=PANEL_2)
            row.pack(fill="x", pady=1)
            tk.Label(row, text=f"{qty:g}×", bg=PANEL_2, fg=MUTED, font=self.f.bold, width=5,
                     anchor="e").pack(side="left")
            tk.Label(row, text=self.item_name(rid, name), bg=PANEL_2, fg=self.quality_color(rid),
                     font=self.f.body, anchor="w").pack(side="left", padx=4)
            tk.Label(row, text=engine.gold_short(unit * qty) if unit else "—", bg=PANEL_2,
                     fg=TEXT, font=self.f.body).pack(side="right", padx=6)
            tk.Label(row, text={"AH": "AH", "vendor": "vendor", "craft": "make"}.get(how, how),
                     bg=PANEL_2, fg=DIM, font=self.f.small).pack(side="right", padx=4)
        if not step and lv["skipped"]:
            reasons = {}
            for _, why in lv["skipped"]:
                reasons[why] = reasons.get(why, 0) + 1
            tk.Label(d, text="Left out: " + ", ".join(f"{n} {w}" for w, n in
                                                      sorted(reasons.items(), key=lambda x: -x[1])),
                     bg=PANEL, fg=DIM, font=self.f.small, anchor="w", justify="left",
                     wraplength=DETAIL_WRAP).pack(fill="x", padx=16, pady=(8, 12))

    def _plan_how(self, plan, rec):
        """How the reagents are got in a plan, in words ("buy all reagents", or a split)."""
        steps = sorted(plan["steps"], key=lambda s: -s["n"])
        if len(steps) == 1:
            return self._option_text(steps[0]["option"], rec)
        return " + ".join(f"{s['n']}× {self._option_text(s['option'], rec)}" for s in steps)

    def fill_plan(self):
        share = float(self.settings.get("sales_share", 0.5))
        hours = self._sell_hours()
        self.plan_title.configure(text=f"What to craft this session ({hours:g} h trade window)")
        self.plan_note.configure(text=(
            f"For each craft: how many will sell in your {hours:g} h window (sold/day × your "
            f"{share:.0%} share × {hours:g} h), so making more just ties up materials. Expected "
            f"profit = that many × profit each, after the AH cut and expected lost deposits. "
            f"Each craft uses its cheapest way to get the reagents (buy them, or make them, "
            f"e.g. smelt bars); Crafting = cast time for the batch. Recipes you can craft now; "
            f"click one for details. Change the window and your share in Settings."))
        rows = []
        for r in self.rows:
            plan = self.session.get(r["recipe"]["item_id"])
            if r["craftable"] and plan and plan["gold"] > 0 and \
                    self.v_prof[r["recipe"]["profession"]].get():
                rows.append((r, plan))
        n_of = lambda p: sum(s["n"] for s in p["steps"])
        key, desc = self.sort["plan"]
        keyf = {"rank": lambda x: x[1]["gold"], "item": lambda x: x[0]["recipe"]["name"],
                "make": lambda x: n_of(x[1]), "gold": lambda x: x[1]["gold"],
                "each": lambda x: x[1]["gold"] / max(n_of(x[1]), 1),
                "time": lambda x: x[1]["secs"], "sold": lambda x: self._per_day(x[0]) or 0,
                "how": lambda x: self._plan_how(x[1], x[0]["recipe"])}.get(key)
        if keyf is None:
            key, desc = "gold", True
            keyf = lambda x: x[1]["gold"]
        self.pt.set_sort(key, desc)
        rows.sort(key=keyf, reverse=desc)
        total = sum(p["gold"] for _, p in rows)
        mins = sum(p["secs"] for _, p in rows) / 60
        table = [{"section": "Crafts that will sell", "color": GOLD,
                  "sub": f"{len(rows)} crafts · {engine.gold_short(total)} if you make them all "
                         f"· {hms(mins * 60)} of crafting"}]
        for n, (r, plan) in enumerate(rows, 1):
            rec = r["recipe"]
            made = n_of(plan)
            per_day = self._per_day(r)
            mins_ = plan["secs"] / 60
            cells = [(f"{n}.", DIM), (rec["name"], self.quality_color(rec["item_id"])),
                     (str(made) if (rec.get("qty", 1) or 1) == 1
                      else f"{made} ({made * rec['qty']:g})", TEXT),
                     (engine.gold_short(plan["gold"]), GOOD),
                     (engine.gold_short(plan["gold"] / made), money_color(plan["gold"])),
                     (hms(plan["secs"]), TEXT),
                     (f"{per_day:.1f}" if per_day is not None else "—", MUTED),
                     (self._plan_how(plan, rec), MUTED)]
            table.append({"iid": str(rec["item_id"]), "stripe": n % 2 == 0, "cells": cells})
        self.pt.set_rows(table)

    # ================================================================== detail panel
    def show_detail(self, iid):
        self.selected = iid
        for w in self.detail.winfo_children():
            w.destroy()
        r = self.row_by_id.get(str(iid))
        if not r:
            tk.Label(self.detail, text="Select a craft to see its\ncost breakdown", bg=PANEL,
                     fg=MUTED, font=self.f.body, justify="center").pack(expand=True)
            return
        d = self._scrolling(self.detail)
        rec = r["recipe"]
        top = tk.Frame(d, bg=PANEL)
        top.pack(fill="x", padx=14, pady=(14, 4))
        tk.Label(top, text=rec["name"], bg=PANEL, fg=self.quality_color(rec["item_id"]),
                 font=self.f.title, anchor="w", wraplength=DETAIL_WRAP, justify="left").pack(fill="x")
        sub = f"{rec['profession']}  ·  Requires {req_text(rec)}"
        if rec.get("required_estimated"):
            sub += " (trainer, est.)"
        tk.Label(top, text=sub, bg=PANEL, fg=MUTED, font=self.f.body, anchor="w").pack(fill="x")

        grid = tk.Frame(d, bg=PANEL)
        grid.pack(fill="x", padx=14, pady=8)
        cut = engine.AH_CUT.get(self.settings.get("faction", "Horde"), 0.05)
        tiles = [
            ("Craft cost", engine.gold(r["cost"]), TEXT),
            (f"Sells for (after {cut:.0%} cut)" + (", none listed: recent average" if r.get("unlisted") else ""),
             engine.gold(r["revenue"]), TEXT),
            ("Profit / craft", engine.gold(r["profit"]), money_color(r["profit"])),
            ("Margin", f"{r['margin'] * 100:.0f}%" if r["margin"] is not None else "—",
             money_color(r["margin"])),
            (f"Deposit, {self.settings.get('listing_hours', 24)} h listing",
             engine.gold(r["deposit"]), TEXT),
            ("Deposits lost / sale", engine.gold(round(r["deposit_loss"])),
             BAD if r["deposit_loss"] >= 1 else MUTED),
        ]
        if rec.get("plan_item_id"):
            tiles.append(("Plan start-up", startup_text(r) or "—",
                          GOLD_SOFT if r["startup"] else MUTED))
            tiles.append(("Crafts to pay off plan", breakeven_text(r) or "—",
                          TEXT if r["breakeven"] else MUTED))
        for i, (label, value, color) in enumerate(tiles):
            t = ui.Tile(grid, label, self.f)
            t.set(value, color)
            t.v.configure(font=self.f.head)
            t.grid(row=i // 2, column=i % 2, sticky="ew", padx=(0 if i % 2 == 0 else 6, 0),
                   pady=(0, 6))
        grid.columnconfigure(0, weight=1)
        grid.columnconfigure(1, weight=1)
        if r["sale_rate"] is not None and r["sale_rate"] < engine.MIN_SALE_RATE:
            rate = (f"TSM has recorded almost no sales ({r['sale_rate']:.0%} of listings): "
                    f"assumes 1 in {round(1 / engine.MIN_SALE_RATE)} listings sells, so "
                    f"{round(1 / engine.MIN_SALE_RATE) - 1} deposits lost per sale. "
                    f"Included in profit.")
        elif r["sale_rate"] is not None:
            rate = (f"{r['sale_rate']:.0%} of listings sell (TSM), so a sale loses "
                    f"{(1 - r['sale_rate']) / max(r['sale_rate'], engine.MIN_SALE_RATE):.2f} "
                    f"deposits on average. Included in profit.")
        else:
            rate = ("No sale rate for this item yet: assumes 1 expired listing per sale. "
                    "Included in profit.")
        tk.Label(d, text=rate, bg=PANEL, fg=DIM, font=self.f.small, anchor="w", justify="left",
                 wraplength=DETAIL_WRAP).pack(fill="x", padx=16)
        self._source_section(d, rec, r)
        self._time_section(d, r)

        ui.Section(d, "Reagents", self.f, f"{len(r['parts'])} needed").pack(fill="x", padx=14,
                                                                            pady=(6, 4))
        box = tk.Frame(d, bg=PANEL)
        box.pack(fill="x", padx=14)
        for rid, name, n, unit, how in r["parts"]:
            row = tk.Frame(box, bg=PANEL_2)
            row.pack(fill="x", pady=1)
            tk.Label(row, text=f"{n}×", bg=PANEL_2, fg=MUTED, font=self.f.bold, width=4,
                     anchor="e").pack(side="left")
            tk.Label(row, text=self.item_name(rid, name), bg=PANEL_2,
                     fg=self.quality_color(rid), font=self.f.body, anchor="w").pack(side="left", padx=4)
            if unit is None:
                tk.Label(row, text="not on AH", bg=PANEL_2, fg=BAD, font=self.f.small).pack(
                    side="right", padx=8, pady=5)
            else:
                tk.Label(row, text=engine.gold(unit * n), bg=PANEL_2, fg=TEXT,
                         font=self.f.body).pack(side="right", padx=8, pady=5)
                tag_color = {"craft": ui.CHIP["Mining"], "vendor": ui.CHIP["Blacksmithing"]}.get(how, MUTED)
                tk.Label(row, text=how, bg=PANEL_2, fg=tag_color, font=self.f.small).pack(side="right")
            seller = (self.recipes.get("items", {}).get(str(rid)) or {}).get("vendor_from")
            if how == "vendor" and seller:
                tk.Label(box, text=f"      sold by {seller} (Zephras)", bg=PANEL, fg=DIM,
                         font=self.f.small, anchor="w").pack(fill="x")

        ui.Section(d, "Demand", self.f, "last 7 days").pack(fill="x", padx=14, pady=(12, 4))
        dm, tsm = self._d(r), self._t(r)
        wk = self.week.get(str(rec["item_id"]))
        lines = []
        hours = min(168, dm["hours"]) if dm else self.track_hours
        extra = hours - self.own_hours
        if dm and dm["units"] and self.track_hours >= 12:
            pd = dm["per_day"]
            lines.append((f"{'Hourly scans' if extra >= 1 else 'Your scans'}: {dm['units']} sold" + (f" · {pd:.1f}/day" if pd else "")
                          + f" · avg {engine.gold_short(dm['avg_price'])} · last {ago(dm['last_sale'])}",
                          GOOD))
        elif self.track_hours >= 12:
            lines.append((f"No sales seen in {self.track_hours:.0f} h of scans", BAD))
        if extra >= 1:
            lines.append((f"{self.own_hours:.0f} h of your scans + {extra:.0f} missed h from auctionhouse.tk.gg", MUTED))
        if tsm:
            rate = tsm.get("sale_rate")
            lines.append((f"TSM: {tsm.get('sold_per_day', 0):,.1f} sold/day per house"
                          + (f" · {rate * 100:.0f}% of listings sell" if rate is not None else "")
                          + (f" · avg sale {engine.gold_short(tsm['avg_sale'])}"
                             if tsm.get("avg_sale") else ""), TEXT))
        elif not (dm and dm["units"]) and self.track_hours < 12:
            lines.append(self._umbral_status())
        pd = self._per_day(r)
        if pd:
            days = r["listed"] / pd
            lines.append((f"{r['listed']:,} listed now ≈ {days:.1f} days of sales"
                          if days >= 0.1 else f"{r['listed']:,} listed now, sells out fast",
                          BAD if days > 7 else TEXT))
        else:
            lines.append((f"{r['listed']:,} listed in {r['listings']} auctions", TEXT))
        avgs = self.windows.get(str(rec["item_id"]), {})
        if avgs:
            parts = [f"{d}d {engine.gold_short(avgs[d][0])}" for d, _ in engine.BLEND if d in avgs]
            srcs = sorted({avgs[d][1] for d in avgs})
            lines.append(("Market avg: " + " · ".join(parts) + f"  ({' + '.join(srcs)})", TEXT))
        if wk:
            lines.append((f"7-day range {engine.gold_short(wk['low'])}–"
                          f"{engine.gold_short(wk['high'])} · ~{wk['avg_qty']:,} listed", MUTED))
        for line, color in lines:
            tk.Label(d, text=line, bg=PANEL, fg=color, font=self.f.body, anchor="w",
                     justify="left", wraplength=DETAIL_WRAP).pack(fill="x", padx=16)
        if wk and len(wk["series"]) >= 2:
            self._sparkline(d, [p[1] for p in wk["series"]])
        foot = tk.Label(d, text=f"Your-scan sales are estimates (a cancelled auction can look like "
                                f"a sale). TSM sales, sale rates and daily history: "
                                f"{umbral_mod.CREDIT} ↗", bg=PANEL, fg=DIM, font=self.f.small,
                        justify="left", anchor="w", wraplength=DETAIL_WRAP, cursor="hand2")
        foot.pack(side="bottom", fill="x", padx=14, pady=10)
        foot.bind("<Button-1>", lambda e: webbrowser.open(umbral_mod.HOME))

        known = int(rec["item_id"]) in set(self.settings.get("known", []))
        ui.Button(d, "✓  Known recipe" if known else "Mark as known",
                  lambda: self.toggle_known(str(rec["item_id"])), self.f,
                  accent=not known).pack(side="bottom", fill="x", padx=14)

    def _scrolling(self, parent):
        """A frame inside `parent` that scrolls (mouse wheel or scrollbar) when it's too tall."""
        canvas = tk.Canvas(parent, bg=PANEL, highlightthickness=0)
        sb = ttk.Scrollbar(parent, orient="vertical", command=canvas.yview)
        inner = tk.Frame(canvas, bg=PANEL)
        win = canvas.create_window(0, 0, window=inner, anchor="nw")

        def layout(_=None):
            canvas.configure(scrollregion=(0, 0, inner.winfo_reqwidth(), inner.winfo_reqheight()))
            canvas.itemconfigure(win, width=canvas.winfo_width())
            if inner.winfo_reqheight() > canvas.winfo_height() > 1:
                if not sb.winfo_ismapped():
                    sb.pack(side="right", fill="y", before=canvas)
            elif sb.winfo_ismapped():
                sb.pack_forget()
                canvas.yview_moveto(0)
        inner.bind("<Configure>", layout)
        canvas.bind("<Configure>", layout)
        canvas.pack(side="left", fill="both", expand=True)

        def wheel(e):
            if sb.winfo_ismapped():
                canvas.yview_scroll(int(-e.delta / 120) * 3, "units")
        canvas.bind("<Enter>", lambda e: canvas.bind_all("<MouseWheel>", wheel))
        canvas.bind("<Leave>", lambda e: canvas.unbind_all("<MouseWheel>"))
        return inner

    def _source_section(self, d, rec, r):
        """Where to get the recipe: trainer, or the plan's vendors/quests/drops (Zephras)."""
        ui.Section(d, "Where to get it", self.f).pack(fill="x", padx=14, pady=(12, 4))
        box = tk.Frame(d, bg=PANEL)
        box.pack(fill="x", padx=16)

        def line(text, color=TEXT, font=None, link=None, pady=0):
            lb = tk.Label(box, text=text, bg=PANEL, fg=color, font=font or self.f.body,
                          anchor="w", justify="left", wraplength=DETAIL_WRAP,
                          cursor="hand2" if link else "")
            lb.pack(fill="x", pady=(pady, 0))
            if link:
                lb.bind("<Button-1>", lambda e: webbrowser.open(link))
            return lb

        plan_id = rec.get("plan_item_id")
        source = rec.get("source") or ""
        if not plan_id:
            if source.startswith("Learned automatically"):
                line(source + ".")
            else:
                line(f"Taught by any {rec['profession']} trainer, at skill {req_text(rec)}.")
            return
        name = rec.get("plan_name") or f"Plan {plan_id}"
        line(name + "  ↗", self.quality_color(plan_id), link=zephras_mod.item_url(plan_id))
        extra = re.sub(r"^.*?skill \d+,?\s*", "", source) if "skill" in source else ""
        if extra:
            line("Needs " + extra, GOLD_SOFT)
        if r["startup"]:
            line(f"On the AH now: {engine.gold_short(r['startup'])}", GOLD_SOFT)
        else:
            line("Not on the AH right now", MUTED)

        hit = store.cached_sources(plan_id)
        if hit is None and plan_id in self._source_errors:
            hit = {"error": self._source_errors.pop(plan_id)}
        if hit is None:
            line("Looking it up on Zephras…", DIM, self.f.small, pady=4)
            self._fetch_sources(plan_id, rec["item_id"])
            return
        if hit.get("error"):
            line(f"Couldn't reach Zephras: {hit['error']}", BAD, self.f.small, pady=4)
            return
        for lst in hit["lists"]:
            limited = lst["title"].lower().startswith("sold in limited")
            line(lst["title"] + (" (vendor restocks slowly)" if limited else ""), MUTED,
                 self.f.small, pady=6)
            rows = lst["rows"]
            if limited:
                line(", ".join(row[0] for row in rows))
                continue
            for row in rows[:SOURCE_ROWS]:
                line(" · ".join(c for c in row if c))
            if len(rows) > SOURCE_ROWS:
                line(f"+ {len(rows) - SOURCE_ROWS} more on Zephras", DIM, self.f.small,
                     link=zephras_mod.item_url(plan_id))
        for note in hit["notes"]:
            line(note, MUTED, self.f.small, pady=4)
        if not hit["lists"] and not hit["notes"]:
            new = " It's new in Forever." if rec.get("new_in_forever") else ""
            line(f"Zephras has no vendor, quest or drop recorded for this plan yet.{new} "
                 f"Players add these as they find them; the app checks again every few days.",
                 MUTED, self.f.small, pady=4)
        line("Look it up on Wowhead ↗  (opens in your browser)", GOLD_SOFT, self.f.body,
             pady=6, link=f"https://www.wowhead.com/forever/item={plan_id}")
        line("Sources: Zephras (player-recorded) ↗", DIM, self.f.small, pady=2,
             link=zephras_mod.item_url(plan_id))

    def _fetch_sources(self, plan_id, iid):
        """Look a plan up on Zephras in the background, then redraw the detail if still shown."""
        if plan_id in self._source_fetching:
            return
        self._source_fetching.add(plan_id)

        def work():
            try:
                store.fetch_sources(plan_id)
                err = None
            except zephras_mod.ZephrasError as e:
                err = str(e)
            except Exception as e:  # a network or parsing surprise shouldn't kill the app
                err = f"{type(e).__name__}: {e}"

            def done():
                self._source_fetching.discard(plan_id)
                if err:
                    self._source_errors[plan_id] = err
                if str(self.selected) == str(iid):
                    self.show_detail(iid)
            self.after(0, done)
        threading.Thread(target=work, daemon=True).start()

    def _time_section(self, d, r):
        rec = r["recipe"]
        cast = rec.get("cast")
        ui.Section(d, "Crafting time", self.f,
                   f"{cast:g} s cast" if cast is not None else "cast time unknown").pack(
            fill="x", padx=14, pady=(10, 4))
        lines = []
        if cast is None:
            lines.append(("Zephras hasn't given this recipe's cast time yet, so it's left out "
                          "of gold/hour and the time plans.", DIM))
        for o in sorted(r.get("options") or [], key=lambda o: -o["profit"] / o["secs"]):
            lines.append((f"{self._option_text(o, rec)}: {engine.gold_short(o['profit'])} "
                          f"profit · {o['secs']:.0f} s each", money_color(o["profit"])))
        cap = self.caps.get(rec["item_id"], 0)
        sess = self.session.get(rec["item_id"])
        if sess and sess["gold"] > 0:
            made = sum(x["n"] for x in sess["steps"])
            lines.append((f"This session: make {made} → {engine.gold_short(sess['gold'])} "
                          f"profit, {sess['secs'] / 60:.1f} min of crafting "
                          f"({self._sell_hours():g} h trade window)", GOOD))
        if r.get("speed"):
            lines.append((f"Gold/hr counts only what sells: {engine.gold_short(r['gph'] or 0)} "
                          f"from an hour, vs {engine.gold_short(r['speed'])} if every craft "
                          f"sold.", MUTED))
        if r.get("options"):
            for m in engine.WINDOWS:
                plan = engine.plan_window([r], m, self.caps)
                if not plan["steps"]:
                    lines.append((f"{m} min: —", DIM))
                    continue
                how = "; ".join(f"{s['n']}× {self._option_text(s['option'], rec)}"
                                for s in plan["steps"])
                lines.append((f"{m} min: {engine.gold_short(plan['gold'])} · {how}",
                              GOOD if plan["gold"] > 0 else DIM))
            qty = rec.get("qty", 1) or 1
            per = f", {qty:g} per craft" if qty != 1 else ""
            lines.append((f"Capped at {cap} crafts: what sells (sold/day × your "
                          f"{float(self.settings.get('sales_share', 0.5)):.0%} share × "
                          f"{self._sell_hours():g} h trade window{per})."
                          if cap else "Fewer than one craft's worth sells in your trade window, "
                                      "so no time plan.", DIM))
        cd = rec.get("cooldown")
        if cd:
            span = f"{cd / 86400:g} days" if cd >= 86400 else f"{cd / 3600:g} h"
            lines.append((f"{span} cooldown (Zephras): at most "
                          f"{max(1, int(self._sell_hours() * 3600 // cd))} per session.", GOLD_SOFT))
        for line, color in lines:
            tk.Label(d, text=line, bg=PANEL, fg=color, font=self.f.small, anchor="w",
                     justify="left", wraplength=DETAIL_WRAP).pack(fill="x", padx=16)

    def _sparkline(self, parent, values):
        w, h = DETAIL_WRAP, 46
        c = tk.Canvas(parent, width=w, height=h, bg=PANEL_2, highlightthickness=0)
        c.pack(padx=16, pady=(6, 0), anchor="w")
        lo, hi = min(values), max(values)
        span = (hi - lo) or 1
        pts = []
        for i, v in enumerate(values):
            x = 8 + i * (w - 16) / (len(values) - 1)
            y = h - 8 - (v - lo) / span * (h - 16)
            pts += [x, y]
        c.create_line(*pts, fill=GOLD, width=2, smooth=True)
        c.create_oval(pts[-2] - 3, pts[-1] - 3, pts[-2] + 3, pts[-1] + 3, fill=GOLD, outline="")
        c.create_text(w - 6, 4, text=engine.gold_short(hi), anchor="ne", fill=DIM, font=self.f.small)
        c.create_text(w - 6, h - 2, text=engine.gold_short(lo), anchor="se", fill=DIM, font=self.f.small)

    # ================================================================== recipes page
    # ================================================================== ledger page
    LEDGER_PERIODS = (("7 days", 7), ("30 days", 30), ("90 days", 90), ("All", None))

    # ================================================================== market page
    # (owner's ask, 1.42.0) Search every item on the auction house away from it: the last scan's prices
    # (Blizzard's hourly snapshot, or the addon's whole-house read when newer), price levels, sales and
    # 21 days of daily lows. Looking only; buying happens in game.
    def _build_market(self, parent):
        page = tk.Frame(parent, bg=PANEL)
        head = tk.Frame(page, bg=PANEL)
        head.pack(fill="x", padx=16, pady=(14, 4))
        tk.Label(head, text="Auction house", bg=PANEL, fg=TITLE, font=self.f.title,
                 anchor="w").pack(fill="x")
        self.mk_note = tk.Label(head, text="", bg=PANEL, fg=DIM, font=self.f.small, anchor="w",
                                justify="left", wraplength=900)
        self.mk_note.pack(fill="x", pady=(2, 0))
        head.bind("<Configure>", lambda e: self.mk_note.configure(wraplength=max(300, e.width - 10)))

        bar = tk.Frame(page, bg=PANEL)
        bar.pack(fill="x", padx=12, pady=(8, 0))
        self.mk_search = tk.StringVar()
        ent = tk.Entry(bar, textvariable=self.mk_search, bg=PANEL_2, fg=TEXT, insertbackground=TEXT,
                       relief="flat", font=self.f.body, highlightthickness=1,
                       highlightbackground=BORDER, highlightcolor=GOLD, width=34)
        ent.pack(side="left", ipady=5, padx=(0, 10))
        tk.Label(bar, text='Search ("quotes" = exact name)', bg=PANEL, fg=DIM,
                 font=self.f.small).pack(side="left")
        self._mk_after = None

        def typed(*_):
            if self._mk_after:
                self.after_cancel(self._mk_after)
            self._mk_after = self.after(200, self.fill_market)
        self.mk_search.trace_add("write", typed)

        chips = ui.Flow(page)
        chips.pack(fill="x", padx=12, pady=(8, 0))
        self.mk_listed = tk.BooleanVar(value=self.settings.get("market_listed", True))
        self.mk_selling = tk.BooleanVar(value=self.settings.get("market_selling", False))

        def flags():
            self.settings["market_listed"] = self.mk_listed.get()
            self.settings["market_selling"] = self.mk_selling.get()
            store.save_settings(self.settings)
            self.fill_market()
        chips.add(ui.Chip(chips, "Listed now", GOOD, self.mk_listed, self.f, flags))
        chips.add(ui.Chip(chips, "Sells daily", GOLD, self.mk_selling, self.f, flags))
        # item types: one at a time ("All" = every type)
        self.mk_class = self.settings.get("market_class") or "All"
        self.mk_class_vars = {}
        self.mk_chips = ui.Flow(page)
        self.mk_chips.pack(fill="x", padx=12, pady=(6, 0))

        cols = [("item", "Item", 220, "w", True), ("cls", "Type", 150, "w", False),
                ("price", "Cheapest", 84, "e", False), ("units", "Listed", 64, "e", False),
                ("auctions", "Auctions", 66, "e", False), ("usual", "Usual price", 92, "e", False),
                ("vs", "vs usual", 74, "e", False), ("sold", "Sold/day", 72, "e", False),
                ("low", "7-day low", 84, "e", False)]
        self.mt = ui.Table(page, cols, self.f, on_select=self._market_detail,
                           on_sort=lambda k: self._sort_by("market", k, self.fill_market))
        credit = tk.Label(page, text=f"Sales data: {umbral_mod.CREDIT}  ↗", bg=PANEL, fg=DIM,
                          font=self.f.small, cursor="hand2")
        credit.pack(side="bottom", anchor="e", padx=14, pady=(0, 8))
        credit.bind("<Button-1>", lambda e: webbrowser.open(umbral_mod.HOME))
        self.mt.pack(fill="both", expand=True, padx=12, pady=(8, 6))
        return page

    def _mk_class_chips(self):
        for w in self.mk_chips.winfo_children():
            w.destroy()
        self.mk_chips.items = []
        counts: dict[str, int] = {}
        for iid in (self.prices.get("items") or {}):
            c = (self.item_index.get(str(iid)) or [None, None, None])[2] or "Other"
            counts[c] = counts.get(c, 0) + 1
        classes = ["All"] + sorted(counts, key=lambda c: -counts[c])
        if self.mk_class not in classes:
            self.mk_class = "All"
        self.mk_class_vars = {}

        def pick(c):
            def fn():
                self.mk_class = c
                for k, v in self.mk_class_vars.items():
                    v.set(k == c)
                self.settings["market_class"] = c
                store.save_settings(self.settings)
                self.fill_market()
            return fn
        for c in classes:
            v = tk.BooleanVar(value=c == self.mk_class)
            self.mk_class_vars[c] = v
            label = c if c == "All" else f"{c} {counts[c]:,}"
            self.mk_chips.add(ui.Chip(self.mk_chips, label, GOLD if c == "All" else MUTED, v, self.f,
                                      pick(c)))
        self._mk_classes_for = (len(self.prices.get("items") or {}), len(self.item_index))

    def _market_rows(self):
        """Every priced item: name, type, the last scan's cheapest / units / auctions, the usual price (median daily
        low of the last 7 days before today) and the cheapest against it, sold a day and the 7-day low. (Until 1.56.0
        "Market" and "ForgeLedger" columns: both equal the cheapest listing for most items.)"""
        ingame = ledger_mod.ingame_daily()
        items = self.prices.get("items") or {}
        own = self.history
        field = self.settings.get("price_field", "smart")
        week = getattr(self, "week", None) or {}
        now = time.time()
        out = []
        for k, p in items.items():
            iid = int(k)
            idx = self.item_index.get(k) or [None, None, None, None]
            pr = (getattr(self, "priced", None) or {}).get(iid) or {}
            w = week.get(k) or {}
            days = addon_mod.daily_lows(own.get(k, []), w.get("daily") or [], now, days=8, ingame=ingame.get(k, ""))
            usual = arbitrage.median_low(days, now)
            lows = [x for x in days if x[0] > now - 7 * 86400]
            unlisted = bool(pr.get("unlisted")) or not p.get("qty")
            out.append({
                "usual": usual, "vs": p["min"] / usual - 1 if usual and p.get("min") and not unlisted else None,
                "id": iid, "name": self.item_name(iid), "cls": idx[2] or "Other", "sub": idx[3] or "",
                "price": p.get("min"), "units": p.get("qty"), "auctions": p.get("listings"),
                "market": p.get("market"), "value": pr.get(field) or pr.get("market"),
                "unlisted": unlisted,
                "sold": self._item_per_day(iid),
                "low": min((x[1] for x in lows), default=None),
                "ladder": p.get("ladder") or []})
        return out

    def fill_market(self):
        if not hasattr(self, "mt") or not hasattr(self, "demand"):
            return
        if getattr(self, "_mk_classes_for", None) != (len(self.prices.get("items") or {}),
                                                     len(self.item_index)):
            self._mk_class_chips()
        lf = store.data_dir() / ledger_mod.FILE
        mt = lf.stat().st_mtime if lf.exists() else 0
        if mt != getattr(self, "_mk_ledger_mtime", None):     # names the addon's scans found
            self._mk_ledger_mtime = mt
            self.ledger_names = (ledger_mod.load() or {}).get("names") or {}
        rows = self._market_rows()
        self.market = {r["id"]: r for r in rows}
        q = self.mk_search.get().strip().lower()
        exact = q[1:-1] if len(q) > 1 and q.startswith('"') and q.endswith('"') else None
        shown = []
        for r in rows:
            n = r["name"].lower()
            if exact is not None and n != exact:
                continue
            if exact is None and q and q not in n and q != str(r["id"]):
                continue
            if self.mk_listed.get() and r["unlisted"]:
                continue
            if self.mk_selling.get() and not (r["sold"] and r["sold"] >= 1):
                continue
            if self.mk_class != "All" and r["cls"] != self.mk_class:
                continue
            shown.append(r)
        key, desc = self.sort["market"]
        keyf = {"item": lambda r: r["name"].lower(), "cls": lambda r: (r["cls"], r["sub"]),
                "price": lambda r: r["price"], "units": lambda r: r["units"],
                "auctions": lambda r: r["auctions"], "usual": lambda r: r["usual"],
                "vs": lambda r: r["vs"], "sold": lambda r: r["sold"],
                "low": lambda r: r["low"]}[key]
        have = sorted([r for r in shown if keyf(r) is not None], key=keyf, reverse=desc)
        shown = have + sorted([r for r in shown if keyf(r) is None], key=lambda r: r["name"].lower())
        self.mt.set_sort(key, desc)
        table = []
        for i, r in enumerate(shown[:3000]):
            un = r["unlisted"]
            sold = r["sold"]
            table.append({"iid": r["id"], "stripe": i % 2 == 1, "cells": [
                (r["name"], self.quality_color(r["id"])),
                (r["cls"] + (f" · {r['sub']}" if r["sub"] and r["sub"] != r["cls"] else ""), MUTED),
                (engine.gold_short(r["price"]) if r["price"] and not un else "—",
                 DIM if un else GOLD_SOFT),
                (f"{r['units']:,}" if r["units"] and not un else "—", TEXT),
                (f"{r['auctions']:,}" if r["auctions"] and not un else "—", MUTED),
                (engine.gold_short(r["usual"]) if r["usual"] else "—", TEXT if r["usual"] else DIM),
                ("—" if r["vs"] is None else f"{r['vs']:+.0%}" if r["vs"] < 9.995 else f"x{r['vs'] + 1:,.0f}",
                 DIM if r["vs"] is None else GOOD if r["vs"] <= -0.15 else BAD if r["vs"] >= 0.25 else MUTED),
                (("—" if sold is None else f"{sold:.1f}" if sold < 10 else f"{sold:,.0f}"),
                 GOOD if (sold or 0) >= 1 else MUTED),
                (engine.gold_short(r["low"]) if r["low"] else "—", MUTED)]})
        self.mt.set_rows(table)
        src = "the in-game read" if self.prices.get("source") == "addon" else "Blizzard's hourly snapshot"
        more = f" (the first 3,000 shown: search to narrow it)" if len(shown) > 3000 else ""
        names = "" if self.item_index else (" Item names are still loading from Blizzard; until then "
                                            "some items show as \"Item 123\".")
        self.mk_note.configure(text=(
            f"{len(shown):,} of {len(rows):,} items{more}. Prices from the last scan, "
            f"{ago(self.prices.get('updated'))} ({src}). Usual price = the middle of the last 7 days' lowest prices; "
            f"green = cheaper than that now, red = dearer. Search works anywhere; buying happens in game. "
            f"Click an item for its price levels and daily lows.{names}{self._neutral_line()}"))

    def _neutral_mtime(self):
        f = store.data_dir() / store.NEUTRAL
        return f.stat().st_mtime if f.exists() else None

    def _neutral_line(self):
        """The neutral house's record (store.update_neutral), read again only when its file changes."""
        f = store.data_dir() / store.NEUTRAL
        mt = f.stat().st_mtime if f.exists() else None
        if mt != getattr(self, "_neutral_mt", "?"):
            self._neutral_mt = mt
            n = store.load_neutral() if mt else {}
            self._neutral_info = (n.get("house_name") or ("neutral house" if n.get("items") else None),
                                  len(n.get("items") or {}), n.get("updated"), len(n.get("daily") or {}))
        name, count, when, days = getattr(self, "_neutral_info", (None, 0, None, 0))
        if not count:
            return ""
        return (f" The neutral {name} is recorded on its own ({count:,} items, {ago(when)}; daily lows of "
                f"{days:,} items kept 60 days), not used for prices yet.")

    def _market_detail(self, iid):
        if getattr(self, "current", None) != "market":
            return
        for w in self.detail.winfo_children():
            w.destroy()
        r = (getattr(self, "market", None) or {}).get(iid)
        if not r:
            tk.Label(self.detail, text="Click an item to see its\nlistings and price history",
                     bg=PANEL, fg=MUTED, font=self.f.body, justify="center").pack(expand=True)
            return
        d = self._scrolling(self.detail)
        top = tk.Frame(d, bg=PANEL)
        top.pack(fill="x", padx=14, pady=(14, 4))
        tk.Label(top, text=r["name"], bg=PANEL, fg=self.quality_color(r["id"]), font=self.f.title,
                 anchor="w", wraplength=DETAIL_WRAP, justify="left").pack(fill="x")
        tk.Label(top, text=" · ".join(x for x in (r["cls"], r["sub"], f"item {r['id']}") if x),
                 bg=PANEL, fg=MUTED, font=self.f.body, anchor="w").pack(fill="x")
        grid = tk.Frame(d, bg=PANEL)
        grid.pack(fill="x", padx=14, pady=8)
        un, sold = r["unlisted"], r["sold"]
        sells = "—"
        if sold:
            hours = 24 / sold
            sells = ("under a minute" if hours < 1 / 60 else f"{hours * 60:.0f} min" if hours < 1 else
                     f"{hours:,.1f} h" if hours < 48 else f"{hours / 24:,.0f} d")
        tiles = [("Cheapest now", "none listed" if un else engine.gold(r["price"]),
                  DIM if un else GOLD_SOFT),
                 ("ForgeLedger's price", engine.gold(r["value"]) if r["value"] else "—", TEXT),
                 ("Sold a day", f"{sold:,.1f}" if sold is not None else "—",
                  GOOD if (sold or 0) >= 1 else MUTED),
                 ("Sells in", sells, TEXT)]
        for n, (label, value, color) in enumerate(tiles):
            t = ui.Tile(grid, label, self.f)
            t.set(value, color)
            t.grid(row=n // 2, column=n % 2, sticky="ew", padx=(0 if n % 2 == 0 else 6, 0), pady=3)
            grid.columnconfigure(n % 2, weight=1)

        def rows_box(lines):
            box = tk.Frame(d, bg=PANEL)
            box.pack(fill="x", padx=14)
            for a, b, c, color in lines:
                row = tk.Frame(box, bg=PANEL_2)
                row.pack(fill="x", pady=1)
                tk.Label(row, text=a, bg=PANEL_2, fg=color, font=self.f.body,
                         anchor="w").pack(side="left", padx=6)
                tk.Label(row, text=c, bg=PANEL_2, fg=DIM, font=self.f.small).pack(side="right", padx=6)
                tk.Label(row, text=b, bg=PANEL_2, fg=TEXT, font=self.f.body).pack(side="right", padx=4)

        if r["ladder"] and not un:
            ui.Section(d, "Listings at the last scan", self.f, ago(self.prices.get("updated"))).pack(
                fill="x", padx=14, pady=(10, 4))
            cum, lines = 0, []
            for unit, n in r["ladder"]:
                cum += n
                lines.append((engine.gold(unit), f"{n:,}", f"{cum:,} so far",
                              GOLD_SOFT if not lines else TEXT))
            rows_box(lines)
            rest = (r["units"] or 0) - cum
            if rest > 0:
                tk.Label(d, text=f"+ {rest:,} more at higher prices (scans keep the cheapest levels).",
                         bg=PANEL, fg=DIM, font=self.f.small, anchor="w").pack(fill="x", padx=16,
                                                                                 pady=(2, 0))
        own = self.history.get(str(r["id"]), [])
        w = (getattr(self, "week", None) or {}).get(str(r["id"])) or {}
        days = addon_mod.daily_lows(own, w.get("daily") or [], time.time(),
                                    ingame=ledger_mod.ingame_daily().get(str(r["id"]), ""))
        if days:
            lows = [x[1] for x in days]
            ui.Section(d, "Daily lows", self.f, f"{len(days)} days").pack(fill="x", padx=14,
                                                                          pady=(10, 4))
            tk.Label(d, text=f"Low {engine.gold_short(min(lows))} · average "
                             f"{engine.gold_short(sum(lows) / len(lows))} · high "
                             f"{engine.gold_short(max(lows))}",
                     bg=PANEL, fg=MUTED, font=self.f.body, anchor="w").pack(fill="x", padx=16,
                                                                             pady=(0, 4))
            rows_box([(time.strftime("%a %d %b", time.gmtime(day)), engine.gold(mn),
                       f"x{q:,}  " + ("scans" if mine else "Umbral"), MUTED)
                      for day, mn, q, mine in days])
        craft = self.row_by_id.get(str(r["id"]))
        if craft and craft.get("profit") is not None:
            ui.Section(d, "Crafting it", self.f).pack(fill="x", padx=14, pady=(10, 4))
            rows_box([("Cost", engine.gold(craft["cost"]), craft["recipe"]["profession"], MUTED),
                      ("Profit", engine.gold(craft["profit"]), "after cut and deposits",
                       money_color(craft["profit"]))])
        link = tk.Label(d, text="Open on Wowhead  ↗", bg=PANEL, fg=GOLD_SOFT, font=self.f.body,
                        cursor="hand2", anchor="w")
        link.pack(fill="x", padx=16, pady=(12, 14))
        link.bind("<Button-1>",
                  lambda e: webbrowser.open(f"https://www.wowhead.com/forever/item={r['id']}"))

    # ================================================================== arbitrage page
    def _build_arbitrage(self, parent):
        """Owner's ask (1.45.0; finished 1.45.1): buy on one house, sell on the other (your faction's and the neutral
        one), both ways, with fl/arbitrage.py's numbers."""
        page = tk.Frame(parent, bg=PANEL)
        head = tk.Frame(page, bg=PANEL)
        head.pack(fill="x", padx=16, pady=(14, 4))
        tk.Label(head, text="Arbitrage", bg=PANEL, fg=TITLE, font=self.f.title, anchor="w").pack(fill="x")
        self.ab_note = tk.Label(head, text="", bg=PANEL, fg=DIM, font=self.f.small, anchor="w",
                                justify="left", wraplength=900)
        self.ab_note.pack(fill="x", pady=(2, 0))
        head.bind("<Configure>", lambda e: self.ab_note.configure(wraplength=max(300, e.width - 10)))
        chips = ui.Flow(page)
        chips.pack(fill="x", padx=12, pady=(8, 0))
        self.ab_dir = self.settings.get("arb_dir") or "both"
        self.ab_dir_vars = {}

        def pick(d):
            def fn():
                self.ab_dir = d
                for k, v in self.ab_dir_vars.items():
                    v.set(k == d)
                self.settings["arb_dir"] = d
                store.save_settings(self.settings)
                self.fill_arbitrage()
            return fn
        for key, text in (("both", "Every route"), ("hn", "Horde → Neutral"), ("nh", "Neutral → Horde"),
                          ("same", "Same house")):
            v = tk.BooleanVar(value=key == self.ab_dir)
            self.ab_dir_vars[key] = v
            chips.add(ui.Chip(chips, text, GOLD, v, self.f, pick(key)))
        # on by default: unmeasured sales and price spikes made most of the first try's "trades" (1.45.0)
        self.ab_measured = tk.BooleanVar(value=self.settings.get("arb_measured", True))
        self.ab_steady = tk.BooleanVar(value=self.settings.get("arb_steady", True))
        self.ab_minprofit = tk.BooleanVar(value=self.settings.get("arb_minprofit", True))
        self.ab_deals = tk.BooleanVar(value=self.settings.get("arb_deals", False))

        def flags():
            self.settings.update(arb_measured=self.ab_measured.get(), arb_steady=self.ab_steady.get(),
                                 arb_minprofit=self.ab_minprofit.get(), arb_deals=self.ab_deals.get())
            store.save_settings(self.settings)
            self.fill_arbitrage()
        chips.add(ui.Chip(chips, "Sales measured", GOOD, self.ab_measured, self.f, flags))
        chips.add(ui.Chip(chips, "Steady price", ui.CHIP.get("Mining", GOLD), self.ab_steady, self.f, flags))
        self.ab_count = tk.Label(chips, text="", bg=PANEL, fg=DIM, font=self.f.small)
        chips.add(self.ab_count)
        chips.add(ui.Chip(chips, "1g+ profit", GOLD_SOFT, self.ab_minprofit, self.f, flags))
        chips.add(ui.Chip(chips, "Deals only", DEAL_COLORS[2][1], self.ab_deals, self.f, flags))
        cols = [("item", "Item", 190, "w", True), ("route", "Route", 120, "w", False),
                ("buy_avg", "Buy at", 84, "e", False), ("sell", "Sell at", 84, "e", False),
                ("each", "Margin each", 86, "e", False), ("n", "Units", 60, "e", False),
                ("profit", "Profit", 90, "e", False), ("roi", "Return", 64, "e", False),
                ("spread", "Spread", 64, "e", False), ("dip", "Buy vs usual", 90, "e", False),
                ("per_day", "Sells a day where sold", 140, "e", False), ("stable", "vs 7-day low", 84, "e", False)]
        self.abt = ui.Table(page, cols, self.f, on_select=self._arb_detail,
                            on_sort=lambda k: self._sort_by("arb", k, self.fill_arbitrage))
        self.abt.pack(fill="both", expand=True, padx=12, pady=(8, 8))
        return page

    def _arb_inputs(self):
        """The numbers fl/arbitrage.py needs, from the app's data (the neutral house's file read again only when
        it changes)."""
        f = store.data_dir() / store.NEUTRAL
        mt = f.stat().st_mtime if f.exists() else None
        if mt != getattr(self, "_arb_neutral_mt", "?"):
            self._arb_neutral_mt = mt
            self.neutral = store.load_neutral() if mt else {}
        n = self.neutral or {}
        now = time.time()
        n_log = store.with_hourly(self.settings, n, n.get("house_id"))
        n_hours = store.observed_hours(n_log, now)
        items = self.recipes.get("items", {})
        own = self.history
        n_filled = store.with_hour_prices(self.settings, {}, n.get("house_id"))
        week = getattr(self, "week", None) or {}

        def vendor_sell(iid):
            idx = self.item_index.get(str(iid))
            if idx and len(idx) > 4 and idx[4] is not None:
                return idx[4]
            it = items.get(str(iid))
            return it.get("vendor_sell") if it and it.get("vendor_sell") is not None else None

        def per_day(house, iid):
            if house == arbitrage.HORDE:
                return self._item_per_day(iid)
            if n_hours < 24:
                return None          # under a day of neutral snapshots: not measured yet
            return store.demand_for(n_log, iid, now)["per_day"]

        def sale_rate(house, iid):
            if house == arbitrage.HORDE:
                t = self.tsm.get(str(iid)) or {}
                return t.get("sale_rate")
            return None

        def daily(house, iid):
            if house == arbitrage.NEUTRAL:
                lows = {d: mn for d, mn, *_ in n.get("daily", {}).get(str(iid)) or []}
                for t, mn, *_ in n_filled.get(str(iid)) or []:
                    d = int(t) // 86400 * 86400
                    lows[d] = min(mn, lows.get(d, mn))
                return [[d, lows[d]] for d in sorted(lows)]
            w = week.get(str(iid)) or {}
            return [[d, mn] for d, mn, _q, _m in addon_mod.daily_lows(own.get(str(iid), []), w.get("daily") or [],
                                                                     now)]
        def seen(house, iid):
            if house == arbitrage.NEUTRAL:
                return store.sale_scans(n_log, iid, now)
            own_rate = self._own_ready() or (self.tsm.get(str(iid)) or {}).get("sold_per_day") is None
            return store.sale_scans(self.sales_log, iid, now) if own_rate else None
        return n, n_hours, vendor_sell, per_day, sale_rate, daily, seen

    def _arb_opps(self):
        """(neutral record, hours of neutral sales observed, every trade both ways), for the tab and Data.lua."""
        n, n_hours, vendor_sell, per_day, sale_rate, daily, seen = self._arb_inputs()
        if not n.get("items"):
            return n, n_hours, []
        # the listing length from Settings, as on the Crafts tab (deposits)
        return n, n_hours, arbitrage.find(self.prices.get("items") or {}, n["items"], vendor_sell, per_day, sale_rate,
                                          daily, time.time(), hours=int(self.settings.get("listing_hours", 24)), seen=seen)

    def _addon_arb(self):
        """ForgeLedgerArb for the in-game Arbitrage page (owner's ask, 1.46.0): every trade, filtered there."""
        try:
            n, n_hours, opps = self._arb_opps()
        except Exception:
            store.log_error("Arbitrage for the addon", traceback.format_exc())
            return addon_mod.arb_lua([], None, None, 0)
        self._save_watch(n, opps)
        return addon_mod.arb_lua(opps, self.prices.get("updated"), n.get("updated"), n_hours, STEADY)

    def fill_arbitrage(self):
        if not hasattr(self, "abt") or not hasattr(self, "demand"):
            return
        n, n_hours, opps = self._arb_opps()
        if not n.get("items"):
            self.abt.set_rows([])
            self.arb = {}
            self.ab_note.configure(text=(
                "No neutral house prices yet. The app records the neutral (Blackwater) house with every price "
                "update (Refresh, or the collector every 20 minutes); come back after the next one."))
            return
        # the listing length from Settings, as on the Crafts tab (deposits)
        self.arb = {f"{o['route']}{o['id']}": o for o in opps}
        shown = []
        for o in opps:
            d = o["route"]
            if self.ab_dir == "same" and d not in ("hh", "nn"):
                continue
            if self.ab_dir not in ("both", "same") and d != self.ab_dir:
                continue
            if self.ab_measured.get() and not o["measured"]:
                continue
            if self.ab_steady.get() and not (o["stable"] and o["stable"] <= STEADY):
                continue
            if self.ab_deals.get() and not o.get("deal"):
                continue
            if self.ab_minprofit.get() and o["profit"] < 10000:
                continue
            shown.append(o)
        key, desc = self.sort["arb"]
        keyf = {"item": lambda o: self.item_name(o["id"]).lower(), "route": lambda o: o["buy"]}.get(
            key, lambda o: o.get(key) if o.get(key) is not None else float("-inf"))
        shown.sort(key=keyf, reverse=desc)
        rows = []
        for i, o in enumerate(shown[:2000]):
            st = o["stable"]
            route = f"{arbitrage.label(o['buy'])} → {arbitrage.label(o['sell_house'])}"
            dl = o.get("deal") or 0
            dip, spread = o.get("dip"), o.get("spread")
            rows.append({"iid": f"{o['route']}{o['id']}", "stripe": i % 2 == 1,
                         "bg": DEAL_COLORS[dl][0] if dl else None, "mark": DEAL_COLORS[dl][1] if dl else None,
                         "cells": [
                (self.item_name(o["id"]), self.quality_color(o["id"])),
                (route, TITLE if o.get("same") else
                 GOLD_SOFT if o["buy"] == arbitrage.HORDE else ui.CHIP.get("Fishing", TEXT)),
                (engine.gold_short(o["buy_avg"]), TEXT),
                (engine.gold_short(o["sell"]), TEXT),
                (engine.gold_short(o["each"]), GOOD),
                (f"{o['n']:,}", TEXT),
                (engine.gold_short(o["profit"]), GOOD),
                (f"{o['roi'] * 100:,.0f}%" if o["roi"] is not None else "—", DEAL_COLORS[dl][1] if dl else TEXT),
                (f"×{spread:.2f}" if spread else "—", DEAL_COLORS[dl][1] if dl else MUTED),
                (f"{(dip - 1) * 100:+.0f}%" if dip else "—",
                 (GOOD if dip <= arbitrage.DIP else TEXT if dip <= 1 else MUTED) if dip else DIM),
                # names the house (owner: "sold/day there" didn't say which market)
                # a sale or two seen isn't a rate (owner, 1.91.0)
                ((f"{o['seen']} seen" if o.get("seen") and not o["measured"] else
                  f"{o['per_day']:.1f}" if o["per_day"] and o["per_day"] < 10 else
                  f"{o['per_day']:,.0f}" if o["per_day"] else "no data") + f" on {arbitrage.label(o['sell_house'])}", TEXT if o["measured"] else DIM),
                (f"{(st - 1) * 100:+.0f}%" if st else "—",
                 (GOOD if st <= STEADY else BAD if st > 1.5 else GOLD_SOFT) if st else DIM)]})
        self.abt.set_sort(key, desc)
        self.abt.set_rows(rows)
        total = sum(o["profit"] for o in shown)
        self.ab_count.configure(text=f"  {len(shown):,} of {len(opps):,} gaps")
        src = "the in-game read" if self.prices.get("source") == "addon" else "Blizzard's snapshot"
        n_own = store.observed_hours(n, time.time())
        meas = (f"Neutral sales measured over {n_hours:,.0f} h this week: {n_own:,.0f} h of your own scans, "
                f"{n_hours - n_own:,.0f} missed h from auctionhouse.tk.gg." if n_hours >= 24 and n_hours - n_own >= 1 else
                f"Neutral sales measured over {n_hours:,.0f} h." if n_hours >= 24 else
                f"Neutral sales aren't measured yet ({n_hours:,.0f} h of snapshots; a day is needed), so Horde → "
                f"Neutral trades are capped at what's listed there now and show \"no data\".")
        self.ab_note.configure(text=(
            f"{len(shown):,} trades shown, {engine.gold_short(total)} profit if all of them sell. "
            f"Your house's prices {ago(self.prices.get('updated'))} ({src}); the neutral {n.get('house_name') or 'house'} "
            f"{ago(n.get('updated'))}. Buy up the cheapest listings on one house while they cost less than the other "
            f"house's cheapest after its cut (15% neutral, 5% yours) and the deposits you'd expect to lose; at most "
            f"what sells there in a day. {meas} \"vs 7-day low\": the selling price against its usual daily low; "
            f"far above it, the gap may not last, so such sales are valued at the usual daily low instead "
            f"(\"Steady price\" hides them: it keeps prices within {(STEADY - 1) * 100:.0f}%, "
            f"\"Sales measured\" those without sales seen in at least {arbitrage.MIN_SEEN} scans of the selling house this "
            f"week: fewer show as \"1 seen\", since a listing that's gone may also have been taken down). Low listings on the buying house "
            f"are always used, however low. Highlighted: deals (green, {arbitrage.DEAL_ROI * 100:.0f}%+ return and "
            f"1g+ profit) and big deals (yellow: {arbitrage.BIG_ROI * 100:.0f}%+ return, or a deal bought from a "
            f"listing at least {(1 - arbitrage.DIP) * 100:.0f}% under that house's usual daily low, \"Buy vs usual\"). "
            f"Spread = selling price ÷ buying price. Same house: buy listings under an item's usual daily low and "
            f"relist them there, at the next price up once you've bought (never above the usual low); items without "
            f"a usual low aren't tried. Travel and posting time aren't counted."))
        if getattr(self, "current", None) == "arbitrage":
            self._arb_detail(self.abt.sel)

    def _arb_detail(self, key):
        if getattr(self, "current", None) != "arbitrage":
            return
        for w in self.detail.winfo_children():
            w.destroy()
        o = (getattr(self, "arb", None) or {}).get(key)
        if not o:
            tk.Label(self.detail, text="Click a trade to see both\nhouses' listings",
                     bg=PANEL, fg=MUTED, font=self.f.body, justify="center").pack(expand=True)
            return
        d = self._scrolling(self.detail)
        buy, sell = arbitrage.label(o["buy"]), arbitrage.label(o["sell_house"])
        top = tk.Frame(d, bg=PANEL)
        top.pack(fill="x", padx=14, pady=(14, 4))
        tk.Label(top, text=self.item_name(o["id"]), bg=PANEL, fg=self.quality_color(o["id"]), font=self.f.title,
                 anchor="w", wraplength=DETAIL_WRAP, justify="left").pack(fill="x")
        tk.Label(top, text=f"Buy on {buy}, sell on {sell} · item {o['id']}", bg=PANEL, fg=MUTED, font=self.f.body,
                 anchor="w").pack(fill="x")
        dl = o.get("deal") or 0
        if dl:
            why = [f"{o['roi'] * 100:,.0f}% return", f"sells at ×{o['spread']:.2f} what it costs"]
            if o.get("dip") is not None and o["dip"] <= arbitrage.DIP:
                why.append(f"cheapest on {buy} is {(1 - o['dip']) * 100:.0f}% under its usual low")
            tk.Label(top, text=("Big deal: " if dl == 2 else "Deal: ") + ", ".join(why), bg=PANEL,
                     fg=DEAL_COLORS[dl][1], font=self.f.body, anchor="w", wraplength=DETAIL_WRAP,
                     justify="left").pack(fill="x", pady=(4, 0))
        grid = tk.Frame(d, bg=PANEL)
        grid.pack(fill="x", padx=14, pady=8)
        tiles = [("Profit", engine.gold(o["profit"]), GOOD), ("Units", f"{o['n']:,}", TEXT),
                 ("Spend", engine.gold(o["cost"]), TEXT),
                 ("Return", f"{o['roi'] * 100:,.0f}%" if o["roi"] is not None else "—", TEXT)]
        for i, (label, value, color) in enumerate(tiles):
            t = ui.Tile(grid, label, self.f)
            t.set(value, color)
            t.grid(row=i // 2, column=i % 2, sticky="ew", padx=(0 if i % 2 == 0 else 6, 0), pady=3)
            grid.columnconfigure(i % 2, weight=1)

        def box(lines):
            b = tk.Frame(d, bg=PANEL)
            b.pack(fill="x", padx=14)
            for a, v, c, color in lines:
                row = tk.Frame(b, bg=PANEL_2)
                row.pack(fill="x", pady=1)
                tk.Label(row, text=a, bg=PANEL_2, fg=color, font=self.f.body, anchor="w").pack(side="left", padx=6)
                tk.Label(row, text=c, bg=PANEL_2, fg=DIM, font=self.f.small).pack(side="right", padx=6)
                tk.Label(row, text=v, bg=PANEL_2, fg=TEXT, font=self.f.body).pack(side="right", padx=4)

        cut = engine.AH_CUT.get(o["sell_house"], 0.05)
        ui.Section(d, "The trade", self.f).pack(fill="x", padx=14, pady=(8, 4))
        lines = [(f"Buy {o['n']:,} on {buy}", engine.gold(o["buy_avg"]), f"up to {engine.gold_short(o['buy_top'])}", TEXT),
                 (f"Post on {sell} at", engine.gold(o["sell"]),
                  "the next price up once you've bought, at most its usual low" if o.get("same") else
                  f"usual low; cheapest now {engine.gold_short(o['sell_now'])} is a spike" if o.get("spike")
                  else "its cheapest now", GOLD_SOFT if o.get("spike") else TEXT),
                 (f"After the {cut * 100:.0f}% cut", engine.gold(o["sell"] * (1 - cut)), "", MUTED)]
        if o["deposit"] is not None:
            lines.append((f"Deposit ({self.settings.get('listing_hours', 24)} h, each)", engine.gold(o["deposit"]),
                          "back when it sells", MUTED))
            lines.append(("Expected lost deposits", engine.gold(o["sell"] * (1 - cut) - o["net"]), "per sale", MUTED))
        else:
            lines.append(("Deposit", "unknown", "no vendor price for it", BAD))
        lines.append(("Net each", engine.gold(o["net"]), f"margin {engine.gold_short(o['each'])}", GOOD))
        few = o.get("seen") and not o["measured"]
        lines.append((f"Sold a day on {sell}", f"{o['seen']} seen this week" if few else
                      f"{o['per_day']:.1f}" if o["per_day"] else "not measured",
                      "too few for a rate" if few else "" if o["measured"] else f"capped at the {o['cap']:,} listed", TEXT if o["measured"] else DIM))
        if o["sell_median"]:
            lines.append((f"Usual daily low on {sell}", engine.gold(o["sell_median"]), "7-day median", MUTED))
        if o.get("buy_median"):
            lines.append((f"Usual daily low on {buy}", engine.gold(o["buy_median"]),
                          f"cheapest now {(o['dip'] - 1) * 100:+.0f}%",
                          GOOD if o["dip"] <= arbitrage.DIP else MUTED))
        box(lines)
        horde = (self.prices.get("items") or {}).get(str(o["id"])) or {}
        neutral = ((getattr(self, "neutral", None) or {}).get("items") or {}).get(str(o["id"])) or {}
        sides = ((o["buy"], horde if o["buy"] == arbitrage.HORDE else neutral),
                 (o["sell_house"], neutral if o["sell_house"] == arbitrage.NEUTRAL else horde))
        for house, p in sides[:1] if o.get("same") else sides:
            lad = arbitrage.ladder(p)
            if not lad:
                continue
            ui.Section(d, f"{arbitrage.label(house)} listings", self.f,
                       f"{p.get('qty') or 0:,} units").pack(fill="x", padx=14, pady=(10, 4))
            cum, lines = 0, []
            for unit, q in lad:
                cum += q
                take = house == o["buy"] and unit <= (o["buy_top"] or 0)
                lines.append((engine.gold(unit), f"{q:,}", f"{cum:,} so far" + ("  · buy" if take else ""),
                              GOOD if take else TEXT))
            box(lines)
        link = tk.Label(d, text="Open on Wowhead  ↗", bg=PANEL, fg=GOLD_SOFT, font=self.f.body, cursor="hand2",
                        anchor="w")
        link.pack(fill="x", padx=16, pady=(12, 14))
        link.bind("<Button-1>", lambda e: webbrowser.open(f"https://www.wowhead.com/forever/item={o['id']}"))

    # ================================================================== flips page
    def _build_flips(self, parent):
        """Owner's ask (1.47.0): auction house flips, bought and later sold, with the house of each side and the
        gain or loss (fl/flips.py)."""
        page = tk.Frame(parent, bg=PANEL)
        head = tk.Frame(page, bg=PANEL)
        head.pack(fill="x", padx=16, pady=(14, 4))
        tk.Label(head, text="Flips", bg=PANEL, fg=TITLE, font=self.f.title, anchor="w").pack(fill="x")
        self.fp_note = tk.Label(head, text="", bg=PANEL, fg=DIM, font=self.f.small, anchor="w",
                                justify="left", wraplength=900)
        self.fp_note.pack(fill="x", pady=(2, 0))
        head.bind("<Configure>", lambda e: self.fp_note.configure(wraplength=max(300, e.width - 10)))
        chips = ui.Flow(page)
        chips.pack(fill="x", padx=12, pady=(8, 0))
        # sold flips, or open ones: bought to flip and not sold yet (owner's ask, 1.49.0)
        self.fp_view = self.settings.get("flips_view") or "sold"
        self.fp_view_vars = {}

        def pick_view(key):
            def go():
                self.fp_view = key
                self.settings["flips_view"] = key
                for k, v in self.fp_view_vars.items():
                    v.set(k == key)
                store.save_settings(self.settings)
                self.fill_flips()
            return go
        for key, text in (("sold", "Sold"), ("open", "Open (not sold yet)")):
            v = tk.BooleanVar(value=key == self.fp_view)
            self.fp_view_vars[key] = v
            chips.add(ui.Chip(chips, text, TITLE, v, self.f, pick_view(key)))
        self.fp_period = {}
        saved = self.settings.get("flips_days", 30)

        def pick(days):
            def go():
                self.settings["flips_days"] = days
                for d, v in self.fp_period.items():
                    v.set(d == days)
                store.save_settings(self.settings)
                self.fill_flips()
            return go
        for label, days in self.LEDGER_PERIODS:
            self.fp_period[days] = tk.BooleanVar(value=days == saved)
            chips.add(ui.Chip(chips, label, GOLD, self.fp_period[days], self.f, pick(days)))
        self.fp_route = self.settings.get("flips_route") or "all"
        self.fp_route_vars = {}

        def pick_route(key):
            def go():
                self.fp_route = key
                self.settings["flips_route"] = key
                for k, v in self.fp_route_vars.items():
                    v.set(k == key)
                store.save_settings(self.settings)
                self.fill_flips()
            return go
        for key, text, color in (("all", "Every house", GOLD), ("same", "Same house", TEXT),
                                 ("cross", "Across houses", GOOD)):
            v = tk.BooleanVar(value=key == self.fp_route)
            self.fp_route_vars[key] = v
            chips.add(ui.Chip(chips, text, color, v, self.f, pick_route(key)))
        tiles = tk.Frame(page, bg=PANEL)
        tiles.pack(fill="x", padx=12, pady=10)
        self.fp_tiles = [ui.Tile(tiles, l, self.f) for l in ("Gain", "Flips", "Spent", "Return", "Won")]
        for i, t in enumerate(self.fp_tiles):
            t.grid(row=0, column=i, sticky="ew", padx=(0 if i == 0 else 8, 0))
            tiles.columnconfigure(i, weight=1)
        self.fp_routes = tk.Label(page, text="", bg=PANEL, fg=MUTED, font=self.f.small, anchor="w", justify="left")
        self.fp_routes.pack(fill="x", padx=16)
        cols = [("item", "Item", 180, "w", True), ("route", "Bought → sold", 130, "w", False),
                ("qty", "Units", 54, "e", False), ("buy", "Bought at", 84, "e", False),
                ("sell", "Sold at", 84, "e", False), ("cut", "Cut", 72, "e", False),
                ("deposits", "Deposits lost", 92, "e", False), ("gain", "Gain / loss", 92, "e", False), ("roi", "Return", 64, "e", False),
                ("held", "Held", 64, "e", False), ("t", "Sold", 96, "e", False)]
        self.fpt = ui.Table(page, cols, self.f, on_select=self._flip_detail,
                            on_sort=lambda k: self._sort_by("flips", k, self.fill_flips))
        ocols = [("item", "Item", 180, "w", True), ("house", "Bought on", 90, "w", False),
                 ("qty", "Units left", 70, "e", False), ("unit", "Bought at", 84, "e", False),
                 ("now", "Sells for now", 92, "e", False), ("deposits", "Deposits lost", 92, "e", False),
                 ("gain", "If sold now", 92, "e", False),
                 ("roi", "Return", 64, "e", False), ("held", "Held", 64, "e", False),
                 ("why", "Flip because", 110, "w", False), ("t", "Bought", 96, "e", False)]
        self.fpo = ui.Table(page, ocols, self.f, on_select=self._flip_detail,
                            on_sort=lambda k: self._sort_by("flips_open", k, self.fill_flips))
        (self.fpo if self.fp_view == "open" else self.fpt).pack(fill="both", expand=True, padx=12, pady=(8, 8))
        return page

    def _open_value(self, f):
        """An open flip's price now where it would sell: the Arbitrage route's selling house, else your own.
        -> (house, unit price or None, cut)"""
        own = self.settings.get("faction", "Horde")
        r = f["route"] or ""
        sell_house = ("Neutral" if r[1] == "n" else own) if len(r) == 2 else \
            (f["house"] if f["house"] == "Neutral" else own)
        if sell_house == "Neutral":
            self._arb_inputs()
            items = (self.neutral or {}).get("items") or {}
        else:
            items = self.prices.get("items") or {}
        p = items.get(str(f["id"]))
        return sell_house, (engine.sell_price(p) if p else None), flips_mod.cut_of(sell_house)

    def _untag_flip(self, *keys):
        lst = set(self.settings.get("flips_untagged") or []) | set(keys)
        self.settings["flips_untagged"] = sorted(lst)
        store.save_settings(self.settings)
        self.fill_flips()

    def _fill_open_flips(self, data):
        own = self.settings.get("faction", "Horde")
        rows = flips_mod.open_flips(data, own, untagged=self.settings.get("flips_untagged") or [])
        days = next((d for d, v in self.fp_period.items() if v.get()), 30)
        if days:
            since = time.time() - days * 86400
            rows = [f for f in rows if f["t"] >= since]
        if self.fp_route == "same":
            rows = [f for f in rows if f["why"] != "arbitrage"]
        elif self.fp_route == "cross":
            rows = [f for f in rows if f["why"] == "arbitrage"]
        now = time.time()
        for f in rows:
            f["sell_house"], f["now"], cut = self._open_value(f)
            f["held"] = now - f["t"]
            f["net_now"] = f["qty"] * f["now"] * (1 - cut) if f["now"] else None
            f["gain"] = f["net_now"] - f["cost"] - f["deposits"] if f["net_now"] is not None else None
            f["roi"] = f["gain"] / f["cost"] if f["gain"] is not None and f["cost"] else None
        self.flip_rows = {f["key"]: {**f, "open": True} for f in rows}
        cost = sum(f["cost"] for f in rows)
        worth = sum(f["net_now"] for f in rows if f["net_now"] is not None)
        gain = sum(f["gain"] for f in rows if f["gain"] is not None)
        priced = [f for f in rows if f["gain"] is not None]
        self.fp_tiles[0].set(engine.gold_short(gain), GOOD if gain >= 0 else BAD,
                             f"If sold now, after the cut ({engine.gold_short(worth)} taken in)")
        self.fp_tiles[1].set(f"{len(rows):,}", TEXT, f"Open flips ({sum(f['qty'] for f in rows):,} units)")
        self.fp_tiles[2].set(engine.gold_short(cost), TEXT, "Spent, on what's still held")
        roi = gain / sum(f["cost"] for f in priced) if priced and sum(f["cost"] for f in priced) else None
        self.fp_tiles[3].set(f"{roi * 100:+.0f}%" if roi is not None else "—", GOOD if (roi or 0) >= 0 else BAD,
                             "Return if sold now")
        self.fp_tiles[4].set(f"{sum(1 for f in priced if f['gain'] > 0):,} of {len(rows):,}", TEXT,
                             "Ahead (worth more than paid)")
        self.fp_routes.configure(text="")
        key, desc = self.sort["flips_open"]
        keyf = {"item": lambda kv: self._ledger_name(kv[1]["id"]).lower()}.get(
            key, lambda kv: kv[1].get(key) if isinstance(kv[1].get(key), (int, float)) else
            (kv[1].get(key) or float("-inf")) if key not in ("house", "why") else str(kv[1].get(key)))
        items = sorted(self.flip_rows.items(), key=keyf, reverse=desc)
        out = []
        for i, (k, f) in enumerate(items):
            g = f["gain"]
            out.append({"iid": k, "stripe": i % 2 == 1, "cells": [
                (self._ledger_name(f["id"]), self.quality_color(f["id"])),
                (f["house"] + ("" if f["known"] else " ?"), TEXT if f["known"] else DIM),
                (f"{f['qty']:,}" + (f" of {f['bought']:,}" if f["bought"] != f["qty"] else ""), TEXT),
                (engine.gold_short(f["unit"]), TEXT),
                (engine.gold_short(f["now"]) if f["now"] else "not listed", TEXT if f["now"] else DIM),
                (self._dep_cell(f["deposits"])),
                (("+" if g >= 0 else "−") + engine.gold_short(abs(g)) if g is not None else "—",
                 GOOD if (g or 0) >= 0 else BAD),
                (f"{f['roi'] * 100:+.0f}%" if f["roi"] is not None else "—", GOOD if (g or 0) >= 0 else BAD),
                (self._held(f["held"]), MUTED),
                ("Arbitrage " + {"hn": "H→N", "nh": "N→H", "hh": "H→H", "nn": "N→N"}.get(f["route"], "") if f["why"] == "arbitrage"
                 else "posted again", GOOD if f["why"] == "arbitrage" else MUTED),
                (time.strftime("%d %b %H:%M", time.localtime(f["t"])), MUTED)]})
        self.fpo.set_sort(key, desc)
        self.fpo.set_rows(out)
        n_un = len(self.settings.get("flips_untagged") or [])
        self.fp_note.configure(text=(
            "Auction purchases bought to flip and not sold yet: ones you listed within a day of buying (from any auction "
            "window), and ones bought just after clicking the item on the in-game Arbitrage page. Sales already "
            f"paired with them (oldest first) are taken off; purchases over {flips_mod.WINDOW_DAYS} days old are "
            "left out. \"If sold now\" = units left x the cheapest listing where it would sell (the Arbitrage "
            "route's house, else yours), after that house's cut, less what they cost and the deposits already lost on them "
            "(listings cancelled or run out since 1.53.0; each loss goes to the oldest purchases still held). Not a flip? Click it and "
            "press \"Not a flip\"." + (f" {n_un} untagged by hand." if n_un else "")
            + f" Read {ago(data.get('saved'))}."))
        if getattr(self, "current", None) == "flips":
            self._flip_detail(self.fpo.sel)

    @staticmethod
    def _dep_cell(c):
        return ("−" + engine.gold_short(c), BAD) if c >= 0.5 else ("—", DIM)

    @staticmethod
    def _held(sec):
        h = sec / 3600
        return f"{h:.0f} h" if h < 48 else f"{h / 24:.0f} d"

    def fill_flips(self):
        if not hasattr(self, "fpt"):
            return
        data = ledger_mod.load()
        self.ledger = data or getattr(self, "ledger", None)
        if not data:
            self.fpt.set_rows([])
            self.fpo.set_rows([])
            self.flip_rows = {}
            for t in self.fp_tiles:
                t.set("—", MUTED)
            self.fp_routes.configure(text="")
            self.fp_note.configure(text="Nothing from the addon yet: it records your auction purchases and sales "
                                        "in game, and the app reads them after a /reload or logout.")
            return
        shown, hidden = (self.fpo, self.fpt) if self.fp_view == "open" else (self.fpt, self.fpo)
        if not shown.winfo_ismapped():
            hidden.pack_forget()
            shown.pack(fill="both", expand=True, padx=12, pady=(8, 8))
        if self.fp_view == "open":
            self._fill_open_flips(data)
            return
        own = self.settings.get("faction", "Horde")
        rows = flips_mod.flips(data, own, untagged=self.settings.get("flips_untagged") or [])
        days = next((d for d, v in self.fp_period.items() if v.get()), 30)
        if days:
            since = time.time() - days * 86400
            rows = [f for f in rows if f["t"] >= since]
        if self.fp_route == "same":
            rows = [f for f in rows if f["buy_house"] == f["sell_house"]]
        elif self.fp_route == "cross":
            rows = [f for f in rows if f["buy_house"] != f["sell_house"]]
        self.flip_rows = {f"{f['id']}:{f['t']}:{i}": f for i, f in enumerate(rows)}
        tot = flips_mod.totals(rows)
        self.fp_tiles[0].set(engine.gold_short(tot["gain"]), GOOD if tot["gain"] >= 0 else BAD,
                             f"Gain, after the cut ({engine.gold_short(tot['net'])} taken in)")
        self.fp_tiles[1].set(f"{tot['n']:,}", TEXT, f"Flips ({tot['units']:,} units)")
        self.fp_tiles[2].set(engine.gold_short(tot["cost"]), TEXT, "Spent, on what was sold")
        self.fp_tiles[3].set(f"{tot['roi'] * 100:+.0f}%" if tot["roi"] is not None else "—",
                             GOOD if (tot["roi"] or 0) >= 0 else BAD, "Return (gain ÷ spent)")
        self.fp_tiles[4].set(f"{tot['won']:,} of {tot['n']:,}", TEXT, "Won (flips with a gain)")
        self.fp_routes.configure(text="   ".join(
            f"{r}: {e['n']:,} flip{'s' if e['n'] != 1 else ''}, {engine.gold_short(e['gain'])}"
            for r, e in sorted(tot["by_route"].items(), key=lambda kv: -kv[1]["gain"])))
        key, desc = self.sort["flips"]
        keyf = {"item": lambda kv: self._ledger_name(kv[1]["id"]).lower(),
                "route": lambda kv: flips_mod.route(kv[1])}.get(
            key, lambda kv: kv[1].get(key) if kv[1].get(key) is not None else float("-inf"))
        items = sorted(self.flip_rows.items(), key=keyf, reverse=desc)
        out = []
        for i, (k, f) in enumerate(items):
            cross = f["buy_house"] != f["sell_house"]
            out.append({"iid": k, "stripe": i % 2 == 1, "cells": [
                (self._ledger_name(f["id"]), self.quality_color(f["id"])),
                (flips_mod.route(f) + ("" if f["known"] else " ?"), GOOD if cross else (TEXT if f["known"] else DIM)),
                (f"{f['qty']:,}", TEXT),
                (engine.gold_short(f["buy"]), TEXT),
                (engine.gold_short(f["sell"]), TEXT),
                (engine.gold_short(f["cut"]), MUTED),
                (self._dep_cell(f["deposits"])),
                (("+" if f["gain"] >= 0 else "−") + engine.gold_short(abs(f["gain"])), GOOD if f["gain"] >= 0 else BAD),
                (f"{f['roi'] * 100:+.0f}%" if f["roi"] is not None else "—", GOOD if f["gain"] >= 0 else BAD),
                (self._held(f["held"]), MUTED),
                (time.strftime("%d %b %H:%M", time.localtime(f["t"])), MUTED)]})
        self.fpt.set_sort(key, desc)
        self.fpt.set_rows(out)
        period = f"the last {days} days" if days else "everything recorded"
        self.fp_note.configure(text=(
            f"Auction sales in {period} paired with your earlier auction purchases of the same item (oldest first, "
            f"bought at most {flips_mod.WINDOW_DAYS} days before; any character). Only purchases you listed within a day of "
            f"buying, or bought from the in-game Arbitrage page, count: the rest was bought to use. Gain = what it sold for after "
            f"that house's cut (5% yours, 15% neutral) less what those units cost and the deposits lost on the way "
            f"(listings cancelled or run out before selling; recorded from addon 1.40.0 on). The house of each side is recorded from "
            f"addon 1.30.0 on; older records (\"?\") count as your own house. Read {ago(data.get('saved'))}."))
        if getattr(self, "current", None) == "flips":
            self._flip_detail(self.fpt.sel)

    def _flip_detail(self, key):
        if getattr(self, "current", None) != "flips":
            return
        for w in self.detail.winfo_children():
            w.destroy()
        f = (getattr(self, "flip_rows", None) or {}).get(key)
        if not f:
            tk.Label(self.detail, text="Click a flip to see what\nwas bought and sold",
                     bg=PANEL, fg=MUTED, font=self.f.body, justify="center").pack(expand=True)
            return
        if f.get("open"):
            self._open_flip_detail(f)
            return
        d = self._scrolling(self.detail)
        top = tk.Frame(d, bg=PANEL)
        top.pack(fill="x", padx=14, pady=(14, 4))
        tk.Label(top, text=self._ledger_name(f["id"]), bg=PANEL, fg=self.quality_color(f["id"]), font=self.f.title,
                 anchor="w", wraplength=DETAIL_WRAP, justify="left").pack(fill="x")
        tk.Label(top, text=f"{flips_mod.route(f)} · item {f['id']}", bg=PANEL, fg=MUTED, font=self.f.body,
                 anchor="w").pack(fill="x")
        grid = tk.Frame(d, bg=PANEL)
        grid.pack(fill="x", padx=14, pady=8)
        tiles = [("Gain / loss", engine.gold(f["gain"]), GOOD if f["gain"] >= 0 else BAD),
                 ("Return", f"{f['roi'] * 100:+.0f}%" if f["roi"] is not None else "—", TEXT),
                 ("Units", f"{f['qty']:,}", TEXT), ("Held", self._held(f["held"]), TEXT)]
        for i, (label, value, color) in enumerate(tiles):
            t = ui.Tile(grid, label, self.f)
            t.set(value, color)
            t.grid(row=i // 2, column=i % 2, sticky="ew", padx=(0 if i % 2 == 0 else 6, 0), pady=3)
            grid.columnconfigure(i % 2, weight=1)

        def line(a, v, c="", color=TEXT):
            row = tk.Frame(d, bg=PANEL_2)
            row.pack(fill="x", padx=14, pady=1)
            tk.Label(row, text=a, bg=PANEL_2, fg=color, font=self.f.body, anchor="w").pack(side="left", padx=6)
            tk.Label(row, text=c, bg=PANEL_2, fg=DIM, font=self.f.small).pack(side="right", padx=6)
            tk.Label(row, text=v, bg=PANEL_2, fg=TEXT, font=self.f.body).pack(side="right", padx=4)
        ui.Section(d, f"Sold on {f['sell_house']}", self.f).pack(fill="x", padx=14, pady=(8, 4))
        line(f"{f['qty']:,} at", engine.gold(f["sell"]), time.strftime("%d %b %H:%M", time.localtime(f["t"])))
        line("Sale", engine.gold(f["gross"]))
        line(f"{flips_mod.cut_of(f['sell_house']) * 100:.0f}% cut", "−" + engine.gold(f["cut"]), "", MUTED)
        line("Taken in", engine.gold(f["net"]), f["who"] or "", GOOD)
        if f.get("deposits", 0) >= 0.5:
            line("Deposits lost", "−" + engine.gold(f["deposits"]), "cancelled or ran out", BAD)
        if f["unpaired"]:
            line(f"{f['unpaired']:,} more in this sale", "not paired", "no purchase found for them", DIM)
        ui.Section(d, "Bought", self.f, f"{len(f['lots'])} purchase{'s' if len(f['lots']) != 1 else ''}").pack(
            fill="x", padx=14, pady=(10, 4))
        for l in f["lots"]:
            line(f"{l['qty']:,} on {l['house']}{'' if l['known'] else ' (?)'}", engine.gold(l["unit"]) + " ea",
                 time.strftime("%d %b %H:%M", time.localtime(l["t"])))
        line("Cost", engine.gold(f["cost"]), "", MUTED)
        ui.Button(d, "Not a flip", lambda: self._untag_flip(*{flips_mod.tag_key(f["id"], l["t"]) for l in f["lots"]}),
                  self.f).pack(anchor="w", padx=14, pady=8)
        if self.settings.get("flips_untagged"):
            ui.Button(d, "Restore all untagged", lambda: (self.settings.__setitem__("flips_untagged", []),
                                                          store.save_settings(self.settings), self.fill_flips()),
                      self.f).pack(anchor="w", padx=14, pady=4)

    def _open_flip_detail(self, f):
        d = self._scrolling(self.detail)
        top = tk.Frame(d, bg=PANEL)
        top.pack(fill="x", padx=14, pady=(14, 4))
        tk.Label(top, text=self._ledger_name(f["id"]), bg=PANEL, fg=self.quality_color(f["id"]), font=self.f.title,
                 anchor="w", wraplength=DETAIL_WRAP, justify="left").pack(fill="x")
        tk.Label(top, text=f"Open flip · bought on {f['house']} · item {f['id']}", bg=PANEL, fg=MUTED,
                 font=self.f.body, anchor="w").pack(fill="x")
        grid = tk.Frame(d, bg=PANEL)
        grid.pack(fill="x", padx=14, pady=8)
        g = f["gain"]
        tiles = [("If sold now", engine.gold(g) if g is not None else "—", GOOD if (g or 0) >= 0 else BAD),
                 ("Return", f"{f['roi'] * 100:+.0f}%" if f["roi"] is not None else "—", TEXT),
                 ("Units left", f"{f['qty']:,} of {f['bought']:,}", TEXT), ("Held", self._held(f["held"]), TEXT)]
        for i, (label, value, color) in enumerate(tiles):
            t = ui.Tile(grid, label, self.f)
            t.set(value, color)
            t.grid(row=i // 2, column=i % 2, sticky="ew", padx=(0 if i % 2 == 0 else 6, 0), pady=3)
            grid.columnconfigure(i % 2, weight=1)

        def line(a, v, c="", color=TEXT):
            row = tk.Frame(d, bg=PANEL_2)
            row.pack(fill="x", padx=14, pady=1)
            tk.Label(row, text=a, bg=PANEL_2, fg=color, font=self.f.body, anchor="w").pack(side="left", padx=6)
            tk.Label(row, text=c, bg=PANEL_2, fg=DIM, font=self.f.small).pack(side="right", padx=6)
            tk.Label(row, text=v, bg=PANEL_2, fg=TEXT, font=self.f.body).pack(side="right", padx=4)
        ui.Section(d, "Bought", self.f).pack(fill="x", padx=14, pady=(8, 4))
        line(f"{f['bought']:,} at", engine.gold(f["unit"]) + " ea", time.strftime("%d %b %H:%M", time.localtime(f["t"])))
        line("Still held", engine.gold(f["cost"]), f"{f['qty']:,} units", MUTED)
        if f.get("deposits", 0) >= 0.5:
            line("Deposits lost so far", "−" + engine.gold(f["deposits"]), "cancelled or ran out", BAD)
        line("By", f["who"] or "?")
        ui.Section(d, f"Selling on {f['sell_house']}", self.f).pack(fill="x", padx=14, pady=(10, 4))
        if f["now"]:
            line("Cheapest now", engine.gold(f["now"]) + " ea")
            line(f"{flips_mod.cut_of(f['sell_house']) * 100:.0f}% cut, all {f['qty']:,}", engine.gold(f["net_now"]),
                 "taken in", GOOD)
        else:
            line("Not listed there now", "—", "", DIM)
        why = ("bought just after clicking it on the Arbitrage page"
               + {"hn": " (Horde → Neutral)", "nh": " (Neutral → Horde)",
                  "hh": " (Horde, same house)", "nn": " (Neutral, same house)"}.get(f["route"], "")
               if f["why"] == "arbitrage" else "you listed it within a day of buying it")
        tk.Label(d, text=f"A flip because {why}.", bg=PANEL, fg=MUTED, font=self.f.small, anchor="w",
                 wraplength=DETAIL_WRAP, justify="left").pack(fill="x", padx=14, pady=(10, 4))
        ui.Button(d, "Not a flip", lambda: self._untag_flip(f["key"]), self.f).pack(anchor="w", padx=14, pady=4)
        if self.settings.get("flips_untagged"):
            ui.Button(d, "Restore all untagged", lambda: (self.settings.__setitem__("flips_untagged", []),
                                                          store.save_settings(self.settings), self.fill_flips()),
                      self.f).pack(anchor="w", padx=14, pady=4)

    # ================================================================== grind spots page
    RUN_COLS = [("t0", "Run", 118), ("dur", "Time", 66), ("gph", "Gold/hr", 84), ("now", "Total", 84),
                ("cash", "Raw gold", 84)]

    def _build_grind(self, parent):
        """Farming sessions from the addon (Farm.lua), filed by spot and kind (fl/grind.py): what dropped, how
        many, what it's worth now and was worth then, gold an hour and each item's share of it."""
        page = tk.Frame(parent, bg=PANEL)
        head = tk.Frame(page, bg=PANEL)
        head.pack(fill="x", padx=16, pady=(14, 4))
        title = tk.Frame(head, bg=PANEL)
        title.pack(fill="x")
        tk.Label(title, text="Grind spots", bg=PANEL, fg=TITLE, font=self.f.title, anchor="w").pack(side="left")
        self.gs_note = tk.Label(head, text="", bg=PANEL, fg=DIM, font=self.f.small, anchor="w",
                                justify="left", wraplength=900)
        self.gs_note.pack(fill="x", pady=(2, 0))
        head.bind("<Configure>", lambda e: self.gs_note.configure(wraplength=max(300, e.width - 10)))
        self.gs_kind = self.settings.get("grind_kind") or "All"
        # Overview (every spot together, 1.59.0) or Spots (one at a time)
        self.gs_page = self.settings.get("grind_page") or "spots"
        self.gs_period = self.settings.get("grind_period") or 0
        self.gs_modes = tk.Frame(title, bg=PANEL)
        self.gs_modes.pack(side="right")
        self.gs_chips = ui.Flow(page)
        self.gs_chips.pack(fill="x", padx=12, pady=(8, 0))
        self.gov = farmview.Overview(page, self.f, self._icon, self._overview_name, self.quality_color,
                                     self._overview_open)
        outer, page = page, tk.Frame(page, bg=PANEL)
        self.gs_body = page
        self.gs_spot, self.gs_session = None, None
        top = self.gs_top = tk.Frame(page, bg=PANEL, height=190)
        top.pack(fill="x", padx=12, pady=(8, 0))
        top.pack_propagate(False)
        cols = [("spot", "Spot", 170, "w", True), ("zone", "Zone", 120, "w", False),
                ("kind", "Kind", 100, "w", False), ("target", "Mobs / what", 110, "w", False),
                ("sessions", "Sessions", 64, "e", False), ("hours", "Time", 74, "e", False),
                ("gph_now", "Gold/hr now", 112, "e", False), ("gph_then", "Gold/hr then", 92, "e", False),
                ("mobs_ph", "Mobs/hr", 64, "e", False), ("top", "Best drop", 150, "w", False)]
        self.gst = ui.Table(top, cols, self.f, on_select=self._grind_pick,
                            on_sort=lambda k: self._sort_by("grind", k, self.fill_grind))
        self.gst.pack(fill="both", expand=True)
        self.gsc = farmview.SpotCards(page, self.f, self._grind_run)
        self.gsc.pack(fill="x", padx=12, pady=(8, 0))
        self.gs_items_head = ui.Section(page, "Drops", self.f, "pick a spot")
        self.gs_items_head.pack(fill="x", padx=12, pady=(10, 4))
        icols = [("item", "Item", 200, "w", True), ("n", "Looted", 64, "e", False),
                 ("chance", "Drop chance", 90, "e", False), ("per_hour", "Per hour", 70, "e", False), ("each_now", "Each now", 84, "e", False),
                 ("now", "Worth now", 92, "e", False), ("each_then", "Each then", 84, "e", False),
                 ("then", "Worth then", 92, "e", False), ("share", "Of the gold", 76, "e", False)]
        self.git = ui.Table(page, icols, self.f,
                            on_sort=lambda k: self._sort_by("grind_items", k, self._fill_grind_items))
        # the same drops by what dropped them (owner's ask, 1.55.0)
        scols = [("item", "Dropped by", 220, "w", True), ("n", "Count", 64, "e", False),
                 ("chance", "Chance", 70, "e", False), ("per", "Dropped per", 88, "e", False),
                 ("each_now", "Each now", 84, "e", False), ("each", "Average value", 112, "e", False),
                 ("now", "Worth now", 92, "e", False), ("share", "Of the gold", 90, "e", False)]
        self._src_keys = []
        self.gs_all = ui.Button(self.gs_items_head, "Expand all", self._src_all, self.f)
        self.gis = ui.Table(page, scols, self.f, on_select=self._src_toggle,
                            on_sort=lambda k: self._sort_by("grind_src", k, self._fill_grind_items))
        self.gis.c.bind("<Button-3>", self._src_menu)
        chips = ui.Flow(page)
        chips.pack(fill="x", padx=12, pady=(0, 4))
        # one row per run, a column per item (owner's ask, 1.56.0, after a farm tracker they use in another game)
        self.grt = ui.RunTable(page, self.RUN_COLS, self.f,
                               on_select=self._grind_run, on_tip=self._grind_tip,
                               on_sort=lambda k: self._sort_by("grind_runs", k, self._fill_grind_items))
        self._icons_busy = False
        self.gs_view = self.settings.get("grind_show") or "runs"
        self.gs_view_vars = {}

        def view(k):
            def fn():
                self.gs_view = k
                for kk, v in self.gs_view_vars.items():
                    v.set(kk == k)
                self.settings["grind_show"] = k
                store.save_settings(self.settings)
                self._fill_grind_items()
            return fn
        for k, label in (("runs", "Items"), ("src", "Farm"), ("items", "Item list")):
            v = tk.BooleanVar(value=k == self.gs_view)
            self.gs_view_vars[k] = v
            chips.add(ui.Chip(chips, label, GOLD, v, self.f, view(k)))
        # Farm and Item list: all sessions added up, or an average session (owner's ask, 1.84.0)
        self.gs_per = "avg" if self.settings.get("grind_per") == "avg" else "total"
        self.gs_per_vars, self.gs_per_chips, self.gs_view_chips = {}, [], chips

        def per(k):
            def fn():
                self.gs_per = k
                for kk, v in self.gs_per_vars.items():
                    v.set(kk == k)
                self.settings["grind_per"] = k
                store.save_settings(self.settings)
                self._fill_grind_items()
            return fn
        for k, label in (("avg", "Average"), ("total", "Total")):
            v = self.gs_per_vars[k] = tk.BooleanVar(value=k == self.gs_per)
            self.gs_per_chips.append(ui.Chip(chips, label, MUTED, v, self.f, per(k)))
        return outer

    def _grind_per(self, n):
        """What to divide the Farm and Item list's amounts by, and how to say so; n = the sessions in them."""
        if self.gs_per != "avg":
            return 1, "total"
        return max(1, n), f"average of {n} sessions" if n > 1 else "one session"

    def _overview_name(self, r):
        return r["name"] or self.item_name(r["id"])

    def _overview_open(self, key, sid=None):
        """A spot or a record clicked in the Overview: show it on the Spots page."""
        self.gs_page, self.gs_spot, self.gs_session = "spots", key, sid
        self.settings["grind_page"] = "spots"
        store.save_settings(self.settings)
        self.fill_grind()

    def _grind_modes(self):
        """The Overview / Spots chips, and the Overview's period."""
        for w in self.gs_modes.winfo_children():
            w.destroy()
        self._gs_mode_vars = []

        def add(label, on, color, field, attr, value):
            def fn():
                setattr(self, attr, value)
                self.settings[field] = value
                store.save_settings(self.settings)
                self.fill_grind()
            v = tk.BooleanVar(value=on)
            self._gs_mode_vars.append(v)
            ui.Chip(self.gs_modes, label, color, v, self.f, fn).pack(side="left", padx=(6, 0))
        for k, label in (("overview", "Overview"), ("spots", "Spots")):
            add(label, k == self.gs_page, GOLD, "grind_page", "gs_page", k)
        if self.gs_page == "overview":
            for days, label in ((0, "All time"), (30, "Last 30 days"), (7, "Last 7 days")):
                add(label, days == self.gs_period, MUTED, "grind_period", "gs_period", days)

    def _fill_overview(self):
        since = time.time() - self.gs_period * 86400 if self.gs_period else 0
        sessions = [s for g in self.gs_groups.values() if self.gs_kind in ("All", g["kind"])
                    for s in g["sessions"] if s["t1"] >= since]
        if getattr(self, "current", None) == "grind":
            self._icons_wanted(sessions)
        self.gov.set(grind_mod.overview(sessions, self._grind_price, time.time()),
                     "No sessions in this period." if self.gs_groups else
                     "No farming sessions yet. Press Start and End on the farming meter in game.")

    # item icons: pictures are made once per size and kept (tkinter drops ones nobody holds)
    def _icon(self, item_id, size=22):
        """An item's icon as a PhotoImage, or None while it isn't known (icons.FIXED names work too)."""
        if not hasattr(self, "_icon_ids"):
            self._icon_ids, self._icon_img = icons_mod.load(), {}
        fid = icons_mod.FIXED.get(item_id) or (self._icon_ids.get(str(item_id)) or {}).get("icon")
        if not fid:
            return None
        if (fid, size) not in self._icon_img:
            f = icons_mod.path(fid, size)
            try:
                img = tk.PhotoImage(master=self, file=str(f)) if f.exists() else None
            except tk.TclError:
                img = None
            if img is None:
                return None
            self._icon_img[(fid, size)] = img
        return self._icon_img[(fid, size)]

    def _icons_wanted(self, sessions):
        """Fetch the icons (and gear's binding) these sessions' items still lack, in the background."""
        if getattr(self, "_icons_busy", False) or time.time() < getattr(self, "_icons_wait", 0):
            return
        if not hasattr(self, "_icon_ids"):
            self._icon_ids, self._icon_img = icons_mod.load(), {}
        want = {}
        for s in sessions:
            for iid, e in s["loot"].items():
                want[int(iid)] = e.get("cls") in grind_mod.GEAR
            for u in s.get("used") or []:
                want.setdefault(u["id"], False)
            for src in s.get("src") or []:
                for iid in src["items"]:
                    if iid != "0":
                        want.setdefault(int(iid), False)
        want = {i: g for i, g in want.items() if icons_mod.due(i, self._icon_ids)}
        fixed = any(self._icon(k) is None for k in icons_mod.FIXED)
        bz = store.client_or_none(self.settings) if want or fixed else None
        if not bz:
            return
        self._icons_busy = True

        def ready():
            self._icon_ids = icons_mod.load()
            if getattr(self, "current", None) == "grind":
                if self.gs_page == "overview":
                    self._fill_overview()
                else:
                    self._fill_grind_items()

        def work():
            try:
                icons_mod.fetch(bz, want, lambda: self.msgs.put(("call", ready)))
            except Exception:
                store.log_error("Loading item icons", traceback.format_exc())
            self._icons_wait = time.time() + 600      # what didn't come this time: not again right away

            def done():
                self._icons_busy = False
                ready()
            self.msgs.put(("call", done))
        threading.Thread(target=work, daemon=True).start()

    def _grind_run(self, sid):
        """Clicking a run shows only it on the left; clicking it again, or the average, shows them all."""
        self.gs_session = None if sid == self.gs_session else sid
        self._fill_grind_items()
        self._grind_detail()

    def _fill_grind_runs(self, g):
        cut = engine.AH_CUT.get(self.settings.get("faction", "Horde"), 0.05)
        binds = {k: v.get("bind") for k, v in getattr(self, "_icon_ids", {}).items()}
        listed = self.prices.get("items") or {}
        t = self.gs_runs = grind_mod.runs(g["sessions"], self._grind_price, cut, binds, lambda i: i in listed)
        self.gs_chance = grind_mod.chances(grind_mod.sources(g["sessions"], self._grind_price))
        icons = []
        for c in t["cols"]:
            name = c["name"] or self.item_name(c["id"])
            icons.append({"key": c["key"], "img": self._icon(c["id"] or c["key"], 36),
                          "label": {"boe": "BoE", "bop": "BoP"}.get(c["key"]) or name[:4],
                          "color": GOLD_SOFT if c["key"] == "boe" else MUTED if c["key"] == "bop"
                          else self.quality_color(c["id"])})

        def num(v, avg):
            return f"{v:,.0f}" if not avg or v >= 100 else f"{v:.1f}" if v >= 0.95 else f"{v:.2f}"

        costs = any(s.get("used") is not None for s in g["sessions"])       # recorded from addon 1.45.0 on
        # dungeons: boss gear won / dropped (owner's ask), to tell a lucky run from a good hour
        dungeon = g["kind"] == "Dungeon"
        usual = t["avg"]["luck"] if t["avg"] else None

        def gear(r, avg):
            if not r["gear"]:
                return "—", DIM
            if avg:
                return f"{r['luck']:.0%} won", GOLD_SOFT
            color = TEXT if not usual or len(t["rows"]) < 2 else \
                GOOD if r["luck"] >= usual * 1.25 else BAD if r["luck"] <= usual * 0.75 else TEXT
            return f"{r['gear'][0]} / {r['gear'][1]}", color

        def row(r, avg=False):
            when = f"Average of {len(t['rows'])}" if avg else time.strftime("%d %b %H:%M", time.localtime(r["t0"]))
            return {"iid": r["id"], "left": [
                (when, GOLD_SOFT if avg else TEXT), (self._hm(r["dur"]), TEXT),
                (engine.gold_short(r["gph"]) if r["gph"] else "—", GOLD_SOFT),
                (engine.gold_short(r["now"]), TEXT), (engine.gold_short(r["cash"]) if r["cash"] else "—", TEXT)]
                + ([(engine.gold_short(-r["spent"]), BAD) if r["spent"] else ("—", DIM)] if costs else [])
                + ([gear(r, avg)] if dungeon else []),
                "cells": {k: (num(v, avg), TEXT) for k, v in r["cells"].items()}}
        key, desc = self.sort["grind_runs"]
        if key in ("t0", "dur", "gph", "now", "cash", "spent", "luck"):
            order = sorted(t["rows"], key=lambda r: -1 if r[key] is None else r[key], reverse=desc)
        else:
            order = sorted(t["rows"], key=lambda r: r["cells"].get(key, 0), reverse=desc)
        self.grt.set(icons, [row(r) for r in order], row(t["avg"], True) if t["avg"] else None, key, desc,
                     self.gs_session, self.RUN_COLS + ([("spent", "Consumables", 100)] if costs else [])
                     + ([("luck", "Boss gear", 88)] if dungeon else []))

    def _gear_tip(self, sid):
        """Hovering Boss gear: which pieces the bosses dropped, which were won, and the run without them."""
        sessions = [s for s in self.gs_groups[self.gs_spot]["sessions"] if s["id"] == sid or not sid]
        got = [s for s in sessions if grind_mod.boss_gear(s)]
        if not got:
            old = all(s.get("rolls") is None for s in sessions)
            return "Boss gear", GOLD_SOFT, [
                "Recorded from addon 1.42.0 on." if old else "No boss gear was rolled on (rolls only come in a group)."]
        gold = engine.gold_short
        rolls = [r for s in got for r in s["rolls"] if r["cls"] in grind_mod.GEAR]
        boss = [r for r in rolls if r["boss"]]
        trash = [r for r in rolls if not r["boss"]]
        won = [r for r in boss if r["won"]]

        def worth(r):
            return max(r["vendor"], (self._grind_price(r["id"]) or 0) if r["q"] else 0)
        total = sum(worth(r) for r in won)
        lines = [("Dropped by bosses", f"{len(boss)}", TEXT), ("Won on rolls", f"{len(won)} ({len(won) / len(boss):.0%})", GOOD)]
        if len(got) > 1:
            lines.append(("Average per run", f"{len(won) / len(got):.1f} of {len(boss) / len(got):.1f}", TEXT))
        lines.append(("Worth of what you won", gold(total), GOLD_SOFT))
        run = next((r for r in self.gs_runs["rows"] if r["id"] == sid), None)
        if run and run["dur"] and won:
            lines.append(("Gold/hr without it", gold(max(0, run["now"] - total) * 3600 / run["dur"]), TEXT))
        if trash:
            lines.append(("Trash gear won", f"{sum(r['won'] for r in trash)} of {len(trash)}", MUTED))
        if run:
            lines.append("Pieces:")
            for r in sorted(boss, key=lambda r: (not r["won"], -worth(r)))[:16]:
                lines.append((r["name"] or self.item_name(r["id"]), "won" if r["won"] else "lost",
                              GOOD if r["won"] else DIM))
        return "Boss gear", GOLD_SOFT, lines

    def _grind_tip(self, key, sid):
        """The pop-up over an item's icon or its number in a run."""
        if key == "luck":
            return self._gear_tip(sid)
        if key == "spent":
            sessions = [s for s in self.gs_groups[self.gs_spot]["sessions"] if s["id"] == sid or not sid]
            used = grind_mod.used_rows(sessions)
            if not used:
                return "Consumables", GOLD_SOFT, ["Recorded from addon 1.45.0 on." if all(
                    s.get("used") is None for s in sessions) else "None used."]
            lines = [(f"{u['name'] or self.item_name(u['id'])} ×{u['n']:,}", engine.gold_short(u["cost"]), TEXT)
                     for u in used[:16]]
            return "Consumables used", GOLD_SOFT, lines + [
                ("In all", engine.gold_short(sum(u["cost"] for u in used)), BAD),
                "At their prices when you used them; already taken off the total and gold per hour."]
        t = self.gs_runs
        c = next((c for c in t["cols"] if c["key"] == key), None)
        if not c:
            return None
        gold = engine.gold_short
        cut = engine.AH_CUT.get(self.settings.get("faction", "Horde"), 0.05)
        lines, combined = [], c["id"] is None
        run = next((r for r in t["rows"] if r["id"] == sid), None) if sid else None
        if run:
            lines.append(("This run", f"{run['cells'].get(key, 0):,} · {gold(run['worth'].get(key, 0))}", GOLD_SOFT))
        lines += [("Average per run", f"{c['avg']:,.0f}" if c["avg"] >= 100 else f"{c['avg']:.2f}".rstrip("0").rstrip("."), TEXT),
                  ("Collected in all", f"{c['n']:,}", TEXT)]
        if not combined:
            lines.append(("Price now", gold(c["each_now"]) + ("" if c["listed"] else " (vendor)"), TEXT))
        if key == grind_mod.REAL:
            lines[-1] = ("Runs they came in", f"{c['in']} of {len(t['rows'])}", TEXT)
            if run:
                lines[0] = ("This run", f"{run['cells'].get(key, 0):,}", GOLD_SOFT)
            return c["name"], self.quality_color(c["id"]), lines + ["A currency: no gold value, so not in the totals."]
        lines += [("Total value", gold(c["now"]), GOLD_SOFT),
                  (f"Net, after the {cut:.0%} cut", gold(c["net"]), GOOD),
                  ("Value when looted", gold(c["then"]), MUTED)]
        ch = self.gs_chance.get(c["id"]) if not combined else None
        if ch:
            lines.append(("Drop chance", self._pct(ch["chance"]), TEXT))
            lines += [(f"   {name}", self._pct(p), MUTED) for name, p in ch["by"][:4]]
        lines.append(("Runs it dropped in", f"{c['in']} of {len(t['rows'])}", TEXT))
        if combined:
            pieces = c["pieces"]
            if run:
                have = next(s for s in self.gs_groups[self.gs_spot]["sessions"] if s["id"] == sid)["loot"]
                pieces = [{**p, "n": have[str(p["id"])]["n"], "now": p["now"] / p["n"] * have[str(p["id"])]["n"]}
                          for p in pieces if str(p["id"]) in have]
            lines.append("In this run:" if run else "Pieces, most valuable first:")
            for p in pieces[:12]:
                lines.append((p["name"] or self.item_name(p["id"]) , (f"{p['n']} · " if p["n"] > 1 else "")
                              + gold(p["now"]), TEXT))
            if len(pieces) > 12:
                lines.append(f"and {len(pieces) - 12} more")
        elif not ch:
            lines.append("Drop chance shows once a run is recorded with addon 1.41.0 or later.")
        return (c["name"] or self.item_name(c["id"]),
                GOLD_SOFT if combined else self.quality_color(c["id"]), lines)

    @staticmethod
    def _pct(p):
        return f"{p * 100:.0f}%" if p >= 0.0995 else f"{p * 100:.1f}%" if p >= 0.00095 else f"{p * 100:.2f}%"

    def _grind_sources(self, g):
        sessions = [s for s in g["sessions"] if not self.gs_session or s["id"] == self.gs_session]
        return sessions, grind_mod.sources(sessions, self._grind_price)

    def _src_toggle(self, iid):
        """A source clicked in the Farm view: open or close it."""
        if not str(iid).startswith("src:"):
            return
        opened = set(self.settings.get("grind_src_open") or [])
        self._src_open(opened ^ {iid[4:]})

    def _rares(self):
        """{creature id: name} of Forever's rares (RareScanner's list, when it's installed)."""
        try:
            return rares.known(addon_mod.wow_dirs(self.settings))
        except Exception:
            return {}

    def _src_menu(self, e):
        """Right-click on a mob in the Farm view: which group it belongs in."""
        i = self.gis._row_at(e.y)
        iid = str(self.gis.rows[i].get("iid") or "") if i is not None else ""
        if not iid.startswith("src:mob:"):
            return
        key = iid[4:]
        moved = self.settings.get("grind_mob_groups") or {}
        menu = tk.Menu(self, tearoff=0, bg=PANEL, fg=TEXT, activebackground=ui.HOVER, activeforeground=GOLD)
        for k, label in ((None, "Decide by itself"), ("main", "On its own"), ("rare", "Rare mob"), ("trash", "Trash mob")):
            menu.add_command(label=("✓  " if moved.get(key) == k else "     ") + label,
                             command=lambda k=k: self._src_move(key, k))
        try:
            menu.tk_popup(e.x_root, e.y_root)
        finally:
            menu.grab_release()

    def _src_move(self, key, group):
        moved = dict(self.settings.get("grind_mob_groups") or {})
        moved.pop(key, None)
        if group:
            moved[key] = group
        self.settings["grind_mob_groups"] = moved
        store.save_settings(self.settings)
        self._fill_grind_items()

    def _src_all(self):
        keys, opened = set(self._src_keys), set(self.settings.get("grind_src_open") or [])
        self._src_open(opened - keys if opened >= keys else opened | keys)

    def _src_open(self, keys):
        self.settings["grind_src_open"] = sorted(keys)
        store.save_settings(self.settings)
        self.gis.sel = None
        self._fill_grind_items()

    def _fill_grind_sources(self, g):
        """The drops by mob, vein, herb, chest...: a row each with its average value, its items under it when
        opened (owner's ask, 1.69.0)."""
        sessions, groups = self._grind_sources(g)
        without = sum(1 for s in sessions if s.get("src") is None)
        runs = self._grind_per(len(sessions) - without)[0]         # an average over the sessions with sources
        key, desc = self.sort["grind_src"]
        total = sum(src["now"] for src in groups)
        opened = set(self.settings.get("grind_src_open") or [])
        # rares and trash mobs in a group each (owner's ask, 1.71.0), judged by all of the spot's sessions
        whole = groups if len(sessions) == len(g["sessions"]) else \
            grind_mod.sources(g["sessions"], self._grind_price)
        names = self._rares()
        rare_ids = set(names) | {i for s in g["sessions"] for i in s.get("rares") or []}
        self._src_group = grind_mod.mob_groups(whole, rare_ids, self.settings.get("grind_mob_groups"))
        order = grind_mod.sort_sources(groups, key, desc)
        part = {k: [x for x in order if self._src_group.get(grind_mod.source_key(x), "main") == k]
                for k in ("main", "rare", "trash")}
        self._src_keys = [grind_mod.source_key(x) for x in groups] + [f"grp:{k}" for k in ("rare", "trash") if part[k]]
        rows = []

        def head(sid, icon, label, note, n, now, level=0, color=TITLE):
            is_open = sid in opened
            share = now / total if total else 0
            rows.append({"iid": "src:" + sid, "icon": self._icon(icon), "bold": True, "indent": 26 * level,
                         "bg": ui.PANEL_2, "mark": GOLD if is_open else None, "note": note,
                         "cells": [(("▾  " if is_open else "▸  ") + label, color), (grind_mod.count_text(n, runs), TEXT),
                                   ("", DIM), ("", DIM), ("", DIM), (engine.gold_short(now / n) if n else "—", GOLD),
                                   (engine.gold_short(now / runs), GOLD_SOFT),
                                   (f"{share * 100:.1f}%", GOOD if share >= 0.2 else TEXT)]})
            return is_open

        def source(src, level=0):
            sid = grind_mod.source_key(src)
            kind = grind_mod.SOURCE_KINDS[src["k"]][0]
            label = src["label"]
            if src["k"] == "mob" and not src["name"]:            # dungeons hide names; the list of rares has theirs
                label = names.get(src["id"]) or label
            if not head(sid, src["k"], label, (f"{kind} · " if src["k"] in ("mob", "skin") else "")
                        + grind_mod.source_text(src, runs), src["count"], src["now"], level):
                return
            for i, r in enumerate(src["items"]):
                money = r["money"]
                ch, per = r["chance"], r["per"]
                rows.append({"iid": f"gs:{sid}:{r['id']}", "indent": 26 * (level + 1),
                             "icon": self._icon("coin" if money else r["id"]), "stripe": i % 2 == 1, "cells": [
                    (r["name"] or self.item_name(r["id"]), GOLD_SOFT if money else self.quality_color(r["id"])),
                    ("—" if money else grind_mod.count_text(r["n"], runs), TEXT),
                    (self._pct(ch) if ch else "—", TEXT),
                    (engine.gold_short(per) if money and per else f"{per:.2f}" if per else "—", MUTED),
                    ("—" if money else engine.gold_short(r["each_now"]) + ("" if r["listed"] else " v"),
                     TEXT if money or r["listed"] else MUTED),
                    (engine.gold_short(r["now"] / src["count"]) if src["count"] else "—", TEXT),
                    (engine.gold_short(r["now"] / runs), GOLD_SOFT),
                    (f"{r['share'] * 100:.1f}%", GOOD if r["share"] >= 0.2 else TEXT)]})

        for src in part["main"]:
            source(src)
        for k, label, color in (("rare", "Rare mobs", "#6fb7ff"), ("trash", "Trash mobs", MUTED)):
            if part[k]:
                kinds = len(part[k])
                note = f"{kinds} kind{'s' if kinds != 1 else ''}" + (
                    f" · each under {grind_mod.TRASH_SHARE * 100:.0f}% of the gold" if k == "trash" else "")
                if head(f"grp:{k}", "mob", label, note, sum(x["count"] for x in part[k]),
                        sum(x["now"] for x in part[k]), color=color):
                    for src in part[k]:
                        source(src, 1)
        every = bool(groups) and opened.issuperset(self._src_keys)
        self.gs_all.configure(text="Collapse all" if every else "Expand all")
        if not rows:
            rows.append({"section": "No sources recorded here", "color": MUTED, "sub":
                         "sessions ended with addon 1.41.0 or later show what each mob, vein or chest dropped"})
        elif without:
            rows.append({"section": f"{without} older session{'s' if without != 1 else ''} not included", "color": MUTED,
                         "sub": "recorded before the addon kept track of sources"})
        self.gis.set_sort(key, desc)
        self.gis.set_rows(rows)

    def _grind_price(self, iid):
        field = self.settings.get("price_field", "smart")
        p = (getattr(self, "priced", None) or {}).get(int(iid))
        if not p:
            return None
        v = p.get(field) or p.get("market")
        return int(v) if v else None

    def fill_grind(self):
        if not hasattr(self, "gst"):
            return
        sessions = grind_mod.load()["sessions"]
        self.gs_groups = grind_mod.spots(sessions)
        counts: dict[str, int] = {}
        for g in self.gs_groups.values():
            counts[g["kind"]] = counts.get(g["kind"], 0) + 1
        for w in self.gs_chips.winfo_children():
            w.destroy()
        self.gs_chips.items = []
        kinds = ["All"] + [k for k in grind_mod.KINDS if k in counts]
        if self.gs_kind not in kinds:
            self.gs_kind = "All"
        self.gs_kind_vars = {}

        def pick(k):
            def fn():
                self.gs_kind = k
                for kk, v in self.gs_kind_vars.items():
                    v.set(kk == k)
                self.settings["grind_kind"] = k
                store.save_settings(self.settings)
                self.fill_grind()
            return fn
        for k in kinds:
            v = tk.BooleanVar(value=k == self.gs_kind)
            self.gs_kind_vars[k] = v
            self.gs_chips.add(ui.Chip(self.gs_chips, k if k == "All" else f"{k} {counts[k]}",
                                      GOLD if k == "All" else MUTED, v, self.f, pick(k)))
        self._grind_modes()
        over = self.gs_page == "overview"
        on, off = (self.gov, self.gs_body) if over else (self.gs_body, self.gov)
        off.pack_forget()
        if not on.winfo_manager():
            on.pack(fill="both", expand=True)
        if getattr(self, "current", None) == "grind":          # the Overview takes the whole width
            if over:
                self.detail.pack_forget()
            elif not self.detail.winfo_manager():
                self.detail.pack(side="left", fill="y", padx=(0, 8), before=self.center)
        if over:
            n = len(sessions)
            self.gs_note.configure(text=(
                f"Every farming session together ({n} so far), at today's prices, before the auction house's cut "
                "and after the consumables you used. "
                "Click a spot or a record to open it." if n else ""))
            self._fill_overview()
            return
        rows = []
        self.gs_stats = {}
        for key, g in self.gs_groups.items():
            if self.gs_kind != "All" and g["kind"] != self.gs_kind:
                continue
            st = grind_mod.stats(g["sessions"], self._grind_price)
            self.gs_stats[key] = st
            best = next((r for r in st["items"] if not r.get("money")), None)
            rows.append({"key": key, "g": g, "st": st, "spot": g["spot"], "zone": g["zone"], "kind": g["kind"],
                         "target": g["target"], "sessions": st["sessions"], "hours": st["dur"],
                         "gph_now": st["gph_now"], "gph_then": st["gph_then"], "mobs_ph": st["mobs_ph"],
                         "top": best["name"] if best else ""})
        key, desc = self.sort["grind"]
        keyf = (lambda r: (r[key] or "").lower()) if key in ("spot", "zone", "kind", "target", "top") else \
            (lambda r: r[key] if r[key] is not None else float("-inf"))
        rows.sort(key=keyf, reverse=desc)
        table = []
        for i, r in enumerate(rows):
            table.append({"iid": r["key"], "stripe": i % 2 == 1, "cells": [
                (r["spot"], TEXT), (r["zone"], MUTED), (r["kind"], GOLD_SOFT), (r["target"] or "—", MUTED),
                (f"{r['sessions']}", TEXT), (self._hm(r["hours"]), TEXT),
                (engine.gold_short(r["gph_now"]) if r["gph_now"] else "—", GOLD_SOFT),
                (engine.gold_short(r["gph_then"]) if r["gph_then"] else "—", TEXT),
                (f"{r['mobs_ph']:,.0f}" if r["mobs_ph"] else "—", MUTED),
                (r["top"] or "—", TEXT)]})
        self.gst.set_sort(key, desc)
        self.gs_top.configure(height=min(190, 62 + 28 * len(table)))      # only as tall as its spots need
        self.gst.set_rows(table)
        if self.gs_spot not in self.gs_stats:
            self.gs_spot = rows[0]["key"] if rows else None
            self.gs_session = None
        if self.gs_spot:
            self.gst.sel = self.gs_spot
            self.gst.redraw()
        hours = sum(s["dur"] for s in sessions) / 3600
        self.gs_note.configure(text=(
            f"{len(sessions)} farming session{'s' if len(sessions) != 1 else ''} ({hours:,.1f} h) in "
            f"{len(self.gs_groups)} spot{'s' if len(self.gs_groups) != 1 else ''}. Now = the higher of the vendor "
            f"price and ForgeLedger's auction price today; then = the same when you farmed it. Before the auction "
            f"house's cut, after the consumables you used (at their price then).") if sessions else
            "No farming sessions yet. In game, press Start on the ForgeLedger farming meter (/forgeledger farm) "
            "and End when you're done; the session comes here after the next /reload or logout, filed under the "
            "spot and the kind of farm it was.")
        self._fill_grind_items()
        if getattr(self, "current", None) == "grind":
            self._grind_detail()

    @staticmethod
    def _hm(seconds):
        m = int(seconds or 0) // 60
        return f"{m // 60}h {m % 60:02d}m" if m >= 60 else f"{m}m"

    def _grind_pick(self, key):
        self.gs_spot, self.gs_session = key, None
        self._fill_grind_items()
        self._grind_detail()

    def _grind_current(self):
        g = (getattr(self, "gs_groups", None) or {}).get(self.gs_spot)
        if not g:
            return None, None
        sessions = g["sessions"]
        if self.gs_session:
            sessions = [s for s in sessions if s["id"] == self.gs_session] or g["sessions"]
        return g, grind_mod.stats(sessions, self._grind_price)

    def _fill_grind_items(self):
        if not hasattr(self, "git"):
            return
        g, st = self._grind_current()
        views = {"runs": self.grt, "src": self.gis, "items": self.git}
        shown = views.get(self.gs_view, self.grt)
        for w in views.values():
            if w is not shown:
                w.pack_forget()
        if not shown.winfo_manager():
            shown.pack(fill="both", expand=True, padx=12, pady=(0, 8))
        if shown is self.gis and g:
            self.gs_all.pack(side="right", padx=(0, 4))
        else:
            self.gs_all.pack_forget()
        flow = self.gs_view_chips
        flow.items = [w for w in flow.items if w not in self.gs_per_chips]
        if shown is self.grt:                                    # its rows are the runs, with their average on top
            for w in self.gs_per_chips:
                w.place_forget()
        else:
            flow.items += self.gs_per_chips
        flow._flow()
        if g and getattr(self, "current", None) == "grind":
            self._icons_wanted(g["sessions"])
        self.gsc.set(g["spot"] if g else "", grind_mod.spot_trend(g["sessions"], self._grind_price) if g else None,
                     self.gs_session)
        if not g:
            self.grt.set([], [], None, None, True)
            self.git.set_rows([])
            self.gis.set_rows([])
            self.gs_items_head.s.configure(text="pick a spot")
            return
        which = "one session" if self.gs_session else f"{st['sessions']} session{'s' if st['sessions'] != 1 else ''}"
        self.gs_items_head.s.configure(text=f"{g['spot']} · {which} · {self._hm(st['dur'])}")
        if shown is self.grt:
            n = len(g["sessions"])
            self.gs_items_head.s.configure(text=f"{g['spot']} · {n} run{'s' if n != 1 else ''} · hover an icon for "
                                                "its numbers, click a run for its details")
            self._fill_grind_runs(g)
            return
        if shown is self.gis:
            said = self._grind_per(sum(1 for s in self._grind_sources(g)[0] if s.get("src") is not None))[1]
            self.gs_items_head.s.configure(text=f"{said} · click to open, right-click a mob to regroup it · average value "
                                                "= worth now per vein, kill or corpse looted")
            self._fill_grind_sources(g)
            return
        key, desc = self.sort["grind_items"]
        runs, said = self._grind_per(st["sessions"])
        self.gs_items_head.s.configure(text=f"{g['spot']} · {which} · {self._hm(st['dur'])} · {said}")
        items = list(st["items"])
        chance = grind_mod.chances(self._grind_sources(g)[1])
        for r in items:
            r["chance"] = (chance.get(r["id"]) or {}).get("chance")
        keyf = (lambda r: r["name"].lower()) if key == "item" else \
            (lambda r: r.get(key) if r.get(key) is not None else float("-inf"))
        items.sort(key=keyf, reverse=desc)
        rows = []
        for i, r in enumerate(items):
            money = r.get("money")
            real = str(r["id"]) == grind_mod.REAL             # a currency: a count, no gold
            name = r["name"] or (self.item_name(r["id"]) if r["id"] > 0 else "")
            rows.append({"iid": f"gi:{r['id']}", "stripe": i % 2 == 1, "icon": self._icon("coin" if money else r["id"]),
                         "cells": [
                (name, GOLD_SOFT if money else self.quality_color(r["id"])),
                ("—" if money else grind_mod.count_text(r["n"], runs), TEXT),
                (self._pct(r["chance"]) if r["chance"] else "—", TEXT),
                (f"{r['per_hour']:,.0f}" if r.get("per_hour") else "—", MUTED),
                ("—" if money or real else engine.gold_short(r["each_now"]) + ("" if r.get("listed") else " v"),
                 TEXT if money or r.get("listed") else MUTED),
                ("—" if real else engine.gold_short(r["now"] / runs), GOLD_SOFT),
                ("—" if money or real else engine.gold_short(r["each_then"]), MUTED),
                ("—" if real else engine.gold_short(r["then"] / runs), TEXT),
                ("—" if real else f"{r['share'] * 100:.1f}%", GOOD if r["share"] >= 0.2 else TEXT)]})
        if st["used"]:
            hours = st["dur"] / 3600
            rows.append({"section": "Consumables used", "color": BAD, "sub":
                         f"{engine.gold_short(st['spent'] / runs)}, at their prices when used; taken off the totals"})
            for i, u in enumerate(st["used"]):
                cost = (engine.gold_short(-u["cost"] / runs), BAD)
                rows.append({"iid": f"gu:{u['id']}", "stripe": i % 2 == 1, "icon": self._icon(u["id"]), "cells": [
                    (u["name"] or self.item_name(u["id"]), self.quality_color(u["id"])), (f"{grind_mod.count_text(u['n'], runs)} used", TEXT),
                    ("—", DIM), (f"{u['n'] / hours:,.0f}" if hours else "—", MUTED), ("—", DIM), cost,
                    (engine.gold_short(u["cost"] / u["n"]), MUTED), cost, ("—", DIM)]})
        self.git.set_sort(key, desc)
        self.git.set_rows(rows)

    def _grind_delete(self, g, sid=None):
        """Delete a whole spot (every session filed under it) or one of its sessions, after a yes."""
        sessions = [s for s in g["sessions"] if sid is None or s["id"] == sid]
        if not sessions:
            return
        n, dur = len(sessions), self._hm(sum(s["dur"] for s in sessions))
        if sid is None:
            title = "Delete this spot"
            what = (f"Delete {' · '.join(x for x in (g['spot'], g['kind'], g['target']) if x)}, with its {n} "
                    f"session{'s' if n != 1 else ''} ({dur})?")
        else:
            title = "Delete this session"
            what = (f"Delete the {time.strftime('%d %b %H:%M', time.localtime(sessions[0]['t0']))} session "
                    f"({dur}) from {g['spot']}?")
        if not messagebox.askyesno(title, what + "\n\nThis can't be undone.", icon="warning", default="no"):
            return
        grind_mod.forget([s["id"] for s in sessions])
        self.gs_session = None
        self.fill_grind()

    def _grind_detail(self):
        if getattr(self, "current", None) != "grind" or self.gs_page == "overview":
            return
        for w in self.detail.winfo_children():
            w.destroy()
        g, st = self._grind_current()
        if not g:
            tk.Label(self.detail, text="Farming sessions show here\nonce you End one in game",
                     bg=PANEL, fg=MUTED, font=self.f.body, justify="center").pack(expand=True)
            return
        d = self._scrolling(self.detail)
        top = tk.Frame(d, bg=PANEL)
        top.pack(fill="x", padx=14, pady=(14, 4))
        tk.Label(top, text=g["spot"], bg=PANEL, fg=TITLE, font=self.f.title, anchor="w",
                 wraplength=DETAIL_WRAP, justify="left").pack(fill="x")
        tk.Label(top, text=" · ".join(x for x in (g["kind"], g["target"], g["zone"]) if x), bg=PANEL, fg=MUTED,
                 font=self.f.body, anchor="w", wraplength=DETAIL_WRAP, justify="left").pack(fill="x")
        grid = tk.Frame(d, bg=PANEL)
        grid.pack(fill="x", padx=14, pady=8)
        tiles = [("Gold an hour, now", engine.gold_short(st["gph_now"]) if st["gph_now"] else "—", GOLD_SOFT),
                 ("Gold an hour, then", engine.gold_short(st["gph_then"]) if st["gph_then"] else "—", TEXT),
                 ("Time farmed", self._hm(st["dur"]), TEXT),
                 ("Mobs an hour", f"{st['mobs_ph']:,.0f}" if st["mobs_ph"] else "—", TEXT)]
        if st.get("xp_ph"):
            tiles.append(("XP an hour", f"{st['xp_ph']:,.0f}", TEXT))
        tiles.append(("Worth now / then", f"{engine.gold_short(st['now'])} / {engine.gold_short(st['then'])}",
                      TEXT))
        for n, (label, value, color) in enumerate(tiles):
            t = ui.Tile(grid, label, self.f)
            t.set(value, color)
            wide = n == len(tiles) - 1 and n % 2 == 0          # two amounts: the whole row
            t.grid(row=n // 2, column=n % 2, columnspan=2 if wide else 1, sticky="ew",
                   padx=(0 if n % 2 == 0 else 6, 0), pady=3)
            grid.columnconfigure(n % 2, weight=1, uniform="t")

        def line(text, right, color=TEXT, on_click=None, bg=PANEL_2):
            row = tk.Frame(d, bg=bg, cursor="hand2" if on_click else "")
            row.pack(fill="x", padx=14, pady=1)
            a = tk.Label(row, text=text, bg=bg, fg=color, font=self.f.body, anchor="w")
            a.pack(side="left", padx=6, pady=2)
            b = tk.Label(row, text=right, bg=bg, fg=TEXT, font=self.f.body)
            b.pack(side="right", padx=6)
            if on_click:
                for w in (row, a, b):
                    w.bind("<Button-1>", lambda e: on_click())

        buttons = tk.Frame(d, bg=PANEL)
        buttons.pack(fill="x", padx=14, pady=(2, 0))
        ui.Button(buttons, "Delete this spot", lambda: self._grind_delete(g), self.f).pack(side="left")
        if self.gs_session:
            sid = self.gs_session
            ui.Button(buttons, "Delete this session", lambda: self._grind_delete(g, sid), self.f).pack(
                side="left", padx=(6, 0))

        ui.Section(d, "Sessions", self.f, "click one to see only it").pack(fill="x", padx=14, pady=(10, 4))

        def choose(sid):
            def fn():
                self.gs_session = sid
                self._fill_grind_items()
                self._grind_detail()
            return fn
        line("All sessions", f"{st['sessions'] if not self.gs_session else len(g['sessions'])}",
             GOLD_SOFT if not self.gs_session else MUTED, choose(None), bg=PANEL_2)
        for s in reversed(g["sessions"]):
            one = grind_mod.stats([s], self._grind_price)
            on = s["id"] == self.gs_session
            line(f"{time.strftime('%d %b %H:%M', time.localtime(s['t0']))}  {s['char'].split(' ')[0]}",
                 f"{self._hm(s['dur'])} · {engine.gold_short(one['gph_now']) if one['gph_now'] else '—'}/h",
                 GOLD_SOFT if on else TEXT, choose(s["id"]), bg=ui.SEL if on else PANEL_2)
        if st["kills"]:
            ui.Section(d, "Killed", self.f, f"{st['mobs']:,} mobs").pack(fill="x", padx=14, pady=(10, 4))
            for name, n in sorted(st["kills"].items(), key=lambda kv: -kv[1])[:12]:
                line(name, f"{n:,}", MUTED)
        if st["used"]:
            ui.Section(d, "Consumables used", self.f, f"{engine.gold_short(st['spent'])}, taken off").pack(
                fill="x", padx=14, pady=(10, 4))
            for u in st["used"][:12]:
                line(f"{u['name'] or self.item_name(u['id'])} ×{u['n']:,}", engine.gold_short(-u["cost"]), MUTED)
        found = self._grind_sources(g)[1]
        if found:
            ui.Section(d, "Looted and gathered", self.f, "worth each, now").pack(fill="x", padx=14, pady=(10, 4))
            for src in found[:20]:
                line(src["label"], f"{src['count']:,} × {engine.gold_short(src['each'])}", MUTED)

    def _item_index_if_due(self):
        """Every item's name and type from Blizzard's item search, weekly (~18 requests, ~15 s)."""
        if not store.item_index_due(self.settings):
            return

        def work():
            try:
                data = store.update_item_index(self.settings, lambda m: None)
            except Exception:
                store.log_error("Loading item names", traceback.format_exc())
                return
            self.msgs.put(("call", lambda: self._item_index_loaded(data)))
        threading.Thread(target=work, daemon=True).start()

    def _item_index_loaded(self, data):
        self.item_index = data.get("items") or {}
        self.fill_market()
        self._addon_export_key = None
        self._export_addon_data()

    def _build_ledger(self, parent):
        """TSM's ledger and dashboard: gold over time, sales, purchases, income and expenses, from
        the addon's records (and TSM's history, copied in once)."""
        page = tk.Frame(parent, bg=PANEL)
        head = tk.Frame(page, bg=PANEL)
        head.pack(fill="x", padx=16, pady=(14, 4))
        tk.Label(head, text="Ledger", bg=PANEL, fg=TITLE, font=self.f.title,
                 anchor="w").pack(fill="x")
        self.lg_note = tk.Label(head, text="", bg=PANEL, fg=DIM, font=self.f.small, anchor="w",
                                justify="left", wraplength=900)
        self.lg_note.pack(fill="x", pady=(2, 0))
        head.bind("<Configure>", lambda e: self.lg_note.configure(wraplength=max(300, e.width - 10)))

        chips = ui.Flow(page)
        chips.pack(fill="x", padx=12, pady=(8, 0))
        self.lg_period = {}
        saved = self.settings.get("ledger_days", 30)

        def pick(days):
            def go():
                self.settings["ledger_days"] = days
                for d, v in self.lg_period.items():
                    v.set(d == days)
                store.save_settings(self.settings)
                self.fill_ledger()
            return go
        for label, days in self.LEDGER_PERIODS:
            self.lg_period[days] = tk.BooleanVar(value=days == saved)
            chips.add(ui.Chip(chips, label, GOLD, self.lg_period[days], self.f, pick(days)))

        tiles = self.lg_grid = ui.TileGrid(page)
        tiles.pack(fill="x", padx=12, pady=10)
        self.lg_tiles = [tiles.add(ui.Tile(tiles, "", self.f, name=l)) for l in
                         ("Gold now", "Items in bags", "Items in bank", "Gold change", "Sales", "Purchases",
                          "Other income", "Expenses")]

        ui.Section(page, "Gold, all characters", self.f, "").pack(fill="x", padx=12, pady=(2, 4))
        self.lg_chart = tk.Canvas(page, height=150, bg=PANEL_2, highlightthickness=1,
                                  highlightbackground=BORDER)
        self.lg_chart.pack(fill="x", padx=12)
        self.lg_chart.bind("<Configure>", lambda e: self._draw_gold())

        def fit(e):                     # a short window: a lower chart, so the table keeps some rows
            h = 150 if e.height >= 760 else 100 if e.height >= 640 else 72
            if e.widget is page and int(self.lg_chart.cget("height")) != h:
                self.lg_chart.configure(height=h)
        page.bind("<Configure>", fit)

        cols = [("item", "Item", 190, "w", True), ("sold", "Sold", 56, "e", False),
                ("revenue", "Revenue", 92, "e", False), ("avg_sale", "Avg sale", 80, "e", False),
                ("bought", "Bought", 60, "e", False), ("spent", "Spent", 92, "e", False),
                ("avg_buy", "Avg buy", 80, "e", False), ("resale", "Resale profit", 96, "e", False),
                ("last", "Last sold", 90, "e", False)]
        self.lgt = ui.Table(page, cols, self.f, on_select=self._ledger_detail,
                            on_sort=lambda k: self._sort_by("ledger", k, self.fill_ledger))
        self.lgt.pack(fill="both", expand=True, padx=12, pady=(10, 8))
        return page

    def _ledger_days(self):
        return next((d for d, v in getattr(self, "lg_period", {}).items() if v.get()), 30)

    def _ledger_name(self, iid):
        names = (getattr(self, "ledger", None) or {}).get("names", {})
        return self.item_name(iid, names.get(str(iid), ""))

    def fill_ledger(self):
        if not hasattr(self, "lgt"):
            return
        self.ledger = ledger_mod.load()
        if not self.ledger:
            self.lg_note.configure(text=(
                "Nothing from the addon yet. The ForgeLedger addon records your purchases, sales, "
                "gold, repairs and postage in game (and copies TSM's history once); the game saves "
                "them when you log out or /reload, and the app picks them up from there."))
            for t in self.lg_tiles:
                t.set("—", MUTED)
            self.lgt.set_rows([])
            self.lg_sum = None
            self._draw_gold()
            return
        days = self._ledger_days()
        sm = ledger_mod.summary(self.ledger, days)
        self.lg_sum = sm
        period = f"the last {days} days" if days else "everything recorded"
        self.lg_note.configure(text=(
            f"Totals for {period}, from the addon's records (the game saves them at logout or "
            f"/reload; read {ago(self.ledger.get('saved'))}). Sales are auction sales from your "
            f"mailbox and vendor sales; Other income and Expenses are gold moved between characters, "
            f"repairs and postage. Resale profit = revenue less what the sold units cost you, for "
            f"items you both bought and sold. Click an item for its history."))
        n_chars = len(ledger_mod.gold_now(self.ledger.get("gold", {})))
        self.lg_tiles[0].set(engine.gold_short(sm["gold_now"]), GOLD_SOFT,
                             f"{n_chars} character{'s' if n_chars != 1 else ''}")
        # what the bags and the bank are worth (owner's ask, 1.43.0): the addon values them as it sees them
        w = ledger_mod.worth(self.ledger.get("chars"))
        self.lg_tiles[1].set(engine.gold_short(w["bags"]) if w["bagsT"] else "—",
                             TEXT if w["bagsT"] else MUTED,
                             f"as of {ago(w['bagsT'])}" if w["bagsT"] else "update the addon")
        self.lg_tiles[2].set(engine.gold_short(w["bank"]) if w["bankT"] else "—",
                             TEXT if w["bankT"] else MUTED,
                             f"as of {ago(w['bankT'])}" if w["bankT"] else "open a bank in game")
        ch = sm["gold_change"]
        self.lg_tiles[3].set((("+" if ch > 0 else "") + engine.gold_short(ch)) if ch is not None else "—",
                             money_color(ch), f"over {period}")
        self.lg_tiles[4].set(engine.gold_short(sm["sales"]), GOOD if sm["sales"] else TEXT,
                             f"AH {engine.gold_short(sm['auction_sales'])} · vendor "
                             f"{engine.gold_short(sm['vendor_sales'])}")
        self.lg_tiles[5].set(engine.gold_short(sm["purchases"]), TEXT, f"{sm['n_buys']} item purchases")
        self.lg_tiles[6].set(engine.gold_short(sm["income"]), TEXT,
                             ", ".join(sorted(sm["income_by"])) or "none")
        self.lg_tiles[7].set(engine.gold_short(sm["expense"]), TEXT,
                             ", ".join(sorted(sm["expense_by"])) or "none")
        self.lg_grid.arrange()
        key, desc = self.sort["ledger"]
        items = list(sm["items"].values())
        keyf = {"item": lambda e: self._ledger_name(e["id"]).lower(), "last": lambda e: e["last_sold"]}
        f = keyf.get(key, lambda e: e.get(key) if e.get(key) is not None else float("-inf"))
        items.sort(key=f, reverse=desc)
        rows = []
        for i, e in enumerate(items):
            rows.append({"iid": f"lg:{e['id']}", "stripe": i % 2 == 1, "cells": [
                (self._ledger_name(e["id"]), self.quality_color(e["id"])),
                (f"{e['sold']:,}" if e["sold"] else "—", TEXT if e["sold"] else DIM),
                (engine.gold_short(e["revenue"]) if e["revenue"] else "—", GOOD if e["revenue"] else DIM),
                (engine.gold_short(e["avg_sale"]), TEXT if e["avg_sale"] else DIM),
                (f"{e['bought']:,}" if e["bought"] else "—", TEXT if e["bought"] else DIM),
                (engine.gold_short(e["spent"]) if e["spent"] else "—", TEXT if e["spent"] else DIM),
                (engine.gold_short(e["avg_buy"]), TEXT if e["avg_buy"] else DIM),
                (engine.gold_short(e["resale"]), money_color(e["resale"])),
                (ago(e["last_sold"]) if e["last_sold"] else "—", MUTED)]})
        self.lgt.set_sort(key, desc)
        self.lgt.set_rows(rows)
        self._draw_gold()
        if getattr(self, "current", None) == "ledger":
            self._ledger_detail(None)

    def _draw_gold(self):
        """The gold chart: every character's gold added up, as a step line over the period."""
        c = getattr(self, "lg_chart", None)
        if c is None:
            return
        c.delete("all")
        w, h = c.winfo_width(), c.winfo_height()
        sm = getattr(self, "lg_sum", None)
        series = sm["series"] if sm else []
        since = sm["since"] if sm else 0
        pts = [(t, v) for t, v in series if t >= since]
        before = [(t, v) for t, v in series if t < since]
        if before:
            pts.insert(0, (since, before[-1][1]))
        if len(pts) < 2 or w < 50:
            c.create_text(w // 2, h // 2, text="No gold history yet" if not pts else "One point so far",
                          fill=DIM, font=self.f.small)
            return
        now = time.time()
        pts.append((now, pts[-1][1]))
        t0, t1 = pts[0][0], now
        lo, hi = min(v for _, v in pts), max(v for _, v in pts)
        if hi == lo:
            hi = lo + 10000
        left, right, top, bottom = 64, 12, 12, 22

        def x(t):
            return left + (t - t0) / max(1, t1 - t0) * (w - left - right)

        def y(v):
            return top + (hi - v) / (hi - lo) * (h - top - bottom)
        for v in (lo, (lo + hi) / 2, hi):
            c.create_line(left, y(v), w - right, y(v), fill=BORDER)
            c.create_text(left - 6, y(v), text=engine.gold_short(v).split(" ")[0], anchor="e",
                          fill=MUTED, font=self.f.small)
        for frac in (0, 0.5, 1):
            t = t0 + frac * (t1 - t0)
            c.create_text(min(max(x(t), left + 24), w - right - 24), h - 10,
                          text=time.strftime("%d %b", time.localtime(t)), fill=MUTED, font=self.f.small)
        line = []
        for i, (t, v) in enumerate(pts):
            if i:
                line += [x(t), y(pts[i - 1][1])]   # steps: gold holds until it changes
            line += [x(t), y(v)]
        c.create_line(*line, fill=GOLD, width=2)

    def _ledger_detail(self, iid):
        """Left panel on the Ledger page: an item's history, or every character's gold."""
        for w in self.detail.winfo_children():
            w.destroy()
        data = getattr(self, "ledger", None)
        if not data:
            tk.Label(self.detail, text="No ledger yet", bg=PANEL, fg=MUTED,
                     font=self.f.body).pack(expand=True)
            return
        d = self._scrolling(self.detail)

        def line(parent, left, right, color=TEXT):
            row = tk.Frame(parent, bg=PANEL_2)
            row.pack(fill="x", padx=14, pady=1)
            tk.Label(row, text=left, bg=PANEL_2, fg=TEXT, font=self.f.body, anchor="w").pack(
                side="left", padx=8, pady=3)
            tk.Label(row, text=right, bg=PANEL_2, fg=color, font=self.f.bold).pack(side="right", padx=8)
        item = int(str(iid).split(":")[1]) if iid and str(iid).startswith("lg:") else None
        if item is None:
            ui.Section(d, "Characters", self.f, "gold, last seen").pack(fill="x", padx=14, pady=(14, 4))
            gold = ledger_mod.gold_now(data.get("gold", {}))
            for name, copper in sorted(gold.items(), key=lambda kv: -kv[1]):
                line(d, name, engine.gold_short(copper), GOLD_SOFT)
            w = ledger_mod.worth(data.get("chars"))
            if w["chars"]:
                ui.Section(d, "Bags and bank", self.f, "worth, last seen").pack(fill="x", padx=14, pady=(12, 4))
                for name, cw in sorted(w["chars"].items(), key=lambda kv: -(kv[1].get("bags", 0) + kv[1].get("bank", 0))):
                    bank = engine.gold_short(cw["bank"]) if cw.get("bankT") else "—"
                    line(d, name, f"bags {engine.gold_short(cw.get('bags', 0))} · bank {bank}")
            sm = getattr(self, "lg_sum", None) or {}
            for title, by in (("Other income", sm.get("income_by", {})),
                              ("Expenses", sm.get("expense_by", {}))):
                ui.Section(d, title, self.f, "this period").pack(fill="x", padx=14, pady=(12, 4))
                if not by:
                    tk.Label(d, text="none", bg=PANEL, fg=DIM, font=self.f.small, anchor="w").pack(
                        fill="x", padx=16)
                for what, copper in sorted(by.items(), key=lambda kv: -kv[1]):
                    line(d, what, engine.gold_short(copper))
            return
        top = tk.Frame(d, bg=PANEL)
        top.pack(fill="x", padx=14, pady=(14, 4))
        tk.Label(top, text=self._ledger_name(item), bg=PANEL, fg=self.quality_color(item),
                 font=self.f.title, anchor="w", wraplength=DETAIL_WRAP, justify="left").pack(fill="x")
        held = []
        for c in (data.get("chars") or {}).values():
            n = {k: int((c.get(k) or {}).get(str(item), 0)) for k in ("bags", "bank", "mail", "ah")}
            if sum(n.values()):
                held.append((c.get("name"), n))
        if held:
            ui.Section(d, "Inventory", self.f, "as last seen").pack(fill="x", padx=14, pady=(8, 4))
            for name, n in held:
                line(d, name, f"{sum(n.values())}  (bags {n['bags']}, bank {n['bank']}, "
                              f"AH {n['ah']}, mail {n['mail']})")
        rows = [("Sold", s) for s in ledger_mod.trades(data.get("sales", [])) if s["id"] == item]
        rows += [("Bought", b) for b in ledger_mod.trades(data.get("buys", [])) if b["id"] == item]
        rows.sort(key=lambda r: -r[1]["t"])
        ui.Section(d, "History", self.f, f"{len(rows)} records").pack(fill="x", padx=14, pady=(10, 4))
        for kind, r in rows[:80]:
            row = tk.Frame(d, bg=PANEL_2)
            row.pack(fill="x", padx=14, pady=1)
            tk.Label(row, text=time.strftime("%d %b %H:%M", time.localtime(r["t"])), bg=PANEL_2,
                     fg=MUTED, font=self.f.small, width=12, anchor="w").pack(side="left", padx=(8, 0))
            tk.Label(row, text=f"{kind} {r['qty']}", bg=PANEL_2, fg=GOOD if kind == "Sold" else TEXT,
                     font=self.f.small, anchor="w").pack(side="left", padx=4)
            tk.Label(row, text=f"{engine.gold_short(r['unit'])} ea", bg=PANEL_2, fg=TEXT,
                     font=self.f.small).pack(side="right", padx=8)
            tk.Label(row, text=r["src"], bg=PANEL_2, fg=DIM, font=self.f.small).pack(side="right")

    def _build_recipes(self, parent):
        page = tk.Frame(parent, bg=PANEL)
        self.rv_prof = self._prof_chips(page, lambda: self.fill_recipes())
        bar = tk.Frame(page, bg=PANEL)
        bar.pack(fill="x", padx=12, pady=(0, 8))
        self.rv_known = tk.BooleanVar(value=False)
        for text, color, var in (("Known only", ui.CHIP["known"], self.rv_known),):
            ui.Chip(bar, text, color, var, self.f, self.fill_recipes).pack(side="left", padx=(0, 6))
        ui.Button(bar, "Export CSV", self.export_csv, self.f).pack(side="right")
        self.rv_search = tk.StringVar()
        ttk.Entry(bar, textvariable=self.rv_search, width=26).pack(side="right", padx=8)
        tk.Label(bar, text="🔍", bg=PANEL, fg=MUTED, font=self.f.body).pack(side="right")
        self.rv_search.trace_add("write", lambda *_: self.fill_recipes())
        tk.Label(page, text="Double-click a recipe to mark it as known. Known recipes have no "
                            "plan start-up cost.", bg=PANEL, fg=MUTED, font=self.f.small,
                 anchor="w").pack(fill="x", padx=14, pady=(0, 6))
        cols = [("known", "✓", 36, "w", False), ("item", "Item", 240, "w", True),
                ("req", "Req.", 56, "e", False), ("source", "Learned from", 240, "w", True),
                ("plan", "Plan on AH", 110, "e", False), ("reagents", "Reagents", 300, "w", True)]
        self.rt = ui.Table(page, cols, self.f, on_select=self.show_detail,
                           on_double=self.toggle_known,
                           on_sort=lambda k: self._sort_by("recipes", k, self.fill_recipes))
        self.rt.pack(fill="both", expand=True, padx=12, pady=(0, 12))
        return page

    def _plan_price(self, rec):
        plan_id = rec.get("plan_item_id")
        p = (getattr(self, "priced", {}).get(int(plan_id)) if plan_id else None) or \
            self.prices.get("items", {}).get(str(plan_id))
        if not p:
            return None
        field = self.settings.get("price_field", "smart")
        if field == "smart":
            return engine.buy_price(p)   # buying one plan: the cheapest listing
        return p.get(field) or p["market"]

    def fill_recipes(self):
        q = self.rv_search.get().strip().lower()
        known = set(self.settings.get("known", []))
        profs = [p for p, v in self.rv_prof.items() if v.get()]
        key, desc = self.sort["recipes"]
        keyf = {"known": lambda r: r["item_id"] in known, "item": lambda r: r["name"],
                "req": lambda r: r.get("required_skill") or 0,
                "source": lambda r: r.get("source") or "",
                "plan": lambda r: self._plan_price(r) or 0,
                "reagents": lambda r: len(r["reagents"])}[key]
        self.rt.set_sort(key, desc)
        table = []
        for prof in profs:
            recs = [r for r in self.recipes.get("recipes", []) if r["profession"] == prof
                    and (not q or q in r["name"].lower() or q in (r.get("source") or "").lower())
                    and (not self.rv_known.get() or r["item_id"] in known)]
            recs.sort(key=keyf, reverse=desc)
            total = sum(1 for r in self.recipes.get("recipes", []) if r["profession"] == prof)
            table.append({"section": prof, "sub": f"{len(recs)} of {total} recipes",
                          "color": ui.CHIP[prof]})
            for n, r in enumerate(recs, 1):
                reag = ", ".join(f"{x[1]}× {self.item_name(x[0], x[2] if len(x) > 2 else '')}"
                                 for x in r["reagents"])
                name = r["name"] + ("  · new" if r.get("new_in_forever") else "")
                plan = self._plan_price(r) if r.get("plan_item_id") else None
                table.append({"iid": str(r["item_id"]), "stripe": n % 2 == 0, "cells": [
                    ("✓" if r["item_id"] in known else "", GOOD),
                    (name, self.quality_color(r["item_id"])), (req_text(r), TEXT),
                    (r.get("source") or "", MUTED),
                    (engine.gold_short(plan) if plan else "", GOLD_SOFT), (reag, TEXT)]})
        self.rt.set_rows(table)

    def toggle_known(self, iid):
        iid = int(iid)
        known = set(self.settings.get("known", []))
        known ^= {iid}
        self.settings["known"] = sorted(known)
        store.save_settings(self.settings)
        self.compute()
        self.fill_crafts()
        self.fill_recipes()
        self.show_detail(str(iid))

    def export_csv(self):
        path = filedialog.asksaveasfilename(defaultextension=".csv",
                                            initialfile="forever_recipes.csv",
                                            filetypes=[("CSV", "*.csv")])
        if not path:
            return
        with open(path, "w", newline="", encoding="utf-8") as fh:
            w = csv.writer(fh)
            w.writerow(["item_id", "name", "profession", "required_skill", "required_is_estimate",
                        "learned_from", "plan_item_id", "makes", "reagents", "new_in_forever"])
            for r in self.recipes.get("recipes", []):
                w.writerow([r["item_id"], r["name"], r["profession"], r.get("required_skill"),
                            r.get("required_estimated", False), r.get("source"),
                            r.get("plan_item_id") or "", r.get("qty", 1),
                            "; ".join(f"{x[1]}x {x[2] if len(x) > 2 else x[0]} ({x[0]})"
                                      for x in r["reagents"]),
                            r.get("new_in_forever", False)])
        messagebox.showinfo(APP, f"Saved {len(self.recipes.get('recipes', []))} recipes.")

    # ================================================================== settings page
    def _build_settings(self, parent):
        page = tk.Frame(parent, bg=PANEL)
        foot = tk.Frame(page, bg=PANEL)
        foot.pack(side="bottom", fill="x", padx=18, pady=14)
        cols = tk.Frame(self._scrolling(page), bg=PANEL)  # scrolls when the window is small
        cols.pack(fill="both", expand=True, padx=18, pady=14)
        left = tk.Frame(cols, bg=PANEL)
        left.pack(side="left", fill="both", expand=True, padx=(0, 24))
        right = tk.Frame(cols, bg=PANEL)
        right.pack(side="left", fill="both", expand=True)
        s = self.settings

        def label(parent, text, muted=False):
            return tk.Label(parent, text=text, bg=PANEL, fg=MUTED if muted else TEXT,
                            font=self.f.small if muted else self.f.body, anchor="w",
                            justify="left", wraplength=520)

        def field(parent, text, var, show=None, width=44):
            row = tk.Frame(parent, bg=PANEL)
            row.pack(fill="x", pady=3)
            tk.Label(row, text=text, bg=PANEL, fg=MUTED, font=self.f.body, width=16,
                     anchor="w").pack(side="left")
            e = ttk.Entry(row, textvariable=var, width=width, show=show or "")
            e.pack(side="left")
            return row

        # ---- left column
        ui.Section(left, "Blizzard API", self.f).pack(fill="x", pady=(0, 6))
        link = tk.Label(left, text="Create a free client at develop.battle.net  ↗", bg=PANEL,
                        fg="#5aa9ff", font=self.f.body, cursor="hand2", anchor="w")
        link.pack(fill="x")
        link.bind("<Button-1>", lambda e: webbrowser.open("https://develop.battle.net/access/clients"))
        self.v_id = tk.StringVar(value=s["client_id"])
        self.v_secret = tk.StringVar(value=s["client_secret"])
        field(left, "Client ID", self.v_id)
        field(left, "Client secret", self.v_secret, show="•")

        ui.Section(left, "Auction house", self.f, "US").pack(fill="x", pady=(14, 6))
        row = tk.Frame(left, bg=PANEL)
        row.pack(fill="x", pady=3)
        tk.Label(row, text="House", bg=PANEL, fg=MUTED, font=self.f.body, width=16,
                 anchor="w").pack(side="left")
        self.v_house = ttk.Combobox(row, width=40, state="readonly")
        self.v_house.pack(side="left")
        if s.get("house_name"):
            self.v_house.set(s["house_name"])
        ui.Button(row, "Load houses", self.load_houses, self.f).pack(side="left", padx=8)
        label(left, "Blizzard doesn't say which ruleset a house belongs to. To find your Horde "
                    "PvP house, enter an item and the lowest price you see for it in game.",
              muted=True).pack(fill="x", pady=(6, 4))
        mrow = tk.Frame(left, bg=PANEL)
        mrow.pack(fill="x", pady=3)
        self.v_mitem = tk.StringVar(value="Thorium Bar")
        self.v_mprice = tk.StringVar()
        ttk.Entry(mrow, textvariable=self.v_mitem, width=20).pack(side="left")
        ttk.Entry(mrow, textvariable=self.v_mprice, width=12).pack(side="left", padx=6)
        tk.Label(mrow, text="e.g. 1g 20s", bg=PANEL, fg=DIM, font=self.f.small).pack(side="left")
        ui.Button(mrow, "Find my house", self.find_house, self.f).pack(side="left", padx=8)

        ui.Section(left, "Your character", self.f).pack(fill="x", pady=(14, 6))
        crow = tk.Frame(left, bg=PANEL)
        crow.pack(fill="x", pady=3)
        tk.Label(crow, text="Add character", bg=PANEL, fg=MUTED, font=self.f.body, width=16,
                 anchor="w").pack(side="left")
        self.v_char = tk.StringVar()
        ent = ttk.Entry(crow, textvariable=self.v_char, width=22)
        ent.pack(side="left")
        ent.bind("<Return>", lambda e: self._add_character())
        ui.Button(crow, "Add", self._add_character, self.f).pack(side="left", padx=(6, 0))
        ui.Button(crow, "Sync from Blizzard", self.sync_character, self.f, accent=True).pack(
            side="left", padx=8)
        self.char_list = tk.Frame(left, bg=PANEL)
        self.char_list.pack(fill="x", pady=(4, 0))
        self._fill_characters()
        self.sync_lbl = label(left, "", muted=True)
        self.sync_lbl.pack(fill="x", pady=(2, 6))
        self._sync_text()
        self.v_skills = {}
        tk.Label(left, text="Skills (blank = you don't have it)", bg=PANEL, fg=MUTED,
                 font=self.f.body, anchor="w").pack(fill="x", pady=(4, 2))
        grid = tk.Frame(left, bg=PANEL)
        grid.pack(fill="x")
        for i, prof in enumerate(store.PROFESSIONS):
            r, c = divmod(i, 2)
            tk.Label(grid, text=prof, bg=PANEL, fg=MUTED, font=self.f.body, width=13,
                     anchor="w").grid(row=r, column=c * 2, sticky="w", pady=2,
                                      padx=(0 if c == 0 else 14, 4))
            v = tk.StringVar(value="" if s["skills"].get(prof) is None else str(s["skills"][prof]))
            ttk.Spinbox(grid, from_=0, to=300, textvariable=v, width=6).grid(
                row=r, column=c * 2 + 1, sticky="w", pady=2)
            self.v_skills[prof] = v
        r = tk.Frame(left, bg=PANEL)
        r.pack(fill="x", pady=(8, 3))
        tk.Label(r, text="Price items at", bg=PANEL, fg=MUTED, font=self.f.body, width=16,
                 anchor="w").pack(side="left")
        self.v_field = tk.StringVar(value=s.get("price_field", "smart"))
        # owner's ask (1.31.0): smart = cheapest where it makes sense (see engine.sell_price/buy_price)
        ttk.Radiobutton(r, text="Smart (default): cheapest listing, skipping stray cheap ones; "
                                "reagents at what buying a session's worth costs", value="smart",
                        variable=self.v_field).pack(side="left")
        r = tk.Frame(left, bg=PANEL)
        r.pack(fill="x")
        tk.Label(r, text="", bg=PANEL, width=16).pack(side="left")
        ttk.Radiobutton(r, text="Lowest listing now", value="min",
                        variable=self.v_field).pack(side="left")
        r = tk.Frame(left, bg=PANEL)
        r.pack(fill="x")
        tk.Label(r, text="", bg=PANEL, width=16).pack(side="left")
        ttk.Radiobutton(r, text="Recent: 1-day 50% · 3-day 30% · 7-day 20%", value="recent",
                        variable=self.v_field).pack(side="left")
        ttk.Radiobutton(r, text="Market value now (cheapest 15%)", value="market",
                        variable=self.v_field).pack(side="left", padx=10)
        r = tk.Frame(left, bg=PANEL)
        r.pack(fill="x")
        tk.Label(r, text="", bg=PANEL, width=16).pack(side="left")
        ttk.Radiobutton(r, text="Average sold price", value="sold",
                        variable=self.v_field).pack(side="left")
        ttk.Radiobutton(r, text="7-day average market", value="avg7",
                        variable=self.v_field).pack(side="left", padx=10)
        r = tk.Frame(left, bg=PANEL)
        r.pack(fill="x", pady=(8, 0))
        tk.Label(r, text="Listing length", bg=PANEL, fg=MUTED, font=self.f.body, width=16,
                 anchor="w").pack(side="left")
        self.v_hours = tk.StringVar(value=str(s.get("listing_hours", 24)))
        for h in (2, 8, 24):
            ttk.Radiobutton(r, text=f"{h} h", value=str(h), variable=self.v_hours).pack(
                side="left", padx=(0, 10))
        tk.Label(left, text="Sets the deposit: 5%, 20% or 60% of the vendor price on your "
                            "faction's house (5× on Blackwater). It's refunded on a sale, so "
                            "profit subtracts only the deposits expected to be lost, from each "
                            "item's TSM sale rate.",
                 bg=PANEL, fg=DIM, font=self.f.small, anchor="w", justify="left",
                 wraplength=520).pack(fill="x", padx=(0, 0), pady=(2, 0))
        self.v_share = tk.StringVar(value=f"{float(s.get('sales_share', 0.5)) * 100:g}")
        self.v_days = tk.StringVar(value=f"{float(s.get('sell_hours', 8)):g}")
        for text, var, hint in (("Your share of sales %", self.v_share,
                                 "of an item's daily sales you expect to win"),
                                ("Trade window (h)", self.v_days,
                                 "how long you'll wait for a session's crafts to sell")):
            r = tk.Frame(left, bg=PANEL)
            r.pack(fill="x", pady=(6, 0))
            tk.Label(r, text=text, bg=PANEL, fg=MUTED, font=self.f.body, width=16,
                     anchor="w").pack(side="left")
            ttk.Entry(r, textvariable=var, width=8).pack(side="left")
            tk.Label(r, text=hint, bg=PANEL, fg=DIM, font=self.f.small).pack(side="left", padx=8)
        r = tk.Frame(left, bg=PANEL)
        r.pack(fill="x", pady=3)
        tk.Label(r, text="Auto-refresh (min)", bg=PANEL, fg=MUTED, font=self.f.body, width=16,
                 anchor="w").pack(side="left")
        self.v_auto = tk.StringVar(value=str(s.get("auto_refresh_minutes", 0)))
        ttk.Spinbox(r, from_=0, to=240, increment=15, textvariable=self.v_auto, width=8).pack(side="left")
        tk.Label(r, text="0 = off", bg=PANEL, fg=DIM, font=self.f.small).pack(side="left", padx=8)



        # ---- right column
        ui.Section(right, "Vendor-bought reagents", self.f).pack(fill="x", pady=(0, 6))
        label(right, "One item ID per line, name optional. These use Blizzard's vendor price "
                     "when it's cheaper than the AH.", muted=True).pack(fill="x", pady=(0, 6))
        self.v_vendor = tk.Text(right, width=40, height=3, bg=PANEL_2, fg=TEXT, insertbackground=TEXT,
                                relief="flat", highlightthickness=1, highlightbackground=BORDER,
                                font=self.f.body, padx=8, pady=6)
        self.v_vendor.insert("1.0", "\n".join(f"{k} {v}" for k, v in s.get("vendor_items", {}).items()))
        self.v_vendor.pack(fill="x")

        ui.Section(right, "Sales tracking", self.f).pack(fill="x", pady=(14, 6))
        label(right, "Your own sales estimates come from comparing hourly scans; background "
                     "collection keeps scanning every 20 minutes while the app is closed. Until "
                     "you have a day of scans, TSM's sales figures from Umbral Market fill in.",
              muted=True).pack(fill="x", pady=(0, 6))
        brow = tk.Frame(right, bg=PANEL)
        brow.pack(fill="x")
        self.bg_btn = ui.Button(brow, "", self.toggle_collector, self.f)
        self.bg_btn.pack(side="left")
        self.bg_lbl = tk.Label(brow, text="", bg=PANEL, fg=MUTED, font=self.f.body)
        self.bg_lbl.pack(side="left", padx=10)
        self._collector_text()
        self.v_umbral = tk.BooleanVar(value=s.get("use_umbral", True))
        urow = tk.Frame(right, bg=PANEL)
        urow.pack(fill="x", pady=(8, 0))
        ui.Chip(urow, "Use Umbral Market data", ui.CHIP["profit"], self.v_umbral, self.f,
                lambda: self.save_settings(quiet=True)).pack(side="left")
        ulink = tk.Label(urow, text="7-day history + TSM sales, free · umbralmarket.com ↗",
                         bg=PANEL, fg=MUTED, font=self.f.small, cursor="hand2")
        ulink.pack(side="left", padx=10)
        ulink.bind("<Button-1>", lambda e: webbrowser.open(umbral_mod.HOME))
        self.v_everlook = tk.BooleanVar(value=s.get("use_everlook", True))
        erow = tk.Frame(right, bg=PANEL)
        erow.pack(fill="x", pady=(8, 0))
        ui.Chip(erow, "Use EverlookDB data", ui.CHIP["profit"], self.v_everlook, self.f,
                lambda: self.save_settings(quiet=True)).pack(side="left")
        elink = tk.Label(erow, text="hourly prices while your PC was off, and which dropped gear sells · everlookdb.com ↗",
                         bg=PANEL, fg=MUTED, font=self.f.small, cursor="hand2")
        elink.pack(side="left", padx=10)
        elink.bind("<Button-1>", lambda e: webbrowser.open(everlook.HOME))
        self.v_hourly = tk.BooleanVar(value=s.get("use_hourly", True))
        hrow = tk.Frame(right, bg=PANEL)
        hrow.pack(fill="x", pady=(8, 0))
        ui.Chip(hrow, "Fill missed hours", ui.CHIP["profit"], self.v_hourly, self.f,
                lambda: self.save_settings(quiet=True)).pack(side="left")
        hlink = tk.Label(hrow, text="hourly sales while your PC was off · auctionhouse.tk.gg ↗",
                         bg=PANEL, fg=MUTED, font=self.f.small, cursor="hand2")
        hlink.pack(side="left", padx=10)
        hlink.bind("<Button-1>", lambda e: webbrowser.open(tkgg.HOME))

        ui.Section(right, "In-game addon", self.f, "ForgeLedger").pack(fill="x", pady=(14, 6))
        label(right, "Reads the whole auction house each time you visit it (or reads wowfah "
                     "Ledger's scan) and hands the prices to the app. The game saves them when "
                     "you log out or press the addon's Send button (a quick /reload); the app "
                     "then collects them by itself and deletes them from the game folder. "
                     "Turn it on once in the game's AddOns list.",
              muted=True).pack(fill="x", pady=(0, 6))
        self.addon_lbl = tk.Label(right, text="", bg=PANEL, fg=MUTED, font=self.f.body,
                                  justify="left", anchor="w", wraplength=380)
        self.addon_lbl.pack(fill="x", pady=(0, 6))
        arow = tk.Frame(right, bg=PANEL)
        arow.pack(fill="x")
        ui.Button(arow, "Collect now", lambda: self._collect_addon(manual=True), self.f).pack(
            side="left")
        ui.Button(arow, "Reinstall addon", self._addon_start, self.f).pack(side="left", padx=8)
        self._addon_text()

        ui.Section(right, "Updates", self.f, f"installed {updater.current_version()}").pack(
            fill="x", pady=(14, 6))
        label(right, "Updates never touch your settings, recipes or price history.",
              muted=True).pack(fill="x", pady=(0, 6))
        ui.Button(right, "Install update from file…", self.install_update_file, self.f).pack(
            anchor="w", pady=(0, 10))
        self.v_repo = tk.StringVar(value=s.get("update_repo", ""))
        self.v_token = tk.StringVar(value=s.get("update_token", ""))
        field(right, "GitHub repo", self.v_repo, width=34)
        field(right, "Token (private)", self.v_token, show="•", width=34)
        label(right, f"The app checks this repo at start-up and every {UPDATE_CHECK_MINUTES} "
                     "minutes while it's open, and shows an Update button in the header "
                     "when there's a newer version.",
              muted=True).pack(fill="x", pady=(4, 6))
        ui.Button(right, "Check GitHub now", lambda: self.check_github(False), self.f).pack(anchor="w")
        ui.Section(right, "Shortcut", self.f).pack(fill="x", pady=(14, 6))
        label(right, "Start menu + desktop shortcut with the app icon. Right-click it → "
                     "\"Pin to taskbar\".", muted=True).pack(fill="x", pady=(0, 6))
        sc = ui.Button(right, "Create shortcuts", self.make_shortcuts, self.f)
        sc.pack(anchor="w")
        if os.name != "nt":
            sc.configure(text="Create shortcuts (Windows only)", fg=DIM)
            sc.command = None

        ui.Button(foot, "Save settings", self.save_settings, self.f, accent=True).pack(side="left")
        self.settings_msg = tk.Label(foot, text="", bg=PANEL, fg=GOOD, font=self.f.body)
        self.settings_msg.pack(side="left", padx=12)
        return page

    def save_settings(self, quiet=False):
        s = self.settings
        s["client_id"] = self.v_id.get().strip()
        s["client_secret"] = self.v_secret.get().strip()
        for prof, v in self.v_skills.items():
            t = v.get().strip()
            s["skills"][prof] = int(t) if t.isdigit() else None
        s["price_field"] = self.v_field.get()
        s["listing_hours"] = int(self.v_hours.get()) if self.v_hours.get().isdigit() else 24

        def num(var, default, lo, hi):
            try:
                return min(hi, max(lo, float(var.get().replace(",", "."))))
            except ValueError:
                return default
        s["sales_share"] = num(self.v_share, 50.0, 1, 100) / 100
        s["sell_hours"] = num(self.v_days, 8.0, 1, 24 * 14)
        s["auto_refresh_minutes"] = int(self.v_auto.get()) if self.v_auto.get().isdigit() else 0
        vendor = {}
        for line in self.v_vendor.get("1.0", "end").splitlines():
            m = re.match(r"\s*(\d+)\s*(.*)", line)
            if m:
                vendor[m.group(1)] = m.group(2).strip()
        s["vendor_items"] = vendor
        s["update_repo"] = self.v_repo.get().strip()
        if self.v_char.get().strip():  # a typed name not yet added counts as added
            self._add_character()
        s["characters"] = store.characters(s)
        s["character"] = ", ".join(s["characters"])
        s["use_umbral"] = bool(self.v_umbral.get())
        s["use_everlook"] = bool(self.v_everlook.get())
        s["use_hourly"] = bool(self.v_hourly.get())
        s["update_token"] = self.v_token.get().strip()
        name = self.v_house.get()
        h = next((h for h in self.houses if self._house_label(h) == name), None)
        if h:
            s["house_id"], s["house_name"], s["faction"] = h["id"], name, h["faction"]
        store.save_settings(s)
        self.refresh_all()
        if not quiet:
            self.after(300, self._umbral_if_due)
            self.settings_msg.configure(text="Saved")
            self.after(2500, lambda: self.settings_msg.configure(text=""))

    @staticmethod
    def _house_label(h):
        return f"{h['name']} (#{h['id']}, {h['faction']} group {h['group']})"

    def report_callback_exception(self, exc, val, tb):
        """A bug in a button or redraw: log it and say so (pythonw has no console)."""
        store.log_error("UI", "".join(traceback.format_exception(exc, val, tb)))
        messagebox.showerror(APP, f"Something went wrong: {val}\n\n(Details saved to errors.log "
                                  "in the data folder.)")

    # ================================================================== background work
    def run(self, label, fn, done=None, quiet=False):
        """Run fn in the background. Errors go to errors.log; a job you started shows them in a
        dialog, an automatic one (quiet) only in the header, so it never interrupts you."""
        if self.busy:
            return
        self.busy = True
        self.progress.configure(text=label)

        def work():
            try:
                result = fn(lambda m: self.msgs.put(("progress", m)))
                self.msgs.put(("done", (done, result)))
            except Exception as e:  # show the message, keep the app alive
                store.log_error(label, traceback.format_exc())
                self.msgs.put(("error", (str(e) or type(e).__name__, quiet,
                                         isinstance(e, store.Busy))))
        threading.Thread(target=work, daemon=True).start()

    def destroy(self):
        # background jobs may still post messages; _poll drops them once the window is gone
        self._closing = True
        super().destroy()

    def _poll(self):
        if getattr(self, "_closing", False):
            return
        try:
            while not getattr(self, "_closing", False):  # a message may close the window (update restart)
                kind, payload = self.msgs.get_nowait()
                if kind == "call":  # work from a background thread that must run on the UI thread
                    payload()
                    continue
                if kind == "progress":
                    self.progress.configure(text=payload, fg=GOLD_SOFT)
                    continue
                self.busy = False
                self.progress.configure(text="")
                if kind == "error":
                    text, quiet, busy = payload
                    if busy:  # the background collector is scanning; its prices load shortly
                        self.progress.configure(text="The background collector is updating "
                                                     "prices; they'll appear in a moment.")
                        self.after(20_000, lambda: self.progress.configure(text=""))
                    elif quiet:
                        self.progress.configure(text=f"Automatic update failed: {text[:90]} "
                                                     "(will retry; details in errors.log)",
                                                fg=BAD)
                        self.after(60_000, lambda: self.progress.configure(text="", fg=GOLD_SOFT))
                    else:
                        messagebox.showerror(APP, text + "\n\n(Details saved to errors.log in "
                                             "the data folder.)")
                else:
                    done, result = payload
                    if done:
                        done(result)
        except queue.Empty:
            pass
        if not getattr(self, "_closing", False):
            self.after(150, self._poll)

    def _auto_refresh(self):
        if not self.busy:
            disk = store.load_prices()
            if (disk.get("updated") or 0) > (self.prices.get("updated") or 0):
                self.prices = disk  # the background collector found newer prices
                self.umbral = store.load_umbral()
                self.refresh_all()
        self._export_addon_data()
        mins = self.settings.get("auto_refresh_minutes") or 0
        upd = self.prices.get("updated") or 0
        if mins and not self.busy and self.settings.get("house_id") and time.time() - upd >= mins * 60:
            self.update_prices(auto=True)
        else:
            self._umbral_if_due()
        self._header_text()
        self.after(60_000, self._auto_refresh)

    def _umbral_if_due(self):
        """Load Umbral Market data as soon as it's switched on, missing or an hour old, rather
        than only at the end of the next price update."""
        if self.busy or not self.recipes.get("recipes") or not store.umbral_due(self.settings):
            return

        def fn(progress):
            try:
                return store.refresh_umbral(self.settings, progress)
            except Exception:  # recorded in umbral.json; the detail panel shows why
                return None

        def done(_):
            self.umbral = store.load_umbral()
            self.refresh_all()
        self.run("Loading Umbral Market data…", fn, done)

    def _new_professions_if_due(self):
        """After an update adds professions, read their recipes once by itself (the recipe list
        was built for fewer). Otherwise go on to craft times and vendor reagents."""
        have = {r["profession"] for r in self.recipes.get("recipes", [])}
        missing = sorted(set(store.PROFESSIONS) - have)
        if not have or not missing or self.settings.get("professions_added") == sorted(
                store.PROFESSIONS) or not self.settings.get("client_id"):
            self._casts_if_due()
            return
        if self.busy:
            self.after(30_000, self._new_professions_if_due)
            return
        self.settings["professions_added"] = sorted(store.PROFESSIONS)
        store.save_settings(self.settings)
        self.update_recipes(label=f"Adding {', '.join(missing)}: reading their recipes once "
                                  f"(about 20 minutes)…", quiet=True)

    def _casts_if_due(self):
        """Read craft times and which reagents vendors sell, where the recipe list doesn't have
        them yet (Zephras; cached in recipes.json)."""
        if self.busy:
            self.after(30_000, self._casts_if_due)
            return
        if not store.casts_missing(self.recipes) and not store.vendor_due(self.recipes) \
                and not store.leveling_due() and not store.ores_due():
            return

        def fn(progress):
            jobs = [store.update_cast_times]
            if store.leveling_due():  # skill-up levels for the Leveling tab, weekly
                jobs.append(lambda pr: store.update_leveling(self.settings, pr))
            if store.ores_due():  # where ore comes up, for the addon's routes, weekly
                jobs.append(store.update_ores)
            jobs.append(store.update_vendor_flags)
            for job in jobs:
                try:
                    job(progress)
                except Exception:  # a bonus; try again at next start
                    store.log_error("background data", traceback.format_exc())
            return store.load_recipes()

        def done(db):
            self.recipes = db
            self.leveling_data = store.load_leveling()
            self.ores = store.load_ores()
            if not (self.ores.get("lists", {}).get("Everloot") or {"full": True})["full"]:
                self.after(3_720_000, self._casts_if_due)       # their hourly limit: the next pages (fl/orespots.py)
            self.wt = whatstraining.load(self.settings)
            self.refresh_all()
        self.run("Reading craft times, skill-up levels and vendor reagents…", fn, done,
                 quiet=True)

    def _umbral_status(self) -> tuple[str, str]:
        """Why an item has no TSM sales line, in words."""
        if not self.settings.get("use_umbral", True):
            return ("No sales data yet: turn on Umbral Market data or background "
                    "collection in Settings.", GOLD_SOFT)
        u, house = self.umbral, self.settings.get("house_id")
        if u.get("error") and u.get("error_house") == house and \
                (u.get("error_ts") or 0) >= (u.get("ts") or 0):
            return (f"Umbral Market data couldn't load: {u['error']} (retrying)", BAD)
        if u.get("house") != house:
            return ("Umbral Market data is loading…", GOLD_SOFT)
        return ("Umbral Market has no TSM sales data for this item.", DIM)

    def _fill_characters(self):
        """The saved characters, each with a remove button. Sync reads all of them."""
        for w in self.char_list.winfo_children():
            w.destroy()
        chars = store.characters(self.settings)
        if not chars:
            tk.Label(self.char_list, text="No characters saved yet.", bg=PANEL, fg=DIM,
                     font=self.f.small, anchor="w").pack(fill="x")
            return
        for name in chars:
            row = tk.Frame(self.char_list, bg=PANEL_2, highlightthickness=1,
                           highlightbackground=BORDER)
            row.pack(fill="x", pady=2)
            tk.Label(row, text=name, bg=PANEL_2, fg=TEXT, font=self.f.body, anchor="w").pack(
                side="left", padx=10, pady=4)
            rm = tk.Label(row, text="✕  Remove", bg=PANEL_2, fg=MUTED, font=self.f.small,
                          cursor="hand2")
            rm.pack(side="right", padx=10)
            rm.bind("<Button-1>", lambda e, n=name: self._remove_character(n))

    def _set_characters(self, chars):
        self.settings["characters"] = chars
        self.settings["character"] = ", ".join(chars)  # older versions read this
        store.save_settings(self.settings)
        self._fill_characters()

    def _add_character(self):
        """Save the typed name (or several, comma-separated) to the character list."""
        chars = store.characters(self.settings)
        for name in re.split(r"[,;]", self.v_char.get()):
            name = " ".join(name.split())
            if name and name.lower() not in {c.lower() for c in chars}:
                chars.append(name)
        self.v_char.set("")
        self._set_characters(chars)

    def _remove_character(self, name):
        self._set_characters([c for c in store.characters(self.settings) if c != name])

    def _sync_text(self):
        when = self.settings.get("character_synced")
        txt = ("Name and surname as shown in game, e.g. Hamilcar Valka. Add your main and each "
               "alt once; Sync reads all of them: every profession's skill (the highest across "
               "your characters) and every recipe any of them knows. It also runs on each "
               "price update.")
        if when:
            txt = f"Last synced {ago(when)}. " + txt
        self.sync_lbl.configure(text=txt)

    def sync_character(self, quiet=False, then=None):
        self.save_settings(quiet=True)
        if not store.characters(self.settings):
            if not quiet:
                messagebox.showinfo(APP, "Add a character (name and surname) first.")
            return

        def done(summary):
            for prof, v in self.v_skills.items():
                sk = self.settings["skills"].get(prof)
                v.set("" if sk is None else str(sk))
            self._sync_text()
            self.refresh_all()
            if not quiet:
                skills = ", ".join(f"{k} {v}" for k, v in summary["skills"].items()) or "none found"
                msg = f"Skills: {skills}\nKnown recipes found: {summary['known']}"
                if not summary["skills"]:
                    msg += ("\n\nBlizzard returned no crafting profession for these characters "
                            f"(it listed: {', '.join(summary['professions']) or 'nothing'}).")
                if summary["unmatched"]:
                    msg += (f"\n\n{len(summary['unmatched'])} recipes didn't match the recipe list "
                            "(try Update recipes): " + ", ".join(summary["unmatched"][:8]))
                messagebox.showinfo(APP, msg)
            if then:
                self.after(50, then)

        def fn(progress):
            try:
                return store.sync_character(self.settings, progress)
            except Exception:
                if quiet:  # a failed background sync shouldn't block price updates
                    return {"skills": {}, "known": 0, "unmatched": [], "professions": []}
                raise
        self.run("Syncing character…", fn, done)

    def update_prices(self, synced=False, auto=False):
        self.save_settings(quiet=True)
        if not synced and store.characters(self.settings) and self.recipes.get("recipes"):
            self.sync_character(quiet=True,
                                then=lambda: self.update_prices(synced=True, auto=auto))
            return
        if not self.recipes.get("recipes"):
            if messagebox.askyesno(APP, "There's no recipe list yet. Download it first?"):
                self.update_recipes(then_prices=True)
            return

        def done(p):
            self.prices = p
            self.umbral = store.load_umbral()
            self.refresh_all()
        from fl import collector
        self.run("Updating prices…",
                 lambda pr: store.update_prices(self.settings, pr, past=not collector.is_enabled()), done,
                 quiet=auto)

    def update_recipes(self, then_prices=False, label="Updating recipes…", quiet=False):
        self.save_settings(quiet=True)

        def done(db):
            self.recipes = db
            self.refresh_all()
            if db.get("notes") and not quiet:
                messagebox.showinfo(APP, "Recipes updated. Notes:\n\n" + "\n".join(db["notes"][:15]))
            if then_prices:
                self.after(100, self.update_prices)
            self.after(2000, self._casts_if_due)
        self.run(label, lambda pr: store.update_recipes(self.settings, pr), done)

    def load_houses(self):
        self.save_settings(quiet=True)

        def done(res):
            _, self.houses = res
            self.v_house.configure(values=[self._house_label(h) for h in self.houses])
            if not self.v_house.get():
                horde = [h for h in self.houses if h["faction"] == "Horde"]
                if horde:
                    self.v_house.set(self._house_label(horde[0]))
            self.progress.configure(text=f"{len(self.houses)} houses found. Pick yours, then Save.")
        self.run("Loading houses…", lambda pr: store.client(self.settings).houses(), done)

    def find_house(self):
        self.save_settings(quiet=True)
        price = parse_money(self.v_mprice.get())
        item = self.v_mitem.get().strip()
        item_id = int(item) if item.isdigit() else next(
            (int(k) for k, v in self.recipes.get("items", {}).items()
             if (v.get("name") or "").lower() == item.lower()), None)
        if price is None or item_id is None:
            messagebox.showwarning(APP, "Enter an item (name from the recipe list, or its ID) and a "
                                        "price like 1g 20s. Update recipes first if names aren't found.")
            return

        def done(ranked):
            best = ranked[0]
            if best["lowest"] is None:
                messagebox.showinfo(APP, "No house lists that item right now.")
                return
            self.houses = self.houses or [{k: h[k] for k in ("id", "name", "faction", "group")}
                                          for h in ranked]
            self.v_house.configure(values=[self._house_label(h) for h in self.houses])
            self.v_house.set(self._house_label(best))
            others = "\n".join(f"  {self._house_label(h)}: {engine.gold(h['lowest'])}"
                               for h in ranked[1:5] if h["lowest"])
            messagebox.showinfo(APP, f"Closest match: {self._house_label(best)}, lowest "
                                     f"{engine.gold(best['lowest'])}.\n\nNext closest:\n{others}\n\n"
                                     "Click Save settings to use it.")
        self.run("Checking every house…",
                 lambda pr: store.match_house(store.client(self.settings), item_id, price, pr), done)

    # ================================================================== updates
    def install_update_file(self):
        path = filedialog.askopenfilename(title="Choose the new ForgeLedger.zip",
                                          filetypes=[("ForgeLedger zip", "*.zip")])
        if not path:
            return
        try:
            data = Path(path).read_bytes()
            new = updater.zip_version(data)
            cur = updater.current_version()
            if not updater.is_newer(new, cur) and not messagebox.askyesno(
                    APP, f"That zip is version {new} and you have {cur}. Install it anyway?"):
                return
            updater.install_zip(data)
        except Exception as e:
            messagebox.showerror(APP, f"Update failed, nothing was changed:\n{e}")
            return
        self._restart(new)

    def check_github(self, quiet=True):
        repo = self.settings.get("update_repo") or (self.v_repo.get().strip() if not quiet else "")
        if not repo:
            if not quiet:
                messagebox.showinfo(APP, "Enter your GitHub repo (owner/name) first.")
            return
        token = self.settings.get("update_token", "")

        def work():
            try:
                v = updater.github_latest(repo, token)
                self.msgs.put(("call", lambda: self._github_result(v, quiet)))
            except Exception as e:
                if not quiet:
                    msg = str(e)

                    def show():
                        self.btn_check.configure(text="⇅  Check for updates")
                        self.progress.configure(text="")
                        messagebox.showerror(APP, f"Couldn't reach GitHub: {msg}")
                    self.msgs.put(("call", show))
        threading.Thread(target=work, daemon=True).start()

    def _periodic_update_check(self):
        """Check GitHub at start-up and then every few minutes while the app is open."""
        if not self.busy:
            self.check_github(True)
        self.after(UPDATE_CHECK_MINUTES * 60_000, self._periodic_update_check)

    def manual_update_check(self):
        if not self.settings.get("update_repo"):
            messagebox.showinfo(APP, "Set your GitHub repo in Settings → Updates first.")
            return
        self.btn_check.configure(text="⇅  Checking…")
        self.progress.configure(text="Checking GitHub for updates…")
        self.check_github(False)

    def _github_result(self, version, quiet):
        if not quiet:
            self.btn_check.configure(text="⇅  Check for updates")
            self.progress.configure(text="")
        if updater.is_newer(version):
            first = self.remote_version != version
            self.remote_version = version
            self.update_btn.configure(text=f"⬆  Update to {version}")
            if not self.update_btn.winfo_ismapped():
                self.update_btn.pack(side="left", padx=4, before=self.house_chip)
            if first and not self.busy:
                self.progress.configure(text=f"ForgeLedger {version} is available")
            if not quiet and messagebox.askyesno(
                    APP, f"ForgeLedger {version} is available (you have "
                         f"{updater.current_version()}). Install it now? The app will restart."):
                self.install_github_update()
        elif not quiet:
            messagebox.showinfo(APP, f"You're up to date ({updater.current_version()}).")

    def install_github_update(self):
        repo, token = self.settings.get("update_repo"), self.settings.get("update_token", "")

        def fn(progress):
            progress("Downloading update…")
            data = updater.github_download(repo, token)
            progress("Installing…")
            updater.install_zip(data)
            return updater.zip_version(data)
        self.run("Updating ForgeLedger…", fn, self._restart)

    def _restart(self, version):
        messagebox.showinfo(APP, f"Updated to {version}. ForgeLedger will restart now.")
        updater.restart()
        self.destroy()

    # ================================================================== refresh
    def refresh_all(self):
        self._header_text()
        self.compute()
        self.fill_crafts()
        self.fill_plan()
        self.fill_leveling()
        self.fill_gathering()
        self.fill_market()
        self.fill_grind()
        if getattr(self, "current", None) == "arbitrage":
            self.fill_arbitrage()
        self.fill_recipes()
        if getattr(self, "current", None) == "leveling":
            self._level_detail(None)
        elif getattr(self, "current", None) == "gathering":
            self._gather_detail(None)
        elif getattr(self, "current", None) == "ledger":
            self.fill_ledger()
        elif getattr(self, "current", None) == "market":
            self._market_detail(self.mt.sel)
        elif not self.selected:
            self.show_detail(None)


if __name__ == "__main__":
    if "--collect" in sys.argv:
        from fl import collector
        sys.exit(collector.run_once())
    App().mainloop()
