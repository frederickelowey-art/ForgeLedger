# ForgeLedger: notes for Claude

A personal Windows desktop app (Python + tkinter, standard library only) that finds profitable
crafts in **every Forever crafting profession** (Alchemy, Blacksmithing, Enchanting, Engineering,
Leatherworking, Tailoring, Mining, Cooking, First Aid) on the **WoW Forever** auction house. Built
for one player with a Horde main (Blacksmithing/Mining) and alts for other professions, on the
**US PvP** ruleset (auction house **#113**). It's a free alternative to
TSM and Gold Capped. It began in a claude.ai chat in December 2026, and this file carries over
that context.

## Owner's preferences (follow these)
- WoW Forever data only, never Classic or other editions: "banned outright" (1.95.0). A source that mixes Classic in is not
  used unless it marks which rows are Forever's; a list being called "Forever" proves nothing, check it. US PvP Horde prices only.
- Back claims with live AH prices and measured data, not guesses or memory.
- Desktop app plus the companion in-game addon "ForgeLedger" (owner's ask, 1.15.0): auction
  house scans, and (1.16.0) a minimap button opening an in-game window in the app's style with
  the Leveling route. No other in-game features unless asked.
- On the Crafts/Plan/Recipes tabs only the **required skill** of a recipe matters (no skill-up
  colors there). The **Leveling** tab (owner's ask, inspired by timesaver.gg's Forever leveling
  tool) does show orange/yellow/green/gray.
- A plan's AH price counts as a one-time **start-up cost**, shown separately from profit per
  craft together with the number of crafts needed to pay it off.
- UI style: dark panels with gold accents, matching a BiS gear addon they use. That means filter
  chips with colored squares, section headers with a gold left bar, item names colored by
  quality, stat tiles, a detail panel on the left and icon navigation on the right.
- Updates arrive in place from GitHub. Never make them reinstall.

## Professions and alts
- One table, `zephras.PROFESSIONS` (name -> skill line id, the same in Blizzard's API), drives
  SeeMeta pages, Blizzard recipe lists, Zephras cast times, Settings skill fields and the profession
  chip rows (their on/off state is `show_professions` in settings). Jewelcrafting and Inscription
  pages exist on SeeMeta but are empty; gathering professions have no crafts.
- Enchanting: only item crafts (rods, wands, oils). Its ~160 enchants are cast onto gear, can't
  be sold on the AH, and are skipped by the parser (spell links, no item link).
- Characters are a saved list in Settings (`settings["characters"]`, Add/Remove; the old
  comma-separated `character` string is migrated). Sync reads every saved character: each
  profession's highest skill, and every recipe any of them knows.
- If one profession's SeeMeta page fails, update_recipes keeps that profession's previous recipes
  and adds a note, rather than failing.
- Blizzard recipe details are cached by recipe id in recipes.json (`bz_recipes`): the first full
  update of all nine professions takes ~20 min (one request per recipe), later ones are quick. After
  an app update adds professions, the app runs that update once by itself (`professions_added`).
- Caps are in crafts (`engine.craft_cap`): items that sell in the window ÷ items per craft (bronze
  smelt = 2, ammo = 200), and at most one per cooldown (Mooncloth 95 h, transmutes). Cooldowns
  come from Zephras's "N hours cooldown" next to the cast time (`cooldown`, `cd_checked`).
- Forever changed some classic recipes (e.g. Minor Healing Potion uses Mild Spices). Blizzard's
  API is the authority for reagents; don't "correct" them from memory.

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
  sale: deposit × (1 − p) / p, p = the item's TSM sale rate. The default price basis is
  "smart" (owner's ask, 1.31.0, after 1.30.0's "min": the lowest price is the price, averages
  mislead with Forever's frequent patches; "use cheapest where it makes sense"). Scans keep a ladder
  per item (`engine.aggregate`: cheapest price levels, up to 12 or half the units). Selling
  (`engine.sell_price`): the cheapest listing unless it's stray units (under 5% of units and over 15%
  below the next level). Buying (`engine.buy_price`, Pricer with n): the average of buying n units up
  the ladder; evaluate prices reagents for a session's crafts (`crafts` = craft_cap per recipe); one
  plan = the cheapest listing. No ladder (older data) = the cheapest listing. `pricing_v4` moved
  "min" settings to "smart". Items with nothing listed now but seen in the last 7 days (own history or
  Umbral) are priced at their 1/3/7-day blend (owner's ask, 1.32.0), flagged `unlisted`: Crafts shows
  "avg" in grey, the detail says "none listed: recent average", the tooltip "Price: recent average
  (none listed)" (prices_lua writes no min for them). "recent" blends the 1/3/7-day market averages 50/30/20 (own scans when
  they cover the window, else Umbral's daily history) and stays as an option and a tooltip reference. Make-vs-buy is
  recursive, so a reagent's cost is the lowest of AH price, vendor price or crafting it yourself.
  Sales are detected by diffing hourly snapshots: a listing that vanished counts as sold only
  if it couldn't have expired (judged by time-left bucket) and nothing cheaper is still listed.
  1.47.6 (owner: Runecloth Bags "sold" 334 a day from a cancel-and-repost): a vanished listing matched by a new
  listing of the same item and quantity at 80-105% of its price is a repost, when 3+ (REPOST_MIN) of the item
  match in one gap (one or two are as likely a sale plus someone's new listing). Measured on a 0.68 h gap of house
  113: 93,922 -> 87,833 units, 227 items changed (Living Essence 80 -> 1, Huge Emerald 82 -> 12, Runecloth
  Reagent Bag 77 -> 8, Thorium Ore 1,007 -> 864).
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
  The Crafts "One list" chip (`crafts_one_list`, owner's ask) sorts every chosen profession as
  one list; rows then show the profession in the Req. column and a profession-colored rank.
- `fl/leveling.py` + `engine.level_route`: the Leveling tab, cheapest route between two skills.
  Recipes and skill-up levels from Zephras profession pages (`zephras.parse_leveling`, every row
  incl. enchants and plan rows, which link the plan item instead of the spell), cached weekly in
  leveling.json by `store.update_leveling` (also fetches Blizzard item details for new reagents
  and plans). Chance per craft = 1 below yellow, (gray − skill)/(gray − yellow) after. DP over skill
  points; one-time cost per recipe (known 0, trainer fee, plan on AH or vendor buy_price; Horde).
  Transmutes and cooldown recipes are excluded (Iron to Gold has a 1 h cooldown per Zephras).
  Working Overtime (legacy talent, "4% a point"): since 1.62.0 (owner's ask) the routes follow the evidence by
  themselves: craftlog.track's "use" (settled answer, else 3:1 either way, SWITCH) decides whether the rank is passed to
  engine.skillup_chance (x1.04 a point). The app uses the rank of the character with the most skill in the profession
  (ledger chars "ot", from Ledger.lua scanProfessions; else the last recorded craft's), the addon its own
  (`ForgeLedgerData.otWorks`; routes written for ranks 0, 5 and your characters', others use the next lower). ReadOvertime
  is nil (such crafts aren't evidence) while points are staged or the tree and spell book disagree, or when it changed
  during the cast; crafts carry the character's name (10th field). 1.27.0 called it "no effect (measured)": wrong. The addon read the skill as the next cast started, ~80%
  of the time before the last craft's point arrived, so points sat one craft late, and scoring that craft by craft says
  "no effect" even for simulated crafts where it works. 1.61.0 (owner's ask: a permanent tracker, to see if it ever gets
  fixed): `fl/craftlog.py` follows the late point as a hidden state and runs two CUSUM sums (works x1.2 / none; 1000:1
  settles, 100,000:1 turns it over, so old crafts can't hide a fix; ~165 yellow / green crafts to see a change). On the
  real 235 crafts at 5/5 (151 yellow / green): 171 points, 176 expected if it works, 163 if not; 19:1 for "works", not
  settled. Leveling tab: the "Working Overtime: ..." button opens the tracker in the left panel; the header says so when
  the settled answer changes (settings overtime_state); the in-game window shows `ForgeLedgerData.otStatus`. Addon
  1.46.0 reads the skill 1 s into each cast (SETTLE) and adds the skill cap and game build: ForgeLedgerDB.crafts
  "t:spell:line:before:after:difficulty:overtime:cap:build" (7 fields before), moved to crafts.json by collect(). Crafts
  only: fishing and gathering skill-ups aren't recorded. The rank comes from ranksPurchased and the spell being known;
  /forgeledger overtime prints every field. New recorder not run in game yet.
  Clicking a recipe's name on the in-game Leveling page (owner's ask, 1.62.0) opens it in the profession window:
  ns.OpenRecipe (Queue.lua) = OpenTradeSkill(line) if needed, then C_TradeSkillUI.OpenRecipe(spell; recipes' `s` in
  Data.lua), else its name in the window's search box. Not run in game yet.
  Skill up panel (owner's ask, 1.64.0: replace EllesmereUI's with accurate numbers; end of UI.lua): a frame on
  ProfessionsFrame.CraftingPage.SchematicForm, redrawn after its Init (hooksecurefunc, as EllesmereUI's
  EUI_BlizzardSkin_ProfessionTabs.lua does), with the chance from the levels, Working Overtime while otWorks, crafts and
  cost a point; levels from Data.lua `ForgeLedgerLevels` (addon.levels_lua, 1,931 of 2,195 recipes; others keep theirs).
  EllesmereUI caches the skill and the recipe's colour (showed 100% at 125 on a 120-145 recipe) and ignores the talent; its
  panel gets alpha 0 while ours shows and its row percentages are rewritten through a SetText hook. Its files aren't
  touched. `/forgeledger skillup` toggles. Not run in game yet.
  Ore spots on the minimap (owner's ask, 1.65.0; Minimap.lua): the owner's own finds from the ForeverGather addon
  (ForeverGatherUnifiedDB.gather.nodes[map], kind "ore"; not a shipped database), copied at every login, plus every vein
  mined since (Mining cast's target name + map position), in ForgeLedgerAccount.ore[map] = "x:y:times:last:name". The
  optional ForeverGather_Data package (ForeverGatherCommunityData.zones) is read live, never copied, and only for four zones (1.95.0). Pins: world yards from
  C_Map.GetWorldPosFromMapPos (x north, y west; spots across zone borders show), scale = half the minimap's width /
  C_Minimap.GetViewRadius (as HereBeDragons), square maps by GetMinimapShape, crop from the hit rect insets. Pins are
  hollow frames in the ore's colour at every distance (owner's ask, 1.65.1): the game draws Find Minerals dots under all
  addon frames, so an icon would cover them. Characters with Mining only; `/forgeledger ore` toggles. Not run
  in game yet.
  Find Minerals range circle (owner's ask, 1.66.0; Minimap.lua): 120 short lines round the minimap's centre while the
  tracking (C_Minimap.GetTrackingInfo spellID 2580) is active. The range isn't published. Default 185 yd since 1.66.1, as
  GatherPath (raised from 100) and Farm Route Planner use on Forever; the first default, 100, was much too small in game
  (owner). `/forgeledger range here` with the mouse on a dot that just appeared measures it (ForgeLedgerAccount.oreRange),
  `range <yards>` / `range reset` set it, `range` toggles. The circle works in game; 185 not confirmed there yet.
  Ore routes (owner's ask, 1.67.0; Minimap.lua, window page "Ore routes", `/forgeledger routes`): per zone the player picks, a
  loop on the minimap (pink, arrows for the direction, an arrow by the character to the nearest part when none is on the map)
  that keeps every recorded spot within 180 yd of the line (owner's figure, 1.68.0; 148 was "far too low"): a tour of the spots (nearest next, 2-opt,
  or-opt), then the stop that saves the most is dropped while all stay in sight. The shortest of 8 starting points
  and the previous route wins (one start gave a longer loop with spots ignored). Burning Steppes: 57 spots, 9,139 yd
  to visit each, 7,123 at 148 yd. Worked out in game, spread over frames; kept in ForgeLedgerAccount.oreRoutes[map] {on, pts, len,
  spots, within} and changed only by Rebuild (never swap a route under the player). Straight lines, no terrain. The page
  previews the loop over the zone's map art. Ignoring (owner's ask, 1.68.0): a button per vein type (all zones) and a click on
  a spot in the preview, ForgeLedgerAccount.oreIgnore {types, spots["map:x:y"]}; ignored spots leave the routes and the
  minimap, the chosen zone's route is redone at once, others offer Rebuild (`sig`). 1.70.0 (owner's ask: clusters were too tight to
  click): painting on the preview, left-drag ignores, right-drag uses again, the wheel sizes the brush (opts routeBrush); the
  route is redone when the button is let go. 1.72.0 (owner's ask): "Unpathable areas" mode of the same brush: a grid 128 cells
  wide per zone, ForgeLedgerAccount.oreBlocked[map] = "row:from-to;...". Planning then measures every leg round the painted
  cells (`net`, leg(): straight if clear, else Dijkstra over the grid pulled tight), and the corners join the route's pts.
  Spots painted over or cut off count if unpainted ground within 180 yd sees them, else they're left out (route `left`).
  Without paint the planner is as before. The page's background is the game's minimap pictures (ForgeLedgerTerrain in
  Data.lua, fl/terrain.py: file numbers read from the player's own MapUtils install, GPL, never copied into the repo), the
  drawn zone map without it. 1.73.0 (owner's ask): the page's map zooms (wheel, up to 8x at the mouse; middle-drag pans;
  Shift + wheel sizes the brush), the paint grid is 256 wide ("256|" in front; 1.72.0's 128 is read doubled), and
  "Preferred route" paint (ForgeLedgerAccount.oreRoads): a yard off it counts as OFFROAD 4, and spots within 180 yd of it
  get their stop on it. A cell is unpathable or preferred, the last paint wins. rough() = grid costs for comparing orders,
  leg() = the pulled way. Run here with stubbed game calls, not in game yet. 1.74.0 (owner: Searing Gorge's loop hugged the
  edges; overlapping itself is fine, even wanted): stops needn't be at veins any more. tours also start from lookouts()
  (few places that see every spot), and tighten() moves the line's corners in between the veins while all stay in sight;
  two stops (out and back) are allowed; straight() walks every cell crossed. 13-24% shorter in 7 zones (Searing Gorge
  3,606 -> 2,790 yd). Routes carry `v` = PLANNER; older ones offer "Rebuild (shorter)". The owner's ForeverGather_Data
  package is installed now, so zones hold its spots too. Run here with stubbed game calls. 1.76.0 (owner's ask): "Hide empty zones" (opts
  routeHideEmpty) leaves zones without a spot in use out of the list, except the chosen one and those with a route on;
  "Hide" on a zone hides it by hand (ForgeLedgerAccount.oreHidden, its route off the minimap), "Show hidden" lists those.
  1.77.0 (owner's ask): "One-way" and "Travel" lines dragged on the page's map (ForgeLedgerAccount.oreLinks[map] =
  "oneway:x1:y1:x2:y2;travel:..."; right-click removes): layWays() adds them to the grid as steps from end to end, over
  unpathable ground too, at the straight ride's cost; one-way only in the drawn direction (its line is unpathable
  otherwise; a side with no way back is left out; no "Other way round" then, route `oneWay`). "Efficiency" (opts
  routeEfficient, route `eff`, `past` = spots in sight): efficient() / trim() cut stretches whose spots cost over DEAR 1.5
  times the loop's average yards a spot (at 1 it shrank to a circle round one cluster). Measured: Eastern Plaguelands
  12,407 -> 9,731 yd for 143 of 159 spots, others 3-20% shorter for 1-10% fewer. Planning time: OBS's Lua is LuaJIT, the
  game's has no JIT (10x slower): time with jit.off(). 1.78.0 (owner's ask: faster): dropStops() keeps
  what each stretch sees between drops (rechecking it took 80% of the time), the hot loops are written out, 16 ms of work a
  frame while the page is open (8 otherwise), no new starting point after 2.5 s of work. Frames without JIT: Mount Hyjal
  589 -> 80, The Barrens 605 -> 151, same lengths.
  1.80.0 (owner's ask): what counts as seen, all through covers(): nothing from a travel line (you're on a flying mount), and a
  vein only from where it can be ridden to within 180 yd, straight, round the paint or down a one-way skip (view(): net.views[spot]
  = cells, a small Dijkstra from the spot; none near = distance alone, so unpainted zones are as before). Spots over 30 yd inside
  paint, or cut off, are left out (`left`). PLANNER 3; older routes with paint or drawn ways offer "Rebuild (better)". Owner's Hyjal,
  efficient: the old loop claimed 380 of 399 spots, 333 could be ridden to; now 366 (checked by separate Python), 9,247 -> 9,462 yd.
  1.81.0 (owner's ask): "Danger" brush (purple, ForgeLedgerAccount.oreDanger; a cell is one of unpathable / danger / preferred):
  a yard there counts as DANGER 3 (net.risk, net.calm = weights without it). Spots in sight of safe ground are seen from there;
  the others (net.risky: only from danger, or behind it) may be left out even without Efficiency (efficient()'s `only`), when they
  cost over DEAR times the loop's average yards a spot (route `skipped`, `danger` = yards through it). Test boxes: 415 -> 1,
  1,428 -> 361, 794 -> 247 yd of danger. Without danger painted the routes are the same. Not run in game yet.
  1.82.0 (owner's ask): nothing paints over unpathable, unpathable paints over all; danger and preferred replace each other. The
  right button only erases the selected paint, and only removes lines of the selected kind.
  1.83.0 (owner: the route dipped into an alcove whose veins show from the road): a vein seen within 180 yd counts when the ride to
  it is up to RIDE 450 yd (1.80.0 had 180). Measured on their Hyjal: alcove veins <= 391 yd from the best place on the road, across
  the ridge they complained about >= 1,359. PLANNER 4. Rebuild with Efficiency also shortens the route there was and keeps it unless
  the new one is worth over 3% more (near ties dropped a whole arm). Hyjal: 9,899 -> 9,665 yd, still 361 spots. Not run in game yet.
  Run here with stubbed game calls, not in game yet.
  1.95.0 (owner: Obsidian Chunks showed in Silithus, squares stood two and three deep): ore spots are Forever's only: your own
  finds, what players saw in Forever (`fl/orespots.py`: field "f" of ForeverDB's Gather.lua, never "c" = Classic; GPL-3.0,
  credit "Data from ForeverDB.net"; daily to ores.json -> `ForgeLedgerOres`; 597 points in 35 zones on 29 Dec, all three moved
  zones at Forever's positions), and ForeverGather_Data only in zones Classic doesn't have (ONLY_FOREVER: Hyjal, Riverglades,
  Shen'dralas, Zephras Isle). That package (= GatherMate2_Data v43 "forever", from Wowhead) is seeded with Classic: 318 places in
  Mulgore, Eastern Plaguelands and Redridge stand where only Classic's map puts them, 74 of Eastern Plaguelands' 77 December
  additions are those converted. Polestar's list (1.85.0-1.94.0) merges Era positions and had the obsidian. Forever Nodes /
  GatherLite are the same Wowhead import. zoneSpots() joins everything within ONE yards into one place (s.kinds, s.keys: ignored
  when any of its keys is). A place is ignored only when all its kinds are. Not run in game yet.
  1.96.0 (owner: 25 yd "will affect some nodes that are not messed up", the overlapping squares they saw were all touching): ONE
  = 12 (doubles are 0-10 yd apart, real neighbours 15 and more, measured), and no square is hidden for overlapping another any
  more. More Forever-only lists (ores.json {"updated", "day", "lists"}): EG Link output (GitHub JIVESCORP/eg-link-output-wowf, CC BY
  4.0; "approached" / "objects" in npcs.json per released build, "wowf", not the beta) and Everloot's public records (loot with
  gatherKind "ore", CC BY-SA 4.0; 47,878 records = 96 pages, over ~25-50 an hour gives HTTP 429 for an hour, so 20 pages an hour
  until read once, then 20 a day, going round). Credits: orespots.CREDIT, in the routes page's footer. 29 Dec: 573 -> 1,265 places in 41 zones
  before any of Everloot's. Silithus: NO Forever-recorded vein found anywhere (ForeverDB "f", EG Link, foreverfraddons/forever-db's
  recordings, AzerDex, Everloot's first ~25 pages); every site that lists some (wowforever.gg, wowfdb, foreveroth, metabot,
  warcraftmaps, Questie, ForeverCore's database) has Classic's or Wowhead's. Don't fill it from those without the owner's word.
  Also dropped: Zephras's "(Classic-based)" levels (15 of 400 were wrong for Forever) and sources, TMB's vein groups.
  Addons can't tell when Find Minerals shows a dot (blocked by Blizzard since Nov 2026), so no ding.
  1.86.0 (owner's ask): vein recorder, to test whether veins share spawn groups (one up at a time) before any group timers
  are built. The owner swaps layers, so older finds (ForgeLedgerAccount.ore: last time only, no layer) can't be used for
  timing: a 191 s "respawn" turned out to be a layer swap. End of Minimap.lua: ForgeLedgerDB.veins "first swing:last
  swing:map:x:y:stay:object:spawn:name", collected into veins.json. 1.87.0: 1.86.0 took the layer from the vein's GUID, but
  since the 20 Nov 2026 hotfix the server, zone and spawn numbers in creature AND object GUIDs are scrambled, each one
  differently (LayerSwap's ids and letters mean nothing on Forever either: 47 players answering in Burning Steppes gave 48
  numbers, no two alike). No addon can name a layer. The game does fire SHARD_TRANSFER at every move, so a "stay" (from one move,
  zone change or loading screen to the next; a /reload keeps it) is what veins share. It was to be compared with the
  TMB addon's groups; those are Classic's, so that's gone (1.95.0): groups may only come out of the records themselves. `/forgeledger veins` = the count in game. Run here with stubbed game calls, not in game yet.
  1.88.0 (owner: "Internal mail database error" and slow mail opening): Open Mail (Helpers.lua openAll) looked for the last full
  mail after every take, so it asked again for one the game still listed; the server refuses that. Now it goes down the list
  once, moves on at MAIL_SUCCESS (single gold / item) or when the mail is emptied, asks a refused one once more, and Mail.lua's
  CheckInbox waits while mail is opened or sent (as TSM on Forever). Repeated requests had also logged gold from players as
  income more than once. The inbox scan reads each invoice once (was 1,275 reads for 50 mails). Simulated mailbox, list 0.3 s
  behind: 23 s and 53 errors -> 10 s and 1 (a planted refusal). Not run in game; that the list lags is inferred from the error.
  1.89.0 (owner: still erroring and slow with 1.88.0): the saved data showed every sale's gold taken at 15:23 while ten kinds of
  expired items sat in the mail over an hour later, with only 20 kinds of items in the bags: the server refuses the items,
  probably AutoLootMailItem on them. Items are now taken one at a time (TakeInboxItem, as the game's Open All); a refused one is
  tried once more TSM's way (GetInboxText, then AutoLootMailItem), then left. Not confirmed in game. Every mail request (any
  addon's), answer and red error at the mailbox goes to ForgeLedgerAccount.mailLog (last 300, written at /reload): read it first.
  Layer addons on Forever (looked into for the owner, 28 Dec 2026; no swap addon of ours built yet): LayerSwap (All Rights
  Reserved; its licence also forbids working round its rules), Layer Anarchy (GPL-3.0), VoidLayer (MIT). All swap by a
  host's group invite; 10 moves per zone and hour. Population: only players seen near you (nameplates, target, mouseover),
  a minimum; VoidLayer compares it between its users' layers ("quietest layer").
- `fl/gathering.py`: the Gathering tab (owner's ask): refine or sell raw, for Mining (recipes
  making a "... Bar", plus any craft made only from mined materials: ore, uncrafted stone, Coal,
  Pitchblende, e.g. sharpening stones and blasting powder) and Skinning (Leatherworking recipes curing hides or combining leather).
  Per craft: product's net sale - raw inputs' net sale - bought reagents (vendor-sold ones:
  Coal, Salt, Flux; cheaper of vendor and AH). Net sale = after the cut and expected lost
  deposits, as on the Crafts tab. Liquidity (`gathering.liquidity`, owner's ask): one craft's worth
  sold a day, refined (units ÷ qty) ÷ raw (slowest raw input, units ÷ per craft); ▲ > 1 means
  refining makes it easier to sell. Raw materials' item tooltips show it too (owner's ask, 1.34.0): Data.lua's
  `ForgeLedgerRefine` (`addon.refine_lua` from `App._addon_refine_rows`, the same compare rows) lists per raw
  item "product:qty:gain:n:liquidity:bought:skill:profession", highest gain per raw unit first; Tooltip.lua shows the top 3 as
  "+X each (+Y per n)", green/red, with the liquidity ratio. Holding Shift multiplies the tooltip's prices (cheapest, recent, sells for,
  avg sale, vendor, crafting cost/profit per item, refining per item) by everything you have (owner's ask,
  1.35.2, not one stack as Auctionator): items in bags, links and ForgeLedger windows = the character's bag
  count (GetItemCount; bank slots add the bank); merchant / buyback / equipped / guild bank = that slot's count
  (tt.processingInfo getterName + getterArgs). MODIFIER_STATE_CHANGED re-runs the owner's OnEnter for
  link / item-id tooltips so Shift takes effect while hovering.
- `addon/ForgeLedger/` + `fl/addon.py`: the companion addon. In game it reads the whole house
  (`C_AuctionHouse.ReplicateItems`, once per 15 min; works on Forever, ~320k auctions). If wowfah
  Ledger's auto-scan is on, or Auctionator's "replicate scan" option with autoscan, it never asks
  itself, only reads their answer (asking too would hang theirs). Owner's Auctionator has that
  option off (default): it pages SendBrowseQuery, which has no 15-min limit. wowfah was
  uninstalled 18 Dec. TSM never asks on Forever: its full-scan module only runs on
  Vanilla/BC/Mists (Forever is its own "FOREVER" version) and its ReplicateItems wrapper is unused. Saves per item "unit:units:auctions,..." ladders (no sellers, no auction ids:
  the game's replicate rows have none, so no sale detection from it) in `ForgeLedgerDB`, at most
  4 scans. Addons can only write files via SavedVariables, which the game writes on /reload,
  logout or quit; the addon's Send button is a /reload. Owner asked for no reload/logout; that's
  impossible without pixel-reading tricks bots use (account risk), so we don't. The app installs
  /updates the addon in the Forever folder at start (Collected.lua is never overwritten), polls
  every 10 s for a settled SavedVariables/ForgeLedger.lua, folds scans into prices.json (history
  points, and current prices if newer; `source: "addon"` keeps them over Blizzard's snapshot for
  30 min, `store.ADDON_FRESH`), then deletes the file and .bak (owner's ask: scans only live in
  the app folder) and writes the newest taken time into Collected.lua so the addon drops them at
  its next load. Checks: faction, and prices must match the API's (no ruleset in-game). State in
  addon.json. The collector also collects. Auctionator on Forever only does a browse scan and
  saves one daily min per item (CBOR); wowfah keeps its scan in memory only.
- TSM replacements (owner's ask, 1.25.0; they use TSM's crafting queue, mailing, banking,
  vendoring and ledger). Queue.lua: per-character queue {product item: crafts}, filled from the
  Crafts page (Queue / Queue all) and shown on the window's Queue page; crafting matches the open
  profession window's recipes to products (GetAllRecipeIDs + GetRecipeSchematic.outputItemID) and
  calls C_TradeSkillUI.CraftRecipe from a click, as TSM does on Forever; casts take crafts off.
  `ns.Needs()` = queue reagents + kept/shown leveling routes. Helpers.lua: a panel beside the bank
  (take what I need / put away spare reagents; split + place into an empty slot, TSM's way),
  mailbox (open all, recording invoices first; send spare reagents to the same-faction alt with the
  highest skill in a profession using them) and vendors (sell junk, buy needed vendor reagents),
  plus Craft next beside the profession window; `/forgeledger helper` hides it. Mail.lua (owner's ask, 1.28.0):
  TSM's mailing screen in the app's style, instead of the mailbox (owner's ask, 1.28.3: MailFrame can't be
  hidden, that closes the mailbox, so it's moved off-screen with a SetPoint hook as TSM does, and put back
  after; "WoW UI" switches back for that visit only; the window drags by its header, position in
  ForgeLedgerAccount `mailing.pos`). Recipients (1.28.4): Alts = characters seen by the addon + the app's
  Settings characters (`ForgeLedgerCharacters` in Data.lua, `addon.characters_lua`) + TSM's
  "s@Name - Faction - PvP" keys (kept in ForgeLedgerAccount `known`); Friends = friends list + Battle.net
  friends online in Forever (their current character only); lists refresh on FRIENDLIST_UPDATE etc. Inbox (search, click to
  take one, Open Mail, All Sold/Bought/Cancelled/Expired/Other by TSM's invoice + subject rules,
  CheckInbox every 15 s as TSM does on Forever, Reload UI countdown), Send (recipient with Recents /
  Alts / Friends / Guild, subject, items by drop or bag right-click, postage, gold / COD), Reagents
  (in place of TSM's Groups: the helper's send-to-alts plan) and Other (disenchantables, excess gold
  above a reserve). Jobs run through Helpers' runner (`ns.Mailing`); recents and the Other page's names
  live in ForgeLedgerAccount (`recent`, `mailing`). Forever doesn't send MAIL_CLOSED (found 1.28.1: the window
  stayed after walking away); it uses PLAYER_INTERACTION_MANAGER_FRAME_SHOW/HIDE like retail (TSM listens to
  those), so every handler passes events through `ns.Interaction` and Mail.lua also follows MailFrame's OnHide. Auction.lua (owner's ask, 1.33.0;
  their Auctionator data: 830 posts, searches, no shopping lists or selling groups; undercut 0%, 8 h,
  low-price confirm): a window beside AuctionHouseFrame (movable, `ForgeLedgerOptions.auction`: open, pos,
  dur = the game's duration index, undercut, view, showLocked). Forever's durations are 2 / 8 / 24 h for
  index 1 / 2 / 3 (Auctionator's Source_Forever/Constants.lua; 1.33-1.34 mislabelled them 12/24/48).
  1.35.0 (owner's ask, after Auctionator's Selling screen): header with bags / sold a day, Deposit / Total /
  After the cut / vs ForgeLedger tiles, and Current prices (price, bid, available, item level, time left,
  yours) / Price info / Your history (own posts in ForgeLedgerAccount `posts`, plus ns.History). Locked items
  (ForgeLedgerAccount `locked`, right-click or the Lock button): hidden unless "Show locked", posting one
  asks first. Cancelling asks first (StaticPopup; its Yes is the hardware event). Sell: auctionable bag items by app value; picking one runs SendSearchQuery
  (commodities) / SendSellSearchQuery (items) and fills the price Auctionator's way (match the cheapest,
  keep it if it's yours, the app's price when none listed), warns when the cheapest is < 85% of the
  app's price, confirms below vendor or under half the app's price (StaticPopup), Space posts
  (PostCommodity / PostItem + CachePendingPost, as Auctionator). Cancel: QueryOwnedAuctions, a
  one-at-a-time undercut search per item, cancel by click (CancelAuction needs a hardware event).
  Buy (owner's ask, 1.36.0: Blizzard's category list + Auctionator's search): AuctionCategories tree (filters ->
  SendBrowseQuery itemClassFilters) and Recent searches (ForgeLedgerAccount `searches`, Auctionator's
  AUCTIONATOR_RECENT_SEARCHES imported once); the box completes names inline like Auctionator (recents, then
  Data.lua `ForgeLedgerNames` = `addon.names_lua`, priced items with names, most sold first); "Exact name" or
  quotes; results show ForgeLedger's price and % vs it; a result -> SendSearchQuery listings. Buying asks first:
  commodities StartCommoditiesPurchase -> COMMODITY_PRICE_UPDATED -> StaticPopup -> ConfirmCommoditiesPurchase;
  items PlaceBid at the buyout (ns.BuyKey lets Leveling.lua's PlaceBid hook record it). Shopping-list reagent
  clicks search here when the window is open (ns.AuctionBuySearch). Options (1.37.0, Auctionator's Extended Search
  Options in a drop-down panel; `ForgeLedgerOptions.auction.buyOpts`): required level min/max (query minLevel /
  maxLevel), item level, buyout price and rarity (filtering the browse results here), quantity to buy. 1.38.0 (owner's
  ask): the scan status, Scan and Send sit in this window's header (ForgeLedger.lua setStatus -> ns.OnScanStatus;
  the auto scan 3 s after opening, then every 15 min, was already there), and Blizzard's AuctionHouseFrame moves
  off-screen while it's open (SetPoint hook, as Mail.lua; hiding it would close the AH), back on × / "WoW UI"
  (this visit) / closing. 1.39.0: Sell page "Price history" view (Data.lua `ForgeLedgerHistory` =
  `addon.history_lua(App._addon_history())`: per item, 21 days of the lowest price per day, own scans first,
  else Umbral's daily minp, kept as umbral.json week[id]["daily"]; only items the characters hold (ledger.json
  chars), sold in 90 days or can craft (settings known): every recipe would double Data.lua); selling shortcuts:
  next item after posting (`autoNext`, default on), Shift+Space skip, Backspace previous, Ctrl-click favourites
  (ForgeLedgerAccount `favs`, pinned first), Space on Cancel = cancel next undercut (asks first). 1.40.0
  (owner's ask): Buy page Lists tab, Auctionator's shopping lists (ForgeLedgerAccount `lists` = {name, items}),
  items in Auctionator's syntax ("quoted" = exact; advanced name;cat;...;quantity with quantity 14th);
  Import / Export "List name^item^item" a line (and the old "**List" format); Search all runs the list's
  browse queries one by one and merges the results. "From crafting" turns the Forever Crafting window's current
  shopping list (UI.lua ns.craftShopping, still to buy, not vendor / craft) into a list; "To crafting" sends a
  list there (ns.SetCraftingList -> ForgeLedgerAccount `craftList`, shown with have / need until Clear). 1.41.0
  (owner's ask, "our own price records like Auctionator"): ForgeLedgerAccount `daily` = {id = "day:unit:units,..."},
  the lowest price per UTC day for 21 days, from every whole-house read (keepDaily) and the auction window's Buy /
  Sell searches (ns.RecordPrice); another in-game exception like `cheapest` (ledger.normalize ignores it). Price
  history shows per day the lowest of the in-game record, the app's scans and Umbral's. 1.41.1: Auctionator's
  price database copied into `daily` once (10 s after entering the world, in batches; Auctionator.Database.db
  {key = {l, h, a}} by day since SCAN_DAY_0 = 1 Jan 2020 local; key = item id or "gr:id:..."; lower price wins;
  `auctionatorDaily` marks it done). 1.42.0 (owner's ask: search the AH away from it): the app's Market tab
  (every item in prices.json: cheapest / listed / auctions / market / ForgeLedger price / sold a day / 7-day low,
  search with "quotes" or an item id, Listed now / Sells daily chips, one item type at a time; the detail shows
  the scan's price ladder and 21 days of daily lows) and the in-game window's Market page (UI.lua: the latest
  in-game read's cheapest + up to 8 price levels per item, ForgeLedgerAccount.cheapest.ladder, newer of that and
  the app's price; daily lows from ns.Daily + ForgeLedgerHistory; Shift-click links). Names: Blizzard's item
  search (`blizzard.item_index`, ~18 requests, item_index.json weekly; lacks ~3,000 old items on the AH) plus
  every name the whole-house read returns (GetReplicateItemInfo's first value -> ForgeLedgerAccount.names ->
  ledger.json names); ForgeLedgerNames now uses all of them. 1.43.0: neutral auction houses (owner's question):
  ForgeLedger.lua tells them apart at AUCTION_HOUSE_SHOW by UnitFactionGroup("npc") (goblin auctioneers), else the
  zone (Booty Bay / Gadgetzan / Everlook); a neutral read is saved with faction "Neutral" (the app's faction check
  skips it) and doesn't touch `cheapest`, `daily` or ns.RecordPrice; the Sell page's "After the cut" uses 15% there
  (ns.AuctionCut). Before 1.43.0 every read was labelled with the player's faction. Farm.lua (owner's ask: Kiwi
  Farm's features; Kiwi Farm prices loot only from Auctionator / TSM / Aux / RECrystallize / Goldwright, so it fell
  to vendor prices once Auctionator was off): session tracker (gold looted, item value = max(vendor, ForgeLedger's
  auction price; app value else in-game cheapest), quest gold, gold/hour, mobs via UNIT_DIED + UNIT_COMBAT as Kiwi
  Farm does on Forever, items, XP/hour, instances entered and reset 5/h 30/day, loot in chat over
  `notify`), starts by itself at the first loot/gold/kill, the clock stops after 5 min without activity; records
  in ForgeLedgerAccount.farm (total, days "YYYY/MM/DD" 30 days, zones), session per character in
  ForgeLedgerOptions.farm; a meter window (Kiwi's) and the window's Farm page; Kiwi Farm's history copied once
  while it's loaded (`farmKiwi`); /forgeledger farm. Bags / bank worth (owner's ask): ns.WorthOf at each bag /
  bank scan -> chars[key].worth {bags, bagsT, bank, bankT}, shown in the window header, the Farm page and the app's
  Ledger tab (ledger.worth); 1.90.0 (owner read "Bags" as gold): labelled "Items in bags / bank", with "Gold" (GetMoney) before them.
  1.97.0 (owner: an equipped BoE, Destiny, made the bank's worth far too high): soulbound copies (each slot's isBound: bind on pickup, or
  bind on equip once worn) count at the vendor price: chars[key].bagsBound / bankBound = {id = how many}, ns.WorthOf(counts, bound).
  A bank seen before that is corrected the next time it's opened. Not run in game yet. Ledger.lua now also takes the interaction events. 1.44.0 (owner's ask): farm
  sessions start and end only by hand (Start / End; no auto start, no idle clock); End saves the session in
  ForgeLedgerDB.farm (t0, t1, dur, char, cash, quests, items, mobs, xp, loot {id = "n:value then:vendor:class:sub:
  quality"}, names, kills by mob name, subs / zones event counts, casts of gathering / fishing spells, inst), taken
  by collect() like crafts (by t1 > collected) into grind.json; the app's Grind spots tab (fl/grind.py) files each
  under kind (Dungeon / Fishing / Gathering / Mob grinding / Other) and spot (sub-zone with >= 40% of events, else
  zone; mobs = the first word most kills share), with drops, per hour, worth now (max(vendor, the app's price);
  "v" = not listed now) and then, gold/hr now and then, and each item's share. Neutral house recorded apart:
  store.update_neutral after each price update (at most every 45 min) downloads the Blackwater house of the same
  group as yours (#116 for #113; settings neutral_house_id overrides) into prices_neutral.json (items, tracked
  history 14 days, daily lows of every item 60 days); in-game neutral reads fold in there too (same_house against
  it). Not used for anything yet (owner: later, cross-market trades); the Market tab's note says it's recorded.
  Measured 19 Dec: 4,101 items, neutral cheapest ~1.66x Horde's. 1.45.0: the Arbitrage tab (owner's ask; a prototype
  until 1.45.1, when the owner approved it as is; fl/arbitrage.py): per item and direction (Horde -> Neutral, Neutral -> Horde) buy up the other house's ladder
  while a unit costs less than net = engine.sell_price(selling house) x (1 - cut: 5% / 15% neutral) - expected lost
  deposits (neutral deposit rate 0.25); capped at the selling house's sold/day x 1 day (Horde: _item_per_day;
  neutral: its own sale detection, store.update_neutral now diffs snapshot_neutral.json for every item like ours,
  trusted after 24 h observed), else at what's listed there ("no data"). Stability = selling price / 7-day median
  daily low; since 1.47.4 (owner: Runecloth Bag "selling at 50g", one in-game read caught 3 of the usual ~100 at 2g)
  a selling price above arbitrage.SPIKE (1.25) x that low is valued at the low (`spike`, `sell_now` kept).
  Filters "Sales measured" and "Steady price" (<= STEADY 1.25) are on by default: the first try showed
  2,740 gaps (22k g), nearly all Horde -> Neutral with unmeasured neutral sales or price spikes; filtered, 14
  (71 g). Vendor sell prices (deposits) now come with Blizzard's item search: item_index.json entries get a fifth
  field (ITEM_INDEX_V 2 re-downloads the index once). 1.46.0 (owner's ask): the in-game window's Arbitrage page
  (UI.lua, nav between Farm and Scans): Data.lua `ForgeLedgerArb` (`addon.arb_lua(App._arb_opps())`, every trade,
  "id:route(hn/nh):units:buy avg:buy top:sell:net:profit:sold a day:measured:vs low"), filtered there with the
  app's chips (route, Sales measured, Steady price, 1g+); clicking a row searches the open auction house (the
  auction window's Buy page via ns.AuctionBuySearch, else Blizzard's search bar); the left panel says "buy here" or
  "post here" by ns.AtNeutral(). The export key includes the neutral file's mtime. 1.91.0 (owner: how can 52 h of
  scattered scans know a Hippogryph Hatchling sells 0.5 a day?): it was one listing gone in one scan; a rate now needs sales in
  arbitrage.MIN_SEEN 3 different scans in 7 days, else "1 seen" and not "measured" (store.sale_scans, o["seen"], 15th field
  of ForgeLedgerArb). Measured 29 Dec: TSM's figures are one regional average per item, the same for every house (Hatchling 0.0
  a day, 163g average sale); our Horde counts are ~5x TSM's (median), so part of ours may be cancelled listings, part a busy
 house: not settled. 1.92.0 (owner's ask): white / green / blue BoE gear selling under 1 a day at your house shows
  the vendor price in the tooltip instead of auction prices (Tooltip.lua slowGear; gear with a recipe is exempt). The rate
  is EverlookDB's (`fl/everlook.py`, sold.json daily, `ForgeLedgerSold` in Data.lua): seven days of hourly snapshots with
  no gaps, one keyless request a house (keys US-B113-Horde / US-B116-Neutral), every item; our own Horde scans track crafting
  items only. 1.96.0 (owner's ask): the days before the first download and the prices, only for what the owner crafts, holds or sees
  in Arbitrage (watch.json, App._save_watch: ~430 items at 113, 200 at 116). Sales: tkgg.history (one request an item, "one at a time":
  20 per house with each collector run, 1 s apart, outside the lock; the app does it itself only when the collector is off) -> past.json,
  only hours neither our scans nor hourly.json have, an hour the item wasn't listed = none sold (their trades list has a sale that emptied
  the shelf); store.demand_for adds them per item. Prices: everlook.history (100 items a request, daily) -> hourprices.json, 7 days;
  store.with_hour_prices -> App.history (never prices["history"] directly) and Arbitrage's neutral daily lows. Measured over 21,457 shared
  hours: their low = our lowest and their p10 = our market price (both median ratio 1.000). Sales hours of a watched item 66 -> 166 of 168,
  price hours 59 -> 167; ~3.5 MB of files, ~17 MB of memory. 1.94.0 (owner's decision: our scans primary, the
  hours they missed filled by hourly data in our own format, no weekly averages): `fl/tkgg.py`, auctionhouse.tk.gg's overview
  (one keyless request a house, units sold per item in each of the last 24 hours; at most hourly, they ask) becomes sales rows
  [time, units, unit price] and observed hours in hourly.json, 8 days (store.update_hourly / with_hourly; slot kinds
  1 missed / 0 scanned, used only for items our scans don't follow / -1 none there). Fetched every 20 h, or 3 h after the last
  when hours were missed (PC off). Off for over 24 h: the older hours stay unknown and aren't counted. Items sold out at the
  download aren't in it ("gone"): those hours are unknown for them. Price = the item's 24 h average there. Checked 29 Dec: in 10
  hours both had, the median item's count is the same (1.0) on both houses. EverlookDB (weekly averages) is only for the gear
  tooltip. 1.93.0: Files: `_save` writes
  without padding (settings.json excepted), sales are one row per scan and price for 14 days (merge_sales), history without
  repeats within the hour (thin_history): prices.json was 75 MB after 12 days, the app used 615 MB. Measured 29 Dec: of the units
  leaving house 113 in a day 56% of commodities and 71% of gear had run out (neutral 61% / 82%), 35% / 9% sold, 9% / 20% taken
  down (auctionhouse.tk.gg, 24 h of hourly flows a house in one request, item history one at a time). engine.detect_sales
  already skips what could have run out. Our Horde rates are a median 1.6-2x EverlookDB's, neutral 1.6-2.2x. TSM's figures come from its users' own sales mail, not from snapshots, so expiries and cancels can't enter. Scans lean to the evening (two thirds of the hours; ~24% more neutral sales an hour then).
  1.47.0 (owner's ask): the
  Flips tab (fl/flips.py): auction sales paired FIFO with earlier auction purchases of the same item (any
  character, bought <= 30 days before); gain = sale x (1 - that house's cut) - cost; deposits lost on expired
  listings aren't counted. Ledger.lua (addon 1.30.0) tags auction rows with the house: buys "Auction@" + Neutral
  (ns.AtNeutral) or the faction; sales by the invoice's consignment (cut / bid >= 0.1 = Neutral, from 1s up), else
  the sender's name. Older "Auction" rows count as your own house, shown with "?". 1.47.1 (owner: Horde AH searches stuck on
  some items): Auction.lua's Buy page took a result's listings only from the event matching its commodity guess
  (stack size when the key isn't cached), so a wrong guess left "Searching..." up; it now takes either event and
  sets the kind from it. `/forgeledger ahtrace` prints every C_AuctionHouse query (hooksecurefunc, with the calling
  files) and the answer / throttle events, to find hangs in Blizzard's own Buy tab. 1.47.2 (owner: stuck in ForgeLedger's window, Blizzard's fine): a Buy
  search or a result's listings with no answer in 5 s is asked again (twice at most for listings, once for a search),
  then the window stops waiting and says so in chat. 1.47.3 (owner: Sell stuck on "Searching..." for Red Winter
  Clothes, item 34085, gear on the AH: 133 single auctions; their only gear in the bag list): search answers go to
  every page waiting on that item (the Cancel page's undercut check used to take them alone) whichever kind they are;
  a Sell search without an answer in 5 s is asked again with SendSearchQuery (gear first uses SendSellSearchQuery),
  twice, then falls back to ForgeLedger's price; an undercut check without an answer in 6 s moves on. Not confirmed
  in game which of these was the cause. 1.47.5 (owner: Red Winter Clothes flips sold but not recorded): invoices
  name the item only; C_Item.GetItemInfoInstant(name) finds only cached items (in the bags), so sales of items no
  longer held were skipped. ns.IdByName falls back to GetItemInfo's link, then ForgeLedgerNames, ForgeLedgerData
  items and ForgeLedgerAccount.names (whole-house reads); an unnamed sale isn't marked seen, so it's retried.
  Identical invoices (item|count|bid|hour) now count apart: the nth such mail in the inbox gets "#n" on its seen
  key (they counted once). 1.48.0 (owner's ask: a manual scan for the latest prices, e.g. an alt at the neutral
  house for Arbitrage): Browse buttons (Auction.lua header, ForgeLedger.lua's panel) run ns.BrowseScan, Auctionator's
  non-replicate scan: SendBrowseQuery("") then RequestMoreBrowseResults until HasFullBrowseResults (no 15-min
  limit; stops on a second press, the AH closing or 20 s without a page). Per item only minPrice + totalQuantity
  (item keys of one item merged); saved as a scan with kind "browse", items "min:units:1" (neutral kept apart as
  usual, keepDaily only). The app (addon.browse_listings) puts it over the last full reading's ladder: levels above
  the new cheapest kept while units last, the rest at the cheapest; items it didn't see aren't listed. Auction.lua's
  Buy page ignores browse pages and refuses searches while it runs; whole-house reads wait. 1.49.0 (owner's ask:
  open flips, but not every AH purchase): a purchase is bought to flip when the item is posted again afterwards
  (ForgeLedgerAccount.posted[id] = latest post, from hooksecurefunc on C_AuctionHouse.PostItem / PostCommodity in
  any window, or seen listed in the owned auctions; the app also reads Auction.lua's `posts` log) or bought within
  15 min of clicking it on the in-game Arbitrage page (ns.FlipIntent -> ForgeLedgerAccount.flipTags "id:t:route").
  flips.open_flips = FIFO leftovers so tagged, under 30 days; the Flips page's "Open (not sold yet)" chip values
  them at the cheapest listing where they'd sell (Arbitrage route's house, else yours) after the cut; "Not a flip"
  untags one (settings flips_untagged, "id:t"). 1.93.0 (owner: a looted Righteous Orb and potions showed as
  flips of ones bought weeks before to use): a purchase is a flip only when the item was listed within a day of buying it
  (flips.meant_to_sell, LIST_WITHIN; sales prove a listing too) or bought from the Arbitrage page; the same in the Sold view
  (which took any purchase), the open view and Ledger.lua's OpenFlipLots; "Not a flip" works in both views. 1.49.1 (owner: after Send a new scan was waiting, or an old one
  seemed unsent): the game re-sends REPLICATE_ITEM_LIST_UPDATE for its kept answer (e.g. after a reload at the AH)
  and lastRead reset on reload, so the same answer became a new scan; now lastRead is saved (ForgeLedgerDB.lastRead)
  and an answer counts only within ANSWER (5 min) of askedAt unless another addon asks. Scans loaded at
  ADDON_LOADED are marked `saved` (on disk already): the waiting count and Send skip them, KEEP (now 6) drops them
  first; Send during a browse scan keeps what it read. 1.50.0 (owner's ask: irregularly low listings matter most
  for Arbitrage; highlight higher margin + wider spread): nothing drops low listings on the buying side (the
  ladder keeps the cheapest levels; only the selling price has guards: stray units, SPIKE). arbitrage.find adds
  buy_median (buying house's 7-day median daily low), dip = cheapest / that, spread = sell / buy avg, and
  deal(o): 0 / 1 (return >= DEAL_ROI 50%, profit >= 1g) / 2 (return >= BIG_ROI 100%, or a deal with dip <= DIP 0.7);
  needs sell_median (no usual selling price = no deal: unmeasured thin markets gave x500 "returns"). On real data:
  2,704 trades, 5 deals, 11 big. Tab: Spread and "Buy vs usual" columns, "Deals only" chip, rows tinted (ui.Table
  row "bg" / "mark"); ForgeLedgerArb rows gain deal:dip:spread; the in-game page tints rows and has the chip too.
  1.51.0 (owner's ask): same-house trades (arbitrage.same_house, routes "hh" / "nn"; every trade has o["route"]):
  buy levels under the item's usual low and relist at the next level up once bought, capped at min(7-day median,
  3-day median) low; past the scan's ladder (the cheapest half of the units) the price is taken as the last level
  (the first try assumed the usual low there and showed Flask of Supreme Power at 4,000g profit in a 35g -> 16g
  crash). Depth = the most profitable one. Real data: 30 Horde same-house trades, 11 with 1g+. "Same house" chip
  (app and in game); flip tags and open flips take hh / nn. 1.52.0 (owner's ask): the auction window's Sell page
  shows a flip's profit / loss: ns.OpenFlipLots(id) (Ledger.lua) = auction buys of the last 30 days left after
  FIFO pairing with auction sales, as flips.py; posting the item is itself the flip signal, so every such lot
  counts there. Tile 4 becomes "Flip profit / loss" (price x units covered x (1 - cut) - their cost, oldest lots
  first; "(n of qty)" when fewer were bought), hover lists the lots; the header line says "flip: N bought at X".
  App-side untags (flips_untagged) aren't known in game. 1.52.1 (owner: a Mooncloth Bag bought for 52g showed as
  8 at 6g 50s, +50g on the flip): Forever's GetItemSearchResultInfo gave quantity 8 for one unstackable bag (identical
  listings grouped), so item purchases and the Buy page's listings cap an auction's quantity at the stack size
  (ns.MaxStack = GetItemInfo's 8th value); Ledger.lua's fixBuys rewrites older auction rows of unstackable items to 1
  at the total (at login and logout). 1.52.2 (owner: Red Winter Clothes Sell still "Searching..."): Auction.lua's
  search() returned early without its 5 s retry when throttled or without an item key, so nothing ended the wait; now
  every search has the watchdog (3 tries, then ForgeLedger's price), and ITEM_SEARCH_RESULTS_ADDED counts as an answer. 1.53.0 (owner's ask: reposting a
  falling item eats the flip): lost deposits count against flips. Ledger.lua records every post's deposit (the game's
  CalculateItem/CommodityDeposit in the PostItem / PostCommodity hook) in ForgeLedgerAccount.deposits "id:qty:copper:t:
  house:hours" and confirmed cancels (CancelAuction hook + AUCTION_CANCELED) in cancels "id:qty:t:house". flips.
  lost_deposits / ns.LostDeposits replay them: sales on that house use up the oldest live listings (deposit back),
  cancels use them up with the deposit lost, leftovers are lost when the duration ends. Each loss goes to the oldest
  purchases still held then; a sale takes its share (flips "deposits", gain net - cost - deposits). Flips page: Deposits
  lost column in both views; the Sell page's flip tile subtracts them (tooltip lists them and this post's deposit).
  Posts and cancels before addon 1.40.0 aren't known. 1.53.2 (owner: 12 Red Winter Clothes in the bags but not on the
  Sell list): `/forgeledger sellcheck [name]` prints every bag item the Sell list leaves out and why (isBound, isLocked,
  IsSellItemValid false or erroring). Cause not known yet. 1.54.0 (owner's ask): the Grind spots detail panel has
  "Delete this spot" (all its sessions; a spot is only its sessions) and "Delete this session", both ask first
  (grind.forget takes ids); collect() only takes sessions newer than `collected`, so deleted ones don't return. 1.55.0 (owner's ask: which mobs, veins
  etc. and what they dropped): Farm.lua reads the loot window (LOOT_READY + LOOT_OPENED, only new counts per corpse /
  node opening) with GetLootSourceInfo's GUIDs, named by UnitNameFromGUID (Forever only; else the cast's target or a unit
  seen before) -> session src rows "kind|id|name|n|opened|item=count=openings;..." (item 0 = copper; kinds mob, skin, vein,
  herb, fish, chest, item; gathering casts within 5 s set the kind and make a new opening) + info. grind.sources: chance
  out of kills by name, else corpses looted: UNIT_DIED's GUID is secret in instances (the Stratholme session had 426
  mobs, no names). Grind spots page: "By mob, vein or chest" chip (`grind_view`). Not run in game yet. 1.69.0 (owner's ask): in the Farm view each
  source is a row of its own, closed until clicked (settings grind_src_open, "Expand all"), with its average value (worth
  now per kill, or per vein, not per swing) and share; sorting (grind.sort_sources) orders sources and their items.
  1.71.0 (owner's ask): rows "Rare mobs" and "Trash mobs" gather those mobs (grind.mob_groups: a mob under TRASH_SHARE 3% of
  the whole spot's gold is trash, a rare is a rare whatever it dropped; veins and chests always stand alone); right-click
  a mob to regroup it (settings grind_mob_groups). Rares: fl/rares.py reads RareScanner's local list (All Rights Reserved:
  read, never copied; Thauris Balgarr is in it, Thaurissan Spy isn't a rare), plus session "rares" = ids Farm.lua saw
  with UnitClassification rare / rareelite (addon 1.55.0, not run in game yet).
  1.84.0 (owner's ask): Farm and Item list have Average / Total chips (settings grind_per, "total" by default): counts and
  worths divided by the sessions (Farm: only those with sources); chances, prices each and shares are the same in both.
  1.75.0 (owner's ask): the farm clock pauses itself at every full hour of a session (Farm.lua credit(), exactly on the
  hour, chat line and sound; Start goes on), and grind.load() counts sessions within 60 s of a full hour as that hour. 1.56.0 (owner's ask, after a farm tracker they use in another game):
  Grind spots' lower half has three views (`grind_show`): Items (ui.RunTable: a row per run, average row on top, a column per
  item headed by its icon; hover = price, total value, net after the cut, average per run, drop chance; gear combined into
  "boe" / "bop" by grind.gear_column), Farm (the 1.55.0 sources) and Item list. fl/icons.py: icons from Blizzard's item media
  (forever-us), JPG -> PNG with Windows' GDI+ through ctypes (tkinter can't open JPGs), kept in icons/ + icons.json with
  gear's binding. Dungeon runs get "Boss gear" won / dropped (owner's ask: tell lucky hours apart): Farm.lua reads
  C_LootHistory at LOOT_HISTORY_UPDATE_DROP (Forever names the field lootListKey, files trash drops as encounters too, and two
  drops can share a key), a drop is a boss's when its encounter was won (ENCOUNTER_END / BOSS_KILL); session "rolls" rows
  "boss|name|item|won|state". Not run in game yet. Ledger tab: ui.TileGrid wraps the tiles by window width (owner's ask).
  Gold now read 0: GetMoney() is 0 at logout, so every log ended in 0; the addon skips it, ledger.real_gold drops old ones.
  Market tab: "Market" and "ForgeLedger" columns equalled the cheapest listing for most items (owner noticed), now "Usual
  price" (7-day median daily low) and "vs usual", from the addon's own `daily` too (ingame_daily.json, ledger.ingame_daily).
  To screenshot the app, use PrintWindow on an alpha-0 window, not the screen (the owner is often in game).
  1.57.0 (owner's ask): Grind spots leave out items worth nothing now and when looted (grind.worthless), except reals
  (Tarnished Undermine Real, currency 3469; Farm.lua counts CURRENCY_DISPLAY_UPDATE gains as session "reals", the app keeps them
  in loot under the old item id 226404, first column). Not run in game yet. 1.58.0 (owner:
  every item on the Sell page sat on "Searching..."): from ReplicateItems until its answer (about 40 s on 21 Dec) the
  game answered no search, and the scan started 3 s after the auction house opened. The automatic scan now waits for
  QUIET (20 s) without a search, post, purchase or cancel (hooks set lastUse); ns.ScanAsking() tells Auction.lua a
  request is unanswered (given up after 90 s), so waiting searches say so, aren't counted as failed tries and run
  after it. The time of the last request is also in ForgeLedgerAccount.scanAsked, since the app strips ForgeLedgerDB
  and the 15-minute limit was forgotten after a logout. Not run in game yet. 1.59.0 (owner's
  ask, after the same tracker from another game): Grind spots has an Overview beside Spots (`grind_page`, `grind_period`
  0 / 30 / 7 days, the kind chips apply): grind.overview() -> fl/farmview.py `Overview`, one canvas over the whole width
  (the detail panel is hidden): total gold line, gold/hr, hours, sessions, active days bars, gold by spot, consistency
  (box from 4 sessions on, rings before; sessions under 10 min left out there and of the gold/hr record), records, top
  24 drops, all at today's prices before the cut; clicking a spot or record opens it. Per spot: farmview.SpotCards
  (grind.spot_trend): total gold, gold/hr and pace with a line over its sessions; pace = mobs an hour in place of that
  game's "trash an hour", items looted an hour at gathering / fishing spots. 1.60.0 (owner's ask): consumables used between Start and End
  are a cost at their price then (never today's), off the totals and gold/hr in game (ns.Farm.Earned) and in the app
  (grind.stats / runs / overview). Farm.lua counts the bags at BAG_UPDATE_DELAYED: fewer of a Consumable (class 0; also
  Trade Goods "Other" and Quest items with a use spell: Demonic Rune, Jujus) = used, at ns.ItemValue, unless a vendor /
  mail / bank / AH / trade / profession window is open or closed under 2 s ago, or something was deleted or a quest
  turned in. Records' spent / used, session "used" {id = "n:cost:meta"} (None in the app = an older addon). An item with
  charges counts at its last charge; ammo isn't counted. Not run in game yet. Ledger.lua also
  logs gold per character ("minute:copper", TSM's format), repairs, postage and gold mailed, imports
  TSM's goldLog / csvIncome / csvExpense once (`tsmGold`), keys characters by full name (Forever's
  UnitName returns name + surname, which mail needs) and stores item names. collect() copies
  ForgeLedgerAccount to ledger.json; the app's Ledger tab (`fl/ledger.py`) shows gold over time,
  sales / purchases / income / expenses per period and per-item resale. Forever's bags: 0 to
  NUM_BAG_SLOTS + reagent bag, then the character bank tabs.
- Kept routes and spares (owner's ask, 1.24.0; a price update once swapped the route after they had
  bought its reagents, and they kept running short): the addon keeps a route per character
  (`ForgeLedgerOptions.routes[line]`, recipe copies + steps + ranks, at the prices then) once they
  buy one of its reagents or gain a point while it was shown (`shown[line]`), or by the "Keep this
  route" button; dropped at the target or with Unlock, and the note compares today's route. The
  shopping list buys for mean + z·sd crafts per step (sum of geometric tries; `spare` = 0/75/90/98%,
  default 90; simulated coverage 91-95% at 90, against 61-73% for the plain expected count).
  1.63.0 (owner's ask: the mathematical average plus a slight buffer as the default): "auto" = mean + 0.5 sd per step
  (Leveling.lua Z.auto; app: leveling.BUFFER / leveling.spare, so the app's list has spares too, "×12 +1"). Exact
  distributions over 172 luck steps of real routes: enough for 86% of steps at +8% gold over the average (plain average
  rounded up 77% / +3%, the old "90" 94% / +15%). A choice stored before is reset to auto once (`spareV`).
- Item tooltips (owner's ask, 1.23.0, replacing TSM's): Tooltip.lua adds the app's price
  (`ForgeLedgerPrices` in Data.lua, `addon.prices_lua`: value / min / sold per day / avg sale per
  item; 1.30.0 adds recent as a fifth field), headed by "Price: cheapest listing" from the newer of
  the in-game read and the app's scan, with how long ago; the cheapest listing at the latest in-game read that had the item
  (owner's ask 1.29.0: kept across reloads in ForgeLedgerAccount `cheapest` = {t, items = {id =
  "unit:units:time"}}, 30 days; an exception to "scans only in the app folder" the owner chose; "Not
  listed at the last scan" when a later read lacked it; ledger.normalize ignores it), vendor price, crafting cost and
  profit (ForgeLedgerCrafts; both per item since 1.79.0, the profit used to be per craft), on a plan / pattern / recipe
  (owner's ask, 1.79.0; rows' `pl` = plan item id) the item it makes with crafting cost, selling price and profit,
  inventory per character and buy/sell history (Sold shows the count and the latest unit price only, owner's ask 1.28.2). Ledger.lua keeps
  those in `ForgeLedgerAccount` (account-wide): bags always, bank / mail / own auctions when
  open; buys from the AH purchase hooks (price from the commodity results or the buyout) and
  BuyMerchantItem; sales from mailbox "seller" invoices (once each, keyed by item, count, bid
  and send hour) and bag losses while a merchant is open; TSM's csvBuys / csvSales copied once
  from TradeSkillMasterDB at login (`tsm` = when). ForgeLedgerAccount shares the saved file with
  ForgeLedgerDB, so collect() rewrites the file without ForgeLedgerDB (`strip_scans`) instead of
  deleting it, and remembers the rewrite (`kept` in addon.json) so it isn't re-read each poll.
- In-game Crafts page (owner's ask, 1.22.0): Data.lua also holds `ForgeLedgerCrafts`
  (`addon.crafts_lua` from `App._addon_craft_rows`): every Crafts-tab row with the app's own
  numbers (cost, sell, profit, Gold/hr, Make, Profit/day, Sold/day, Sells in, startup, flags known
  / quick / grind) and its reagents "id:n:unit:src". The addon only filters (profession chips =
  the character's professions, or all while a slot is open; Profitable, Can learn by the
  character's skill, Known, Selling, Quick sale, Grindable; search) and sorts by column. Left
  panel: the chosen craft's reagents x Make, or the session shopping list (every shown craft with
  Make > 0). Shows "Sales data by Umbral Market" when Umbral data was used (their terms).
- In-game window (addon 1.1.0: Leveling.lua, UI.lua, Minimap.lua): the app writes Data.lua into
  the addon folder (`addon.leveling_lua`/`write_data`, from `_export_addon_data` when prices or
  leveling settings change; install() never overwrites it). Per profession and rank cap
  (75/150/225/300) it holds `engine.level_choices` (level_route's DP run backwards: best next
  step from every skill), so the addon follows the chain from the character's own skill
  (GetProfessions/GetProfessionInfo give the skill line ids). Routes are written for every Working
  Overtime rank 0-5 (`routes[ot][target]`); the addon reads the character's own rank from its
  Legacy Professions trait tree (C_Traits, tree 1187, node 110290 / spell 1225451, activeRank) and
  falls back to the app's setting. Chips show only professions the character knows, or all of
  them while a primary slot is open (owner's ask, 1.17.0). Trainer-only comes from the app. The shopping list
  checks the bags (C_Item.GetItemCount, refreshed on BAG_UPDATE_DELAYED): a check mark when all of
  a reagent is there, "have/need" when part is; clicking a reagent searches the auction house's
  Buy tab (AuctionHouseFrame.SearchBar:SetSearchText + StartSearch, Blizzard's own path). AH purchases go
  to the mail, so they count too (owner's ask): hooks on C_AuctionHouse.ConfirmCommoditiesPurchase
  + COMMODITY_PURCHASE_SUCCEEDED, and PlaceBid at buyout + AUCTION_HOUSE_PURCHASE_COMPLETED, add to
  per-character ForgeLedgerOptions.bought; bag gains while the mailbox is open take them off
  (dropped after 30 days, mail's lifetime). Chat isn't parsed: the won message has no quantity. The game reads Data.lua only at login or /reload. Minimap button is a plain
  named button on Minimap (EllesmereUI's flyout collects those) plus AddonCompartmentFunc; /forgeledger
  opens the window, and Bindings.xml adds key bindings (Keybindings > AddOns > ForgeLedger; the game
  loads Bindings.xml itself, a new file needs a full game restart). The tests compile every addon file with OBS Studio's lua51.dll when it's installed (1.67.0; ctypes, and code can be run that way with stubbed game calls), but the game's own API still needs testing in game.
- `fl/whatstraining.py`: reads the What's Training addon (MIT) from the owner's Forever install
  (registry InstallPath, D:\Battlenet\World of Warcraft\_forever_ on their PC): its
  `Crafting/Recipes/Camelot` files ("camelot" = Forever's game type) give per spell the learn
  skill, trainer fee, plan item (`teach`), bound plans, faction limits, and rank fees
  (Journeyman 5s @50, Expert 50s @125, Artisan 5g @200). Local files only, nothing downloaded.
  Other addons the owner has (AtlasLootClassic_Crafting, TradeSkillMaster, Auctionator, Questie)
  are in the same AddOns folder if more data is needed.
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
- To try the app on real data without touching the owner's, copy `%APPDATA%\ForgeLedger` to a
  scratch folder and set `FORGELEDGER_HOME` to it. Set `use_umbral` to false in that copy first:
  the owner's app already fetches Umbral hourly, and a second copy would break their terms.
- Keep it to the standard library (no pip installs on the owner's PC).
- Don't scrape **wowfah.com**: its terms forbid automated collection. Linking to it is fine.
- Don't fetch from **Wowhead** either: ZAM's EULA (Section 8, corp.fanbyte.com/legal/terms) bans
  access by "spiders, robots, crawlers, data mining tools", and their staff say scraping is against
  the terms. Links that open Wowhead in the owner's browser are fine (the detail panel has one per
  plan). SeeMeta has no item pages of its own (it links to Wowhead), so Zephras is the plan-source
  data.
- Errors: background jobs log tracebacks to errors.log in the data folder (pythonw has no
  console); automatic jobs (auto-refresh, background data) show failures in the header, not a
  dialog. Check errors.log first when the owner reports an error.
- Recipe data and some endpoint shapes are unofficial for Forever. Fail with a clear message,
  never with silently wrong numbers.

## Open questions / not yet verified on the real PC
- The addon hasn't run in game yet (no Lua here; written against wowfah's working calls). Check
  its first scan: panel placement on the AH window, and why the in-game read (319k) counts more
  auctions than the API (237k).
- Whether Forever's character professions endpoint returns `known_recipes` or only skill levels.
- Whether the scheduled task and the pinned taskbar icon behave on Windows 11 (they were
  written blind).
- Vendor reagents are detected from Zephras's player-recorded "Sold by" lists (base reagents only,
  unlimited-stock sellers, re-checked every 14 days; `store.update_vendor_flags`), priced at
  Blizzard's purchase_price. The Settings list adds to that. The old manual list (Weak/Strong/Elemental Flux, Coal) can be edited in
  Settings.
- Deposits use the classic duration factors (2/8/24 h = ×1/×4/×12 of 5% of vendor price, 5× on
  Blackwater), which players measured but Blizzard hasn't published. Items with no TSM sale rate
  assume 50% of listings sell.
