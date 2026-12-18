# ForgeLedger: notes for Claude

A personal Windows desktop app (Python + tkinter, standard library only) that finds profitable
**Blacksmithing and Mining** crafts on the **WoW Forever** auction house. Built for one player:
a Horde character on the **US PvP** ruleset (auction house **#113**). It's a free alternative to
TSM and Gold Capped. It began in a claude.ai chat in December 2026, and this file carries over
that context.

## Owner's preferences (follow these)
- WoW Forever data only, never Classic or other editions. US PvP Horde prices only.
- Back claims with live AH prices and measured data, not guesses or memory.
- Desktop app only. No in-game addon for now; they may want a companion addon later.
- Only the **required skill** of a recipe matters. Don't show the orange/yellow/green/grey
  skill-up colors.
- A plan's AH price counts as a one-time **start-up cost**, shown separately from profit per
  craft together with the number of crafts needed to pay it off.
- UI style: dark panels with gold accents, matching a BiS gear addon they use. That means filter
  chips with colored squares, section headers with a gold left bar, item names colored by
  quality, stat tiles, a detail panel on the left and icon navigation on the right.
- Updates arrive in place from GitHub. Never make them reinstall.

## Layout
- `forgeledger.py`: the tkinter app (Crafts / Recipes / Settings pages, header, detail panel).
  `--collect` runs a headless price scan for the scheduled task.
- `fl/blizzard.py`: Blizzard Game Data API. Forever has **no realms**. Auction houses hang off
  rulesets: `/data/wow/ruleset/{id}/auctions/` (the trailing slash matters), then
  `/auctions/{house}` and `/auctions/{house}/commodities`, in namespace `dynamic-forever-us`.
  Game data lives in `static-forever-us`, characters in `profile-forever-us`, and characters are
  addressed as `name-surname`. Client-credentials OAuth.
- `fl/seemeta.py`: parses seemeta.com's Forever profession pages for required skill, source and
  plan item ID. It parses by HTML structure, not class names. Blizzard's API has no skill levels.
- `fl/umbral.py`: Umbral Market's free API (umbralmarket.com/forever/developers). It provides
  7-day/90-day price history and TSM sales data (`sold_per_day`, `sale_rate`, `avg_sale`).
  **Their terms:** show a visible "Data by Umbral Market" link wherever this data appears, fetch
  whole houses (`/items`, `/history`) at most about hourly, and send a User-Agent naming the tool.
  In Umbral's `/houses`, set A = PvP and US Horde = house 113.
- `fl/engine.py`: market value = average of the cheapest 15% of units. Profit is calculated
  after the 5% cut (15% on Blackwater) and minus the listing deposits expected to be lost per
  sale: deposit × (1 − p) / p, p = the item's TSM sale rate. The default price basis "recent"
  blends the 1/3/7-day market averages 50/30/20 (own scans when they cover the window, else
  Umbral's daily history); the owner wants recent days weighted most. Make-vs-buy is
  recursive, so a reagent's cost is the lowest of AH price, vendor price or crafting it yourself.
  Sales are detected by diffing hourly snapshots: a listing that vanished counts as sold only
  if it couldn't have expired (judged by time-left bucket) and nothing cheaper is still listed.
- `fl/zephras.py`: craft (cast) times from zephras.com, which reads the Forever game files
  (Blizzard's API and SeeMeta have none). Two profession pages give trainer recipes; plan
  recipes need one item page each ("Created by" table). Cached per recipe in recipes.json
  (`cast`, `cast_checked`); robots.txt allows it. Credit "Craft times: Zephras" on the Plan page.
  The detail panel's "Where to get it" reads the plan item's page too (vendors, quests, drops;
  player-recorded, so new Forever plans often show nothing yet), cached in sources.json for 3 days
  and fetched in the background when a craft is clicked.
- Time planning (`engine.TimePlanner`, `plan_window`): per craft, every buy-or-craft choice for
  its reagents (e.g. smelt your own bars) as Pareto options of (cost, seconds); seconds = cast
  times only (the owner asked to leave posting time out). Each window (15/30/45/60 min) is filled
  greedily along each recipe's upper hull of (seconds, profit), capped by demand: sold/day ×
  your share × trade window hours (Settings, default 8 h). When demand caps a craft, the slower but cheaper option
  (smelting) wins; the owner asked for exactly that. The Plan page is a session plan (owner's ask): per craft, make only
  what sells in the trade window (cap), its most profitable option with time unlimited, giving
  expected profit, crafting minutes and reagents. The Crafts "Gold/hr" column is the capped 1-hour
  profit (owner: an uncapped rate on items nobody buys is meaningless). Liquidity: Profit/day = profit × sold/day ×
  share; "Sells in" = 24 h / sold per day; "Quick sale" = ≤6 h and ≥60% of listings sell.
- `fl/store.py`: settings and data files in `%APPDATA%\ForgeLedger` (`settings.json`,
  `recipes.json`, `prices.json`, `snapshot.json`, `umbral.json`, `collector.log`). There's a
  lock file so the app and the collector never update at the same time.
- `fl/collector.py`: Windows scheduled task "ForgeLedger price collector", every 20 minutes.
- `fl/updater.py`: in-place updates from a zip or from this GitHub repo's `VERSION` file. The app
  checks at start-up and every 10 minutes, and there's a "Check for updates" header button.
- `fl/shortcut.py` + `assets/`: Start menu and desktop shortcuts with the anvil icon, for pinning
  to the taskbar.
- `fl/ui.py`: palette, fonts and widgets (Button, Chip, Tile, Section, NavButton, and a
  virtualised canvas `Table`).

## Working rules
- **Releasing:** raise `VERSION` and push to `main`. Every running copy then shows "Update to
  x.y.z". Commits that don't change `VERSION` aren't offered to the app.
- Run the tests before every push: `python -m unittest discover tests`. They're offline, with fake
  Blizzard, SeeMeta and Umbral responses copied from real ones.
- Keep it to the standard library (no pip installs on the owner's PC).
- Don't scrape **wowfah.com**: its terms forbid automated collection. Linking to it is fine.
- Don't fetch from **Wowhead** either: ZAM's EULA (Section 8, corp.fanbyte.com/legal/terms) bans
  access by "spiders, robots, crawlers, data mining tools", and their staff say scraping is against
  the terms. Links that open Wowhead in the owner's browser are fine (the detail panel has one per
  plan). SeeMeta has no item pages of its own (it links to Wowhead), so Zephras is the plan-source
  data.
- Recipe data and some endpoint shapes are unofficial for Forever. Fail with a clear message,
  never with silently wrong numbers.

## Open questions / not yet verified on the real PC
- Whether Forever's character professions endpoint returns `known_recipes` or only skill levels.
- Whether the scheduled task and the pinned taskbar icon behave on Windows 11 (they were
  written blind).
- The vendor reagent list (Weak/Strong/Elemental Flux, Coal) is a guess; it can be edited in
  Settings.
- Deposits use the classic duration factors (2/8/24 h = ×1/×4/×12 of 5% of vendor price, 5× on
  Blackwater), which players measured but Blizzard hasn't published. Items with no TSM sale rate
  assume 50% of listings sell.
