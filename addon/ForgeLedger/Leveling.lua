-- The cheapest way to level a profession, from the data the ForgeLedger app writes into Data.lua.
--
-- For every rank cap (75, 150, 225, 300) the app worked out, at today's prices, the best next step from every
-- skill below it: "craft recipe r from skill a to b". Following that chain from the character's own skill gives
-- the same route as the app's Leveling tab. Crafts count the expected misses: orange always gives a point, from
-- yellow to gray the chance falls, (gray - skill) / (gray - yellow). Working Overtime counts while the app's
-- tracker (fl/craftlog.py) finds that it works (ForgeLedgerData.otWorks), at the character's own rank.

local _, ns = ...

ns.TARGETS = { 75, 150, 225, 300 }

local parsed = {}   -- [line .. ":" .. overtime .. ":" .. target] = { [a] = { r, b } }

-- routes[overtime][target]: the app writes one set per Working Overtime rank (0-5)
local function chain(line, target, ot)
  local key = line .. ":" .. ot .. ":" .. target
  if parsed[key] then return parsed[key] end
  local p = ForgeLedgerData and ForgeLedgerData.profs and ForgeLedgerData.profs[line]
  -- the app writes the ranks your characters have, 0 and 5: another rank follows the next lower one's
  local byOt
  for r = ot, 0, -1 do
    byOt = byOt or (p and p.routes and p.routes[r])
  end
  local text = type(byOt) == "table" and byOt[target] or nil
  if not text then return nil end
  local out, a = {}, 1
  for cell in (text .. ","):gmatch("([^,]*),") do
    local r, b = cell:match("^(%d+):(%d+)$")
    if r then out[a] = { tonumber(r), tonumber(b) } end
    a = a + 1
  end
  parsed[key] = out
  return out
end

function ns.Chance(skill, rec, overtime)
  local y, x = rec.y, rec.x
  if not (y and x) then return 1 end
  if skill >= x then return 0 end
  if skill < y or x <= y then return 1 end
  local bonus = ForgeLedgerData and ForgeLedgerData.otWorks and 0.04 * (overtime or 0) or 0
  return math.min(1, (x - skill) / (x - y) * (1 + bonus))
end

