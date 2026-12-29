-- ForgeLedger: reads every auction on the house with the game's whole-house read and keeps, per item, the
-- price ladder (each unit price with the units and auctions at it) for the ForgeLedger desktop app.
--
-- Never kept: sellers, bidders or auction ids. Only buyouts count; bid-only auctions are skipped.
--
-- The game writes an addon's saved data only on /reload, logout or quit. The app picks the file up then,
-- deletes it, and writes the time of the newest scan it took into Collected.lua; at the next load this
-- addon drops every scan up to that time, so the scans only live on in the app's folder.
--
-- Reading: when another addon (wowfah Ledger's auto-scan) asks for a whole-house read, this one reads the
-- same answer, so the two never fight over the game's 15-minute limit. Without one, it asks for a read
-- itself when the auction house opens and every 15 minutes while it stays open (/forgeledger auto off).

local _, ns = ...

local GAP = 15 * 60       -- the game allows one whole-house read every 15 minutes
local STEP = 2500         -- auctions read per frame, so the game never stalls
local KEEP = 6            -- scans kept until the app collects them (a full read is about 1-2 MB of text, a browse less)
local ANSWER = 300        -- a whole-house answer counts only this long after someone asked for it (1.49.1)
local MIN_APART = 120     -- two answers closer than this are the same read seen twice

local browsing, browseFinish   -- the browse scan in hand, and its end (defined with it, further down; 1.48.0)
local reading             -- the read in hand: { t, n, at, read, items = { [item id] = { [unit] = { units, auctions } } } }
local lastRead = 0
local open, turn = false, 0
local asking              -- GetTime() of a whole-house request the game hasn't answered yet (1.58.0)
local lastUse = 0         -- GetTime() of the last search, post, purchase or cancel at the auction house
local QUIET = 20          -- the scan by itself starts only after this many seconds without one
local PATIENCE = 90       -- a request unanswered this long is given up
local panel

local function say(msg) print("|cffd4a017ForgeLedger|r: " .. msg) end

local function num(n)
  if BreakUpLargeNumbers then return BreakUpLargeNumbers(n) end
  return tostring(n)
end

local function opts()
  ForgeLedgerOptions = ForgeLedgerOptions or {}
  if ForgeLedgerOptions.autoScan == nil then ForgeLedgerOptions.autoScan = true end
  return ForgeLedgerOptions
end

local function db()
  ForgeLedgerDB = ForgeLedgerDB or {}
  ForgeLedgerDB.v = 1
  ForgeLedgerDB.scans = ForgeLedgerDB.scans or {}
  return ForgeLedgerDB
end

-- when a whole-house read was last asked for. Also kept in ForgeLedgerAccount: the app removes ForgeLedgerDB from the
-- saved file, so after a logout the 15 minutes were forgotten and the game was asked too early (1.58.0)
local function askedAt()
  local a = ns.acct and ns.acct() or nil
  return math.max(db().askedAt or 0, a and tonumber(a.scanAsked) or 0)
end

-- seconds a whole-house request has been waiting for the game's answer, else nil. Until it comes (about 40 s on
-- 21 Dec) the auction house answered no other search.
function ns.ScanAsking() return asking and GetTime() - asking or nil end

if C_AuctionHouse and hooksecurefunc then
  for _, fn in ipairs({ "SendBrowseQuery", "SendSearchQuery", "SendSellSearchQuery", "PostItem", "PostCommodity",
                        "StartCommoditiesPurchase", "PlaceBid", "CancelAuction" }) do
    if C_AuctionHouse[fn] then hooksecurefunc(C_AuctionHouse, fn, function() lastUse = GetTime() end) end
  end
end

-- another addon reads the whole house by itself: read its answers instead of asking for our own, since
-- the game allows one read per 15 minutes and a second request would leave theirs waiting forever.
-- wowfah Ledger with auto-scan on; Auctionator only with its "replicate scan" option ticked (by default
-- it pages through ordinary searches, which have no 15-minute limit).
local function othersScan()
  if type(WowfahLedgerDB) == "table" and WowfahLedgerDB.autoScan == true then return "wowfah Ledger" end
  local cfg = Auctionator and Auctionator.Config
  if cfg and cfg.Get and cfg.Options and cfg.Options.REPLICATE_SCAN and cfg.Options.AUTOSCAN then
    local ok, rep, autoOn = pcall(function() return cfg.Get(cfg.Options.REPLICATE_SCAN), cfg.Get(cfg.Options.AUTOSCAN) end)
    if ok and rep and autoOn then return "Auctionator" end
  end
  return nil
end

