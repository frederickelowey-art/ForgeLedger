# ForgeLedger

A desktop app that shows which **Blacksmithing** and **Mining** crafts make money on your
WoW Forever auction house. It uses Blizzard's official API for prices and SeeMeta's Forever
recipe pages for required skill levels and plan sources. It's free and doesn't need an addon.

## Setup (one time, about 5 minutes)

1. **Install Python 3.10 or newer** from python.org. On Windows, tick "Add python.exe to PATH".
   tkinter, which the app's window needs, comes with that installer.
2. **Create a Blizzard API client** at https://develop.battle.net/access/clients. Sign in with
   your Battle.net account and click *Create Client*. Any name works; leave the redirect URL
   empty or put `http://localhost`. Copy the **Client ID** and **Client Secret**.
3. Start the app: double-click `Start ForgeLedger.bat` (Windows), or run `python forgeledger.py`.
4. In **Settings**:
   - Paste the client ID and secret.
   - Click **Load houses** and pick your house. Blizzard's API doesn't say which ruleset a house
     belongs to, so use **Find my house**: type an item (for example Thorium Bar) and the lowest
     price you see for it at the Horde auction house in game. Then click **Save settings**.
   - Enter your character's name and surname (for example Hamilcar Valka) and click **Sync from
     Blizzard**. This fills in your Blacksmithing and Mining skill and checks every recipe you
     know. It syncs again on each price update. Your character can take a while to appear in
     Blizzard's API after you log out, and you can still set skills and checkmarks by hand.
5. Click **Update recipes**. This runs once and takes a few minutes, because it reads every
   recipe and item from Blizzard. Then click **Update prices**. Prices refresh roughly once an hour
   on Blizzard's side, and you can set the app to refresh on its own in Settings.

## Demand: what actually sells

Blizzard's API shows what's listed, not what sold. ForgeLedger estimates sales by comparing each
hourly snapshot of your auction house with the previous one:

- A commodity stack that shrank (for example 40 ore down to 10) means 30 units were bought.
- A listing that disappeared counts as sold only if it couldn't have expired in the meantime,
  based on its time-left bucket, and if it was priced like something a buyer would pick.
  Buyers take the cheapest first, so it only counts if nothing cheaper is still listed. For gear,
  that means within 15% of the cheapest listing.
- A cancelled auction that passes both checks still looks like a sale, so treat the numbers as
  good estimates rather than exact counts. Gaps longer than 6 hours between scans are skipped.

The Crafts list shows **Sold/day** and **Avg sold** (the average price things actually sold at
over the last 7 days). The **Selling** filter hides items nobody has bought. The detail panel
shows units sold, the last sale, and how many days of sales are currently listed. In Settings you
can price everything at **Average sold price** instead of the listed market value.

Demand needs a run of scans: about a day before the numbers mean much, and a week for steady
ones. Turn on **Settings → Sales tracking → background collection**. It adds a Windows scheduled
task that scans every 20 minutes even while the app is closed. Its log is `collector.log` in
your AppData folder.

### 7-day history from day one: Umbral Market

Your own scans need time to build up, so ForgeLedger also reads
[Umbral Market](https://umbralmarket.com/forever)'s free WoW Forever price API (no key or
account). It has:

- up to 90 days of daily price history for your auction house. The app uses the last 7 days for
  the detail panel's chart, the 7-day range, and the **7-day average market** pricing option.
- TSM's sales figures for each item: sold per day, the share of listings that sell, and the
  average sale price. These fill **Sold/day** and **Avg sold** until you have a day of your own
  scans. They are averages across the region's houses rather than just yours, so they're a guide.

