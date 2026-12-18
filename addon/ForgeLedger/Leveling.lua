-- The cheapest way to level a profession, from the data the ForgeLedger app writes into Data.lua.
--
-- For every rank cap (75, 150, 225, 300) the app worked out, at today's prices, the best next step from every
-- skill below it: "craft recipe r from skill a to b". Following that chain from the character's own skill gives
-- the same route as the app's Leveling tab. Crafts count the expected misses: orange always gives a point, from
-- yellow to gray the chance falls, (gray - skill) / (gray - yellow), made 4% larger per Working Overtime point.

local _, ns = ...

ns.TARGETS = { 75, 150, 225, 300 }

local parsed = {}   -- [line .. ":" .. overtime .. ":" .. target] = { [a] = { r, b } }

-- routes[overtime][target]: the app writes one set per Working Overtime rank (0-5)
local function chain(line, target, ot)
  local key = line .. ":" .. ot .. ":" .. target
  if parsed[key] then return parsed[key] end
  local p = ForgeLedgerData and ForgeLedgerData.profs and ForgeLedgerData.profs[line]
  local byOt = p and p.routes and p.routes[ot]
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
  local bonus = math.max(0, math.min(5, overtime or 0)) * 0.04
  return math.min(1, (x - skill) / (x - y) * (1 + bonus))   -- Working Overtime multiplies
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

