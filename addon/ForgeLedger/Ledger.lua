-- The ledger behind the item tooltips: what each character holds (bags, bank, mail, auctions) and
-- what was bought and sold, at what price. Kept in ForgeLedgerAccount (account-wide SavedVariables;
-- the app never deletes it, unlike the scans in ForgeLedgerDB).
--   chars[key]  = { name, faction, t, bags = { [id] = n }, bank = {...}, mail = {...}, ah = {...} }
--   buys, sales = { "id:qty:unit copper:time:source:character", ... }  (source Auction / Vendor / ...)
--   seen        = { [mail invoice key] = time }  (auction sales already taken from the mailbox)
--   tsm         = time TSM's history was copied in (once)
-- Bank, mail and auctions are as last seen: the game only lets an addon look while they're open.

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
  return a
end

local function charKey()
  local realm = GetRealmName and GetRealmName() or ""
  return (UnitName("player") or "?") .. "-" .. realm
end

local function me()
  local a = acct()
  local key = charKey()
  local c = a.chars[key]
  if not c then
    c = { bags = {}, bank = {}, mail = {}, ah = {} }
    a.chars[key] = c
  end
  c.name, c.faction, c.t = UnitName("player"), UnitFactionGroup("player"), time()
  return c
end

-- ------------------------------------------------------------------ history
local version = 0      -- bumped on every new record; the tooltip's index follows it

local function add(list, id, qty, unit, when, source, who)
  if not (id and qty and qty > 0 and unit and unit >= 0) then return end
  local src = (tostring(source or ""):gsub("[:\n]", ""))
  local name = (tostring(who or UnitName("player") or ""):gsub("[:\n]", ""))
  list[#list + 1] = string.format("%d:%d:%d:%d:%s:%s", id, qty, math.floor(unit + 0.5), when or time(), src, name)
  while #list > MAX_ROWS do table.remove(list, 1) end
  version = version + 1
end

function ns.RecordBuy(id, qty, unit, source)
  if unit then add(acct().buys, id, qty, unit, time(), source) end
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
-- which container ids are bags and which the bank (Enum.BagIndex where the game has it)
local BAGS, BANK
local function containers()
  if BAGS then return BAGS, BANK end
  BAGS, BANK = {}, {}
  if Enum and Enum.BagIndex then
    for name, idx in pairs(Enum.BagIndex) do
      if type(idx) == "number" then
        if name == "Backpack" or name:match("^Bag_%d") or name == "ReagentBag" then
          BAGS[#BAGS + 1] = idx
        elseif name:find("Bank") and not name:find("Account") then
          BANK[#BANK + 1] = idx
        end
      end
    end
  end
  if #BAGS == 0 then
    for i = 0, NUM_BAG_SLOTS or 4 do BAGS[#BAGS + 1] = i end
  end
  if #BANK == 0 then
    BANK[1] = BANK_CONTAINER or -1
    local first = (NUM_BAG_SLOTS or 4) + 1
    for i = first, first + (NUM_BANKBAGSLOTS or 6) - 1 do BANK[#BANK + 1] = i end
  end
  return BAGS, BANK
end

local function count(list)
  local out = {}
  if not (C_Container and C_Container.GetContainerNumSlots) then return out end
  for _, bag in ipairs(list) do
    local ok, n = pcall(C_Container.GetContainerNumSlots, bag)
    for slot = 1, ok and n or 0 do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID then out[info.itemID] = (out[info.itemID] or 0) + (info.stackCount or 1) end
    end
  end
  return out
end

local bankOpen, merchantOpen, lastBags = false, false, nil

local function scanBags()
  local bags = count((containers()))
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
  me().bags = bags
end

local function scanBank()
  local _, bank = containers()
  me().bank = count(bank)
end

local function scanMail()
  if not GetInboxNumItems then return end
  local mail = {}
  local a = acct()
  local now = time()
  for i = 1, GetInboxNumItems() do
    for j = 1, ATTACHMENTS_MAX_RECEIVE or 16 do
      local ok, _, itemID, _, n = pcall(GetInboxItem, i, j)
      if ok and itemID then mail[itemID] = (mail[itemID] or 0) + (n or 1) end
    end
    -- an auction sold: the invoice names the item, the count and the price. Each is taken once;
    -- its key is the time it was sent (worked out from the days it has left).
    local ok, kind, itemName, _, bid, _, _, _, _, _, _, n = pcall(GetInboxInvoiceInfo, i)
    if ok and kind == "seller" and itemName and bid and bid > 0 then
      local daysLeft = select(7, GetInboxHeaderInfo(i)) or 30
      local sent = now - math.floor((30 - daysLeft) * 86400)
      local hour = math.floor(sent / 3600)
      local key = itemName .. "|" .. (n or 1) .. "|" .. bid .. "|"
      if not (a.seen[key .. hour] or a.seen[key .. (hour - 1)] or a.seen[key .. (hour + 1)]) then
        local id = C_Item and C_Item.GetItemInfoInstant and C_Item.GetItemInfoInstant(itemName)
        if not id and GetItemInfoInstant then id = GetItemInfoInstant(itemName) end
        if id then
          a.seen[key .. hour] = now
          ns.RecordSale(id, n or 1, bid / math.max(1, n or 1), "Auction", sent)
        end
      end
    end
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
    end
  end
  me().ah = ah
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

-- ------------------------------------------------------------------ events
local f = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "BAG_UPDATE_DELAYED", "BANKFRAME_OPENED",
                     "BANKFRAME_CLOSED", "PLAYERBANKSLOTS_CHANGED", "MAIL_INBOX_UPDATE", "MERCHANT_SHOW",
                     "MERCHANT_CLOSED", "AUCTION_HOUSE_SHOW", "OWNED_AUCTIONS_UPDATED" }) do
  pcall(f.RegisterEvent, f, e)
end
f:SetScript("OnEvent", function(_, event)
  local ok, err = pcall(function()
    if event == "PLAYER_LOGIN" then
      -- after every addon has loaded, so TSM's saved data is there
      C_Timer.After(5, function() pcall(importTSM) end)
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
      merchantOpen = true; lastBags = count((containers()))
    elseif event == "MERCHANT_CLOSED" then
      merchantOpen = false
    elseif event == "AUCTION_HOUSE_SHOW" then
      -- ask for our own auctions (the Auctions tab does the same)
      C_Timer.After(2, function()
        pcall(C_AuctionHouse.QueryOwnedAuctions, {})
      end)
    elseif event == "OWNED_AUCTIONS_UPDATED" then
      scanAuctions()
    end
  end)
  if not ok and ns.debug then ns.say("ledger: " .. tostring(err)) end
end)