-- scans not yet written to disk: the ones loaded at login / reload are in the saved file already, waiting only for
-- the app to take them, so they don't count (1.49.1, owner: after Send the status said a scan was still waiting)
-- over KEEP: drop the oldest scan already on disk first, else the oldest
local function trimScans(d)
  while #d.scans > KEEP do
    local drop = 1
    for i, s in ipairs(d.scans) do if s.saved then drop = i; break end end
    table.remove(d.scans, drop)
  end
end

local function waiting()
  local n = 0
  for _, s in ipairs(db().scans) do if not s.saved then n = n + 1 end end
  if n == 0 then return "" end
  return string.format(" %d scan%s wait%s for the app: log out, or press Send.", n, n == 1 and "" or "s", n == 1 and "s" or "")
end

local function setStatus(text)
  ns.scanStatus = text
  if panel then panel.status:SetText(text) end
  if ns.OnScanStatus then pcall(ns.OnScanStatus, text) end     -- the ForgeLedger auction window's header
end

local function idleStatus()
  if reading then return end
  local text
  if lastRead > 0 then
    text = "Read the house at " .. date("%H:%M", lastRead) .. "."
  elseif othersScan() then
    text = "Reads the house when " .. othersScan() .. " scans."
  elseif opts().autoScan then
    text = "Reads the house once you pause here for " .. QUIET .. " s."
  else
    text = "Press Scan to read the house."
  end
  setStatus(text .. waiting())
end

-- Which auction house is open (1.43.0, owner's question): the neutral houses (Booty Bay, Gadgetzan,
-- Everlook; Blizzard's API calls Forever's one "Blackwater") are a separate market with a 15% cut. Their
-- auctioneers are goblins with no faction, while the Horde and Alliance auctioneers belong to their
-- faction, so UnitFactionGroup("npc") at AUCTION_HOUSE_SHOW tells them apart when it answers; otherwise the
-- zone does. A neutral read is saved as faction "Neutral" (the app skips it) and leaves the in-game
-- cheapest prices and daily lows alone.
local NEUTRAL_ZONES = { ["Booty Bay"] = true, ["Gadgetzan"] = true, ["Everlook"] = true }
local houseFaction
local function detectHouse()
  local f = UnitExists("npc") and UnitFactionGroup("npc") or nil
  if f == "Horde" or f == "Alliance" or f == "Neutral" then
    houseFaction = f
  else                                           -- no answer: go by where the player stands
    local z = GetSubZoneText and GetSubZoneText() or ""
    local zone = GetZoneText and GetZoneText() or ""
    houseFaction = (NEUTRAL_ZONES[z] or NEUTRAL_ZONES[zone]) and "Neutral" or UnitFactionGroup("player")
  end
  return houseFaction
end
function ns.HouseFaction() return houseFaction or UnitFactionGroup("player") end
function ns.AtNeutral() return houseFaction == "Neutral" end
function ns.AuctionCut() return houseFaction == "Neutral" and 0.15 or 0.05 end

