-- Item tooltips: the app's price and sales for the item, the cheapest listing in this session's
-- whole-house read, the vendor price, the crafting cost, what every character holds, and what was
-- bought and sold (Ledger.lua). /forgeledger tooltip turns it off and on.

local _, ns = ...

local GOLD, TEXT, MUTED = { 0.96, 0.77, 0 }, { 0.9, 0.9, 0.9 }, { 0.55, 0.55, 0.58 }

local function money(c)
  if not c then return "-" end
  c = math.floor(c + 0.5)
  if GetMoneyString then return GetMoneyString(c, true) end
  return ns.Money(c)
end

local function ago(t)
  local s = time() - (t or 0)
  if s < 3600 then return math.max(1, math.floor(s / 60)) .. " min ago" end
  if s < 86400 then return math.floor(s / 3600) .. " h ago" end
  local d = math.floor(s / 86400)
  return d .. (d == 1 and " day ago" or " days ago")
end

-- "value:min:sold per day:average sale:recent" from the app (recent since 1.30.0)
local function appPrice(id)
  local p = ForgeLedgerPrices and ForgeLedgerPrices.items and ForgeLedgerPrices.items[id]
  if not p then return nil end
  local v, m, sd, avg, rec = p:match("^([^:]*):([^:]*):([^:]*):([^:]*):?([^:]*)$")
  return tonumber(v), tonumber(m), tonumber(sd), tonumber(avg), tonumber(rec)
end

-- how many of an item sell a day at your house over the last seven days (EverlookDB, through the app); nil without the
-- list, 0 for an item not in it (under about three sales in the week)
local soldList
local function soldADay(id)
  local d = ForgeLedgerSold
  if not (d and d.items) then return nil end
  if not soldList then
    soldList = {}
    for i, n in d.items:gmatch("(%d+):([%d%.]+)") do soldList[tonumber(i)] = tonumber(n) end
  end
  return soldList[id] or 0
end