It refreshes at most once an hour, as part of a price update. You can turn it off in Settings →
Sales tracking. Data by [Umbral Market](https://umbralmarket.com/forever).

(wowfah.com has excellent per-house sales estimates too, but its terms don't allow automated
collection, so ForgeLedger doesn't pull from it. Check items there by hand.)

## Taskbar and icon

On the first start, ForgeLedger offers to add a shortcut with its icon to your Start menu and
desktop. You can also do this from **Settings → Shortcut**. To pin it to the taskbar, right-click
the shortcut and choose **Pin to taskbar**. On Windows 11 that option may be under **Show more
options**. The shortcut starts the app without a console window.

## Using it

- **Crafts** (⚒ in the right-hand bar) lists every recipe with its craft cost, sale price, profit after the 5% Horde AH cut,
  margin, and how many units are listed (more units listed means it sells more easily). Click a
  row to see each reagent's cost and where it comes from:
  - **AH**: bought at the market value.
  - **vendor**: one of the vendor items listed in Settings, at Blizzard's listed vendor price.
  - **craft**: cheaper to make yourself, for example smelting Thorium Ore into bars for an armor
    piece.
- **Plan start-up** is the AH price of the recipe's plan, if you haven't marked the recipe as
  known. **Pay-off crafts** is how many crafts it takes for profits to cover the plan. Profit / craft
  doesn't include the plan, because you only buy it once. "not on AH" means the plan exists but
  nobody is selling it right now. Recipes you mark as known show "owned" and cost nothing to start.
- **Recipes** lists every Forever Blacksmithing and Mining recipe with its required skill, where
  it's learned, the plan's current AH price, and its reagents. Double-click a
  recipe to mark it as known. Then tick **Only recipes I know** on the Crafts tab. **Export CSV**
  saves the whole list.
- "Market value" is the average of the cheapest 15% of units listed. This is the same idea TSM
  uses, and it ignores a single cheap listing or obviously overpriced ones. You can switch to
  *Lowest listing* in Settings.

## Updating

Your settings, recipes, known-recipe checkmarks and price history are stored in your AppData
folder, separate from the program, so updating never loses anything.

- **From a file:** go to Settings → **Install update from file…** and pick the new
  ForgeLedger.zip. You don't need to unzip it. The app installs the update and restarts.
- **From GitHub (the normal way):** the app checks
  [frederickelowey-art/ForgeLedger](https://github.com/frederickelowey-art/ForgeLedger) at
  start-up by reading its `VERSION` file. When there's a newer version, an **Update** button
  appears in the header, and one click installs it. If the repo is private, add a fine-grained
  token with read-only Contents access in Settings → Updates.

**Releasing a change:** commit it, raise the number in `VERSION`, and push to `main`.

## Things to know

- Listing deposits are **not** included in profit.
- The game doesn't say at what skill a trainer starts teaching a recipe. For trainer recipes the
  app shows an estimate with a ~ (for example ~110): the latest point you could learn it, so the
  real requirement is that number or lower.
- The vendor reagent list (Weak Flux, Strong Flux, Coal, Elemental Flux) is a starting guess. If
  Forever sells something differently, edit the list in Settings.
- Blizzard hasn't officially documented its Forever API. If Blizzard changes it, the app shows an
  error instead of wrong numbers.
- Your data is stored in `%APPDATA%\ForgeLedger` on Windows (`~/.forgeledger` elsewhere), and
  includes your Blizzard client secret, so don't share that folder.

## Files

- `forgeledger.py`: the app window
- `fl/blizzard.py`: Blizzard API client (Forever rulesets and auction houses, recipes, items)
- `fl/seemeta.py`: reads skill levels and recipe sources from SeeMeta
- `fl/engine.py`: price math, including make-vs-buy
- `fl/store.py`: settings and the local recipe and price files
- `fl/ui.py`: the dark theme and widgets
- `fl/updater.py`: in-place updates from a zip or GitHub
- `fl/veins.py`: every vein mined with its layer (`python -m fl.veins`)
- `fl/orespots.py`: where players saw ore in WoW Forever. Data from [ForeverDB.net](https://foreverdb.net) (GPL-3.0; its
  Classic spawn points are not read), [Efficient Games](https://efficient.games) (EG Link output, CC BY 4.0) and
  [Everloot](https://everloot.app) (CC BY-SA 4.0), downloaded by the app
- `fl/tkgg.py`, `fl/everlook.py`: the hours your own scans missed: sales from
  [auctionhouse.tk.gg](https://auctionhouse.tk.gg), prices from [EverlookDB](https://everlookdb.com)
- `fl/umbral.py`: Umbral Market API (7-day history, TSM sales data)
- `fl/collector.py`: background price collection (`forgeledger.py --collect`)
- `fl/shortcut.py`: Start menu and desktop shortcuts on Windows
- `assets/`: the app icon
- `VERSION`: the version number the updater compares
- `tests/`: offline tests (`python -m unittest discover tests`)