-- -> { steps = { { rec, from, to, crafts, n, cost } }, ranks, shopping = { { id, qty, unit, src } }, reagents,
--      learn, rankFees, total, crafts, stuckAt } or nil, why
function ns.Route(line, start, target, ot)
  local data = ForgeLedgerData
  if not data then return nil, "No data from the ForgeLedger app yet. Open the app, then /reload." end
  local p = data.profs and data.profs[line]
  if not p then return nil, "The app has no leveling data for this profession." end
  ot = math.max(0, math.min(5, ot or data.overtime or 0))
  local ch = chain(line, target, ot)
  if not ch then return nil, "No route to " .. target .. ". Update the ForgeLedger app, then /reload." end
  local steps, a = {}, math.max(1, start)
  local stuckAt
  while a < target do
    local c = ch[a]
    if not c then stuckAt = a; break end
    local rec, b = p.recipes[c[1]], c[2]
    local last = steps[#steps]
    if last and last.rec == rec and last.to == a then
      last.to = b
    else
      last = { rec = rec, from = a, to = b, crafts = 0 }
      steps[#steps + 1] = last
    end
    for s = a, b - 1 do
      local chance = ns.Chance(s, rec, ot)
      last.crafts = last.crafts + (chance > 0 and 1 / chance or 0)
    end
    a = b
  end
  local shop, byId = {}, {}
  local reagents, learn, crafts = 0, 0, 0
  for _, st in ipairs(steps) do
    st.n = math.ceil(st.crafts - 1e-9)
    st.cost = st.crafts * (st.rec.e or 0)
    learn = learn + (st.rec.c or 0)
    crafts = crafts + st.n
    for _, part in ipairs(ns.Parts(st.rec)) do
      local s = byId[part.id]
      if not s then
        s = { id = part.id, qty = 0, unit = part.unit, src = part.src }
        byId[part.id] = s
        shop[#shop + 1] = s
      end
      s.qty = s.qty + part.n * st.n
    end
  end
  for _, s in ipairs(shop) do reagents = reagents + s.qty * s.unit end
  table.sort(shop, function(x, y) return x.qty * x.unit > y.qty * y.unit end)
  local ranks = ranksNeeded(p.ranks, start, target)
  local rankFees = 0
  for _, r in ipairs(ranks) do rankFees = rankFees + (r.cost or 0) end
  return { steps = steps, ranks = ranks, shopping = shop, reagents = reagents, learn = learn, rankFees = rankFees,
           total = reagents + learn + rankFees, crafts = crafts, stuckAt = stuckAt, left = p.left or 0 }
end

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

function ns.ReadOvertime()
  if not (C_Traits and C_Traits.GetConfigIDByTreeID and C_Traits.GetNodeInfo) then return nil end
  local ok, rank = pcall(function()
    local tree = (Constants and Constants.LegacyConsts and Constants.LegacyConsts.LEGACY_TREE_PROFESSIONS_ID)
      or LEGACY_PROFESSIONS_TREE
    local configID = C_Traits.GetConfigIDByTreeID(tree)
    if not configID then return nil end
    local info = C_Traits.GetNodeInfo(configID, OVERTIME_NODE)
    if info and info.ID and info.ID ~= 0 and nodeSpell(configID, info) == OVERTIME_SPELL then
      return info.activeRank
    end
    -- the node was renumbered: find the perk by its spell
    for _, nodeID in ipairs(C_Traits.GetTreeNodes(tree) or {}) do
      local n = C_Traits.GetNodeInfo(configID, nodeID)
      if n and nodeSpell(configID, n) == OVERTIME_SPELL then return n.activeRank end
    end
    return 0   -- the tree is there and the perk isn't bought
  end)
  if ok and type(rank) == "number" then return math.max(0, math.min(5, rank)) end
  return nil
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
      local name, _, level, maxLevel, _, _, line = GetProfessionInfo(id)
      if line then out[line] = { name = name, skill = level or 0, max = maxLevel or 0 } end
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
        local key = AuctionHouseFrame and AuctionHouseFrame.ItemBuyFrame and AuctionHouseFrame.ItemBuyFrame:GetItemKey()
        if not key then return end
        for i = 1, C_AuctionHouse.GetNumItemSearchResults(key) do
          local info = C_AuctionHouse.GetItemSearchResultInfo(key, i)
          if info and info.auctionID == auctionID then
            -- only a buyout ends in a purchase now; a plain bid may never win
            if info.buyoutAmount and bid >= info.buyoutAmount then
              pendingBids[auctionID] = { id = key.itemID, n = info.quantity or 1,
                                         unit = bid / math.max(1, info.quantity or 1) }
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
                     "MAIL_SHOW", "MAIL_CLOSED", "BAG_UPDATE_DELAYED" }) do
  pcall(buyer.RegisterEvent, buyer, e)
end
buyer:SetScript("OnEvent", function(_, event, arg)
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
-- "time:spell:skill line:skill before:skill after:difficulty:overtime rank" (difficulty: the
-- game's 0 orange, 1 yellow, 2 green, 3 gray, -1 unknown; overtime -1 when unreadable). The app
-- takes them with the scans and deletes the file, as it does with scans.
-- The skill before is read when the cast starts; the skill after when the next craft starts (the
-- last one's skill point has arrived by then) or 3 seconds after it finishes.
local MAX_CRAFTS = 3000
local casting, finished = nil, nil

local function skills()
  local out = {}
  for line, p in pairs(ns.MyProfessions()) do out[line] = p.skill end
  return out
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

local function finish(c)
  if not c then return end
  local after = skills()
  local line = nil
  for l, s in pairs(after) do
    if c.before[l] and s ~= c.before[l] then line = l end   -- the skill that moved
  end
  line = line or c.line
  if not (line and c.before[line] and after[line]) then return end
  local d = ns.db and ns.db()
  if not d then return end
  if type(d.crafts) ~= "table" then d.crafts = {} end
  d.crafts[#d.crafts + 1] = string.format("%d:%d:%d:%d:%d:%d:%d", c.t, c.spell, line, c.before[line],
    after[line], c.d, c.ot)
  while #d.crafts > MAX_CRAFTS do table.remove(d.crafts, 1) end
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
      if finished then finish(finished); finished = nil end
      casting = { guid = guid, spell = spellID, t = time(), before = skills(), line = recipeLine(spellID),
                  d = tonumber(info.relativeDifficulty) or -1, ot = ns.ReadOvertime() or -1 }
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
      if casting and casting.guid == guid then
        local c = casting
        finished, casting = c, nil
        C_Timer.After(3, function() if finished == c then finished = nil; pcall(finish, c) end end)
      end
    elseif casting and casting.guid == guid then
      casting = nil   -- interrupted or failed: no craft
    end
  end)
end)
