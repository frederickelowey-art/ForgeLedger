-- The ledger behind the item tooltips: what each character holds (bags, bank, mail, auctions) and
-- what was bought and sold, at what price. Kept in ForgeLedgerAccount (account-wide SavedVariables;
-- the app never deletes it, unlike the scans in ForgeLedgerDB).
--   chars[key]  = { name, faction, t, bags = { [id] = n }, bank = {...}, mail = {...}, ah = {...},
--                   bagsBound, bankBound = { [id] = how many of those are soulbound },
--                   worth = { bags, bagsT, bank, bankT } }  (copper: Farm.lua's ns.ItemValue, 1.43.0)
--   buys, sales = { "id:qty:unit copper:time:source:character", ... }  (source Auction / Vendor / ...;
--                 since 1.47.0 auction rows say the house: "Auction@Horde", "Auction@Neutral" (flips))
--   seen        = { [mail invoice key] = time }  (auction sales already taken from the mailbox)
--   tsm         = time TSM's history was copied in (once); tsmGold = TSM's gold log, income and expenses
--   names[id]   = item name, for the app's Ledger tab (items it has no other name for)
--   gold[name]  = { "minute:copper", ... }  (TSM's format: gold over time, per character)
--   income, expense = { "time|type|copper|other|character", ... }  (Money Transfer, Repair Bill, Postage)
-- Characters are keyed by their full name: on Forever UnitName gives the name and the surname
-- ("Hamilcar Valka"), which is also what mail needs. Bank, mail and auctions are as last seen: the
-- game only lets an addon look while they're open.

local _, ns = ...

local MAX_ROWS = 20000          -- per list; the oldest go first
local SEEN_DAYS = 31            -- auction mail lasts 30 days

local function acct()
  ForgeLedgerAccount = ForgeLedgerAccount or {}
  local a = ForgeLedgerAccount
  a.v = 1
  a.chars = a.chars or {}
  a.buys = a.buys or {}
  a.sales = a.sales or {}
  a.seen = a.seen or {}
  a.gold = a.gold or {}
  a.income = a.income or {}
  a.expense = a.expense or {}
  a.names = a.names or {}
  return a
end

-- item names for the app: asked for at login, written down at logout (the game has them by then)
local function nameItems(request)
  local a = acct()
  local ids = {}
  for _, list in ipairs({ a.buys, a.sales }) do
    for _, row in ipairs(list) do
      local id = tonumber(row:match("^(%d+):"))
      if id and not a.names[id] then ids[id] = true end
    end
  end
  for id in pairs(ids) do
    local name = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
    if name then
      a.names[id] = name
    elseif request and C_Item and C_Item.RequestLoadItemDataByID then
      pcall(C_Item.RequestLoadItemDataByID, id)
    end
  end
end
ns.acct = acct

-- "Hamilcar Valka": the name and, on Forever, the surname (as TSM and the mail want it)
function ns.FullName()
  local name, surname = UnitName("player")
  if surname and surname ~= "" then
    local sep = Constants and Constants.CharacterNameSeparatorConsts
      and Constants.CharacterNameSeparatorConsts.CHARACTERNAME_SURNAME_SEPARATOR or " "
    return name .. sep .. surname
  end
  return name or "?"
end

local function me()
  local a = acct()
  local key = ns.FullName()
  local c = a.chars[key]
  if not c then
    -- 1.23.0 keyed characters as "name-realm" without the surname
    local old = (UnitName("player") or "?") .. "-" .. (GetRealmName and GetRealmName() or "")
    c = a.chars[old] or { bags = {}, bank = {}, mail = {}, ah = {} }
    a.chars[old] = nil
    a.chars[key] = c
  end
  c.name, c.faction, c.t = key, UnitFactionGroup("player"), time()
  return c
end
ns.Me = me

-- ------------------------------------------------------------------ history
local version = 0      -- bumped on every new record; the tooltip's index follows it

local function add(list, id, qty, unit, when, source, who)
  if not (id and qty and qty > 0 and unit and unit >= 0) then return end
  local src = (tostring(source or ""):gsub("[:\n]", ""))
  local name = (tostring(who or ns.FullName()):gsub("[:\n]", ""))
  list[#list + 1] = string.format("%d:%d:%d:%d:%s:%s", id, qty, math.floor(unit + 0.5), when or time(), src, name)
  while #list > MAX_ROWS do table.remove(list, 1) end
  version = version + 1
end

-- the auction house you're at: "Neutral" at Booty Bay / Gadgetzan / Everlook, else your faction's (1.47.0, flips)
local function houseTag()
  return "Auction@" .. ((ns.AtNeutral and ns.AtNeutral()) and "Neutral" or (UnitFactionGroup("player") or "Horde"))
end

-- ------------------------------------------------------------------ flips (owner's ask, 1.49.0)
-- Which purchases were bought to flip: (1) any you list within a day of buying (1.93.0; any later until then) (ForgeLedgerAccount.posted = { [id] =
-- latest time it was posted or seen listed by you }), (2) a purchase made just after clicking the item on the
-- Arbitrage page (ForgeLedgerAccount.flipTags = { "id:time:route", ... }). The app's Flips page reads both.
local intent                    -- { id, route, t }: the Arbitrage row clicked last
function ns.FlipIntent(id, routeTag)
  intent = id and { id = id, route = routeTag or "", t = time() } or nil
end

local function markPosted(id, when)
  if not id then return end
  local a = acct()
  a.posted = a.posted or {}
  if (a.posted[id] or 0) < when then a.posted[id] = when end
end
ns.MarkPosted = markPosted

-- an item's stack size, nil until the game has the item cached. 1.52.1 (owner: a Mooncloth Bag bought for 52g was
-- recorded as 8 at 6g 50s): Forever's item search results gave quantity 8 for a single bag (identical listings
-- grouped), so one auction's quantity is capped at the stack size.
function ns.MaxStack(id)
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  if not (get and id) then return nil end
  local ok, n = pcall(function() return (select(8, get(id))) end)
  return ok and tonumber(n) or nil
end

-- rows recorded before 1.52.1: an auction purchase of an unstackable item for more than one is one item at the total
local function fixBuys()
  local list = acct().buys
  if type(list) ~= "table" then return end
  for i, row in ipairs(list) do
    local id, qty, unit, rest = row:match("^(%d+):(%d+):(%d+):(.*)$")
    id, qty, unit = tonumber(id), tonumber(qty), tonumber(unit)
    if id and qty and qty > 1 and rest:match("^%d+:Auction") then
      local stack = ns.MaxStack(id)
      if stack == 1 then
        list[i] = string.format("%d:1:%d:%s", id, qty * unit, rest)
        version = version + 1
      elseif not stack and C_Item and C_Item.RequestLoadItemDataByID then
        pcall(C_Item.RequestLoadItemDataByID, id)     -- known by logout (fixBuys runs again then)
      end
    end
  end
end

function ns.RecordBuy(id, qty, unit, source)
  if source == "Auction" then source = houseTag() end
  if not unit then return end
  local now = time()
  add(acct().buys, id, qty, unit, now, source)
  if intent and intent.id == id and now - intent.t <= 900 and tostring(source):find("^Auction") then
    local a = acct()
    a.flipTags = a.flipTags or {}
    a.flipTags[#a.flipTags + 1] = string.format("%d:%d:%s", id, now, intent.route)
    while #a.flipTags > 1000 do table.remove(a.flipTags, 1) end
  end
end

-- Your auction purchases of an item not sold yet (1.52.0, owner's ask: the Sell page shows a flip's profit or loss):
-- auction sales are paired with earlier auction purchases oldest first, as the app's Flips tab does (purchases
-- within 30 days of the sale); what's left from the last 30 days, oldest first: { {qty, unit, t, house, dep}, ... }.
-- dep (1.53.0) = deposits already lost on them: listings cancelled or run out (ns.LostDeposits) go to the oldest
-- purchases still held then, and a sale takes its share along (flips.py does the same).
local function ownHouse(src)
  return (tostring(src or ""):match("^Auction@(.+)$")) or (UnitFactionGroup("player") or "Horde")
end

-- deposits lost on an item's listings, oldest first: { {t, units, per}, ... }
function ns.LostDeposits(id, h)
  h = h or ns.History(id) or { sales = {} }
  local a, ev = acct(), {}
  for _, r in ipairs(a.deposits or {}) do
    local i, q, d, t, house, hours = r:match("^(%d+):(%d+):(%d+):(%d+):([^:]*):?(%d*)$")
    if tonumber(i) == id and tonumber(q) > 0 then
      ev[#ev + 1] = { t = tonumber(t), o = 1, kind = "post", house = house ~= "" and house or ownHouse(), qty = tonumber(q),
                      per = tonumber(d) / tonumber(q), ends = tonumber(t) + (tonumber(hours) or 24) * 3600 }
    end
  end
  if #ev == 0 then return {} end
  for _, r in ipairs(a.cancels or {}) do
    local i, q, t, house = r:match("^(%d+):(%d+):(%d+):?(.*)$")
    if tonumber(i) == id then
      ev[#ev + 1] = { t = tonumber(t), o = 2, kind = "cancel", house = house ~= "" and house or ownHouse(), qty = tonumber(q) }
    end
  end
  for _, s in ipairs(h.sales) do
    if tostring(s.src or ""):find("^Auction") then
      ev[#ev + 1] = { t = s.t, o = 0, kind = "sale", house = ownHouse(s.src), qty = s.qty }
    end
  end
  table.sort(ev, function(x, y) if x.t ~= y.t then return x.t < y.t end return x.o < y.o end)
  local live, lost = {}, {}
  local function expire(t)
    for _, L in ipairs(live) do
      if L.left > 0 and L.ends <= t then lost[#lost + 1] = { t = L.ends, units = L.left, per = L.per }; L.left = 0 end
    end
  end
  for _, e in ipairs(ev) do
    expire(e.t)
    if e.kind == "post" then
      live[#live + 1] = { left = e.qty, per = e.per, ends = e.ends, house = e.house }
    else
      local q = e.qty
      for _, L in ipairs(live) do
        if q <= 0 then break end
        if L.left > 0 and L.house == e.house then
          local take = math.min(L.left, q)
          L.left, q = L.left - take, q - take
          if e.kind == "cancel" and L.per > 0 then lost[#lost + 1] = { t = e.t, units = take, per = L.per } end
        end
      end
    end
  end
  expire(time())
  local out = {}
  for _, x in ipairs(lost) do if x.per > 0 then out[#out + 1] = x end end
  table.sort(out, function(x, y) return x.t < y.t end)
  return out
end

function ns.OpenFlipLots(id)
  local h = ns.History(id)
  if not h then return {} end
  local now, window = time(), 30 * 86400
  -- bought to flip (1.93.0, as the app's flips.py): listed within a day of buying, still within that day now (posting it
  -- makes it one), or bought from the Arbitrage page. Anything else was bought to use, whatever is sold later
  local a, listed, tagged = acct(), {}, {}
  for _, r in ipairs(a.deposits or {}) do
    local i, t = r:match("^(%d+):%d+:%d+:(%d+)")
    if tonumber(i) == id then listed[#listed + 1] = tonumber(t) end
  end
  if a.posted and a.posted[id] then listed[#listed + 1] = a.posted[id] end
  for _, s in ipairs(h.sales) do
    if tostring(s.src or ""):find("^Auction") then listed[#listed + 1] = s.t end
  end
  for _, r in ipairs(a.flipTags or {}) do
    local i, t = r:match("^(%d+):(%d+)")
    if tonumber(i) == id then tagged[tonumber(t)] = true end
  end
  local function meant(t)
    if tagged[t] or now - t <= 86400 then return true end
    for _, x in ipairs(listed) do if x >= t and x <= t + 86400 then return true end end
    return false
  end
  local lots = {}
  for _, b in ipairs(h.buys) do
    if tostring(b.src or ""):find("^Auction") and meant(b.t) then
      lots[#lots + 1] = { qty = b.qty, left = b.qty, unit = b.unit, t = b.t, dep = 0,
                          house = (b.src:match("^Auction@(.+)$")) or nil }
    end
  end
  local losses, li = ns.LostDeposits(id, h), 1
  local function charge(upto)
    while losses[li] and losses[li].t <= upto do
      local x = losses[li]
      li = li + 1
      local units = x.units
      for _, l in ipairs(lots) do
        if units <= 0 then break end
        if l.left > 0 and l.t <= x.t and x.t - l.t <= window then
          local take = math.min(l.left, units)
          l.dep = l.dep + take * x.per
          units = units - take
        end
      end
    end
  end
  for _, s in ipairs(h.sales) do
    if tostring(s.src or ""):find("^Auction") then
      charge(s.t)
      local need = s.qty
      for _, l in ipairs(lots) do
        if need <= 0 then break end
        if l.left > 0 and l.t <= s.t and s.t - l.t <= window then
          local take = math.min(l.left, need)
          l.dep = l.dep - l.dep * take / l.left
          l.left = l.left - take
          need = need - take
        end
      end
    end
  end
  charge(math.huge)
  local out = {}
  for _, l in ipairs(lots) do
    if l.left > 0 and now - l.t <= window then
      out[#out + 1] = { qty = l.left, unit = l.unit, t = l.t, house = l.house, dep = l.dep }
    end
  end
  return out
end

-- deposits and cancels (1.53.0, owner's ask: lost deposits count against flips). A deposit comes back when the listing
-- sells; it's lost when the listing is cancelled or runs out. ForgeLedgerAccount.deposits = { "id:qty:copper:time:
-- house:hours", ... } for every post, cancels = { "id:qty:time:house", ... }; the app (flips.py) and OpenFlipLots work
-- out which listings sold, were cancelled or ran out.
local HOURS = { 2, 8, 24 }        -- Forever's durations by the game's index
local MAX_DEP = 3000
local function houseName()
  return (ns.AtNeutral and ns.AtNeutral()) and "Neutral" or (UnitFactionGroup("player") or "Horde")
end
local function push(key, row)
  local a = acct()
  a[key] = a[key] or {}
  local list = a[key]
  list[#list + 1] = row
  while #list > MAX_DEP do table.remove(list, 1) end
  version = version + 1
end

-- every post, from any window (Blizzard's, Auctionator's, ours)
if hooksecurefunc and C_AuctionHouse then
  local function posted(commodity, loc, dur, qty)
    local ok, id = pcall(function() return C_Item.GetItemID(loc) end)
    if not (ok and id) then return end
    local now = time()
    markPosted(id, now)
    qty = tonumber(qty) or 1
    -- the game's own deposit (the item is still in the bag slot while the post goes through)
    local okD, d
    if commodity then okD, d = pcall(C_AuctionHouse.CalculateCommodityDeposit, id, dur, qty)
    else okD, d = pcall(C_AuctionHouse.CalculateItemDeposit, loc, dur, qty) end
    if okD and tonumber(d) then
      push("deposits", string.format("%d:%d:%d:%d:%s:%d", id, qty, d, now, houseName(), HOURS[dur] or 24))
    end
  end
  if C_AuctionHouse.PostItem then
    pcall(hooksecurefunc, C_AuctionHouse, "PostItem", function(loc, dur, qty) posted(false, loc, dur, qty) end)
  end
  if C_AuctionHouse.PostCommodity then
    pcall(hooksecurefunc, C_AuctionHouse, "PostCommodity", function(loc, dur, qty) posted(true, loc, dur, qty) end)
  end
  -- cancels: the auction's item and quantity from the owned list now, recorded when the game confirms it
  local pendingCancel = {}
  if C_AuctionHouse.CancelAuction then
    pcall(hooksecurefunc, C_AuctionHouse, "CancelAuction", function(auctionID)
      pcall(function()
        for i = 1, C_AuctionHouse.GetNumOwnedAuctions() do
          local info = C_AuctionHouse.GetOwnedAuctionInfo(i)
          if info and info.auctionID == auctionID and info.itemKey then
            pendingCancel[auctionID] = { id = info.itemKey.itemID, qty = info.quantity or 1, house = houseName() }
            return
          end
        end
      end)
    end)
  end
  function ns.CancelDone(auctionID)
    local c = auctionID and pendingCancel[auctionID]
    if not c then return end
    pendingCancel[auctionID] = nil
    push("cancels", string.format("%d:%d:%d:%s", c.id, c.qty, time(), c.house))
  end
end

function ns.RecordSale(id, qty, unit, source, when)
  add(acct().sales, id, qty, unit, when or time(), source)
end

-- { buys = { {qty, unit, t, src, who}, ... newest last }, sales = {...} } for one item
local index, indexVersion = nil, -1
function ns.History(id)
  if indexVersion ~= version or not index then
    index = {}
    for kind, list in pairs({ buys = acct().buys, sales = acct().sales }) do
      for _, row in ipairs(list) do
        local i, q, u, t, src, who = row:match("^(%d+):(%d+):(%d+):(%d+):([^:]*):?(.*)$")
        if i then
          local e = index[tonumber(i)]
          if not e then e = { buys = {}, sales = {} }; index[tonumber(i)] = e end
          local l = e[kind]
          l[#l + 1] = { qty = tonumber(q), unit = tonumber(u), t = tonumber(t), src = src, who = who }
        end
      end
    end
    for _, e in pairs(index) do
      table.sort(e.buys, function(a, b) return a.t < b.t end)
      table.sort(e.sales, function(a, b) return a.t < b.t end)
    end
    indexVersion = version
  end
  return index[id]
end

-- { [character key] = { name, bags, bank, mail, ah } } for every character seen
function ns.Characters()
  return acct().chars
end

-- ------------------------------------------------------------------ inventory
-- which container ids are bags and which the bank. As TSM does on Forever: the backpack, the bags
-- and the reagent bag, then the character bank's tabs right after them.
local BAGS, BANK
local function containers()
  if BAGS then return BAGS, BANK end
  BAGS, BANK = {}, {}
  local inv = Constants and Constants.InventoryConstants
  local last = (NUM_BAG_SLOTS or 4) + (inv and inv.NumReagentBagSlots or 0)
  for i = 0, last do BAGS[#BAGS + 1] = i end
  local tabs = inv and inv.NumCharacterBankSlots
  if tabs then
    for i = last + 1, last + tabs do BANK[#BANK + 1] = i end
  else
    BANK[1] = BANK_CONTAINER or -1
    for i = last + 1, last + (NUM_BANKBAGSLOTS or 6) do BANK[#BANK + 1] = i end
  end
  return BAGS, BANK
end
ns.Containers = containers

-- { [id] = n } in these bags, and how many of them are soulbound
local function count(list)
  local out, bound = {}, {}
  if not (C_Container and C_Container.GetContainerNumSlots) then return out, bound end
  for _, bag in ipairs(list) do
    local ok, n = pcall(C_Container.GetContainerNumSlots, bag)
    for slot = 1, ok and n or 0 do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID then
        local id, n = info.itemID, info.stackCount or 1
        out[id] = (out[id] or 0) + n
        if info.isBound then bound[id] = (bound[id] or 0) + n end
      end
    end
  end
  return out, bound
end

local bankOpen, merchantOpen, lastBags = false, false, nil

local function scanBags()
  local bags, bound = count((containers()))
  -- selling to a vendor: what left the bags while the merchant is open, at the vendor's price
  if merchantOpen and lastBags then
    for id, old in pairs(lastBags) do
      local gone = old - (bags[id] or 0)
      if gone > 0 then
        local sell = select(11, (C_Item and C_Item.GetItemInfo or GetItemInfo)(id))
        if sell and sell > 0 then ns.RecordSale(id, gone, sell, "Vendor") end
      end
    end
  end
  lastBags = bags
  local c = me()
  c.bags, c.bagsBound = bags, bound
  -- what the bags are worth (owner's ask, 1.43.0), for the window and the app's Ledger tab
  if ns.WorthOf then
    c.worth = c.worth or {}
    c.worth.bags, c.worth.bagsT = math.floor(ns.WorthOf(bags, bound)), time()
  end
end

local function scanBank()
  local _, bank = containers()
  local c = me()
  c.bank, c.bankBound = count(bank)
  if ns.WorthOf then
    c.worth = c.worth or {}
    c.worth.bank, c.worth.bankT = math.floor(ns.WorthOf(c.bank, c.bankBound)), time()
  end
end

-- an item's id from its name (invoices only name the item). The game's own lookup only finds items it has cached
-- (e.g. in the bags), so everything sold off and gone used to be skipped (1.47.5, owner: Red Winter Clothes flips
-- missing); then the names the addon keeps (every whole-house read, the app's Data.lua, the ledger's own).
local byName, byNameSize = nil, -1
local function idByName(name)
  local id = C_Item and C_Item.GetItemInfoInstant and C_Item.GetItemInfoInstant(name)
  if not id and GetItemInfoInstant then id = GetItemInfoInstant(name) end
  if not id then
    local link = select(2, (C_Item and C_Item.GetItemInfo or GetItemInfo)(name))
    id = link and tonumber(link:match("item:(%d+)"))
  end
  if id then return id end
  local a = acct()
  local size = 0
  for _ in pairs(a.names) do size = size + 1 end
  if not byName or size ~= byNameSize then
    byName, byNameSize = {}, size
    for _, t in ipairs({ ForgeLedgerNames or {}, (ForgeLedgerData and ForgeLedgerData.items) or {}, a.names }) do
      for k, v in pairs(t) do
        if type(v) == "string" and tonumber(k) then byName[v:lower()] = tonumber(k) end
      end
    end
  end
  return byName[name:lower()]
end
ns.IdByName = idByName

local function invoiceKey(i)
  local ok, kind, itemName, _, bid, _, _, cut, _, _, _, n = pcall(GetInboxInvoiceInfo, i)
  if not (ok and kind == "seller" and itemName and bid and bid > 0) then return nil end
  local daysLeft = select(7, GetInboxHeaderInfo(i)) or 30
  local sent = time() - math.floor((30 - daysLeft) * 86400)
  return itemName .. "|" .. (n or 1) .. "|" .. bid .. "|", math.floor(sent / 3600), itemName, bid, cut, n, sent
end

-- an auction sold: the invoice names the item, the count and the price. Each is taken once; its key is the time
-- it was sent (worked out from the days it has left), and, for identical sales (same item, count and price in
-- the same hour, e.g. several of one item posted at one price), which of them it is in the inbox: they used to
-- count once (1.47.5). Called for every mail when the inbox is read, and for each one just before Open all takes
-- it. A sale whose item can't be named yet isn't marked as taken, so a later read tries again.
-- `before` = { [key] = hours } of the mails above it, when all are read in one go (reading them again for every mail
-- made 1,275 invoice reads of a full inbox, at every change).
function ns.TakeInvoice(i, before)
  local a, now = acct(), time()
  local key, hour, itemName, bid, cut, n, sent = invoiceKey(i)
  if not key then return end
  local nth = 1
  if before then
    local hours = before[key] or {}
    before[key] = hours
    for _, h2 in ipairs(hours) do if math.abs(h2 - hour) <= 1 then nth = nth + 1 end end
    hours[#hours + 1] = hour
  else
    for j = 1, i - 1 do
      local k2, h2 = invoiceKey(j)
      if k2 == key and math.abs(h2 - hour) <= 1 then nth = nth + 1 end
    end
  end
  local suffix = nth > 1 and ("#" .. nth) or ""
  for _, h in ipairs({ hour, hour - 1, hour + 1 }) do
    if a.seen[key .. h .. suffix] then return end
  end
  local id = idByName(itemName)
  if id then
    a.seen[key .. hour .. suffix] = now
    -- which house sold it: its cut (5% faction, 15% neutral, rounded down; told apart from 1s up), else the
    -- sender's name (1.47.0, flips)
    local house
    if cut and bid >= 100 then
      house = (cut / bid >= 0.1) and "Neutral" or (UnitFactionGroup("player") or "Horde")
    else
      local sender = select(3, GetInboxHeaderInfo(i))
      if type(sender) == "string" and (sender:find("Blackwater") or sender:find("Neutral")) then house = "Neutral"
      elseif type(sender) == "string" and sender ~= "" then house = UnitFactionGroup("player") or "Horde" end
    end
    ns.RecordSale(id, n or 1, bid / math.max(1, n or 1), house and ("Auction@" .. house) or "Auction", sent)
  elseif ns.debug then
    ns.say("ledger: couldn't tell which item \"" .. itemName .. "\" is; its sale waits for the next mailbox visit.")
  end
end

local function scanMail()
  if not GetInboxNumItems then return end
  local mail, before = {}, {}
  local a = acct()
  local now = time()
  for i = 1, GetInboxNumItems() do
    for j = 1, ATTACHMENTS_MAX_RECEIVE or 16 do
      local ok, _, itemID, _, n = pcall(GetInboxItem, i, j)
      if ok and itemID then mail[itemID] = (mail[itemID] or 0) + (n or 1) end
    end
    ns.TakeInvoice(i, before)
  end
  for k, t in pairs(a.seen) do
    if now - t > SEEN_DAYS * 86400 then a.seen[k] = nil end
  end
  me().mail = mail
end

local function scanAuctions()
  if not (C_AuctionHouse and C_AuctionHouse.GetNumOwnedAuctions) then return end
  local ah = {}
  for i = 1, C_AuctionHouse.GetNumOwnedAuctions() do
    local info = C_AuctionHouse.GetOwnedAuctionInfo(i)
    -- status 0 = still listed (1 = sold, waiting in the mail)
    if info and info.itemKey and (info.status or 0) == 0 then
      local id = info.itemKey.itemID
      ah[id] = (ah[id] or 0) + (info.quantity or 1)
      local a = acct()
      if not (a.posted and a.posted[id]) then markPosted(id, time()) end   -- listed before posts were recorded
    end
  end
  me().ah = ah
end

-- ------------------------------------------------------------------ money
local GOLD_POINTS = 5000        -- per character

-- a point in the character's gold log ("minute:copper", as TSM keeps it): at login, logout and
-- every change, at most one point per 5 minutes unless the gold moved by 10% or more
local function logGold(force)
  local copper = GetMoney and GetMoney()
  if not copper then return end
  local a = acct()
  local name = ns.FullName()
  local log = a.gold[name]
  -- while logging out the game already says 0 (found 1.56.0: every logout ended the log with a 0)
  if copper == 0 and log and #log > 0 then return end
  if not log then log = {}; a.gold[name] = log end
  local minute = math.floor(time() / 60)
  local last = log[#log]
  local lm, lc = 0, -1
  if last then
    local m, c = last:match("^(%d+):(%d+)$")
    lm, lc = tonumber(m) or 0, tonumber(c) or -1
  end
  if lc == copper then return end
  local moved = lc <= 0 or math.abs(copper - lc) >= 0.1 * lc
  if not force and not moved and minute - lm < 5 then
    log[#log] = minute .. ":" .. copper     -- replace the recent point
    return
  end
  log[#log + 1] = minute .. ":" .. copper
  while #log > GOLD_POINTS do table.remove(log, 1) end
end

-- income / expense: "time|type|copper|other|character"
function ns.RecordMoney(kind, what, copper, other, when)
  if not (copper and copper > 0) then return end
  local list = acct()[kind]
  if not list then return end
  list[#list + 1] = string.format("%d|%s|%d|%s|%s", when or time(), what, copper, (other or ""):gsub("|", ""),
    ns.FullName())
  while #list > MAX_ROWS do table.remove(list, 1) end
end

if hooksecurefunc then
  -- repairs: the bill, read just before paying it
  pcall(hooksecurefunc, "RepairAllItems", function(guild)
    if guild then return end
    local cost = GetRepairAllCost and GetRepairAllCost()
    if cost and cost > 0 then ns.RecordMoney("expense", "Repair Bill", cost, "Merchant") end
  end)
  -- postage and gold sent to other characters
  pcall(hooksecurefunc, "SendMail", function(recipient)
    local postage = GetSendMailPrice and GetSendMailPrice()
    if postage and postage > 0 then ns.RecordMoney("expense", "Postage", postage, recipient) end
    local money = GetSendMailMoney and GetSendMailMoney()
    if money and money > 0 then ns.RecordMoney("expense", "Money Transfer", money, recipient) end
  end)
end

-- vendor purchases: the item, how many, and the price per item
if hooksecurefunc then
  pcall(hooksecurefunc, "BuyMerchantItem", function(index, qty)
    pcall(function()
      local id = GetMerchantItemID and GetMerchantItemID(index)
      local price, stack
      if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
        local info = C_MerchantFrame.GetItemInfo(index)
        price, stack = info and info.price, info and info.stackCount
      elseif GetMerchantItemInfo then
        local _, _, p, s = GetMerchantItemInfo(index)
        price, stack = p, s
      end
      if id and price and price > 0 then
        stack = math.max(1, stack or 1)
        ns.RecordBuy(id, qty or stack, price / stack, "Vendor")
        if ns.BoughtFor then pcall(ns.BoughtFor, id) end
      end
    end)
  end)
end

-- ------------------------------------------------------------------ TSM's history, once
-- TSM keeps its accounting as CSV text in TradeSkillMasterDB ("...@internalData@csvBuys" and
-- "...@internalData@csvSales": itemString,stackSize,quantity,price,otherPlayer,player,time,source).
-- Copied in at the first login with this version while TSM is still installed.
local function importTSM()
  local a = acct()
  if a.tsm or type(TradeSkillMasterDB) ~= "table" then return end
  local got, seen = { buys = 0, sales = 0 }, {}
  for key, text in pairs(TradeSkillMasterDB) do
    local kind = type(key) == "string" and type(text) == "string" and
      (key:match("@internalData@csvBuys$") and "buys" or key:match("@internalData@csvSales$") and "sales")
    if kind then
      for line in text:gmatch("[^\n]+") do
        local item, _, qty, price, _, who, t, source = line:match("^([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*)")
        local id = item and tonumber(item:match("^i:(%d+)"))
        qty, price, t = tonumber(qty), tonumber(price), tonumber(t)
        if id and qty and price and t and not seen[kind .. line] then
          seen[kind .. line] = true
          add(a[kind], id, qty, price, t, source, who)
          got[kind] = got[kind] + 1
        end
      end
    end
  end
  for _, list in pairs({ a.buys, a.sales }) do
    table.sort(list, function(x, y)
      return (tonumber(x:match("^%d+:%d+:%d+:(%d+)")) or 0) < (tonumber(y:match("^%d+:%d+:%d+:(%d+)")) or 0)
    end)
  end
  a.tsm = time()
  if ns.say and (got.buys > 0 or got.sales > 0) then
    ns.say(string.format("copied TSM's history: %d purchases and %d sales.", got.buys, got.sales))
  end
end

-- TSM's gold log per character ("s@Name Surname - Faction - Ruleset@internalData@goldLog" =
-- "minute,copper" lines) and its income / expense ("type,amount,otherPlayer,player,time"), once
local function importTSMMoney()
  local a = acct()
  if a.tsmGold or type(TradeSkillMasterDB) ~= "table" then return end
  local points, rows = 0, 0
  for key, text in pairs(TradeSkillMasterDB) do
    if type(key) == "string" and type(text) == "string" then
      local who = key:match("^s@(.-) %- [^@]+@internalData@goldLog$")
      local kind = key:match("@internalData@csvIncome$") and "income" or key:match("@internalData@csvExpense$") and "expense"
      if who then
        local old = a.gold[who] or {}
        local merged, seen = {}, {}
        for line in text:gmatch("[^\n]+") do
          local m, c = line:match("^(%d+),(%d+)$")
          if m and not seen[m] then seen[m] = true; merged[#merged + 1] = m .. ":" .. c; points = points + 1 end
        end
        for _, v in ipairs(old) do
          local m = v:match("^(%d+):")
          if m and not seen[m] then seen[m] = true; merged[#merged + 1] = v end
        end
        table.sort(merged, function(x, y) return tonumber(x:match("^(%d+)")) < tonumber(y:match("^(%d+)")) end)
        while #merged > GOLD_POINTS do table.remove(merged, 1) end
        a.gold[who] = merged
      elseif kind then
        for line in text:gmatch("[^\n]+") do
          local what, amount, other, player, t = line:match("^([^,]*),([^,]*),([^,]*),([^,]*),([^,]*)$")
          amount, t = tonumber(amount), tonumber(t)
          if amount and t then
            local list = a[kind]
            list[#list + 1] = string.format("%d|%s|%d|%s|%s", t, what:gsub("|", ""), amount, other:gsub("|", ""),
              player:gsub("|", ""))
            rows = rows + 1
          end
        end
      end
    end
  end
  for _, kind in ipairs({ "income", "expense" }) do
    table.sort(a[kind], function(x, y) return (tonumber(x:match("^(%d+)")) or 0) < (tonumber(y:match("^(%d+)")) or 0) end)
  end
  a.tsmGold = time()
  if ns.say and (points > 0 or rows > 0) then
    ns.say(string.format("copied TSM's gold history (%d points) and %d income and expense records.", points, rows))
  end
end

-- the character's professions and skill, for sending reagents to the alt who crafts with them
local function scanProfessions()
  if not ns.MyProfessions then return end
  local out = {}
  for line, p in pairs(ns.MyProfessions()) do out[line] = p.skill end
  me().profs = out
  local rank = ns.ReadOvertime and ns.ReadOvertime()     -- Working Overtime, for the app's leveling routes
  if rank then me().ot = rank end
end

-- ------------------------------------------------------------------ events
local f = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "BAG_UPDATE_DELAYED", "BANKFRAME_OPENED",
                     "BANKFRAME_CLOSED", "PLAYERBANKSLOTS_CHANGED", "MAIL_INBOX_UPDATE", "MERCHANT_SHOW",
                     "MERCHANT_CLOSED", "AUCTION_HOUSE_SHOW", "OWNED_AUCTIONS_UPDATED", "AUCTION_CANCELED", "PLAYER_MONEY",
                     "PLAYER_LOGOUT", "SKILL_LINES_CHANGED", "TRAIT_CONFIG_UPDATED", "PLAYER_INTERACTION_MANAGER_FRAME_SHOW",
                     "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" }) do
  pcall(f.RegisterEvent, f, e)
end
f:SetScript("OnEvent", function(_, event, arg)
  -- Forever opens the bank and vendors with the interaction events (ns.Interaction)
  if ns.Interaction then event = ns.Interaction(event, arg) end
  if not event then return end
  local ok, err = pcall(function()
    if event == "PLAYER_LOGIN" then
      -- after every addon has loaded, so TSM's saved data is there
      C_Timer.After(5, function()
        pcall(importTSM); pcall(importTSMMoney); pcall(logGold, true)
        pcall(nameItems, true)
        pcall(fixBuys)
      end)
      C_Timer.After(8, function() pcall(scanProfessions) end)
    elseif event == "PLAYER_MONEY" then
      logGold(false)
    elseif event == "PLAYER_LOGOUT" then
      logGold(true)
      pcall(nameItems, false)
      pcall(fixBuys)
    elseif event == "SKILL_LINES_CHANGED" then
      scanProfessions()
    elseif event == "TRAIT_CONFIG_UPDATED" then
      C_Timer.After(1, function() pcall(scanProfessions) end)
    elseif event == "PLAYER_ENTERING_WORLD" or event == "BAG_UPDATE_DELAYED" then
      scanBags()
      if bankOpen then scanBank() end
    elseif event == "BANKFRAME_OPENED" then
      bankOpen = true; scanBank()
    elseif event == "BANKFRAME_CLOSED" then
      bankOpen = false
    elseif event == "PLAYERBANKSLOTS_CHANGED" then
      if bankOpen then scanBank() end
    elseif event == "MAIL_INBOX_UPDATE" then
      scanMail()
    elseif event == "MERCHANT_SHOW" then
      merchantOpen = true; lastBags = (count((containers())))
    elseif event == "MERCHANT_CLOSED" then
      merchantOpen = false
    elseif event == "AUCTION_HOUSE_SHOW" then
      -- ask for our own auctions (the Auctions tab does the same)
      C_Timer.After(2, function()
        pcall(C_AuctionHouse.QueryOwnedAuctions, {})
      end)
    elseif event == "AUCTION_CANCELED" then
      if ns.CancelDone then ns.CancelDone(arg) end
    elseif event == "OWNED_AUCTIONS_UPDATED" then
      scanAuctions()
    end
  end)
  if not ok and ns.debug then ns.say("ledger: " .. tostring(err)) end
end)