-- white, green and blue gear that binds when equipped and sells less than once a day is worth what a vendor pays
-- (owner's ask, 1.92.0). Gear the app has a recipe for keeps its auction price: that's for crafting it, not a drop.
local function slowGear(id, craft)
  local _, _, q, _, _, _, _, _, _, _, sell, class, _, bind = (C_Item and C_Item.GetItemInfo or GetItemInfo)(id)
  if craft or not q or q > 3 or (class ~= 2 and class ~= 4) or bind ~= 2 or not sell or sell <= 0 then return nil end
  local n = soldADay(id)
  return n and n < 1 and n or nil
end

-- the craft that makes an item (the most profitable, when several do)
local crafts, plans
local function craftOf(id)
  if not crafts then
    crafts = {}
    for _, r in ipairs(ForgeLedgerCrafts and ForgeLedgerCrafts.rows or {}) do
      local old = crafts[r.i]
      if not old or (r.pr or -math.huge) > (old.pr or -math.huge) then crafts[r.i] = r end
    end
  end
  return crafts[id]
end

-- the craft a plan, pattern or recipe teaches (owner's ask, 1.79.0)
local function taughtBy(id)
  if not plans then
    plans = {}
    for _, r in ipairs(ForgeLedgerCrafts and ForgeLedgerCrafts.rows or {}) do if r.pl then plans[r.pl] = r end end
  end
  return plans[id]
end

-- quantity, and min / average / max unit price, of a list of records
local function spread(list)
  local n, total, lo, hi = 0, 0, nil, nil
  for _, r in ipairs(list) do
    n = n + r.qty
    total = total + r.qty * r.unit
    lo = (not lo or r.unit < lo) and r.unit or lo
    hi = (not hi or r.unit > hi) and r.unit or hi
  end
  return n, n > 0 and total / n or nil, lo, hi
end

-- what the units still held cost: the newest purchases that add up to them
local function smartBuy(buys, held)
  if held <= 0 then return nil end
  local need, total, got = held, 0, 0
  for i = #buys, 1, -1 do
    local take = math.min(need, buys[i].qty)
    total, got, need = total + take * buys[i].unit, got + take, need - take
    if need <= 0 then break end
  end
  return got > 0 and total / got or nil
end

-- what refining a raw material makes against selling it raw (the app's Gathering tab), best first:
-- { item, name, qty, gain (copper a craft), n (of this raw a craft), liq (refined / raw sold a day), bought }
local function refinesOf(id)
  local list = ForgeLedgerRefine and ForgeLedgerRefine.raw and ForgeLedgerRefine.raw[id]
  if not list then return nil end
  local names = ForgeLedgerRefine.names or {}
  local out = {}
  for _, cell in ipairs(list) do
    local it, q, g, n, liq, b = cell:match("^([^:]*):([^:]*):([^:]*):([^:]*):([^:]*):([^:]*)")
    it = tonumber(it)
    if it and tonumber(g) then
      out[#out + 1] = { item = it, qty = tonumber(q) or 1, gain = tonumber(g), n = tonumber(n) or 1,
                        liq = tonumber(liq), bought = tonumber(b) or 0,
                        name = names[it] or (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(it))
                          or ("item " .. it) }
    end
  end
  -- highest profit per unit of this raw first (owner's ask, 1.34.1)
  table.sort(out, function(a, b) return a.gain / a.n > b.gain / b.n end)
  return #out > 0 and out or nil
end

local GOOD, BAD = { 0.36, 0.8, 0.42 }, { 0.9, 0.36, 0.33 }

local function line(tt, left, right, indent, color)
  color = color or TEXT
  tt:AddDoubleLine((indent and "  " or "") .. left, right or "", color[1], color[2], color[3], 1, 1, 1)
end

-- how many to price when Shift is held (owner's ask, 1.35.2: everything you have, not one stack):
-- an item in your bags or bank, or shown by a link or a ForgeLedger window: all of it this character holds
-- (bags, plus the bank when hovering the bank); a merchant, buyback, equipped or guild bank slot: that slot's count
local function shiftCount(tt, id)
  local info = tt.processingInfo
  local args = info and info.getterArgs
  local getter = info and info.getterName
  local function held(bank)
    local n = C_Item.GetItemCount and C_Item.GetItemCount(id, bank) or (GetItemCount and GetItemCount(id, bank)) or 0
    return n > 0 and n or nil
  end
  if getter == "GetBagItem" and args then
    local bags = ns.Containers and ns.Containers() or {}
    local inBags = false
    for _, b in ipairs(bags) do if b == args[1] then inBags = true end end
    local loc = ItemLocation:CreateFromBagAndSlot(args[1], args[2])
    local slot = C_Item.DoesItemExist(loc) and C_Item.GetStackCount(loc) or nil
    return held(not inBags) or slot, inBags and "in your bags" or "in your bags and bank"
  elseif getter == "GetInventoryItem" and args then
    return GetInventoryItemCount(args[1], args[2]), nil
  elseif getter == "GetMerchantItem" and args then
    local i = C_MerchantFrame and C_MerchantFrame.GetItemInfo and C_MerchantFrame.GetItemInfo(args[1])
    return i and i.stackCount or select(4, GetMerchantItemInfo and GetMerchantItemInfo(args[1])), nil
  elseif getter == "GetBuybackItem" and args then
    return select(4, GetBuybackItemInfo(args[1])), nil
  elseif getter == "GetGuildBankItem" and args then
    return select(2, GetGuildBankItemInfo(args[1], args[2])), nil
  end
  return held(false), "in your bags"
end

local function addLines(tt, id)
  if not id or (ns.opts and ns.opts().tooltip == false) then return end
  -- Shift shows the prices for everything you have (owner's ask, 1.35.1 / 1.35.2, after Auctionator's stack prices)
  local stack, where = 1, nil
  if IsShiftKeyDown() then
    local ok, n, w = pcall(shiftCount, tt, id)
    if ok and n and n > 1 then stack, where = n, w end
  end
  local xs = stack > 1 and (" x" .. stack) or ""
  local function sm(c) return money(c and c * stack) end
  local v, m, sd, avg, recent = appPrice(id)
  local live, liveUnits, liveT, lastRead
  if ns.LiveMin then live, liveUnits, liveT, lastRead = ns.LiveMin(id) end
  local sell = select(11, (C_Item and C_Item.GetItemInfo or GetItemInfo)(id))
  local craft, taught = craftOf(id), taughtBy(id)
  local hist = ns.History and ns.History(id)
  local chars = ns.Characters and ns.Characters() or {}
  local held, holders = 0, {}
  for _, c in pairs(chars) do
    local b, k, ml, a = c.bags and c.bags[id] or 0, c.bank and c.bank[id] or 0, c.mail and c.mail[id] or 0,
      c.ah and c.ah[id] or 0
    if b + k + ml + a > 0 then
      held = held + b + k + ml + a
      holders[#holders + 1] = { name = c.name or "?", n = b + k + ml + a, b = b, k = k, m = ml, a = a }
    end
  end
  local refines = refinesOf(id)
  if not (v or live or (sell and sell > 0) or craft or taught or refines or hist or held > 0) then return end

  tt:AddLine(" ")
  if stack > 1 then
    tt:AddDoubleLine("ForgeLedger", "for " .. stack .. (where and (" " .. where) or ""), GOLD[1], GOLD[2], GOLD[3],
      MUTED[1], MUTED[2], MUTED[3])
  else
    tt:AddLine("ForgeLedger", GOLD[1], GOLD[2], GOLD[3])
  end
  local slow = slowGear(id, craft)
  if slow then
    tt:AddDoubleLine("Price: vendor" .. xs, sm(sell), GOLD[1], GOLD[2], GOLD[3], GOLD[1], GOLD[2], GOLD[3])
    line(tt, slow > 0 and string.format("only %.1f a day sell on the auction house", slow)
      or "hardly ever sells on the auction house", "", true, MUTED)
    v, m, sd, avg, recent, live, sell = nil, nil, nil, nil, nil, nil, nil      -- no auction prices below
  end
  local basis = ForgeLedgerPrices and ForgeLedgerPrices.basis or "market"
  -- the price: the cheapest listing (owner's ask, 1.30.0), from whichever scan is newer, the in-game read
  -- or the app's, with how long ago it was scanned
  local appT = ForgeLedgerPrices and ForgeLedgerPrices.prices
  local cheap, cheapN, cheapT, inGame
  if live and (not m or not appT or appT == 0 or liveT >= appT) then
    cheap, cheapN, cheapT, inGame = live, liveUnits, liveT, true
  elseif m then
    cheap, cheapT = m, appT
  end
  if cheap then
    tt:AddDoubleLine("Price: cheapest listing" .. xs, sm(cheap) .. (stack == 1 and cheapN and (" x" .. cheapN) or ""),
      GOLD[1], GOLD[2], GOLD[3], GOLD[1], GOLD[2], GOLD[3])
    if cheapT and cheapT > 0 then
      line(tt, "scanned " .. ago(cheapT) .. (inGame and " (in game)" or " (app)")
        .. (stack > 1 and cheapN and (", " .. cheapN .. " listed at that price") or ""), "", true, MUTED)
    end
    if inGame and lastRead and lastRead > liveT + 60 then
      line(tt, "not listed at the last scan (" .. ago(lastRead) .. ")", "", true, MUTED)
    end
  end
  if not cheap and v then
    -- nothing listed at the app's scan: the app prices it at the recent average
    tt:AddDoubleLine("Price: recent average (none listed)" .. xs, sm(v), GOLD[1], GOLD[2], GOLD[3], GOLD[1], GOLD[2], GOLD[3])
  elseif recent and recent ~= cheap then
    line(tt, "Recent average (1/3/7 days)" .. xs, sm(recent), true, MUTED)
  end
  if v and basis == "smart" then
    -- the app's selling price: the cheapest listing unless that's a few stray cheap units
    if m and v > m then line(tt, "Sells for (stray cheap listings skipped)" .. xs, sm(v), true) end
  elseif v and basis ~= "min" and basis ~= "recent" then
    line(tt, "Price (" .. basis .. ")" .. xs, sm(v), true)
  end
  if sd or avg then
    local left = sd and (sd < 10 and string.format("%.1f", sd) or string.format("%d", sd)) .. " sold a day" or ""
    line(tt, left ~= "" and left or "Average sale", avg and ("avg " .. sm(avg) .. xs) or "", true)
  end
  if sell and sell > 0 then line(tt, "Vendor sell" .. xs, sm(sell), true) end
  if craft and craft.c then
    local q = craft.q or 1
    if stack > 1 then
      -- per item made, times the stack
      line(tt, "Crafting cost" .. xs, sm(craft.c / q) .. (craft.pr and
        ("  profit " .. (craft.pr < 0 and "-" or "") .. sm(math.abs(craft.pr) / q)) or ""), true)
    else
      local per = q > 1 and (" (" .. q .. " a craft)") or ""
      line(tt, "Crafting cost" .. per, money(craft.c / q) .. (craft.pr and
        ("  profit " .. (craft.pr < 0 and "-" or "") .. money(math.abs(craft.pr) / q)) or ""), true)
    end
  end
  if taught then                                 -- per item made; Shift counts plans, so it doesn't multiply these
    local q = taught.q or 1
    line(tt, "Makes " .. (taught.n or "?") .. (q > 1 and (" (" .. q .. " a craft)") or ""), "", false, GOLD)
    local each = q > 1 and " each" or ""
    if taught.c then
      line(tt, "Crafting cost" .. each, money(taught.c / q), true)
    else
      local missing = {}
      for part in (taught.p or ""):gmatch("[^;]+") do
        local rid, src = part:match("^(%d+):.*:(%a+)$")
        rid = tonumber(rid)
        if src == "none" then missing[#missing + 1] = ForgeLedgerCrafts.items and ForgeLedgerCrafts.items[rid] or ("item " .. rid) end
      end
      line(tt, "Crafting cost" .. each, "unknown", true)
      if #missing > 0 then line(tt, "no price for " .. table.concat(missing, ", "), "", true, MUTED) end
    end
    if taught.s then line(tt, "Sells for" .. each, money(taught.s), true) end
    if taught.pr then
      tt:AddDoubleLine("  Profit after cut and deposits" .. each, (taught.pr < 0 and "-" or "+") .. money(math.abs(taught.pr) / q),
        TEXT[1], TEXT[2], TEXT[3], unpack(taught.pr >= 0 and GOOD or BAD))
    end
  end
  if refines then
    -- owner's ask (1.34.0): refining profit on the raw material, as the Crafts profit on crafted items.
    -- gain = the refined item's sale minus what the raw would sell for, both after the cut and lost
    -- deposits, minus bought reagents (Coal, Flux, Salt)
    line(tt, "Refining (profit over selling raw)", "", false, GOLD)
    for k, r in ipairs(refines) do
      if k > 3 then break end
      local each = r.gain / r.n
      local right = (each < 0 and "-" or "+") .. money(math.abs(each)) .. " each"
      if stack > 1 then
        right = (each < 0 and "-" or "+") .. sm(math.abs(each)) .. " for " .. stack
      elseif r.n > 1 then
        right = right .. "  (" .. (r.gain < 0 and "-" or "+") .. money(math.abs(r.gain)) .. " per " .. r.n .. ")"
      end
      local left = r.name .. ((r.qty or 1) > 1 and (" x" .. r.qty) or "")
      tt:AddDoubleLine("  " .. left, right, TEXT[1], TEXT[2], TEXT[3],
        unpack(r.gain > 0 and GOOD or BAD))
      if r.liq then
        line(tt, r.liq >= 1 and string.format("sells %.1fx as fast as raw", r.liq)
          or string.format("sells %.1fx as fast as raw (slower)", r.liq), "", true, MUTED)
      end
    end
    if #refines > 3 then line(tt, "+" .. (#refines - 3) .. " more on the app's Gathering tab", "", true, MUTED) end
    if refines[1].gain <= 0 then line(tt, "Selling it raw pays more", "", true, MUTED) end
  end

  if held > 0 then
    line(tt, "Inventory", held .. " total", false, GOLD)
    table.sort(holders, function(a, b) return a.n > b.n end)
    for _, h in ipairs(holders) do
      line(tt, h.name, string.format("%d (%d bags, %d bank, %d AH, %d mail)", h.n, h.b, h.k, h.a, h.m), true, MUTED)
    end
  end
  if hist and #hist.buys > 0 then
    local n, av, lo, hi = spread(hist.buys)
    line(tt, "Purchased", string.format("%d (%s / %s / %s)", n, money(lo), money(av), money(hi)), false, GOLD)
    local smart = smartBuy(hist.buys, held)
    if smart then line(tt, "Smart avg buy price", money(smart), true) end
    line(tt, "Last purchased", ago(hist.buys[#hist.buys].t), true)
  end
  if hist and #hist.sales > 0 then
    local n = spread(hist.sales)
    local last = hist.sales[1]
    for _, r in ipairs(hist.sales) do if (r.t or 0) >= (last.t or 0) then last = r end end
    line(tt, "Sold", n .. " (last " .. money(last.unit) .. ")", false, GOLD)   -- owner's ask: the latest price only
    line(tt, "Last sold", ago(last.t), true)
  end
  tt:Show()
end

-- the item a tooltip shows: modern clients hand it to post-call hooks; older ones have OnTooltipSetItem
if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
  TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tt, data)
    if tt ~= GameTooltip and tt ~= ItemRefTooltip then return end
    pcall(addLines, tt, data and data.id)
  end)
else
  local function hook(tt)
    tt:HookScript("OnTooltipSetItem", function(self)
      local _, link = self:GetItem()
      local id = link and tonumber(link:match("item:(%d+)"))
      pcall(addLines, self, id)
    end)
  end
  hook(GameTooltip)
  if ItemRefTooltip then hook(ItemRefTooltip) end
end

-- Shift pressed or released while hovering: Blizzard redraws slot tooltips (bags, merchant) itself; tooltips shown
-- from a link or an item id (ForgeLedger's windows, Auctionator's lists) are redrawn here by re-entering their owner
local SLOT_GETTERS = { GetBagItem = true, GetInventoryItem = true, GetMerchantItem = true, GetBuybackItem = true,
                       GetGuildBankItem = true }
local mod = CreateFrame("Frame")
mod:RegisterEvent("MODIFIER_STATE_CHANGED")
mod:SetScript("OnEvent", function(_, _, key)
  if key ~= "LSHIFT" and key ~= "RSHIFT" then return end
  local tt = GameTooltip
  if not (tt and tt:IsShown()) then return end
  local info = tt.processingInfo
  if info and SLOT_GETTERS[info.getterName] then return end
  local owner = tt:GetOwner()
  if not owner or not owner.IsMouseOver or not owner:IsMouseOver() then return end
  local enter = owner.GetScript and owner:GetScript("OnEnter")
  if enter then pcall(enter, owner) end
end)