-- the cheapest listing of every item at its latest read, kept across reloads (owner's ask, 1.29.0) in
-- ForgeLedgerAccount.cheapest = { t = time of the latest read, items = { [id] = "unit:units:time" } }:
-- the tooltip shows it with how long ago it was read. Items not listed at a read keep their older entry
-- (the tooltip says so); entries older than 30 days go.
local function keepCheapest(t, items)
  local a = ns.acct and ns.acct() or nil
  if not a then return end
  local c = a.cheapest or { items = {} }
  a.cheapest = c
  c.items = c.items or {}
  c.t = t
  for id, ladder in pairs(items) do
    local unit, units = ladder:match("^(%d+):(%d+)")
    if unit then c.items[id] = unit .. ":" .. units .. ":" .. t end
  end
  for id, e in pairs(c.items) do
    local et = tonumber(e:match(":(%d+)$"))
    if not et or t - et > 30 * 86400 then c.items[id] = nil end
  end
  -- the cheapest price levels at that read, for the Market page away from the auction house (owner's ask,
  -- 1.42.0): "unit:units:auctions,..." up to 8 levels; gone with the item's cheapest entry
  c.ladder = c.ladder or {}
  for id, ladder in pairs(items) do
    local parts, n = {}, 0
    for e in ladder:gmatch("[^,]+") do
      n = n + 1
      if n > 8 then break end
      parts[n] = e
    end
    c.ladder[id] = table.concat(parts, ",")
  end
  for id in pairs(c.ladder) do if not c.items[id] then c.ladder[id] = nil end end
end

-- the lowest price of every item per day, kept in game like Auctionator's price database (owner's ask,
-- 1.41.0; another exception to "scans only in the app folder", like `cheapest`): ForgeLedgerAccount.daily =
-- { [id] = "day:unit:units,..." } newest first, day = unix day start (UTC, as the app's), 21 days. Filled by
-- every whole-house read and by the auction window's searches (ns.RecordPrice).
local DAYS_KEPT = 21
local function dailyTable()
  local a = ns.acct and ns.acct() or nil
  if not a then return nil end
  a.daily = a.daily or {}
  return a.daily
end

local function recordDay(d, id, unit, units, today)
  local s = d[id]
  if not s then d[id] = today .. ":" .. unit .. ":" .. (units or 0); return end
  local first, rest = s:match("^([^,]*),?(.*)$")
  local fd, fu = first:match("^(%d+):(%d+)")
  if tonumber(fd) == today then
    if unit < tonumber(fu) then d[id] = today .. ":" .. unit .. ":" .. (units or 0) .. (rest ~= "" and ("," .. rest) or "") end
    return
  end
  -- a new day: put it first, drop days past the window
  local keep, n, oldest = { today .. ":" .. unit .. ":" .. (units or 0) }, 1, today - (DAYS_KEPT - 1) * 86400
  for e in s:gmatch("[^,]+") do
    local ed = tonumber(e:match("^(%d+)"))
    if ed and ed >= oldest and n < DAYS_KEPT then keep[#keep + 1] = e; n = n + 1 end
  end
  d[id] = table.concat(keep, ",")
end

function ns.RecordPrice(id, unit, units)
  if not (id and unit and unit > 0) or ns.AtNeutral() then return end
  local d = dailyTable()
  if not d then return end
  recordDay(d, id, math.floor(unit), units, math.floor(time() / 86400) * 86400)
end

local function keepDaily(t, items)
  local d = dailyTable()
  if not d then return end
  local today = math.floor(t / 86400) * 86400
  for id, ladder in pairs(items) do
    local unit, units = ladder:match("^(%d+):(%d+)")
    if unit then recordDay(d, id, tonumber(unit), tonumber(units), today) end
  end
  -- items not seen for the whole window go
  local oldest = today - (DAYS_KEPT - 1) * 86400
  for id, s in pairs(d) do
    local fd = tonumber(s:match("^(%d+)"))
    if not fd or fd < oldest then d[id] = nil end
  end
end

-- Auctionator's price database, copied once (owner's ask, 1.41.1): Auctionator.Database.db, as Auctionator
-- loads it, is { [key] = { l = {[day] = lowest low}, h = {[day] = highest low}, a = {[day] = most listed} } },
-- key the item id (or "gr:id:..." for gear), day counted from 1 Jan 2020 local time. Each day merges with ours,
-- the lower price kept; 21 days at most. Done in batches so login doesn't stutter.
local function importAuctionator()
  local a = ns.acct and ns.acct() or nil
  local adb = Auctionator and Auctionator.Database and Auctionator.Database.db
  local day0 = Auctionator and Auctionator.Constants and Auctionator.Constants.SCAN_DAY_0
  if not a or a.auctionatorDaily or type(adb) ~= "table" or not day0 then return end
  local d = dailyTable()
  local oldest = (math.floor(time() / 86400) - (DAYS_KEPT - 1)) * 86400
  local keys = {}
  for k in pairs(adb) do keys[#keys + 1] = k end
  local i, items, days = 1, 0, 0
  local function batch()
    local stop = math.min(#keys, i + 499)
    for j = i, stop do
      local k = keys[j]
      local e = adb[k]
      local id = tonumber(k) or tonumber(tostring(k):match("^gr:(%d+)"))
      if id and type(e) == "table" and type(e.h) == "table" then
        -- ours and theirs, by UTC day start
        local merged = {}
        for ent in (d[id] or ""):gmatch("[^,]+") do
          local ed, eu, en = ent:match("^(%d+):(%d+):(%d+)")
          if ed then merged[tonumber(ed)] = { tonumber(eu), tonumber(en) } end
        end
        local added = false
        for dk, high in pairs(e.h) do
          local low = (e.l and e.l[dk]) or high
          local n = e.a and e.a[dk] or 0
          local day = math.floor((day0 + (tonumber(dk) or 0) * 86400 + 43200) / 86400) * 86400
          if day >= oldest and tonumber(low) then
            local cur = merged[day]
            if not cur or low < cur[1] then merged[day] = { low, n }; added = true; days = days + 1 end
          end
        end
        if added then
          local order = {}
          for day in pairs(merged) do order[#order + 1] = day end
          table.sort(order, function(x, y) return x > y end)
          local parts = {}
          for m = 1, math.min(#order, DAYS_KEPT) do
            local x = merged[order[m]]
            parts[m] = order[m] .. ":" .. x[1] .. ":" .. (x[2] or 0)
          end
          d[id] = table.concat(parts, ",")
          items = items + 1
        end
      end
    end
    i = stop + 1
    if i <= #keys then
      C_Timer.After(0, batch)
    else
      a.auctionatorDaily = time()
      say(string.format("copied Auctionator's price history: %d days of prices for %d items.", days, items))
    end
  end
  batch()
end

function ns.Daily(id)
  local d = ForgeLedgerAccount and ForgeLedgerAccount.daily
  return d and d[id]
end

local function finish()
  local r = reading
  reading = nil
  local items, kinds = {}, 0
  for id, ladder in pairs(r.items) do
    local prices = {}
    for p in pairs(ladder) do prices[#prices + 1] = p end
    table.sort(prices)
    local parts = {}
    for i, p in ipairs(prices) do
      local s = ladder[p]
      parts[i] = p .. ":" .. s[1] .. ":" .. s[2]
    end
    items[id] = table.concat(parts, ",")
    kinds = kinds + 1
  end
  local d = db()
  local house = r.house or UnitFactionGroup("player")
  d.scans[#d.scans + 1] = { t = r.t, realm = GetRealmName(), faction = house,
                            player = UnitFactionGroup("player"), n = r.n, read = r.read, items = items }
  trimScans(d)
  lastRead = r.t
  d.lastRead = r.t
  if house ~= "Neutral" then
    keepCheapest(r.t, items)
    keepDaily(r.t, items)
  end
  -- every item's name, for the Market page's search and the app (ledger.json names)
  local acc = ns.acct and ns.acct()
  if acc then
    acc.names = acc.names or {}
    for id, name in pairs(r.names) do acc.names[id] = name end
  end
  say(string.format("read %s auctions (%s items)%s.%s", num(r.read), num(kinds),
    house == "Neutral" and " at a neutral auction house: kept apart from your faction's prices" or "", waiting()))
  idleStatus()
  if ns.OnScan then pcall(ns.OnScan) end
end

local function step()
  local r = reading
  if not r then return end
  local stop = math.min(r.n, r.at + STEP)
  for i = r.at, stop - 1 do                      -- the game numbers these from nought
    local name, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, _, id = C_AuctionHouse.GetReplicateItemInfo(i)
    if id and id > 0 and name and name ~= "" then r.names[id] = name end
    if id and id > 0 and count and count > 0 and buyout and buyout > 0 then
      local unit = math.floor(buyout / count + 0.5)
      local ladder = r.items[id]
      if not ladder then ladder = {}; r.items[id] = ladder end
      local s = ladder[unit]
      if s then s[1] = s[1] + count; s[2] = s[2] + 1 else ladder[unit] = { count, 1 } end
      r.read = r.read + 1
    end
  end
  r.at = stop
  setStatus(string.format("Reading %s of %s auctions...", num(r.at), num(r.n)))
  if r.at >= r.n then finish() else C_Timer.After(0, step) end
end

local function onReplicate()
  -- the game keeps the last answer and sends REPLICATE_ITEM_LIST_UPDATE again (item names arriving, a reload at
  -- the auction house); lastRead lives in the saved data so a reload doesn't forget it, and an answer counts only
  -- shortly after a read was asked for, by us or by another addon (1.49.1: a reload made the same answer a new scan)
  lastRead = math.max(lastRead, db().lastRead or 0)
  if reading or time() - lastRead < MIN_APART then return end
  if not othersScan() and time() - askedAt() > ANSWER then return end
  local n = C_AuctionHouse.GetNumReplicateItems() or 0
  if n == 0 then return end
  reading = { t = time(), n = n, at = 0, read = 0, items = {}, names = {}, house = ns.HouseFaction() }
  step()
end

local function ask(clicked)
  if not (C_AuctionHouse and C_AuctionHouse.ReplicateItems) then
    say("this game does not offer a whole-house read.")
    return
  end
  if not open then
    if clicked then say("open the auction house first.") end
    return
  end
  if reading then return end
  if browsing then
    if clicked then say("a browse scan is running; press Browse to stop it first.") end
    return
  end
  if asking then
    if clicked then say("the game is still working on the last scan request.") end
    return
  end
  local wait = GAP - (time() - askedAt())
  if wait > 0 then
    if clicked then say(string.format("the game allows one read every 15 minutes. Wait %d min.", math.ceil(wait / 60))) end
    return
  end
  db().askedAt = time()
  local a = ns.acct and ns.acct() or nil
  if a then a.scanAsked = db().askedAt end
  local mine = GetTime()
  asking = mine
  setStatus("Scan asked for: searches wait until the game answers...")
  C_AuctionHouse.ReplicateItems()
  C_Timer.After(PATIENCE, function()
    if asking ~= mine then return end
    asking = nil
    setStatus("The game didn't answer the scan." .. waiting())
  end)
end

-- by itself, every 15 minutes while the auction house is open, but only once it has been left alone for QUIET s
-- (1.58.0, owner: every item on the Sell page sat on "Searching..."; the scan asked for 3 s after opening held them)
local function auto()
  turn = turn + 1
  local mine = turn
  if not (open and opts().autoScan) or othersScan() then return end
  local quiet = QUIET - (GetTime() - lastUse)
  if quiet <= 0 then ask(false) end
  local wait = math.max(5, GAP - (time() - askedAt()) + 1, quiet)
  C_Timer.After(wait, function() if mine == turn then auto() end end)
end

local function send()
  if reading then say("wait for the read to finish.") return end
  if browsing then browseFinish(true) end        -- keep what the browse scan read so far (a reload would lose it)
  local fresh = 0
  for _, s in ipairs(db().scans) do if not s.saved then fresh = fresh + 1 end end
  if fresh == 0 then
    say(#db().scans > 0 and "nothing new to send: the scans here are in the saved file already; the app takes them from there."
        or "nothing to send yet.")
    return
  end
  ReloadUI()     -- the game writes saved data on a reload; the app picks it up from there
end

local function button(parent, text, width, onClick)
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetSize(width, 20)
  b:SetText(text)
  b:SetScript("OnClick", onClick)
  return b
end

local function makePanel()
  if panel then return end
  local parent = AuctionHouseFrame or AuctionFrame or UIParent
  panel = CreateFrame("Frame", nil, parent)
  panel:SetSize(420, 22)
  if parent == UIParent then panel:SetPoint("TOP", 0, -10)
  else panel:SetPoint("BOTTOMRIGHT", parent, "TOPRIGHT", -4, 2) end
  local sendB = button(panel, "Send", 52, send)
  sendB:SetPoint("RIGHT")
  sendB:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText("Send to ForgeLedger")
    GameTooltip:AddLine("Reloads the interface, which makes the game save the scans so the app can take them. Logging out does the same.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  sendB:SetScript("OnLeave", function() GameTooltip:Hide() end)
  local scanB = button(panel, "Scan", 52, function() ask(true) end)
  scanB:SetPoint("RIGHT", sendB, "LEFT", -4, 0)
  local browseB = button(panel, "Browse", 60, function() ns.BrowseScan() end)
  browseB:SetPoint("RIGHT", scanB, "LEFT", -4, 0)
  local label = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  label:SetPoint("RIGHT", browseB, "LEFT", -6, 0)
  label:SetText("|cffd4a017ForgeLedger|r")
  panel.status = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  panel.status:SetPoint("RIGHT", label, "LEFT", -6, 0)
  panel.status:SetJustifyH("RIGHT")
  if parent == UIParent then
    panel:Hide()
  end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("AUCTION_HOUSE_SHOW")
frame:RegisterEvent("AUCTION_HOUSE_CLOSED")
frame:RegisterEvent("REPLICATE_ITEM_LIST_UPDATE")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:SetScript("OnEvent", function(_, event, arg)
  if event == "PLAYER_ENTERING_WORLD" then
    frame:UnregisterEvent("PLAYER_ENTERING_WORLD")
    C_Timer.After(10, function() pcall(importAuctionator) end)     -- once Auctionator has decoded its database
    return
  end
  if event == "ADDON_LOADED" and arg == "ForgeLedger" then
    -- scans the app has already taken (it says so in Collected.lua) are dropped here
    local taken = tonumber(ForgeLedgerCollected) or 0
    local keep = {}
    for _, s in ipairs(db().scans) do
      if (tonumber(s.t) or 0) > taken then keep[#keep + 1] = s end
    end
    -- what's left was loaded from the saved file: on disk already, the app takes it from there
    for _, s in ipairs(keep) do s.saved = true end
    db().scans = keep
    -- the same for recorded crafts (Leveling.lua): "t:spell:line:before:after:difficulty:overtime"
    local crafts = {}
    for _, c in ipairs(type(db().crafts) == "table" and db().crafts or {}) do
      if (tonumber(tostring(c):match("^(%d+)")) or 0) > taken then crafts[#crafts + 1] = c end
    end
    db().crafts = crafts
    -- and for mined veins (Minimap.lua): "first swing:last swing:..."
    local veins = {}
    for _, v in ipairs(type(db().veins) == "table" and db().veins or {}) do
      if (tonumber(tostring(v):match("^%d+:(%d+)")) or 0) > taken then veins[#veins + 1] = v end
    end
    db().veins = veins
    -- ended farming sessions (Farm.lua) the app has taken: the same, by their end time
    local farm = {}
    for _, f in ipairs(type(db().farm) == "table" and db().farm or {}) do
      if type(f) == "table" and (tonumber(f.t1) or 0) > taken then farm[#farm + 1] = f end
    end
    db().farm = farm
    opts()
  elseif event == "AUCTION_HOUSE_SHOW" then
    open = true
    detectHouse()
    if houseFaction == "Neutral" then say("neutral auction house: its prices are kept apart from your faction's, and the cut here is 15%.") end
    C_Timer.After(0.1, function()               -- after the game has built its auction window
      makePanel()
      if panel:GetParent() == UIParent then panel:Show() end
      idleStatus()
    end)
    lastUse = GetTime()
    C_Timer.After(3, auto)                      -- starts the wait for a quiet moment
  elseif event == "AUCTION_HOUSE_CLOSED" then
    open = false
    asking = nil
    if browsing then browseFinish(true) end
    houseFaction = nil
    turn = turn + 1
    if reading then
      reading = nil
      say("the auction house closed before the read finished.")
    end
    if panel and panel:GetParent() == UIParent then panel:Hide() end
  elseif event == "REPLICATE_ITEM_LIST_UPDATE" then
    local was = asking
    asking = nil
    onReplicate()
    if was and not reading and not browsing then idleStatus() end
  end
end)

SLASH_FORGELEDGER1 = "/forgeledger"
SLASH_FORGELEDGER2 = "/fled"
SlashCmdList.FORGELEDGER = function(msg)
  msg = strlower(strtrim(msg or ""))
  if msg == "" then
    if ns.Toggle then ns.Toggle() end
  elseif msg == "scan" then ask(true)
  elseif msg == "send" then send()
  elseif msg == "auto on" or msg == "auto off" then
    opts().autoScan = msg == "auto on"
    say("reading by itself is " .. (opts().autoScan and "on" or "off") .. ".")
  elseif msg == "overtime" then
    for _, l in ipairs(ns.OvertimeReport and ns.OvertimeReport() or { "not loaded" }) do
      DEFAULT_CHAT_FRAME:AddMessage("|cffe8b64cForgeLedger|r " .. l)
    end
  elseif msg == "sell" or msg == "auction" then
    if ns.ShowAuctionSafe then ns.ShowAuctionSafe() else say("the Sell / Cancel window (Auction.lua) didn't load: restart the game fully, or turn on Lua errors (/console scriptErrors 1) and /reload to see why.") end
  elseif msg == "helper" then
    opts().helper = opts().helper == false
    say("the bank / mail / vendor helper is " .. (opts().helper and "on" or "off") .. ".")
    if ns.RefreshHelper then pcall(ns.RefreshHelper) end
  elseif msg == "farm" or msg:match("^farm ") then
    if ns.FarmCommand then ns.FarmCommand(strtrim(msg:sub(5))) end
  elseif msg == "sellcheck" or msg:match("^sellcheck ") then
    if ns.SellCheck then ns.SellCheck(strtrim(msg:sub(10))) end
  elseif msg == "ahtrace" then
    ns.TraceAH(not ns.ahTrace)
  elseif msg == "ore" then
    opts().ore = opts().ore == false
    say("ore spots on the minimap are " .. (opts().ore and "on" or "off") .. (ns.OreCount and
        " (" .. ns.OreCount() .. " recorded)" or "") .. ".")
    if ns.RefreshOre then ns.RefreshOre() end
  elseif msg == "veins" then
    if ns.VeinReport then ns.VeinReport() end
  elseif msg == "route" or msg == "routes" then
    ns.Toggle("routes")
  elseif msg == "range" or msg:match("^range ") then
    if ns.OreRange then ns.OreRange(strtrim(msg:sub(6))) end
  elseif msg == "skillup" then
    opts().skillup = opts().skillup == false
    say("the Skill up panel in the profession window is " .. (opts().skillup and "on" or "off") .. ".")
    if ns.RefreshSkillUp then ns.RefreshSkillUp() end
  elseif msg == "tooltip" then
    opts().tooltip = opts().tooltip == false
    say("item tooltips are " .. (opts().tooltip and "on" or "off") .. ".")
  else
    say("/forgeledger (window) | scan | send | auto on | auto off | tooltip | skillup | ore | veins | range | routes | helper | overtime | sell | sellcheck | farm | ahtrace." .. waiting())
  end
end

-- for the window (UI.lua)
ns.say, ns.num, ns.opts, ns.waiting, ns.db = say, num, opts, waiting, db

-- /forgeledger ahtrace (1.47.0, to find why some auction house searches hang): prints every auction house query,
-- with the addon or Blizzard file that sent it, and the answers and throttle events that follow. Off by default and
-- after a /reload.
local AH_CALLS = { "SendBrowseQuery", "SendSearchQuery", "SendSellSearchQuery", "ReplicateItems", "QueryOwnedAuctions",
                   "RequestMoreBrowseResults", "RequestMoreCommoditySearchResults", "RequestMoreItemSearchResults" }
local AH_EVENTS = { "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
                    "COMMODITY_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_UPDATED", "REPLICATE_ITEM_LIST_UPDATE",
                    "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT", "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED",
                    "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED", "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED",
                    "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "AUCTION_HOUSE_SHOW_ERROR", "AUCTION_HOUSE_SHOW_NOTIFICATION",
                    "OWNED_AUCTIONS_UPDATED" }
local traceFrame, hooked
local function tsay(m)
  DEFAULT_CHAT_FRAME:AddMessage(string.format("|cff5c5c63%.1f|r |cffe8b64cAH|r %s", GetTime() % 1000, m))
end
local function caller()
  -- the Lua files on the stack, e.g. "Blizzard_AuctionHouseUI/...", "ForgeLedger/Auction.lua:261" (lines 5xx of
  -- ForgeLedger.lua are this trace's own hook and are left out)
  local out = {}
  for line in (debugstack and debugstack(2, 4, 0) or ""):gmatch("[^\n]+") do
    local f = line:match("AddOns[/\\]([^%]\"]-%.lua:%d+)") or line:match("([%w_]+%.lua:%d+)")
    if f and not f:find("ForgeLedger.lua:" .. "5", 1, true) then out[#out + 1] = f:gsub("\\", "/") end
  end
  return #out > 0 and table.concat(out, " < ") or "?"
end
local function keyText(a)
  if type(a) == "table" then
    if a.itemID then return "item " .. a.itemID .. (C_Item.GetItemNameByID and (" " .. (C_Item.GetItemNameByID(a.itemID) or "")) or "") end
    if a.searchString then return '"' .. a.searchString .. '"' end
  end
  return a ~= nil and tostring(a) or ""
end
function ns.TraceAH(on)
  ns.ahTrace = on
  if on and not hooked and C_AuctionHouse then
    hooked = true
    for _, fn in ipairs(AH_CALLS) do
      if C_AuctionHouse[fn] then
        hooksecurefunc(C_AuctionHouse, fn, function(a)
          if ns.ahTrace then
            local ready = C_AuctionHouse.IsThrottledMessageSystemReady and C_AuctionHouse.IsThrottledMessageSystemReady()
            tsay(fn .. " " .. keyText(a) .. "  |cff8b8b93from " .. caller() .. (ready and "" or ", throttled") .. "|r")
          end
        end)
      end
    end
    traceFrame = CreateFrame("Frame")
    for _, e in ipairs(AH_EVENTS) do pcall(traceFrame.RegisterEvent, traceFrame, e) end
    traceFrame:SetScript("OnEvent", function(_, e, a)
      if ns.ahTrace then tsay("|cff8b8b93" .. e:gsub("AUCTION_HOUSE_", "") .. "|r " .. keyText(a)) end
    end)
  end
  say("auction house trace is " .. (on and "on: search as usual, and the queries and answers show in chat. "
    .. "/forgeledger ahtrace again to stop." or "off."))
end

-- Forever opens and closes the mailbox, bank and vendors with PLAYER_INTERACTION_MANAGER_FRAME_SHOW / HIDE
-- (as retail does; TSM listens to those on Forever); MAIL_CLOSED and the like may never come. Each event
-- handler passes its event through this: the interaction events become the old names, nil if unrelated.
local PI = Enum and Enum.PlayerInteractionType or {}
local OPENED = { [PI.MailInfo or -1] = "MAIL_SHOW", [PI.Banker or -2] = "BANKFRAME_OPENED",
                 [PI.CharacterBanker or -3] = "BANKFRAME_OPENED", [PI.Merchant or -4] = "MERCHANT_SHOW" }
local CLOSED = { [PI.MailInfo or -1] = "MAIL_CLOSED", [PI.Banker or -2] = "BANKFRAME_CLOSED",
                 [PI.CharacterBanker or -3] = "BANKFRAME_CLOSED", [PI.Merchant or -4] = "MERCHANT_CLOSED" }
function ns.Interaction(event, kind)
  if event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" then return OPENED[kind] end
  if event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then return CLOSED[kind] end
  return event
end

-- the cheapest listing of an item in this session's newest whole-house read: unit copper, units at
-- that price, and when it was read (nil when no read has it)
-- the cheapest listing at the latest in-game read that had the item: unit price, units, when it was read,
-- and when the latest read of all was (later than the item's when it wasn't listed then)
function ns.LiveMin(id)
  local c = ForgeLedgerAccount and ForgeLedgerAccount.cheapest
  local e = c and c.items and c.items[id]
  if not e then return nil end
  local unit, units, t = e:match("^(%d+):(%d+):(%d+)$")
  if not unit then return nil end
  return tonumber(unit), tonumber(units), tonumber(t), c.t
end
-- ------------------------------------------------------------------ browse scan (owner's ask, 1.48.0)
-- A manual scan with no 15-minute limit, as Auctionator does without its replicate option: an empty search that
-- pages through every item on the house. Per item it only gives the cheapest price and how many are listed (no
-- price levels above the cheapest); the app puts those over the last whole-house read's ladder. Saved as a scan
-- with kind "browse", items "cheapest:units:1"; a neutral house is kept apart as for whole-house reads.
-- browsing = { t, house, pages, n, keys, items = { [id] = { min, units } } } (declared at the top)

local function browseRead()
  local b = browsing
  if not b then return end
  for _, r in ipairs(C_AuctionHouse.GetBrowseResults() or {}) do
    local id, p, q = r.itemKey and r.itemKey.itemID, r.minPrice, r.totalQuantity
    if id and p and p > 0 and q and q > 0 then
      local e = b.items[id]
      -- one result per item key (gear of several item levels has several): cheapest of them, units added up
      local k = id .. ":" .. (r.itemKey.itemLevel or 0) .. ":" .. (r.itemKey.itemSuffix or 0)
      if not b.keys[k] then
        b.keys[k] = true
        if e then e[1] = math.min(e[1], p); e[2] = e[2] + q else b.items[id] = { p, q }; b.n = b.n + 1 end
      end
    end
  end
end

browseFinish = function(stopped)
  local b = browsing
  browsing = nil
  if not b then return end
  if b.n == 0 then
    say(stopped and "browse scan stopped." or "the browse scan found nothing.")
    idleStatus()
    return
  end
  local items, units = {}, 0
  for id, e in pairs(b.items) do
    items[id] = e[1] .. ":" .. e[2] .. ":1"
    units = units + e[2]
  end
  local d = db()
  d.scans[#d.scans + 1] = { t = b.t, kind = "browse", realm = GetRealmName(), faction = b.house,
                            player = UnitFactionGroup("player"), n = b.n, read = units, items = items,
                            partial = stopped or nil }
  trimScans(d)
  if b.house ~= "Neutral" then keepDaily(b.t, items) end
  say(string.format("browse scan%s: %s items, %s units listed (cheapest of each)%s.%s",
    stopped and " (stopped part way)" or "", num(b.n), num(units),
    b.house == "Neutral" and ", at a neutral auction house: kept apart" or "", waiting()))
  idleStatus()
  if ns.OnScan then pcall(ns.OnScan) end
end

local function browseMore()
  local b = browsing
  if not b then return end
  if not open then browseFinish(true); return end
  if C_AuctionHouse.HasFullBrowseResults and C_AuctionHouse.HasFullBrowseResults() then browseFinish(false); return end
  if not (C_AuctionHouse.IsThrottledMessageSystemReady and C_AuctionHouse.IsThrottledMessageSystemReady()) then
    C_Timer.After(0.2, browseMore); return
  end
  b.asked = GetTime()
  C_AuctionHouse.RequestMoreBrowseResults()
end

function ns.BrowseScan()
  if browsing then browseFinish(true); return end           -- a second press stops it
  if not open then say("open the auction house first."); return end
  if reading then say("wait for the whole-house read to finish first."); return end
  if not (C_AuctionHouse.IsThrottledMessageSystemReady and C_AuctionHouse.IsThrottledMessageSystemReady()) then
    say("the auction house is busy; press Browse again in a moment."); return
  end
  browsing = { t = time(), house = ns.HouseFaction(), items = {}, keys = {}, n = 0, pages = 0, asked = GetTime() }
  setStatus("Browse scan: asking...")
  C_AuctionHouse.SendBrowseQuery({ searchString = "", filters = {}, itemClassFilters = {},
    sorts = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } } })
  -- no answer for 20 s: keep what came and stop
  local function watch()
    local b = browsing
    if not b then return end
    if GetTime() - b.asked > 20 then browseFinish(true); return end
    C_Timer.After(2, watch)
  end
  C_Timer.After(2, watch)
end
function ns.Browsing() return browsing ~= nil end

local browseEv = CreateFrame("Frame")
browseEv:RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
pcall(browseEv.RegisterEvent, browseEv, "AUCTION_HOUSE_BROWSE_RESULTS_ADDED")
browseEv:SetScript("OnEvent", function()
  local b = browsing
  if not b then return end
  b.pages = b.pages + 1
  b.asked = GetTime()
  browseRead()
  setStatus(string.format("Browse scan: %s items so far... (press Browse to stop)", num(b.n)))
  C_Timer.After(0.05, browseMore)
end)

ns.Scan = function() ask(true) end
ns.ScanIdle = function() idleStatus() end
ns.Send = send
ns.ScanState = function()
  return { reading = reading and { at = reading.at, n = reading.n } or nil, lastRead = lastRead, open = open,
           pending = (function() local n = 0; for _, s in ipairs(db().scans) do if not s.saved then n = n + 1 end end; return n end)(), others = othersScan(), auto = opts().autoScan }
end