-- "id:n:unit:src;..." -> { { id, n, unit, src } }
function ns.Parts(rec)
  if rec._parts then return rec._parts end
  local out = {}
  for id, n, unit, src in (rec.p or ""):gmatch("(%d+):([%d%.]+):(%d+):(%a*)") do
    out[#out + 1] = { id = tonumber(id), n = tonumber(n), unit = tonumber(unit), src = src }
  end
  rec._parts = out
  return out
end

function ns.ItemName(id)
  local n = (ForgeLedgerData and ForgeLedgerData.items and ForgeLedgerData.items[id])
    or (ForgeLedgerCrafts and ForgeLedgerCrafts.items and ForgeLedgerCrafts.items[id])
  if n then return n end
  local name = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or (GetItemInfo and GetItemInfo(id))
  return name or ("Item " .. id)
end

-- Ranks to train on the way: each one lifts the cap of the one before it, so it's needed when that cap is at
-- or above your skill and below the target.
local function ranksNeeded(ranks, start, target)
  local out, prev = {}, 75
  for _, r in ipairs(ranks or {}) do
    if start <= prev and prev < target then
      out[#out + 1] = { name = r.name, at = r.at, cap = r.cap, cost = r.cost, prevCap = prev }
    end
    prev = r.cap
  end
  return out
end

-- Spare reagents: crafting from yellow up is luck, so buying for the expected number of crafts runs
-- short about half the time. Each step's crafts are a sum of geometric tries (one per skill point, chance
-- p each: mean 1/p, variance (1-p)/p^2); buying for mean + z * sd covers the step with that confidence
-- (normal approximation). ForgeLedgerOptions.spare = the confidence in percent, 0 for none, or the default "auto"
-- (owner's ask, 1.63.0): the average plus a slight buffer, half the usual swing (0.5 sd). Measured on 172 steps of real
-- routes: enough for 86% of steps at 8% more gold than the average; "90" took 15% more for 94%.
ns.SPARE = { "auto", 0, 75, 90, 98 }
local Z = { auto = 0.5, [0] = 0, [75] = 0.674, [90] = 1.282, [98] = 2.054 }

function ns.Spare()
  local o = ns.opts and ns.opts()
  if o and o.spareV ~= 2 then o.spare, o.spareV = nil, 2 end      -- a choice from before "auto": the new default once
  local v = o and o.spare
  if v == nil or not Z[v] then v = "auto" end
  return v
end

-- the steps the app's chain gives from `start`: { { rec, from, to } }, and where it stops
local function chainSteps(p, ch, start, target)
  local steps, a = {}, math.max(1, start)
  while a < target do
    local c = ch[a]
    if not c then return steps, a end
    local rec, b = p.recipes[c[1]], c[2]
    local last = steps[#steps]
    if last and last.rec == rec and last.to == a then
      last.to = b
    else
      steps[#steps + 1] = { rec = rec, from = a, to = b }
    end
    a = b
  end
  return steps, nil
end

-- a kept route's steps from `start` on (the ones already passed drop off)
local function lockedSteps(lock, start, target)
  local steps, reached = {}, start
  for _, st in ipairs(lock.steps or {}) do
    if st.to > start then
      steps[#steps + 1] = { rec = st.rec, from = math.max(st.from, start), to = st.to }
      reached = st.to
    end
  end
  return steps, reached < target and reached or nil
end

-- -> { steps = { { rec, from, to, crafts, n, spare, cost } }, ranks, shopping = { { id, qty, unit, src } },
--      reagents, learn, rankFees, total, crafts, stuckAt, locked } or nil, why
-- With `lock` (a kept route, see ns.Lock) its steps are followed, at the prices it was kept with.
function ns.Route(line, start, target, ot, lock)
  local data = ForgeLedgerData
  if not data then return nil, "No data from the ForgeLedger app yet. Open the app, then /reload." end
  local p = data.profs and data.profs[line]
  if not p and not lock then return nil, "The app has no leveling data for this profession." end
  ot = math.max(0, math.min(5, ot or data.overtime or 0))
  local steps, stuckAt
  if lock then
    steps, stuckAt = lockedSteps(lock, math.max(1, start), target)
  else
    local ch = chain(line, target, ot)
    if not ch then return nil, "No route to " .. target .. ". Update the ForgeLedger app, then /reload." end
    steps, stuckAt = chainSteps(p, ch, start, target)
  end
  local z = Z[ns.Spare()] or 0
  local shop, byId = {}, {}
  local reagents, learn, crafts, spareCost = 0, 0, 0, 0
  for _, st in ipairs(steps) do
    local mean, var = 0, 0
    for s = st.from, st.to - 1 do
      local chance = ns.Chance(s, st.rec, ot)
      if chance > 0 then
        mean = mean + 1 / chance
        var = var + (1 - chance) / (chance * chance)
      end
    end
    st.crafts = mean
    st.n = math.ceil(mean - 1e-9)
    st.spare = math.max(0, math.ceil(mean + z * math.sqrt(var) - 1e-9) - st.n)
    st.cost = mean * (st.rec.e or 0)
    learn = learn + (st.rec.c or 0)
    crafts = crafts + st.n
    spareCost = spareCost + st.spare * (st.rec.e or 0)
    for _, part in ipairs(ns.Parts(st.rec)) do
      local s = byId[part.id]
      if not s then
        s = { id = part.id, qty = 0, unit = part.unit, src = part.src }
        byId[part.id] = s
        shop[#shop + 1] = s
      end
      s.qty = s.qty + part.n * (st.n + st.spare)
    end
  end
  for _, s in ipairs(shop) do reagents = reagents + s.qty * s.unit end
  table.sort(shop, function(x, y) return x.qty * x.unit > y.qty * y.unit end)
  local ranks = ranksNeeded(p and p.ranks or lock.ranks, start, target)
  local rankFees = 0
  for _, r in ipairs(ranks) do rankFees = rankFees + (r.cost or 0) end
  return { steps = steps, ranks = ranks, shopping = shop, reagents = reagents, learn = learn, rankFees = rankFees,
           total = reagents + learn + rankFees, crafts = crafts, stuckAt = stuckAt, left = p and p.left or 0,
           spareCost = spareCost, locked = lock }
end

-- ------------------------------------------------------------------ keeping a route
-- Prices change, and with them the cheapest route; once you've started on one (bought one of its
-- reagents, or gained a point in the profession while it was shown) it's kept until the target or
-- until you let it go. Per character: ForgeLedgerOptions.routes[line] =
--   { target, t = when kept, prices = the app's price time, steps = { { rec = copy, from, to } }, ranks }
-- and the last route shown from the character's own skill waits in ForgeLedgerOptions.shown[line].
local function store(key)
  local o = ns.opts and ns.opts()
  if not o then return {} end
  if type(o[key]) ~= "table" then o[key] = {} end
  return o[key]
end

local function copyRec(rec)
  local out = {}
  for k, v in pairs(rec) do
    if type(k) == "string" and k:sub(1, 1) ~= "_" then out[k] = v end
  end
  return out
end

local function snapshot(line, route, target, from)
  local data = ForgeLedgerData
  local p = data and data.profs and data.profs[line]
  local steps = {}
  for _, st in ipairs(route.steps) do
    steps[#steps + 1] = { rec = copyRec(st.rec), from = st.from, to = st.to }
  end
  local items = {}
  for _, s in ipairs(route.shopping) do items[s.id] = true end
  return { target = target, from = from, prices = data and data.prices or 0, steps = steps,
           ranks = p and p.ranks, items = items }
end

-- the route kept for a profession, or nil (dropped once the character reaches its target)
function ns.Lock(line, skill)
  local kept = store("routes")
  local lock = kept[line]
  if lock and skill and skill >= (lock.target or 0) then kept[line] = nil; return nil end
  return lock
end

function ns.Unlock(line)
  store("routes")[line] = nil
end

local function keep(line, why)
  local pending = store("shown")[line]
  if not pending or store("routes")[line] then return end
  pending.t, pending.why = time(), why
  pending.items = nil
  store("routes")[line] = pending
  store("shown")[line] = nil
  if ns.say then
    ns.say(string.format("kept your %s route to %d (%s); it won't change with new prices. Unlock it in the window.",
      (ForgeLedgerData and ForgeLedgerData.profs and ForgeLedgerData.profs[line] and ForgeLedgerData.profs[line].name)
        or "leveling", pending.target or 0, why))
  end
end

function ns.KeepNow(line, route, target, from)
  store("shown")[line] = snapshot(line, route, target, from)
  keep(line, "kept by hand")
end

-- the window shows a route from the character's own skill: remember it, in case they start on it
function ns.Shown(line, route, target, from)
  if store("routes")[line] or not route or #route.steps == 0 then return end
  local pending = store("shown")[line]
  -- the skill rose since the route was last shown (whichever event handler runs first): keep that one
  if type(pending) == "table" and pending.from and from > pending.from and from < (pending.target or 0) then
    keep(line, "you started leveling")
    return
  end
  store("shown")[line] = snapshot(line, route, target, from)
end

-- a purchase of one of a shown route's reagents keeps that route
function ns.BoughtFor(id)
  for line, pending in pairs(store("shown")) do
    if type(pending) == "table" and pending.items and pending.items[id] then keep(line, "you bought its reagents") end
  end
end

-- a skill point gained in a profession whose route was shown keeps it
local watch = CreateFrame("Frame")
pcall(watch.RegisterEvent, watch, "SKILL_LINES_CHANGED")
watch:SetScript("OnEvent", function()
  pcall(function()
    for line, p in pairs(ns.MyProfessions()) do
      local pending = store("shown")[line]
      if type(pending) == "table" and pending.from and p.skill > pending.from and p.skill < (pending.target or 0) then
        keep(line, "you started leveling")
      end
    end
  end)
end)

-- Working Overtime, from the character's Legacy Professions tree (a trait tree: Blizzard's
-- Constants.LegacyConsts.LEGACY_TREE_PROFESSIONS_ID = 1187; the perk is node 110290, spell 1225451).
-- -> rank 0-5, or nil when the game doesn't say (no Legacy tree yet, or the API changed)
local LEGACY_PROFESSIONS_TREE, OVERTIME_NODE, OVERTIME_SPELL = 1187, 110290, 1225451

local function nodeSpell(configID, info)
  for _, entryID in ipairs(info.entryIDs or {}) do
    local entry = C_Traits.GetEntryInfo(configID, entryID)
    local def = entry and entry.definitionID and C_Traits.GetDefinitionInfo(entry.definitionID)
    if def and def.spellID then return def.spellID end
  end
end

-- the Working Overtime node's info, or nil
local function overtimeNode()
  if not (C_Traits and C_Traits.GetConfigIDByTreeID and C_Traits.GetNodeInfo) then return nil end
  local tree = (Constants and Constants.LegacyConsts and Constants.LegacyConsts.LEGACY_TREE_PROFESSIONS_ID)
    or LEGACY_PROFESSIONS_TREE
  local configID = C_Traits.GetConfigIDByTreeID(tree)
  if not configID then return nil end
  local info = C_Traits.GetNodeInfo(configID, OVERTIME_NODE)
  if info and info.ID and info.ID ~= 0 and nodeSpell(configID, info) == OVERTIME_SPELL then return info, configID end
  -- the node was renumbered: find the perk by its spell
  for _, nodeID in ipairs(C_Traits.GetTreeNodes(tree) or {}) do
    local n = C_Traits.GetNodeInfo(configID, nodeID)
    if n and nodeSpell(configID, n) == OVERTIME_SPELL then return n, configID end
  end
  return false, configID     -- the tree is there, the perk isn't in it
end

-- whether the game says the character knows the perk's spell (nil when it can't tell)
local function overtimeKnown()
  if C_SpellBook and C_SpellBook.IsSpellKnown then
    local ok, v = pcall(C_SpellBook.IsSpellKnown, OVERTIME_SPELL)
    if ok and v ~= nil then return v end
  end
  if IsPlayerSpell then
    local ok, v = pcall(IsPlayerSpell, OVERTIME_SPELL)
    if ok then return v end
  end
  return nil
end

-- Working Overtime's rank 0-5, or nil when the game doesn't say. The ranks bought (not the node's
-- activeRank alone, which once read 5 on a character whose tooltip said 0/5 "Click to learn"),
-- and 0 when the game says the perk's spell isn't known. nil too while points are moved around but
-- not applied, or when the tree and the spell book disagree: such crafts aren't used as evidence.
function ns.ReadOvertime()
  local ok, rank = pcall(function()
    local info, configID = overtimeNode()
    if info == nil then return nil end
    local known = overtimeKnown()
    if info == false then if known then return nil end return 0 end
    if C_Traits.ConfigHasStagedChanges and C_Traits.ConfigHasStagedChanges(configID) then return nil end
    if known == false then return 0 end
    local n = info.ranksPurchased or info.currentRank or info.activeRank
    if known and n == 0 then return nil end
    return n
  end)
  if ok and type(rank) == "number" then return math.max(0, math.min(5, rank)) end
  return nil
end

-- /forgeledger overtime: everything the game says about the perk, to check the reading
function ns.OvertimeReport()
  local ok, info, configID = pcall(overtimeNode)
  local lines = { "Working Overtime on " .. (ns.FullName and ns.FullName() or UnitName("player")) .. ":" }
  if not ok then
    lines[#lines + 1] = "  error: " .. tostring(info)
  elseif info == nil then
    lines[#lines + 1] = "  no Legacy Professions tree (config " .. tostring(configID) .. ")"
  elseif info == false then
    lines[#lines + 1] = "  the tree is there but the perk isn't in it"
  else
    lines[#lines + 1] = string.format("  node %s: activeRank %s, currentRank %s, ranksPurchased %s, maxRanks %s",
      tostring(info.ID), tostring(info.activeRank), tostring(info.currentRank), tostring(info.ranksPurchased),
      tostring(info.maxRanks))
  end
  lines[#lines + 1] = "  spell 1225451 known: " .. tostring(overtimeKnown())
  lines[#lines + 1] = "  ForgeLedger reads it as: " .. tostring(ns.ReadOvertime())
  return lines
end

-- the character's professions: { [skill line] = { name, skill, max } }, and how many of the two
-- primary slots are open. GetProfessions() gives prof1, prof2 (the primary slots, nil when
-- empty), archaeology, fishing, cooking, first aid.
function ns.MyProfessions()
  local out = {}
  if not GetProfessions then return out, 0 end
  local slots = { GetProfessions() }
  local open = (slots[1] and 0 or 1) + (slots[2] and 0 or 1)
  for i = 1, 6 do
    local id = slots[i]
    if id then
      local name, _, level, maxLevel, _, _, line, bonus = GetProfessionInfo(id)
      if line then out[line] = { name = name, skill = level or 0, max = maxLevel or 0, bonus = bonus or 0 } end
    end
  end
  return out, open
end

-- 12345 copper -> "1g 23s" (as the app writes money)
function ns.Money(c)
  c = math.floor((c or 0) + 0.5)
  local g, s, cc = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
  if g > 0 then return string.format("%dg %02ds", g, s) end
  if s > 0 then return string.format("%ds %02dc", s, cc) end
  return cc .. "c"
end

-- ------------------------------------------------------------------ bought, still in the mail
-- Auction house purchases go to the mailbox, so the shopping list counts them as soon as they're
-- bought: ForgeLedgerOptions.bought[itemID] = { n = still in the mail, t = last purchase }.
-- Commodities (reagents): ConfirmCommoditiesPurchase(itemID, quantity), then the game answers
-- COMMODITY_PURCHASE_SUCCEEDED or COMMODITY_PURCHASE_FAILED. Single items: PlaceBid(auctionID,
-- bid) at the buyout, then AUCTION_HOUSE_PURCHASE_COMPLETED(auctionID). Taking them from the mail
-- (bag count rising while the mailbox is open) moves them back out of the list.
local MAIL_DAYS = 30
local pendingBuy, pendingBids, mailOpen, mailSeen = nil, {}, false, {}

local function bought()
  local o = ns.opts and ns.opts()
  if not o then return {} end
  if type(o.bought) ~= "table" then o.bought = {} end
  local now = time()
  for id, b in pairs(o.bought) do
    if type(b) ~= "table" or (b.n or 0) <= 0 or now - (b.t or 0) > MAIL_DAYS * 86400 then o.bought[id] = nil end
  end
  return o.bought
end

local function bagCount(id)
  if C_Item and C_Item.GetItemCount then return C_Item.GetItemCount(id) or 0 end
  return GetItemCount and GetItemCount(id) or 0
end

-- how many of an item were bought on the auction house and are still waiting in the mail
function ns.InMail(id)
  local b = bought()[id]
  return b and b.n or 0
end

local function record(id, n)
  if not (id and n and n > 0) then return end
  local list = bought()
  local b = list[id] or { n = 0 }
  b.n, b.t = b.n + n, time()
  list[id] = b
  if mailOpen then mailSeen[id] = bagCount(id) end
  pcall(ns.BoughtFor, id)
  if ns.RefreshLeft then ns.RefreshLeft() end
end

if C_AuctionHouse and hooksecurefunc then
  if C_AuctionHouse.ConfirmCommoditiesPurchase then
    hooksecurefunc(C_AuctionHouse, "ConfirmCommoditiesPurchase", function(itemID, quantity)
      -- the price: the cheapest listings that fill the quantity (not our own), as the game buys them
      local total = 0
      pcall(function()
        local left = quantity
        for i = 1, C_AuctionHouse.GetNumCommoditySearchResults(itemID) do
          local info = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
          if not info then break end
          local take = math.min(left, (info.quantity or 0) - (info.numOwnerItems or 0))
          if take > 0 then total = total + take * (info.unitPrice or 0); left = left - take end
          if left <= 0 then break end
        end
        if left > 0 then total = 0 end
      end)
      pendingBuy = { id = itemID, n = quantity, t = GetTime(), unit = total > 0 and total / quantity or nil }
    end)
  end
  if C_AuctionHouse.PlaceBid then
    hooksecurefunc(C_AuctionHouse, "PlaceBid", function(auctionID, bid)
      pcall(function()
        local key = ns.BuyKey or (AuctionHouseFrame and AuctionHouseFrame.ItemBuyFrame and AuctionHouseFrame.ItemBuyFrame:GetItemKey())
        if not key then return end
        for i = 1, C_AuctionHouse.GetNumItemSearchResults(key) do
          local info = C_AuctionHouse.GetItemSearchResultInfo(key, i)
          if info and info.auctionID == auctionID then
            -- only a buyout ends in a purchase now; a plain bid may never win
            if info.buyoutAmount and bid >= info.buyoutAmount then
              local n = math.max(1, info.quantity or 1)
              local stack = ns.MaxStack and ns.MaxStack(key.itemID)
              if stack and stack >= 1 and n > stack then n = stack end   -- grouped listings (1.52.1)
              pendingBids[auctionID] = { id = key.itemID, n = n, unit = bid / n }
            end
            return
          end
        end
      end)
    end)
  end
end

local buyer = CreateFrame("Frame")
for _, e in ipairs({ "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED", "AUCTION_HOUSE_PURCHASE_COMPLETED",
                     "MAIL_SHOW", "MAIL_CLOSED", "BAG_UPDATE_DELAYED", "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" }) do
  pcall(buyer.RegisterEvent, buyer, e)
end
buyer:SetScript("OnEvent", function(_, event, arg)
  event = ns.Interaction(event, arg)
  if not event then return end
  if event == "COMMODITY_PURCHASE_SUCCEEDED" then
    if pendingBuy and GetTime() - pendingBuy.t < 120 then
      record(pendingBuy.id, pendingBuy.n)
      if ns.RecordBuy then ns.RecordBuy(pendingBuy.id, pendingBuy.n, pendingBuy.unit, "Auction") end
    end
    pendingBuy = nil
  elseif event == "COMMODITY_PURCHASE_FAILED" then
    pendingBuy = nil
  elseif event == "AUCTION_HOUSE_PURCHASE_COMPLETED" then
    local b = arg and pendingBids[arg]
    if b then
      pendingBids[arg] = nil; record(b.id, b.n)
      if ns.RecordBuy then ns.RecordBuy(b.id, b.n, b.unit, "Auction") end
    end
  elseif event == "MAIL_SHOW" then
    mailOpen = true
    for id in pairs(bought()) do mailSeen[id] = bagCount(id) end
  elseif event == "MAIL_CLOSED" then
    mailOpen, mailSeen = false, {}
  elseif event == "BAG_UPDATE_DELAYED" and mailOpen then
    local list, changed = bought(), false
    for id, b in pairs(list) do
      local now = bagCount(id)
      local got = now - (mailSeen[id] or now)
      mailSeen[id] = now
      if got > 0 then
        b.n = b.n - got
        if b.n <= 0 then list[id] = nil end
        changed = true
      end
    end
    if changed and ns.RefreshLeft then ns.RefreshLeft() end
  end
end)

-- ------------------------------------------------------------------ recording crafts
-- Each craft and what it did to the skill, so the app can measure how Working Overtime works
-- (multiplying the chance, or adding to it): ForgeLedgerDB.crafts gets
-- "time:spell:skill line:skill before:skill after:difficulty:overtime rank:skill cap:game build:character" (difficulty: the
-- game's 0 orange, 1 yellow, 2 green, 3 gray, -1 unknown; overtime -1 when unreadable or changed during the cast). The app
-- takes them with the scans and deletes the file, as it does with scans.
-- A craft's skill point arrives a moment after it finishes, usually after the next cast has started (up to addon 1.45
-- the skill was read right then, so points were counted one craft late). So the skill is read SETTLE seconds into each
-- cast: that's the skill after the craft before it and before this one. The last craft's is read 3 seconds after it.
local MAX_CRAFTS = 3000
local SETTLE = 1
local casting, finished = nil, nil

local function skills()
  local out = {}
  for line, p in pairs(ns.MyProfessions()) do out[line] = p.skill end
  return out
end

-- "1.60.1.70425": tells crafts before and after a patch apart
local function build()
  if not GetBuildInfo then return "" end
  local version, number = GetBuildInfo()
  return (tostring(version or "") .. "." .. tostring(number or "")):gsub("[^%w%.]", "")
end

local function recipeInfo(spellID)
  if not (C_TradeSkillUI and C_TradeSkillUI.GetRecipeInfo) then return nil end
  local ok, info = pcall(C_TradeSkillUI.GetRecipeInfo, spellID)
  return ok and type(info) == "table" and info or nil
end

-- the recipe's skill line; every craft needs one, since a craft that gave no point has no moved
-- skill to tell it by (and dropping those would make the chances look better than they are)
local function recipeLine(spellID)
  local mine = ns.MyProfessions()
  local function known(l) return type(l) == "number" and mine[l] and l or nil end
  if C_TradeSkillUI and C_TradeSkillUI.GetTradeSkillLineForRecipe then
    local ok, line, _, parent = pcall(C_TradeSkillUI.GetTradeSkillLineForRecipe, spellID)
    if ok and (known(parent) or known(line)) then return known(parent) or known(line) end
  end
  if C_TradeSkillUI and C_TradeSkillUI.GetBaseProfessionInfo then
    local ok, info = pcall(C_TradeSkillUI.GetBaseProfessionInfo)
    if ok and type(info) == "table" and known(info.professionID) then return info.professionID end
  end
  -- the open profession window's name
  local name
  if GetTradeSkillLine then
    local ok, n = pcall(GetTradeSkillLine)
    if ok then name = n end
  end
  if type(name) == "string" then
    for line, p in pairs(mine) do
      if p.name == name then return line end
    end
  end
  return nil
end

local function finish(c, after)
  if not c or not c.before then return end
  after = after or skills()
  local line = nil
  for l, s in pairs(after) do
    if c.before[l] and s ~= c.before[l] then line = l end   -- the skill that moved
  end
  line = line or c.line
  if not (line and c.before[line] and after[line]) then return end
  local d = ns.db and ns.db()
  if not d then return end
  if type(d.crafts) ~= "table" then d.crafts = {} end
  d.crafts[#d.crafts + 1] = string.format("%d:%d:%d:%d:%d:%d:%d:%d:%s:%s", c.t, c.spell, line, c.before[line],
    after[line], c.d, c.ot, (ns.MyProfessions()[line] or {}).max or 0, (build()),
    (tostring(ns.FullName and ns.FullName() or UnitName("player") or ""):gsub("[:%c]", "")))
  while #d.crafts > MAX_CRAFTS do table.remove(d.crafts, 1) end
end

-- the last craft's point is in and this cast isn't done: close that one, start this one
local function settle(c)
  if c.before then return end
  c.before = skills()
  if finished then local last = finished; finished = nil; finish(last, c.before) end
  local info = recipeInfo(c.spell)
  c.d = info and tonumber(info.relativeDifficulty) or c.d
end

local recorder = CreateFrame("Frame")
for _, e in ipairs({ "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_INTERRUPTED",
                     "UNIT_SPELLCAST_FAILED" }) do
  pcall(recorder.RegisterUnitEvent, recorder, e, "player")
end
recorder:SetScript("OnEvent", function(_, event, unit, guid, spellID)
  if unit ~= "player" then return end
  pcall(function()
    if event == "UNIT_SPELLCAST_START" then
      local info = recipeInfo(spellID)
      if not info then return end
      local c = { guid = guid, spell = spellID, t = time(), line = recipeLine(spellID),
                  d = tonumber(info.relativeDifficulty) or -1, ot = ns.ReadOvertime() or -1 }
      casting = c
      C_Timer.After(SETTLE, function() if casting == c then pcall(settle, c) end end)
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
      if casting and casting.guid == guid then
        local c = casting
        settle(c)                 -- a cast shorter than SETTLE
        if ns.ReadOvertime() ~= c.ot then c.ot = -1 end
        finished, casting = c, nil
        C_Timer.After(3, function() if finished == c then finished = nil; pcall(finish, c) end end)
      end
    elseif casting and casting.guid == guid then
      casting = nil   -- interrupted or failed: no craft
    end
  end)
end)
