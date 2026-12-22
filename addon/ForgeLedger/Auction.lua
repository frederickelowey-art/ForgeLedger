-- Auctionator's selling and cancelling, in the app's style (owner's ask, 1.33.0), beside the auction house.
--   Sell:   the bag items that can be auctioned, by value. Picking one searches its listings and fills the price
--           as the owner's Auctionator did: match the cheapest listing (undercut %, 0 by default), keep the
--           price if the cheapest is already yours, ForgeLedger's price when nothing is listed. Warns when the
--           cheapest listing is far below ForgeLedger's price (a stray). Quantity, 12/24/48 h, deposit, a
--           confirmation for prices below the vendor or under half ForgeLedger's price; Space posts.
--   Cancel: your auctions; "Check for undercuts" searches each item (one at a time, as the game allows);
--           click a row, or "Cancel next undercut", to cancel (the game wants a click for each).
-- Posting and cancelling are protected: they only run from a click or key press, never by themselves.

local _, ns = ...

local W, H, PAD = 860, 640, 10
local LIST_W, ROW_H = 260, 22
local BAG_ROWS, RESULT_ROWS, CANCEL_ROWS = 24, 13, 23
local DUR_HOURS = { 2, 8, 24 }          -- Forever's three auction durations (index 1 / 2 / 3)

local U, C, hex, text, tex, panel, flatButton, paint
local ahUI                              -- Blizzard's auction window aside / back (defined with the window)
local A                                -- the window
local page = "buy"
local sell = { list = {}, offset = 0, results = {} }
local can = { rows = {}, offset = 0, lowest = {}, queue = nil }
local ahOpen = false

local function o()
  local opts = ns.opts()
  opts.auction = opts.auction or {}
  local a = opts.auction
  -- the duration as the game's index (1.35.0; before, "duration" held 12/24/48, Auctionator's names for 1/2/3,
  -- which on Forever are 2 / 8 / 24 h)
  if a.dur == nil then a.dur = ({ [12] = 1, [24] = 2, [48] = 3 })[a.duration] or 2 end
  if a.undercut == nil then a.undercut = 0 end
  if a.open == nil then a.open = true end
  return a
end

local function say(msg) if ns.say then ns.say(msg) else print("ForgeLedger: " .. msg) end end
local function money(c) return ns.Money(c or 0) end

local function ready()
  return C_AuctionHouse and C_AuctionHouse.IsThrottledMessageSystemReady and C_AuctionHouse.IsThrottledMessageSystemReady()
end

-- a whole-house scan is waiting for its answer; the game answers no search until then (1.58.0)
local function scanWait() return ns.ScanAsking and ns.ScanAsking() ~= nil end
local SCAN_NOTE = "Waiting for the whole-house scan to finish (up to a minute or so); this search runs by itself after it."
local function busyWhy()
  return scanWait() and "a whole-house scan is waiting for the game's answer; try again when it's done."
    or "the auction house is busy; try again in a moment."
end

-- the app's price for an item ("value:min:..." in Data.lua): its selling price, and the cheapest at its scan
local function appPrice(id)
  local p = ForgeLedgerPrices and ForgeLedgerPrices.items and ForgeLedgerPrices.items[id]
  if not p then return nil end
  local v, m = p:match("^([^:]*):([^:]*)")
  return tonumber(v), tonumber(m)
end

local function itemName(id, link)
  return (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or (link and link:match("%[(.-)%]"))
    or (ns.ItemName and ns.ItemName(id)) or ("item " .. tostring(id))
end

-- "12g 50s", "12.5" (gold), "1,000" -> copper; nil if unreadable
local function parseMoney(s)
  s = (s or ""):lower():gsub(",", ""):gsub("%s", "")
  if s == "" then return nil end
  local n = tonumber(s)
  if n then return math.floor(n * 10000 + 0.5) end
  local g, sv, c = s:match("(%d+)g"), s:match("(%d+)s"), s:match("(%d+)c")
  if not (g or sv or c) then return nil end
  return (tonumber(g) or 0) * 10000 + (tonumber(sv) or 0) * 100 + (tonumber(c) or 0)
end

-- copper -> what parseMoney reads back ("12g 50s 3c")
local function moneyText(c)
  c = math.floor(c or 0)
  local g, s, cc = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
  local out = {}
  if g > 0 then out[#out + 1] = g .. "g" end
  if s > 0 then out[#out + 1] = s .. "s" end
  if cc > 0 or #out == 0 then out[#out + 1] = cc .. "c" end
  return table.concat(out, " ")
end

local function hours(sec)
  if not sec then return "" end
  if sec >= 3600 then return math.floor(sec / 3600) .. " h" end
  return math.max(1, math.floor(sec / 60)) .. " min"
end

-- ------------------------------------------------------------------ bags
local function isCommodity(loc)
  local ok, s = pcall(C_AuctionHouse.GetItemCommodityStatus, loc)
  return ok and Enum.ItemCommodityStatus and s == Enum.ItemCommodityStatus.Commodity
end

-- one entry per item (commodities) or per exact item (gear): { key, id, link, icon, quality, count, commodity }
local function bagItems()
  local byKey, out = {}, {}
  for _, bag in ipairs((ns.Containers())) do
    local ok, n = pcall(C_Container.GetContainerNumSlots, bag)
    for slot = 1, ok and n or 0 do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID and not info.isBound then
        local loc = ItemLocation:CreateFromBagAndSlot(bag, slot)
        local okV, valid = pcall(C_AuctionHouse.IsSellItemValid, loc, false)
        if okV and valid then
          local commodity = isCommodity(loc)
          local key = commodity and ("c" .. info.itemID) or (info.hyperlink or ("i" .. info.itemID))
          local e = byKey[key]
          if not e then
            e = { key = key, id = info.itemID, link = info.hyperlink, icon = info.iconFileID, quality = info.quality,
                  count = 0, commodity = commodity }
            e.name = info.itemName or itemName(info.itemID, info.hyperlink)
            e.value = appPrice(info.itemID)
            byKey[key] = e
            out[#out + 1] = e
          end
          e.count = e.count + (info.stackCount or 1)
        end
      end
    end
  end
  table.sort(out, function(a, b)
    local va, vb = (a.value or 0) * a.count, (b.value or 0) * b.count
    if va ~= vb then return va > vb end
    return a.name < b.name
  end)
  return out
end

-- /forgeledger sellcheck [name] (1.53.2, owner: Red Winter Clothes in the bags but not on the Sell list): every bag
-- item the Sell list leaves out, and why (soulbound, locked in the bag, or the game says it can't be auctioned)
function ns.SellCheck(filter)
  filter = filter and filter ~= "" and filter:lower() or nil
  local shown = 0
  for _, bag in ipairs((ns.Containers())) do
    local ok, n = pcall(C_Container.GetContainerNumSlots, bag)
    for slot = 1, ok and n or 0 do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID then
        local name = info.itemName or itemName(info.itemID, info.hyperlink) or ("item " .. info.itemID)
        if not filter or tostring(name):lower():find(filter, 1, true) then
          local loc = ItemLocation:CreateFromBagAndSlot(bag, slot)
          local okV, valid = pcall(C_AuctionHouse.IsSellItemValid, loc, false)
          local why
          if info.isBound then why = "soulbound"
          elseif not okV then why = "the game's check failed: " .. tostring(valid)
          elseif not valid then why = "the game says it can't be auctioned" .. (info.isLocked and " (it's locked in the bag: a post or trade in progress?)" or "")
          elseif filter then why = "can be sold (" .. (isCommodity(loc) and "commodity" or "item") .. ")" end
          if why then
            shown = shown + 1
            say(string.format("bag %d slot %d: %s x%d - %s%s", bag, slot, info.hyperlink or name, info.stackCount or 1, why,
              ahOpen and "" or " (the auction house isn't open)"))
          end
        end
      end
    end
  end
  if shown == 0 then say(filter and ("nothing in your bags matches " .. filter .. ".") or "every unbound bag item can be sold.") end
end

-- where the item is now (stacks move): a bag slot holding it
local function findLoc(e)
  for _, bag in ipairs((ns.Containers())) do
    local ok, n = pcall(C_Container.GetContainerNumSlots, bag)
    for slot = 1, ok and n or 0 do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID == e.id and not info.isBound
         and (e.commodity or info.hyperlink == e.link) then
        return ItemLocation:CreateFromBagAndSlot(bag, slot)
      end
    end
  end
end

-- ------------------------------------------------------------------ widgets
local function editBox(parent, w, hint)
  local b = CreateFrame("EditBox", nil, parent, "BackdropTemplate")
  b:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  b:SetBackdropColor(hex(C.panel2)); b:SetBackdropBorderColor(hex(C.border))
  b:SetSize(w, 26)
  b:SetFontObject("GameFontHighlight")
  b:SetTextInsets(8, 8, 0, 0)
  b:SetAutoFocus(false)
  b:SetJustifyH("RIGHT")
  b.hint = text(b, "GameFontHighlightSmall", C.dim)
  b.hint:SetPoint("RIGHT", -9, 0)
  b.hint:SetText(hint or "")
  b:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  b:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  b:SetScript("OnEditFocusGained", function(self) self:SetBackdropBorderColor(hex(C.gold)); self:HighlightText() end)
  b:SetScript("OnEditFocusLost", function(self) self:SetBackdropBorderColor(hex(C.border)) end)
  b:SetScript("OnTextChanged", function(self, user)
    self.hint:SetShown(self:GetText() == "")
    if self.onChange then self.onChange(self, user) end
  end)
  return b
end

local function label(parent, s, color, size)
  local fs = text(parent, "GameFontHighlightSmall", color or C.muted, size)
  fs:SetText(s or "")
  return fs
end

local function actionButton(parent, s, w, h, onClick, accent)
  local b = flatButton(parent, s, w, h or 26, function(self) if self.enabled ~= false then onClick(self) end end, accent)
  function b:SetUsable(on)
    self.enabled = on
    self:SetAlpha(on and 1 or 0.45)
  end
  return b
end

-- ------------------------------------------------------------------ Sell
-- (1.35.0, owner's ask: Auctionator's information) header with the item and what you hold; quantity, price,
-- duration, deposit / total / after the cut; then Current prices (price, bid, available, item level, time
-- left, yours), Price info (ForgeLedger's numbers) and Your history (posts, sales, purchases).
-- Locked items (owner's ask): right-click in the list; hidden unless "Show locked", and posting one asks first.

local function acct()
  local a = ns.acct and ns.acct() or {}
  a.locked = a.locked or {}
  a.posts = a.posts or {}
  return a
end

local function isLocked(id) return acct().locked[id] and true or false end

local function setLocked(e, on)
  acct().locked[e.id] = on or nil
  say((on and "locked " or "unlocked ") .. (e.link or e.name) .. (on and ": it won't be offered for sale." or "."))
  if on and sell.sel and sell.sel.id == e.id and not o().showLocked then sell.sel = nil end
  ns.RefreshAuction()
end

local function selected() return sell.sel end

local function price() return parseMoney(sell.price:GetText()) end
local function quantity() return tonumber(sell.qty:GetText()) end

-- the game's three durations: on Forever 2 / 8 / 24 h (Auctionator's Source_Forever/Constants.lua)
local function durLabel(i)
  local h = DUR_HOURS[i] or 8
  return h .. " h", h
end
local function duration() return o().dur end

local function postLimit(e)
  local loc = findLoc(e)
  if not loc then return 0 end
  local ok, n = pcall(C_AuctionHouse.GetAvailablePostCount, loc)
  return math.min(ok and n or e.count, e.count)
end

local function deposit(e, qty)
  local loc = findLoc(e)
  if not loc or not qty or qty < 1 then return nil end
  local ok, d
  if e.commodity then ok, d = pcall(C_AuctionHouse.CalculateCommodityDeposit, e.id, duration(), qty)
  else ok, d = pcall(C_AuctionHouse.CalculateItemDeposit, loc, duration(), qty) end
  return ok and d or nil
end

local function setPrice(c)
  sell.filling = true
  sell.price:SetText(c and moneyText(c) or "")
  sell.filling = false
end

-- the price to post at, from the listings (Auctionator's way, with the owner's undercut)
local function suggest()
  local e = selected()
  if not e then return end
  local lowest = sell.results[1]
  if lowest then
    if lowest.mine then return lowest.unit, "matches your own cheapest listing" end
    local cut = tonumber(o().undercut) or 0
    local p = math.max(1, math.floor(lowest.unit * (1 - cut / 100)))
    return p, cut > 0 and string.format("%s%% under the cheapest listing", cut) or "matches the cheapest listing"
  end
  if e.value then return e.value, "nothing listed: ForgeLedger's price" end
end

local function search(e, tries)
  sell.results, sell.searched, sell.searchFor = {}, false, e
  tries = tries or 0
  sell.tries = tries
  sell.sid = (sell.sid or 0) + 1
  local sid = sell.sid
  local function giveUp(why)
    sell.searched, sell.pending = true, false
    if not sell.userPrice then setPrice((suggest())) end
    say((why or ("the auction house didn't answer for " .. (e.name or "that item")))
      .. "; the price is ForgeLedger's. Pick it again to retry.")
    ns.RefreshAuction()
  end
  -- 1.52.2 (owner: Red Winter Clothes still on "Searching..."): every search has this watchdog, also when it couldn't
  -- be sent (throttled, no item key); before, those returned early and nothing ever ended the wait
  C_Timer.After(5, function()
    if not (ahOpen and sell.sid == sid and not sell.searched) then return end
    if scanWait() then                          -- held up by the scan: keep waiting, not a failed try
      search(sell.searchFor or e, tries)
      ns.RefreshAuction()
    elseif tries >= 2 then giveUp() else search(sell.searchFor or e, tries + 1) end
  end)
  local loc = findLoc(e)
  if not loc then giveUp((e.name or "that item") .. " isn't in your bags any more"); return end
  local ok, key = pcall(C_AuctionHouse.GetItemKeyFromItem, loc)
  if not ok or not key then giveUp("the game gave no auction key for " .. (e.name or "that item")); return end
  sell.key = key
  if not ready() then sell.pending = true; return end      -- THROTTLED_SYSTEM_READY or the watchdog asks again
  sell.pending = false
  local sorts = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } }
  -- gear: the sell search first; asked again, the plain item search (1.47.3: some gear, e.g. Red Winter Clothes,
  -- sat on "Searching..." for good)
  local sent = pcall(function()
    if e.commodity or tries > 0 then
      C_AuctionHouse.SendSearchQuery(key, sorts, true)
    else
      C_AuctionHouse.SendSellSearchQuery(key, sorts, true)
    end
  end)
  if not sent and tries >= 2 then giveUp() end
end

local function isFav(id) return acct().favs and acct().favs[id] and true or false end
local function setFav(e, on)
  local a = acct()
  a.favs = a.favs or {}
  a.favs[e.id] = on or nil
  ns.RefreshAuction()
end

local function choose(e)
  sell.sel = e
  sell.userPrice, sell.userQty = false, false
  sell.resOffset = 0
  setPrice(nil)
  if e then
    sell.filling = true
    sell.qty:SetText(tostring(postLimit(e)))
    sell.filling = false
    search(e)
  end
  ns.RefreshAuction()
end

-- why a post needs a yes first: locked, below what a vendor pays, or under half ForgeLedger's price
local function confirmWhy(e, qty, p)
  local why = {}
  if isLocked(e.id) then why[#why + 1] = e.name .. " is locked from sale." end
  local vendor = select(11, (C_Item and C_Item.GetItemInfo or GetItemInfo)(e.link or e.id))
  if vendor and vendor > 0 and vendor > p * 0.95 then
    why[#why + 1] = string.format("At %s each it sells for less than a vendor pays (%s each).", money(p), money(vendor))
  elseif e.value and p < e.value * 0.5 then
    why[#why + 1] = string.format("%s each is less than half ForgeLedger's price (%s).", money(p), money(e.value))
  end
  if #why == 0 then return nil end
  return table.concat(why, "\n") .. string.format("\n\nPost %d x %s anyway?", qty, e.name)
end

local function logPost(e, qty, p)
  local list = acct().posts[e.id] or {}
  list[#list + 1] = string.format("%d:%d:%d:%d", time(), qty, p, select(2, durLabel(duration())))
  while #list > 30 do table.remove(list, 1) end
  acct().posts[e.id] = list
end

-- Skip (Shift+Space) and Previous (Backspace), as Auctionator's selling shortcuts
local function selectRel(d)
  local list = sell.list or {}
  if #list == 0 then return end
  local at = 0
  for i, e in ipairs(list) do if sell.sel and e.key == sell.sel.key then at = i end end
  local i = at + d
  if at == 0 then i = d > 0 and 1 or #list end
  if i < 1 or i > #list then return end
  choose(list[i])
  if i <= sell.offset then sell.offset = i - 1 elseif i > sell.offset + BAG_ROWS - 1 then sell.offset = i - BAG_ROWS + 1 end
  ns.RefreshAuction()
end

local function post(confirmed)
  local e = selected()
  if not (e and ahOpen) then return end
  local qty, p = quantity(), price()
  if not p or p < 1 then say("enter a price first."); return end
  if not qty or qty < 1 then say("enter a quantity first."); return end
  local limit = postLimit(e)
  if qty > limit then qty = limit end
  if qty < 1 then say(e.name .. " is no longer in your bags."); return end
  if not ready() then say(busyWhy()); return end
  local dep = deposit(e, qty) or 0
  if dep > GetMoney() then say("you can't pay the " .. money(dep) .. " deposit."); return end
  if not confirmed then
    local why = confirmWhy(e, qty, p)
    if why then StaticPopup_Show("FORGELEDGER_CONFIRM_POST", why); return end
  end
  local loc = findLoc(e)
  if not loc then say(e.name .. " is no longer in your bags."); return end
  local dur = duration()
  if e.commodity then
    if C_AuctionHouse.PostCommodity(loc, dur, qty, p) and AuctionHouseFrame and AuctionHouseFrame.CommoditiesSellFrame then
      pcall(AuctionHouseFrame.CommoditiesSellFrame.CachePendingPost, AuctionHouseFrame.CommoditiesSellFrame, loc, dur, qty, p)
    end
  else
    if C_AuctionHouse.PostItem(loc, dur, qty, nil, p) and AuctionHouseFrame and AuctionHouseFrame.ItemSellFrame then
      pcall(AuctionHouseFrame.ItemSellFrame.CachePendingPost, AuctionHouseFrame.ItemSellFrame, loc, dur, qty, nil, p)
    end
  end
  logPost(e, qty, p)
  say(string.format("posted %d x %s at %s each (%s).", qty, e.link or e.name, money(p), (durLabel(dur))))
  sell.posted = e.key
  -- the item to move on to afterwards (owner's ask, 1.39.0: Auctionator's auto-select next)
  sell.nextKey = nil
  local list = sell.list or {}
  for i, x in ipairs(list) do
    if x.key == e.key then
      local nx = list[i + 1] or list[i - 1]
      sell.nextKey = nx and nx.key
    end
  end
end

StaticPopupDialogs["FORGELEDGER_CONFIRM_POST"] = {
  text = "%s", button1 = ACCEPT or "Accept", button2 = CANCEL or "Cancel",
  OnAccept = function() post(true) end,
  timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}

local function readCommodity(id)
  local out = {}
  for i = 1, C_AuctionHouse.GetNumCommoditySearchResults(id) or 0 do
    local r = C_AuctionHouse.GetCommoditySearchResultInfo(id, i)
    if r then
      out[#out + 1] = { unit = r.unitPrice, qty = r.quantity, mine = r.containsOwnerItem and true or false,
                        left = r.timeLeftSeconds, owned = r.numOwnerItems }
    end
  end
  return out
end

local function readItems(key)
  local out = {}
  for i = 1, C_AuctionHouse.GetNumItemSearchResults(key) or 0 do
    local r = C_AuctionHouse.GetItemSearchResultInfo(key, i)
    if r and (r.buyoutAmount or r.bidAmount) then
      out[#out + 1] = { unit = r.buyoutAmount, bid = r.bidAmount, qty = r.quantity or 1,
                        mine = r.containsOwnerItem and true or false, band = r.timeLeft,
                        ilvl = r.itemKey and r.itemKey.itemLevel, link = r.itemLink }
    end
  end
  table.sort(out, function(a, b) return (a.unit or math.huge) < (b.unit or math.huge) end)
  return out
end

local function sellResults(list)
  sell.results, sell.searched = list, true
  local e = sell.searchFor
  if e and list[1] and list[1].unit and ns.RecordPrice then
    local n = 0
    for _, x in ipairs(list) do if x.unit == list[1].unit then n = n + (x.qty or 1) end end
    ns.RecordPrice(e.id, list[1].unit, n)
  end
  if not sell.userPrice then setPrice((suggest())) end
  -- the game can say 0 can be posted while a scan holds it up: fill the quantity again (1.58.0)
  local limit = e and not sell.userQty and postLimit(e) or 0
  if limit > 0 then
    sell.filling = true
    sell.qty:SetText(tostring(limit))
    sell.filling = false
  end
  ns.RefreshAuction()
end

-- "value:min:sold a day:average sale:recent" (Data.lua)
local function appInfo(id)
  local p = ForgeLedgerPrices and ForgeLedgerPrices.items and ForgeLedgerPrices.items[id]
  if not p then return {} end
  local v, m, sd, avg, rec = p:match("^([^:]*):([^:]*):([^:]*):([^:]*):?([^:]*)$")
  return { value = tonumber(v), min = tonumber(m), sold = tonumber(sd), avg = tonumber(avg), recent = tonumber(rec) }
end

local function ago(t)
  local s = time() - (t or 0)
  if s < 3600 then return math.max(1, math.floor(s / 60)) .. " min ago" end
  if s < 86400 then return math.floor(s / 3600) .. " h ago" end
  local d = math.floor(s / 86400)
  return d .. (d == 1 and " day ago" or " days ago")
end

local BANDS = { [0] = "< 30 min", [1] = "30 min - 2 h", [2] = "2 - 12 h", [3] = "12 - 48 h" }

-- the lower part's three views
local VIEWS = { { "prices", "Current prices" }, { "past", "Price history" }, { "info", "Price info" },
                { "history", "Your history" } }
local RES_COLS = { { "Price each", 130, "RIGHT" }, { "Bid", 110, "RIGHT" }, { "Available", 80, "RIGHT" },
                   { "Item level", 76, "RIGHT" }, { "Time left", 100, "RIGHT" }, { "", 60, "RIGHT" } }

local function infoLines(e)
  local out = {}
  local function add(l, r, c) out[#out + 1] = { l, r or "", c } end
  local a = appInfo(e.id)
  local live, liveN, liveT = nil, nil, nil
  if ns.LiveMin then live, liveN, liveT = ns.LiveMin(e.id) end
  local appT = ForgeLedgerPrices and ForgeLedgerPrices.prices
  add("ForgeLedger's price", a.value and money(a.value) or "none", C.gold)
  if a.min then add("Cheapest at the app's scan", money(a.min) .. (appT and appT > 0 and ("   " .. ago(appT)) or "")) end
  if live then add("Cheapest at the last in-game scan", money(live) .. (liveN and (" x" .. liveN) or "") .. "   " .. ago(liveT)) end
  local lowest = sell.results[1]
  if lowest and lowest.unit then add("Cheapest right now", money(lowest.unit) .. (lowest.mine and "  (yours)" or ""), C.text) end
  if a.recent then add("Recent average (1/3/7 days)", money(a.recent)) end
  if a.sold then add("Sold a day", (a.sold < 10 and string.format("%.1f", a.sold) or string.format("%d", a.sold))) end
  if a.avg then add("Average sale", money(a.avg)) end
  local vendor = select(11, (C_Item and C_Item.GetItemInfo or GetItemInfo)(e.link or e.id))
  if vendor and vendor > 0 then add("Vendor pays", money(vendor)) end
  local held = 0
  for _, c in pairs(ns.Characters and ns.Characters() or {}) do
    held = held + (c.bags and c.bags[e.id] or 0) + (c.bank and c.bank[e.id] or 0) + (c.mail and c.mail[e.id] or 0)
  end
  if held > 0 then add("All characters hold", held .. " (bags, bank, mail)") end
  if isLocked(e.id) then add("Locked from sale", "right-click it in the list to unlock", C.goldSoft) end
  return out
end

-- the lowest price each day (Data.lua's ForgeLedgerHistory: the app's own scans, else Umbral's daily lowest),
-- newest first, with today's in-game read and the listings right now on top
local function pastLines(e)
  local out = {}
  local lowest = sell.results[1]
  if lowest and lowest.unit then
    out[#out + 1] = { "Right now", money(lowest.unit) .. "  x" .. (lowest.qty or 1), C.gold }
  end
  if ns.LiveMin then
    local live, n, t = ns.LiveMin(e.id)
    if live then out[#out + 1] = { "Last in-game scan, " .. ago(t), money(live) .. (n and ("  x" .. n) or ""), C.text } end
  end
  -- per day the lowest of: the in-game record (ns.Daily, every read and search), the app's scans, Umbral's
  local days = {}
  local function put(day, unit, qty, src)
    day, unit = tonumber(day), tonumber(unit)
    local cur = days[day]
    if not cur or unit < cur.unit or (unit == cur.unit and src == "in game") then
      days[day] = { unit = unit, qty = tonumber(qty) or 0, src = src }
    end
  end
  for day, unit, qty in ((ns.Daily and ns.Daily(e.id)) or ""):gmatch("(%d+):(%d+):(%d+)") do put(day, unit, qty, "in game") end
  local s = ForgeLedgerHistory and ForgeLedgerHistory[e.id]
  for day, unit, qty, src in (s or ""):gmatch("(%d+):(%d+):(%d+):(%a)") do
    put(day, unit, qty, src == "o" and "app scans" or "Umbral")
  end
  local order = {}
  for day in pairs(days) do order[#order + 1] = day end
  table.sort(order, function(a, b) return a > b end)
  local lo, hi, sum, n = nil, nil, 0, 0
  for _, day in ipairs(order) do
    if n >= 21 then break end
    local x = days[day]
    lo = (not lo or x.unit < lo) and x.unit or lo
    hi = (not hi or x.unit > hi) and x.unit or hi
    sum, n = sum + x.unit, n + 1
    out[#out + 1] = { date("%a %d %b", day + 43200), money(x.unit) .. (x.qty > 0 and ("  x" .. x.qty) or "") ..
      "  |cff5c5c63" .. x.src .. "|r", C.muted }
  end
  if n > 0 then
    sell.pastNote = string.format("lowest each day: %d days, low %s, average %s, high %s", n, money(lo), money(sum / n), money(hi))
  else
    sell.pastNote = "no history yet for this item"
    if #out == 0 then out[1] = { "No price history yet: it builds up with every scan and search.", "", C.muted } end
  end
  return out
end

local function historyLines(e)
  local ev = {}
  for _, s in ipairs(acct().posts[e.id] or {}) do
    local t, q, u, h = s:match("^(%d+):(%d+):(%d+):?(%d*)")
    if t then ev[#ev + 1] = { t = tonumber(t), what = "Posted", qty = tonumber(q), unit = tonumber(u), h = tonumber(h) } end
  end
  local hist = ns.History and ns.History(e.id)
  for _, r in ipairs(hist and hist.sales or {}) do ev[#ev + 1] = { t = r.t or 0, what = "Sold", qty = r.qty, unit = r.unit } end
  for _, r in ipairs(hist and hist.buys or {}) do ev[#ev + 1] = { t = r.t or 0, what = "Bought", qty = r.qty, unit = r.unit } end
  table.sort(ev, function(a, b) return a.t > b.t end)
  local out = {}
  for _, x in ipairs(ev) do
    local c = x.what == "Sold" and C.good or (x.what == "Bought" and C.goldSoft or C.text)
    out[#out + 1] = { string.format("%s %d x %s", x.what, x.qty or 0, money(x.unit)) .. (x.h and x.h > 0 and ("  (" .. x.h .. " h)") or ""),
                      ago(x.t), c }
  end
  if #out == 0 then out[1] = { "Nothing posted, sold or bought yet.", "", C.muted } end
  return out
end

local function buildSell(p)
  local f = CreateFrame("Frame", nil, p)
  f:SetAllPoints()
  sell.f = f

  -- the bag list
  local list = panel(f)
  list:SetPoint("TOPLEFT", PAD, -56); list:SetPoint("BOTTOMLEFT", PAD, PAD)
  list:SetWidth(LIST_W)
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, d) sell.offset = sell.offset - d * 3; ns.RefreshAuction() end)
  local head = CreateFrame("Frame", nil, list)
  head:SetPoint("TOPLEFT", 1, -1); head:SetPoint("TOPRIGHT", -1, -1); head:SetHeight(22)
  local hb = tex(head, C.panel2); hb:SetAllPoints()
  local a = label(head, "In your bags"); a:SetPoint("LEFT", 8, 0)
  local b = label(head, "Value each"); b:SetPoint("RIGHT", -8, 0)
  sell.rows = {}
  for k = 1, BAG_ROWS do
    local r = CreateFrame("Button", nil, list)
    r:SetHeight(ROW_H)
    r:SetPoint("TOPLEFT", 1, -24 - (k - 1) * ROW_H); r:SetPoint("RIGHT", -1, 0)
    r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    r.bg = tex(r, k % 2 == 0 and C.stripe or C.panel); r.bg:SetAllPoints()
    r.sel = tex(r, C.sel, "BORDER"); r.sel:SetAllPoints(); r.sel:Hide()
    r.hl = tex(r, C.hover, "BORDER"); r.hl:SetAllPoints(); r.hl:Hide()
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(18, 18); r.icon:SetPoint("LEFT", 5, 0); r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    r.lock = r:CreateTexture(nil, "OVERLAY")
    r.lock:SetSize(12, 14); r.lock:SetPoint("BOTTOMRIGHT", r.icon, "BOTTOMRIGHT", 3, -2)
    r.lock:SetTexture("Interface\\PetBattles\\PetBattle-LockIcon")
    r.star = r:CreateTexture(nil, "OVERLAY")
    r.star:SetSize(12, 12); r.star:SetPoint("TOPLEFT", r.icon, "TOPLEFT", -4, 4)
    r.star:SetTexture("Interface\\COMMON\\ReputationStar"); r.star:SetTexCoord(0, 0.5, 0, 0.5)
    r.name = text(r, "GameFontHighlightSmall", C.text)
    r.name:SetPoint("LEFT", 28, 0); r.name:SetWidth(LIST_W - 110)
    r.value = text(r, "GameFontHighlightSmall", C.goldSoft)
    r.value:SetPoint("RIGHT", -8, 0); r.value:SetJustifyH("RIGHT")
    r:SetScript("OnEnter", function(self)
      self.hl:Show()
      if self.e then
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if self.e.link then GameTooltip:SetHyperlink(self.e.link) else GameTooltip:SetItemByID(self.e.id) end
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(isLocked(self.e.id) and "Locked from sale. Right-click to unlock." or "Right-click to lock it from sale.",
          0.91, 0.71, 0.3)
        GameTooltip:AddLine(isFav(self.e.id) and "A favourite. Ctrl-click to unpin it." or "Ctrl-click to pin it to the top as a favourite.",
          0.91, 0.71, 0.3)
        GameTooltip:Show()
      end
    end)
    r:SetScript("OnLeave", function(self) self.hl:Hide(); GameTooltip:Hide() end)
    r:SetScript("OnClick", function(self, button)
      if not self.e then return end
      if button == "RightButton" then setLocked(self.e, not isLocked(self.e.id))
      elseif IsControlKeyDown() then setFav(self.e, not isFav(self.e.id))
      else choose(self.e) end
    end)
    sell.rows[k] = r
  end
  sell.empty = label(list, "Nothing in your bags can be auctioned.", C.muted)
  sell.empty:SetPoint("CENTER")
  sell.showLocked = flatButton(list, "", LIST_W - 2, 22, function()
    o().showLocked = not o().showLocked
    ns.RefreshAuction()
  end)
  sell.showLocked:SetPoint("BOTTOMLEFT", 1, 1)

  -- the chosen item
  local x = PAD + LIST_W + PAD
  local right = CreateFrame("Frame", nil, f)
  right:SetPoint("TOPLEFT", x, -56); right:SetPoint("BOTTOMRIGHT", -PAD, PAD)
  sell.right = right
  sell.icon = right:CreateTexture(nil, "ARTWORK")
  sell.icon:SetSize(40, 40); sell.icon:SetPoint("TOPLEFT", 0, 0); sell.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  sell.name = text(right, "GameFontHighlightLarge", C.text, 16)
  sell.name:SetPoint("TOPLEFT", sell.icon, "TOPRIGHT", 10, -2); sell.name:SetPoint("RIGHT", -110, 0)
  sell.sub = label(right, "", C.muted)
  sell.sub:SetPoint("TOPLEFT", sell.name, "BOTTOMLEFT", 0, -5); sell.sub:SetPoint("RIGHT", -110, 0)
  sell.lockBtn = actionButton(right, "Lock", 100, 24, function()
    local e = selected()
    if e then setLocked(e, not isLocked(e.id)) end
  end)
  sell.lockBtn:SetPoint("TOPRIGHT", 0, -2)
  sell.favBtn = actionButton(right, "Favourite", 100, 24, function()
    local e = selected()
    if e then setFav(e, not isFav(e.id)) end
  end)
  sell.favBtn:SetPoint("TOPRIGHT", sell.lockBtn, "BOTTOMRIGHT", 0, -4)
  sell.pick = label(right, "Pick an item on the left. Right-click one to lock it from sale.", C.muted, 13)
  sell.pick:SetPoint("TOPLEFT", 0, -14)

  local y = -52
  local ql = label(right, "Quantity", C.text, 12); ql:SetPoint("TOPLEFT", 0, y - 6)
  sell.qty = editBox(right, 70, "0")
  sell.qty:SetPoint("TOPLEFT", 80, y)
  sell.qty:SetNumeric(true)
  sell.qty.onChange = function(_, user)
    if user then sell.userQty = true end
    ns.RefreshAuction()
  end
  sell.max = actionButton(right, "Max", 46, 26, function()
    local e = selected()
    if e then sell.qty:SetText(tostring(postLimit(e))) end
  end)
  sell.max:SetPoint("LEFT", sell.qty, "RIGHT", 6, 0)
  sell.of = label(right, "", C.muted); sell.of:SetPoint("LEFT", sell.max, "RIGHT", 8, 0)
  local dl = label(right, "Duration", C.text, 12); dl:SetPoint("TOPLEFT", 300, y - 6)
  sell.durs = {}
  local prev
  for i = 1, 3 do
    local b2 = flatButton(right, (durLabel(i)), 52, 26, function()
      o().dur = i
      ns.RefreshAuction()
    end)
    if prev then b2:SetPoint("LEFT", prev, "RIGHT", 5, 0) else b2:SetPoint("TOPLEFT", 364, y) end
    b2.i = i
    sell.durs[i] = b2
    prev = b2
  end

  y = y - 34
  local pl = label(right, "Price each", C.text, 12); pl:SetPoint("TOPLEFT", 0, y - 6)
  sell.price = editBox(right, 150, "0")
  sell.price:SetPoint("TOPLEFT", 80, y)
  sell.price.onChange = function(_, user) if user and not sell.filling then sell.userPrice = true end; ns.RefreshAuction() end
  local ul = label(right, "Undercut %", C.text, 12); ul:SetPoint("TOPLEFT", 300, y - 6)
  sell.undercut = editBox(right, 46, "0")
  sell.undercut:SetPoint("TOPLEFT", 380, y)
  sell.undercut:SetText(tostring(o().undercut))
  sell.undercut.onChange = function(self, user)
    if not user then return end
    o().undercut = math.max(0, math.min(99, tonumber(self:GetText()) or 0))
    if not sell.userPrice then setPrice((suggest())) end
    ns.RefreshAuction()
  end
  sell.why = label(right, "", C.dim)
  sell.why:SetPoint("LEFT", sell.undercut, "RIGHT", 10, 0); sell.why:SetPoint("RIGHT", 0, 0)

  -- deposit / total / after the cut, as stat tiles
  y = y - 38
  sell.tiles = {}
  local tw = 140
  for k, name in ipairs({ "Deposit", "Total price", "After the 5% cut", "Profit vs ForgeLedger" }) do
    local t = CreateFrame("Frame", nil, right, "BackdropTemplate")
    t:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    t:SetBackdropColor(hex(C.panel)); t:SetBackdropBorderColor(hex(C.border))
    t:SetSize(tw - 6, 42)
    t:SetPoint("TOPLEFT", (k - 1) * tw, y)
    t.k = label(t, name, C.muted); t.k:SetPoint("TOPLEFT", 8, -6)
    t.v = text(t, "GameFontHighlight", C.text, 13); t.v:SetPoint("BOTTOMLEFT", 8, 6)
    sell.tiles[k] = t
  end
  sell.tiles[4].k:SetText("vs ForgeLedger's price")
  -- on a flip, the fourth tile shows its profit or loss; hovering lists the purchases (1.52.0)
  sell.tiles[4]:EnableMouse(true)
  sell.tiles[4]:SetScript("OnEnter", function(self)
    local f = sell.flip
    if not f then return end
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:SetText("Flip: your auction purchases not sold yet")
    for _, l in ipairs(f.lots) do
      GameTooltip:AddDoubleLine(string.format("%d bought %s%s", l.qty, date("%d %b %H:%M", l.t),
        l.house and (" on " .. l.house) or ""), money(l.unit) .. " each", 1, 1, 1, 1, 1, 1)
      if (l.dep or 0) >= 1 then
        GameTooltip:AddDoubleLine("    deposits lost on them so far", "-" .. money(math.floor(l.dep + 0.5)), 0.6, 0.6, 0.6, 1, 0.45, 0.45)
      end
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddDoubleLine("Posting " .. f.qty .. ", " .. f.n .. " of them bought", "cost " .. money(f.cost), 0.8, 0.8, 0.8, 0.8, 0.8, 0.8)
    if f.dep >= 1 then
      GameTooltip:AddDoubleLine("Deposits lost (cancelled or ran out)", "-" .. money(math.floor(f.dep + 0.5)), 0.8, 0.8, 0.8, 1, 0.45, 0.45)
    end
    GameTooltip:AddDoubleLine("At this price, after the cut", money(math.floor(f.net)), 0.8, 0.8, 0.8, 0.8, 0.8, 0.8)
    if f.postDep and f.postDep > 0 then
      GameTooltip:AddDoubleLine("This post's deposit, lost if it doesn't sell", money(f.postDep), 0.6, 0.6, 0.6, 0.6, 0.6, 0.6)
    end
    if f.n < f.qty then
      GameTooltip:AddLine(string.format("The other %d weren't bought on the auction house (or before the last 30 days), so they aren't counted.", f.qty - f.n), 0.6, 0.6, 0.6, true)
    end
    GameTooltip:AddLine("Purchases are matched oldest first; sales already made used up the oldest. A deposit comes back when the listing sells and is lost when it's cancelled or runs out (recorded from addon 1.40.0).", 0.6, 0.6, 0.6, true)
    GameTooltip:Show()
  end)
  sell.tiles[4]:SetScript("OnLeave", function() GameTooltip:Hide() end)

  y = y - 50
  sell.warn = label(right, "", C.goldSoft)
  sell.warn:SetPoint("TOPLEFT", 0, y - 4); sell.warn:SetPoint("RIGHT", -110, 0)
  sell.useApp = actionButton(right, "Use its price", 100, 22, function()
    local e = selected()
    if e and e.value then sell.userPrice = true; setPrice(e.value); ns.RefreshAuction() end
  end)
  sell.useApp:SetPoint("TOPRIGHT", 0, y)

  y = y - 28
  sell.post = actionButton(right, "Post", 10, 32, function() post(false) end, true)
  sell.post:SetPoint("TOPLEFT", 0, y); sell.post:SetPoint("RIGHT", -150, 0)
  sell.autoNext = flatButton(right, "", 142, 32, function()
    o().autoNext = not (o().autoNext ~= false)
    ns.RefreshAuction()
  end)
  sell.autoNext:SetPoint("TOPRIGHT", 0, y)
  sell.autoNext:SetScript("OnEnter", function(self)
    self:SetBackdropColor(hex(C.hover))
    GameTooltip:SetOwner(self, "ANCHOR_TOP"); GameTooltip:SetText("After posting")
    GameTooltip:AddLine("On: the next item in the list is picked after each post. Shift+Space skips an item, Backspace goes back.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  sell.autoNext:SetScript("OnLeave", function(self) self:SetBackdropColor(hex(self.on and C.sel or C.panel2)); GameTooltip:Hide() end)
  sell.post.label:SetFont(sell.post.label:GetFont(), 13, "")

  -- the lower part: Current prices / Price info / Your history
  y = y - 44
  sell.views = {}
  local px = 0
  for _, v in ipairs(VIEWS) do
    local vb = CreateFrame("Button", nil, right)
    vb.label = text(vb, "GameFontHighlight", C.text, 13)
    vb.label:SetPoint("LEFT", 10, 0)
    vb.label:SetText(v[2])
    vb:SetSize(vb.label:GetStringWidth() + 20, 24)
    vb:SetPoint("TOPLEFT", px, y)
    vb.bar = tex(vb, C.gold, "ARTWORK"); vb.bar:SetPoint("LEFT"); vb.bar:SetSize(3, 18)
    vb:SetScript("OnClick", function() o().view = v[1]; sell.resOffset = 0; ns.RefreshAuction() end)
    vb.key = v[1]
    sell.views[#sell.views + 1] = vb
    px = px + vb:GetWidth() + 10
  end
  sell.viewNote = label(right, "", C.dim); sell.viewNote:SetPoint("TOPRIGHT", 0, y - 6)

  local res = panel(right)
  res:SetPoint("TOPLEFT", 0, y - 28); res:SetPoint("BOTTOMRIGHT", 0, 0)
  res:EnableMouseWheel(true)
  res:SetScript("OnMouseWheel", function(_, d) sell.resOffset = (sell.resOffset or 0) - d * 3; ns.RefreshAuction() end)
  sell.resHead = CreateFrame("Frame", nil, res)
  sell.resHead:SetPoint("TOPLEFT", 1, -1); sell.resHead:SetPoint("TOPRIGHT", -1, -1); sell.resHead:SetHeight(22)
  local rh = tex(sell.resHead, C.panel2); rh:SetAllPoints()
  local cx = 0
  for _, col in ipairs(RES_COLS) do
    local fs = label(sell.resHead, col[1]); fs:SetPoint("LEFT", cx, 0); fs:SetWidth(col[2] - 10); fs:SetJustifyH(col[3])
    cx = cx + col[2]
  end
  sell.res = {}
  for k = 1, RESULT_ROWS do
    local r = CreateFrame("Button", nil, res)
    r:SetHeight(20)
    r:SetPoint("TOPLEFT", 1, -24 - (k - 1) * 20); r:SetPoint("RIGHT", -1, 0)
    r.bg = tex(r, k % 2 == 0 and C.stripe or C.panel); r.bg:SetAllPoints()
    r.hl = tex(r, C.hover, "BORDER"); r.hl:SetAllPoints(); r.hl:Hide()
    r.cells = {}
    local c2 = 0
    for c, col in ipairs(RES_COLS) do
      local fs = text(r, "GameFontHighlightSmall", C.text)
      fs:SetPoint("LEFT", c2, 0); fs:SetWidth(col[2] - 10); fs:SetJustifyH(col[3])
      r.cells[c] = fs
      c2 = c2 + col[2]
    end
    -- the info / history views use two cells: a label on the left and its value on the right
    r.l = text(r, "GameFontHighlightSmall", C.muted); r.l:SetPoint("LEFT", 10, 0)
    r.r = text(r, "GameFontHighlightSmall", C.text); r.r:SetPoint("RIGHT", -10, 0); r.r:SetJustifyH("RIGHT")
    r:SetScript("OnEnter", function(self) if self.unit then self.hl:Show() end end)
    r:SetScript("OnLeave", function(self) self.hl:Hide() end)
    r:SetScript("OnClick", function(self)          -- post at this listing's price
      if self.unit then sell.userPrice = true; setPrice(self.unit); ns.RefreshAuction() end
    end)
    sell.res[k] = r
  end
  sell.resNote = label(res, "", C.muted); sell.resNote:SetPoint("CENTER", 0, -10)
  sell.resNote:SetWidth(340); sell.resNote:SetWordWrap(true); sell.resNote:SetJustifyH("CENTER")
end

local function setTile(k, s, color)
  local t = sell.tiles[k]
  t.v:SetText(s or "-")
  paint(t.v, color or C.text)
end

local function refreshSell()
  if sell.dirty or not sell.all then
    sell.all = bagItems()
    sell.dirty = false
  end
  local showLocked = o().showLocked
  local list, nLocked = {}, 0
  for _, e in ipairs(sell.all) do
    if isLocked(e.id) then nLocked = nLocked + 1 end
    if showLocked or not isLocked(e.id) then list[#list + 1] = e end
  end
  -- favourites first (ctrl-click), keeping the value order within each part
  local favs, rest = {}, {}
  for _, e in ipairs(list) do if isFav(e.id) then favs[#favs + 1] = e else rest[#rest + 1] = e end end
  for _, e in ipairs(rest) do favs[#favs + 1] = e end
  list = favs
  sell.list = list
  -- keep the chosen item (by key)
  if sell.sel then
    local again
    for _, e in ipairs(list) do if e.key == sell.sel.key then again = e end end
    sell.sel = again
  end
  local rowsShown = BAG_ROWS - 1
  sell.offset = math.max(0, math.min(sell.offset, #list - rowsShown))
  for k, r in ipairs(sell.rows) do
    local e = k <= rowsShown and list[sell.offset + k]
    r.e = e or nil
    if e then
      local locked = isLocked(e.id)
      r.icon:SetTexture(e.icon)
      r.icon:SetDesaturated(locked)
      r.lock:SetShown(locked)
      r.star:SetShown(isFav(e.id))
      r.name:SetText(e.name .. (e.count > 1 and ("  |cff8b8b93x" .. e.count .. "|r") or ""))
      r.name:SetTextColor(U.itemColor(e.id))
      r.name:SetAlpha(locked and 0.5 or 1)
      r.value:SetText(e.value and money(e.value) or "")
      r.value:SetAlpha(locked and 0.5 or 1)
      r.sel:SetShown(sell.sel ~= nil and sell.sel.key == e.key)
      r:Show()
    else
      r:Hide()
    end
  end
  sell.empty:SetShown(#list == 0)
  sell.showLocked.label:SetText(nLocked == 0 and "No locked items (right-click one to lock it)" or
    ((showLocked and "Hide locked items" or "Show locked items") .. " (" .. nLocked .. ")"))
  paint(sell.showLocked.label, nLocked == 0 and C.dim or C.text)

  local e = sell.sel
  for _, w in ipairs({ sell.icon, sell.name, sell.sub, sell.lockBtn, sell.favBtn }) do w:SetShown(e ~= nil) end
  sell.pick:SetShown(e == nil)
  for _, b in ipairs(sell.durs) do
    local on = b.i == o().dur
    b.on = on
    b:SetBackdropColor(hex(on and C.sel or C.panel2)); b:SetBackdropBorderColor(hex(on and C.gold or C.border))
    paint(b.label, on and C.gold or C.text)
  end
  local an = o().autoNext ~= false
  sell.autoNext.label:SetText(an and "Then next item: on" or "Then next item: off")
  sell.autoNext.on = an
  sell.autoNext:SetBackdropColor(hex(an and C.sel or C.panel2)); sell.autoNext:SetBackdropBorderColor(hex(an and C.gold or C.border))
  paint(sell.autoNext.label, an and C.gold or C.muted)
  local view = o().view or "prices"
  for _, vb in ipairs(sell.views) do
    local on = vb.key == view
    paint(vb.label, on and C.gold or C.muted)
    vb.bar:SetShown(on)
  end
  if not e then
    for k = 1, 4 do setTile(k, "-", C.dim) end
    sell.warn:SetText(""); sell.useApp:Hide(); sell.of:SetText(""); sell.why:SetText("")
    sell.post.label:SetText("Post"); sell.post:SetUsable(false)
    sell.resHead:Hide()
    for _, r in ipairs(sell.res) do r:Hide() end
    sell.resNote:SetText(""); sell.viewNote:SetText("")
    return
  end
  local locked = isLocked(e.id)
  sell.icon:SetTexture(e.icon)
  sell.name:SetText(e.name); sell.name:SetTextColor(U.itemColor(e.id))
  local limit = postLimit(e)
  local a = appInfo(e.id)
  local bits = { e.count .. " in your bags" }
  if a.sold then bits[#bits + 1] = (a.sold < 10 and string.format("%.1f", a.sold) or string.format("%d", a.sold)) .. " sold a day" end
  if not e.commodity then bits[#bits + 1] = "each its own auction" end
  if locked then bits[#bits + 1] = "|cffe8b64clocked from sale|r" end
  do
    local fl = ns.OpenFlipLots and ns.OpenFlipLots(e.id) or {}
    if #fl > 0 then
      local n, c = 0, 0
      for _, l in ipairs(fl) do n, c = n + l.qty, c + l.qty * l.unit end
      bits[#bits + 1] = string.format("|cff7fd67fflip: %d bought at %s|r", n, money(math.floor(c / n + 0.5)))
    end
  end
  sell.sub:SetText(table.concat(bits, "   "))
  sell.lockBtn.label:SetText(locked and "Unlock" or "Lock")
  sell.favBtn.label:SetText(isFav(e.id) and "Unfavourite" or "Favourite")
  sell.of:SetText("of " .. limit)

  local p, qty = price(), quantity() or 0
  local dep = deposit(e, qty)
  paint(sell.price, p and C.text or C.bad)
  local _, why = suggest()
  sell.why:SetText(why and not sell.userPrice and why or (sell.userPrice and "your price" or ""))
  setTile(1, dep and money(dep) or "-")
  setTile(2, p and qty > 0 and money(p * qty) or "-", C.gold)
  local cut = ns.AuctionCut and ns.AuctionCut() or 0.05
  sell.tiles[3].k:SetText(string.format("After the %d%% cut", cut * 100 + 0.5))
  setTile(3, p and qty > 0 and money(math.floor(p * qty * (1 - cut))) or "-", C.goldSoft)
  -- a flip (owner's ask, 1.52.0): auction purchases of this item not sold yet -> profit or loss at this price
  local lots = ns.OpenFlipLots and ns.OpenFlipLots(e.id) or {}
  sell.flip = nil
  if #lots > 0 and p and qty > 0 then
    local n, cost, dep, need = 0, 0, 0, qty
    for _, l in ipairs(lots) do
      if need <= 0 then break end
      local take = math.min(l.qty, need)
      n, cost, need = n + take, cost + take * l.unit, need - take
      dep = dep + (l.dep or 0) * take / l.qty         -- deposits already lost on these (1.53.0)
    end
    local net = p * n * (1 - cut)
    sell.flip = { lots = lots, n = n, qty = qty, cost = cost, dep = dep, net = net, gain = net - cost - dep,
                  postDep = deposit(e, qty) }
  end
  if sell.flip then
    local f = sell.flip
    sell.tiles[4].k:SetText(f.n < qty and string.format("Flip profit (%d of %d)", f.n, qty) or "Flip profit / loss")
    local g = math.floor(f.gain + 0.5)
    setTile(4, (g >= 0 and "+" or "-") .. money(math.abs(g)) .. string.format("  %+.0f%%", f.cost > 0 and g / f.cost * 100 or 0),
      g >= 0 and C.good or C.bad)
  elseif p and e.value then
    sell.tiles[4].k:SetText("vs ForgeLedger's price")
    local d = (p - e.value) / e.value
    setTile(4, string.format("%+.0f%%", d * 100), d >= -0.05 and C.good or (d >= -0.25 and C.goldSoft or C.bad))
  else
    sell.tiles[4].k:SetText("vs ForgeLedger's price")
    setTile(4, "-", C.dim)
  end

  local lowest = sell.results[1]
  local warn
  if sell.searched and lowest and lowest.unit and not lowest.mine and e.value and lowest.unit < e.value * 0.85 then
    warn = string.format("The cheapest listing (%s) is well below ForgeLedger's price (%s): a stray?",
      money(lowest.unit), money(e.value))
  elseif sell.searched and not lowest then
    warn = "Nothing listed right now" .. (e.value and ", so it starts at ForgeLedger's price." or ".")
  end
  if locked then warn = "Locked from sale: posting asks first." end
  sell.warn:SetText(warn or "")
  sell.useApp:SetShown(not locked and warn ~= nil and e.value ~= nil and p ~= e.value)

  local ok = ahOpen and p and p > 0 and qty > 0 and qty <= limit and ready()
  sell.post.label:SetText(ok and string.format("Post %d x %s at %s each for %s   (Space)", qty, e.name, money(p),
      (durLabel(o().dur))) or (not ready() and ahOpen and "Waiting for the auction house..." or "Post"))
  sell.post:SetUsable(ok and true or false)

  -- the lower part
  local rows, isTable
  if view == "prices" then
    rows, isTable = sell.results, true
  elseif view == "past" then
    rows = pastLines(e)
  elseif view == "info" then
    rows = infoLines(e)
  else
    rows = historyLines(e)
  end
  sell.resHead:SetShown(isTable and true or false)
  sell.resOffset = math.max(0, math.min(sell.resOffset or 0, #rows - RESULT_ROWS))
  for k, r in ipairs(sell.res) do
    local x = rows[sell.resOffset + k]
    r.unit = nil
    for _, c in ipairs(r.cells) do c:SetText("") end
    r.l:SetText(""); r.r:SetText("")
    if x and isTable then
      r:ClearAllPoints(); r:SetPoint("TOPLEFT", 1, -24 - (k - 1) * 20); r:SetPoint("RIGHT", -1, 0)
      r.unit = x.unit
      local c = r.cells
      c[1]:SetText(x.unit and money(x.unit) or "bid only"); paint(c[1], (sell.resOffset + k) == 1 and C.gold or C.text)
      c[2]:SetText(x.bid and x.bid > 0 and money(x.bid) or ""); paint(c[2], C.muted)
      c[3]:SetText(x.qty or 1)
      c[4]:SetText(x.ilvl and x.ilvl > 0 and x.ilvl or ""); paint(c[4], C.muted)
      c[5]:SetText(x.left and ((x.left >= 3600 and math.floor(x.left / 3600) .. " h") or math.max(1, math.floor(x.left / 60)) .. " min")
        or (x.band and BANDS[x.band]) or ""); paint(c[5], C.muted)
      c[6]:SetText(x.mine and "Yours" or ""); paint(c[6], C.good)
      r:Show()
    elseif x then
      r:ClearAllPoints(); r:SetPoint("TOPLEFT", 1, -4 - (k - 1) * 20); r:SetPoint("RIGHT", -1, 0)
      r.l:SetText(x[1]); paint(r.l, x[3] or C.muted)
      r.r:SetText(x[2])
      r:Show()
    else
      r:Hide()
    end
  end
  if view == "prices" then
    sell.resNote:SetText(not sell.searched and (scanWait() and SCAN_NOTE or "Searching...") or (#rows == 0 and "None listed." or ""))
    sell.viewNote:SetText(#rows > 0 and (#rows .. " listings, cheapest first: click one to post at its price") or "")
  else
    sell.resNote:SetText("")
    sell.viewNote:SetText(view == "history" and "posts from this window, sales and purchases from your mail" or
      (view == "past" and (sell.pastNote or "") or "ForgeLedger's numbers for this item"))
  end
end

-- ------------------------------------------------------------------ sortable column headers
-- (owner's ask, 1.40.1) click a header to sort by it, again to reverse; the choice is kept per table
local function sortHeads(head, cols, x0, inset, stateKey, keys)
  local heads = {}
  local x = x0
  for i, col in ipairs(cols) do
    local b = CreateFrame("Button", nil, head)
    b:SetPoint("LEFT", x, 0); b:SetSize(col[2], 22)
    b.fs = label(b, col[1])
    b.fs:SetPoint("LEFT", inset, 0); b.fs:SetWidth(col[2] - 2 * inset); b.fs:SetJustifyH(col[3] or "LEFT")
    b.key, b.title = keys[i], col[1]
    if b.key then
      b:SetScript("OnClick", function(self)
        local st = o()[stateKey]
        if st and st[1] == self.key then st[2] = not st[2] else o()[stateKey] = { self.key, false } end
        ns.RefreshAuction()
      end)
      b:SetScript("OnEnter", function(self) paint(self.fs, C.text) end)
      b:SetScript("OnLeave", function() ns.RefreshAuction() end)
    end
    heads[i] = b
    x = x + col[2]
  end
  return heads
end

local function paintHeads(heads, stateKey)
  local st = o()[stateKey]
  for _, b in ipairs(heads) do
    local on = st and b.key and st[1] == b.key
    b.fs:SetText(b.title .. (on and (st[2] and "  v" or "  ^") or ""))
    paint(b.fs, on and C.gold or C.muted)
  end
end

-- a sorted copy; values from fn(x), nil last
local function sorted(list, fn, desc)
  local out, val = {}, {}
  for i, x in ipairs(list) do out[i] = x; val[x] = fn(x) end
  table.sort(out, function(a, b)
    local va, vb = val[a], val[b]
    if va == nil then return false end
    if vb == nil then return true end
    if va == vb then return false end
    if desc then return va > vb end
    return va < vb
  end)
  return out
end

-- ------------------------------------------------------------------ Cancel
local function ownedRows()
  local out = {}
  for i = 1, C_AuctionHouse.GetNumOwnedAuctions() or 0 do
    local a = C_AuctionHouse.GetOwnedAuctionInfo(i)
    if a and a.auctionID then
      local id = a.itemKey and a.itemKey.itemID
      out[#out + 1] = { id = a.auctionID, item = id, key = a.itemKey, link = a.itemLink, qty = a.quantity or 1,
                        price = a.buyoutAmount, bidder = a.bidder, sold = a.status == 1, left = a.timeLeftSeconds,
                        name = itemName(id, a.itemLink) }
    end
  end
  return out
end

local function keyString(key)
  return key and table.concat({ key.itemID or 0, key.itemLevel or 0, key.itemSuffix or 0, key.battlePetSpeciesID or 0 }, ":") or "?"
end

-- the cheapest listing by someone else, per item, from a live search; or the last scan's
local function lowestFor(r)
  local live = can.lowest[keyString(r.key)]
  if live ~= nil then return live or nil, "now" end
  if ns.LiveMin then
    local unit, _, t = ns.LiveMin(r.item)
    if unit then return unit, t end
  end
end

local function undercut(r)
  if r.sold or not r.price or r.bidder then return false end
  local low, when = lowestFor(r)
  return low ~= nil and low < r.price and when == "now"
end

local function doCancel(r)
  if not (r and ahOpen) or r.sold then return end
  C_AuctionHouse.CancelAuction(r.id)
  say("cancelled " .. (r.link or r.name) .. ".")
end

StaticPopupDialogs["FORGELEDGER_CONFIRM_CANCEL"] = {
  text = "%s", button1 = YES or "Yes", button2 = NO or "No",
  OnAccept = function(_, data) doCancel(data) end,
  timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}

-- asks first (owner's ask, 1.35.0); the game takes the Yes click as the hardware event cancelling needs
local function cancelAuction(r)
  if not (r and ahOpen) or r.sold then return end
  if C_AuctionHouse.CanCancelAuction and not C_AuctionHouse.CanCancelAuction(r.id) then
    say("that auction can't be cancelled (it has a bid, or it's sold).")
    return
  end
  local okC, cost = pcall(C_AuctionHouse.GetCancelCost, r.id)
  local low = lowestFor(r)
  local msg = string.format("Cancel %d x %s at %s each?%s%s", r.qty or 1, r.name, r.price and money(r.price) or "bid",
    low and ("\nCheapest now: " .. money(low) .. ".") or "",
    okC and cost and cost > 0 and ("\nCancelling costs " .. money(cost) .. ".") or "\nThe deposit is not returned.")
  local d = StaticPopup_Show("FORGELEDGER_CONFIRM_CANCEL", msg)
  if d then d.data = r end
end

-- check each item's listings, one search at a time
local function checkNext()
  local q = can.queue
  if not q then return end
  if #q == 0 then can.queue, can.current = nil, nil; ns.RefreshAuction(); return end
  if not ready() or scanWait() then C_Timer.After(0.3, checkNext); return end
  local r = table.remove(q, 1)
  can.current = r
  local sorts = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } }
  C_AuctionHouse.SendSearchQuery(r.key, sorts, true)
  -- no answer in 6 s: leave this item unchecked and go on (1.47.3; a stuck check used to hold its item's answers)
  C_Timer.After(6, function()
    if can.current == r then can.current = nil; checkNext() end
  end)
  ns.RefreshAuction()
end

local function checkUndercuts()
  local seen, q = {}, {}
  for _, r in ipairs(can.rows) do
    if not r.sold and r.key then
      local k = keyString(r.key)
      if not seen[k] then seen[k] = true; q[#q + 1] = r end
    end
  end
  can.lowest = {}
  can.queue, can.total = q, #q
  checkNext()
end

local function cancelResults(list)
  local r = can.current
  if not r then return end
  local low = false
  for _, x in ipairs(list) do
    if not x.mine then low = x.unit; break end
  end
  can.lowest[keyString(r.key)] = low
  can.current = nil
  C_Timer.After(0.1, checkNext)
  ns.RefreshAuction()
end

local CAN_COLS = { { "Item", 466 }, { "Qty", 50, "RIGHT" }, { "Your price", 100, "RIGHT" }, { "Lowest", 100, "RIGHT" },
                   { "", 90, "RIGHT" }, { "Left", 50, "RIGHT" } }

local function buildCancel(p)
  local f = CreateFrame("Frame", nil, p)
  f:SetAllPoints()
  can.f = f
  can.check = actionButton(f, "Check for undercuts", 200, 28, function()
    if ahOpen and not can.queue then checkUndercuts() end
  end)
  can.check:SetPoint("TOPLEFT", PAD, -56)
  can.next = actionButton(f, "Cancel next undercut", 220, 28, function()
    for _, r in ipairs(can.rows) do
      if undercut(r) then cancelAuction(r); return end
    end
  end, true)
  can.next:SetPoint("LEFT", can.check, "RIGHT", 10, 0)
  can.note = label(f, "", C.muted)
  can.note:SetPoint("LEFT", can.next, "RIGHT", 12, 0); can.note:SetPoint("RIGHT", -PAD, 0)
  can.note:SetWordWrap(true)

  local list = panel(f)
  list:SetPoint("TOPLEFT", PAD, -94); list:SetPoint("BOTTOMRIGHT", -PAD, PAD)
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, d) can.offset = can.offset - d * 3; ns.RefreshAuction() end)
  local head = CreateFrame("Frame", nil, list)
  head:SetPoint("TOPLEFT", 1, -1); head:SetPoint("TOPRIGHT", -1, -1); head:SetHeight(22)
  local hb = tex(head, C.panel2); hb:SetAllPoints()
  local x = 8
  can.heads = sortHeads(head, CAN_COLS, x - 8, 8, "canSort", { "name", "qty", "price", "lowest", "status", "left" })
  can.rowsUI = {}
  for k = 1, CANCEL_ROWS do
    local r = CreateFrame("Button", nil, list)
    r:SetHeight(ROW_H)
    r:SetPoint("TOPLEFT", 1, -24 - (k - 1) * ROW_H); r:SetPoint("RIGHT", -1, 0)
    r.bg = tex(r, k % 2 == 0 and C.stripe or C.panel); r.bg:SetAllPoints()
    r.hl = tex(r, C.hover, "BORDER"); r.hl:SetAllPoints(); r.hl:Hide()
    r.cells = {}
    local cx = 8
    for c, col in ipairs(CAN_COLS) do
      local fs = text(r, "GameFontHighlightSmall", C.text)
      fs:SetPoint("LEFT", cx, 0); fs:SetWidth(col[2] - 8); fs:SetJustifyH(col[3] or "LEFT")
      r.cells[c] = fs
      cx = cx + col[2]
    end
    r:SetScript("OnEnter", function(self)
      self.hl:Show()
      local a = self.a
      if not a then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      if a.link then GameTooltip:SetHyperlink(a.link) else GameTooltip:SetItemByID(a.item) end
      if not a.sold then
        local okC, cost = pcall(C_AuctionHouse.GetCancelCost, a.id)
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Click to cancel this auction" .. (okC and cost and cost > 0 and (" (costs " .. money(cost) .. ")") or "")
          .. "; it asks first.", 1, 0.82, 0)
      end
      GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function(self) self.hl:Hide(); GameTooltip:Hide() end)
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(16, 16); r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92); r.icon:SetPoint("LEFT", 8, 0)
    r.cells[1]:ClearAllPoints(); r.cells[1]:SetPoint("LEFT", 30, 0); r.cells[1]:SetWidth(CAN_COLS[1][2] - 30)
    r:SetScript("OnClick", function(self) cancelAuction(self.a) end)
    can.rowsUI[k] = r
  end
  can.empty = label(list, "", C.muted); can.empty:SetPoint("CENTER")
end

local function refreshCancel()
  local rows = can.rows
  local cst = o().canSort
  if cst then
    local fns = {
      name = function(a) return (a.name or ""):lower() end, qty = function(a) return a.qty end,
      price = function(a) return a.price end, lowest = function(a) return (lowestFor(a)) end,
      status = function(a) return a.sold and 0 or (undercut(a) and 1 or (a.bidder and 2 or 3)) end,
      left = function(a) return a.left end,
    }
    if fns[cst[1]] then rows = sorted(rows, fns[cst[1]], cst[2]) end
  end
  can.shown = rows
  paintHeads(can.heads, "canSort")
  can.offset = math.max(0, math.min(can.offset, #rows - CANCEL_ROWS))
  local nUnder = 0
  for _, r in ipairs(rows) do if undercut(r) then nUnder = nUnder + 1 end end
  for k, ui in ipairs(can.rowsUI) do
    local a = rows[can.offset + k]
    ui.a = a
    if a then
      local c = ui.cells
      c[1]:SetText(a.name); c[1]:SetTextColor(U.itemColor(a.item))
      ui.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(a.item))
      c[2]:SetText(a.qty)
      c[3]:SetText(a.price and money(a.price) or "bid")
      local low, when = lowestFor(a)
      if when == "now" then
        c[4]:SetText(low and money(low) or "none"); paint(c[4], C.text)
      elseif low then
        c[4]:SetText(money(low) .. "*"); paint(c[4], C.muted)
      else
        c[4]:SetText("-"); paint(c[4], C.dim)
      end
      local status, sc
      if a.sold then status, sc = "Sold", C.good
      elseif a.bidder then status, sc = "Has a bid", C.goldSoft
      elseif undercut(a) then status, sc = "Undercut", C.bad
      elseif when == "now" then status, sc = "Lowest", C.good
      else status, sc = "", C.dim end
      c[5]:SetText(status); paint(c[5], sc)
      c[6]:SetText(a.sold and "" or hours(a.left)); paint(c[6], C.muted)
      ui:Show()
    else
      ui:Hide()
    end
  end
  can.empty:SetText(#rows == 0 and (ahOpen and "You have no auctions." or "Open the auction house.") or "")
  local busy = can.queue ~= nil
  can.check.label:SetText(busy and string.format("Checking %d of %d...", (can.total or 0) - #can.queue, can.total or 0)
    or "Check for undercuts")
  can.check:SetUsable(ahOpen and not busy and #rows > 0)
  can.next.label:SetText(nUnder > 0 and ("Cancel next undercut (" .. nUnder .. ")") or "Cancel next undercut")
  can.next:SetUsable(ahOpen and nUnder > 0)
  can.note:SetText("Lowest with * is from the last scan, not checked live.")
end

-- ------------------------------------------------------------------ Buy
-- (1.36.0, owner's ask: Blizzard's category list on the side, Auctionator's search box that fills in the rest of
-- a name, its recent searches.) Search -> SendBrowseQuery (with the chosen category's filters); a result ->
-- SendSearchQuery for its listings. Buying: commodities StartCommoditiesPurchase -> COMMODITY_PRICE_UPDATED ->
-- a yes -> ConfirmCommoditiesPurchase; items: a yes -> PlaceBid at the buyout. Every purchase asks first.

local buy = { results = {}, offset = 0, listings = {}, lOffset = 0, open = {}, catOffset = 0, qtyFor = {} }
local BUY_LEFT_W, BUY_ROWS, LIST_ROWS, CAT_ROWS = 200, 11, 8, 22
local BUY_COLS = { { "Price", 120, "RIGHT" }, { "Name", 225 }, { "Available", 80, "RIGHT" },
                   { "ForgeLedger", 105, "RIGHT" }, { "vs FL price", 80, "RIGHT" } }
local LIST_COLS = { { "Price each", 130, "RIGHT" }, { "Available", 90, "RIGHT" }, { "Item level", 80, "RIGHT" },
                    { "Time left", 110, "RIGHT" }, { "", 60, "RIGHT" } }

local function searches()
  local a = acct()
  a.searches = a.searches or {}
  if not a.searchesFromAuctionator and type(AUCTIONATOR_RECENT_SEARCHES) == "table" then
    -- the owner's Auctionator recents, once (their text fill came from these)
    for _, s in ipairs(AUCTIONATOR_RECENT_SEARCHES) do
      if type(s) == "string" and s ~= "" and #a.searches < 30 then a.searches[#a.searches + 1] = s end
    end
    a.searchesFromAuctionator = true
  end
  return a.searches
end

local function remember(term)
  term = (term or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if term == "" then return end
  local list = searches()
  for i = #list, 1, -1 do if list[i]:lower() == term:lower() then table.remove(list, i) end end
  table.insert(list, 1, term)
  while #list > 30 do table.remove(list) end
end

-- names to complete: recent searches first, then every item ForgeLedger knows a name for, most sold first
local nameList
local function names()
  if nameList then return nameList end
  local seen, out = {}, {}
  local function add(n, rank, id)
    if type(n) ~= "string" or n == "" then return end
    local k = n:lower()
    if seen[k] then return end
    seen[k] = true
    out[#out + 1] = { n = n, k = k, r = rank or 0, id = id }
  end
  local sold = function(id) return (appInfo(id).sold or 0) end
  for id, n in pairs(ForgeLedgerNames or {}) do add(n, sold(id), id) end
  for id, n in pairs(ForgeLedgerCrafts and ForgeLedgerCrafts.items or {}) do add(n, sold(id), id) end
  for id, n in pairs(ForgeLedgerRefine and ForgeLedgerRefine.names or {}) do add(n, sold(id), id) end
  for id, n in pairs(ForgeLedgerData and ForgeLedgerData.items or {}) do add(n, sold(id), id) end
  for id, n in pairs(acct().names or {}) do add(n, sold(id), id) end
  table.sort(out, function(a, b) if a.r ~= b.r then return a.r > b.r end return a.k < b.k end)
  nameList = out
  return out
end

-- an item's id from its name (for sending a list to the crafting window)
local function idOf(name)
  local k = (name or ""):lower()
  for _, x in ipairs(names()) do if x.k == k and x.id then return x.id end end
  local id = C_Item.GetItemInfoInstant and C_Item.GetItemInfoInstant(name)
  return id
end

local function complete(cur)
  cur = cur:lower()
  for _, s in ipairs(searches()) do if s:lower():sub(1, #cur) == cur then return s end end
  for _, x in ipairs(names()) do if x.k:sub(1, #cur) == cur then return x.n end end
end

-- the categories, as Blizzard's Buy tab lists them (AuctionCategories, from the auction house's own UI)
local function catRows()
  local out = {}
  local function walk(list, depth, path)
    for i, c in ipairs(list or {}) do
      local key = path .. "/" .. i
      out[#out + 1] = { c = c, depth = depth, key = key, has = c.subCategories and #c.subCategories > 0 }
      if buy.open[key] and c.subCategories then walk(c.subCategories, depth + 1, key) end
    end
  end
  walk(AuctionCategories, 0, "")
  return out
end

local function keyName(key)
  local info = C_AuctionHouse.GetItemKeyInfo(key)
  if info and info.itemName then return info.itemName, info.quality, info.isCommodity end
  return C_Item.GetItemNameByID and C_Item.GetItemNameByID(key.itemID), nil, nil
end

-- Search options (owner's ask, 1.37.0, Auctionator's Extended Search Options): required level and item level
-- ranges, buyout price range, rarity, and how many to buy. Level goes to the game's query; the rest filters the
-- results here (the browse results carry the item level, quality and lowest price).
local RARITIES = { { nil, "Any" }, { 0, "Poor" }, { 1, "Common" }, { 2, "Uncommon" }, { 3, "Rare" }, { 4, "Epic" } }

local function bo()
  local a = o()
  a.buyOpts = a.buyOpts or {}
  return a.buyOpts
end

local function optsSet()
  local n = 0
  for k, v in pairs(bo()) do if v ~= nil and v ~= "" then n = n + 1 end end
  return n
end

local function passes(x)
  local f = bo()
  local il = x.key and x.key.itemLevel
  if f.minIlvl and (not il or il < f.minIlvl) then return false end
  if f.maxIlvl and il and il > f.maxIlvl then return false end
  if f.minPrice and (x.price or 0) < f.minPrice then return false end
  if f.maxPrice and (x.price or 0) > f.maxPrice then return false end
  if f.rarity ~= nil then
    local q = x.quality or (C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(x.id))
    if q ~= f.rarity then return false end
  end
  return true
end

local function doSearch(term)
  if not ahOpen then say("open the auction house first."); return end
  term = term or buy.box:GetText()
  term = (term or ""):gsub("^%s+", ""):gsub("%s+$", "")
  local exact = o().exact
  if term:match('^".*"$') then exact, term = true, term:sub(2, -2) end
  if term == "" and not buy.cat then say("type a name or pick a category."); return end
  if ns.Browsing and ns.Browsing() then say("a browse scan is running; press Browse to stop it first."); return end
  if not ready() then say(busyWhy()); return end
  remember(term ~= "" and term or nil)
  buy.term, buy.exactNow = term, exact
  buy.results, buy.offset, buy.sel, buy.listings, buy.searching = {}, 0, nil, {}, true
  local q = { searchString = term, sorts = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } },
              filters = {} }
  if buy.cat and buy.cat.filters then q.itemClassFilters = buy.cat.filters end
  if bo().minLvl then q.minLevel = bo().minLvl end
  if bo().maxLvl then q.maxLevel = bo().maxLvl end
  C_AuctionHouse.SendBrowseQuery(q)
  -- no answer in 5 s (a dropped or throttled request): ask again once, then stop waiting (1.47.2)
  buy.qid = (buy.qid or 0) + 1
  local qid = buy.qid
  local function check(tries)
    if not (ahOpen and buy.searching and buy.qid == qid and not buy.run) then return end
    if tries >= 2 then
      buy.searching = false
      say("the auction house didn't answer that search; try it again.")
      ns.RefreshAuction()
      return
    end
    if ready() then C_AuctionHouse.SendBrowseQuery(q) end
    C_Timer.After(5, function() check(tries + 1) end)
  end
  C_Timer.After(5, function() check(1) end)
  buy.box:ClearFocus()
  if buy.drop then buy.drop:Hide() end
  ns.RefreshAuction()
end

local function readBrowse()
  local out = {}
  local term = buy.term and buy.term:lower()
  for _, r in ipairs(C_AuctionHouse.GetBrowseResults() or {}) do
    local name, quality, commodity = keyName(r.itemKey)
    if not (buy.exactNow and term and term ~= "" and name and name:lower() ~= term) then
      local x = { key = r.itemKey, id = r.itemKey.itemID, price = r.minPrice, qty = r.totalQuantity,
                  mine = r.containsOwnerItem, name = name, quality = quality, commodity = commodity }
      if passes(x) then out[#out + 1] = x end
    end
    if ns.RecordPrice and r.minPrice and (not r.itemKey.itemLevel or r.itemKey.itemLevel == 0 or commodity) then
      ns.RecordPrice(r.itemKey.itemID, r.minPrice)
    end
  end
  buy.results, buy.searching = out, false
  buy.full = C_AuctionHouse.HasFullBrowseResults and C_AuctionHouse.HasFullBrowseResults()
end

local function pickResult(r, tries)
  if not tries then r.tries = 0 end
  buy.sel, buy.listings, buy.lOffset, buy.lSearched = r, {}, 0, false
  local _, _, commodity = keyName(r.key)
  if commodity == nil then
    -- no item key info yet: stackable items are commodities
    local stack = select(8, (C_Item and C_Item.GetItemInfo or GetItemInfo)(r.id))
    commodity = (stack or 1) > 1
  end
  r.commodity = commodity
  local want = r.name and buy.qtyFor[r.name:lower()]
  buy.qty:SetText(r.commodity and tostring(want or bo().qty or 1) or "")
  if ready() then
    C_AuctionHouse.SendSearchQuery(r.key, { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } }, true)
  else
    buy.pending = true
  end
  -- the listings' answer can be dropped, and the throttle's "ready" event missed: ask again after 5 s, twice at
  -- most, then say so instead of "Searching..." for good (1.47.2, owner: stuck in ForgeLedger's window only)
  C_Timer.After(5, function()
    if not (ahOpen and buy.sel == r and not buy.lSearched) then return end
    if not scanWait() then r.tries = (r.tries or 0) + 1 end
    if r.tries > 2 then
      buy.pending, buy.lSearched = false, true
      say("the auction house didn't answer for " .. (r.name or "that item") .. "; click it again to retry.")
      ns.RefreshAuction()
      return
    end
    buy.pending = false
    pickResult(r, true)
  end)
  ns.RefreshAuction()
end

local function readBuyListings(r)
  local out = {}
  if r.commodity then
    for i = 1, C_AuctionHouse.GetNumCommoditySearchResults(r.id) or 0 do
      local x = C_AuctionHouse.GetCommoditySearchResultInfo(r.id, i)
      if x then out[#out + 1] = { unit = x.unitPrice, qty = x.quantity, own = x.numOwnerItems or 0, left = x.timeLeftSeconds,
                                  mine = x.containsOwnerItem } end
    end
  else
    for i = 1, C_AuctionHouse.GetNumItemSearchResults(r.key) or 0 do
      local x = C_AuctionHouse.GetItemSearchResultInfo(r.key, i)
      local q, stack = x and x.quantity or 1, ns.MaxStack and ns.MaxStack(r.id)
      if stack and stack >= 1 and q > stack then q = stack end          -- grouped listings (1.52.1)
      if x then out[#out + 1] = { id = x.auctionID, unit = x.buyoutAmount, bid = x.bidAmount, qty = q,
                                  band = x.timeLeft, ilvl = x.itemKey and x.itemKey.itemLevel, link = x.itemLink,
                                  mine = x.containsOwnerItem, key = x.itemKey } end
    end
    table.sort(out, function(a, b) return (a.unit or math.huge) < (b.unit or math.huge) end)
  end
  return out
end

-- what n units cost bought from the cheapest up (not your own), and the highest unit price paid
local function commodityCost(n)
  local total, left, top = 0, n, nil
  for _, x in ipairs(buy.listings) do
    local take = math.min(left, (x.qty or 0) - (x.own or 0))
    if take > 0 then total, left, top = total + take * x.unit, left - take, x.unit end
    if left <= 0 then break end
  end
  if left > 0 then return nil end
  return total, top
end

StaticPopupDialogs["FORGELEDGER_CONFIRM_BUY"] = {
  text = "%s", button1 = (PURCHASE or BUY or "Buy"), button2 = CANCEL or "Cancel",
  OnAccept = function(_, data)
    if not data then return end
    if data.commodity then
      C_AuctionHouse.ConfirmCommoditiesPurchase(data.id, data.n)
    else
      ns.BuyKey = data.key
      C_AuctionHouse.PlaceBid(data.auction, data.price)
      ns.BuyKey = nil
    end
  end,
  OnCancel = function(_, data)
    if data and data.commodity and C_AuctionHouse.CancelCommoditiesPurchase then C_AuctionHouse.CancelCommoditiesPurchase() end
  end,
  timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}

local function buyCommodity()
  local r = buy.sel
  if not (r and r.commodity and ahOpen) then return end
  local n = tonumber(buy.qty:GetText())
  if not n or n < 1 then say("enter how many to buy."); return end
  if not commodityCost(n) then say("not that many listed (your own don't count)."); return end
  buy.starting = { id = r.id, n = n, name = r.name or ("item " .. r.id) }
  C_AuctionHouse.StartCommoditiesPurchase(r.id, n)      -- the game answers with the exact price
end

local function buyItem(x)
  local r = buy.sel
  if not (r and x and x.id and x.unit and ahOpen) or x.mine then return end
  if x.unit > GetMoney() then say("you don't have " .. money(x.unit) .. "."); return end
  local v = appInfo(r.id).value
  local msg = string.format("Buy %s%s for %s?%s", x.link or r.name or "it", (x.qty or 1) > 1 and (" x" .. x.qty) or "",
    money(x.unit), v and string.format("\nForgeLedger's price: %s.", money(v)) or "")
  local d = StaticPopup_Show("FORGELEDGER_CONFIRM_BUY", msg)
  if d then d.data = { commodity = false, auction = x.id, price = x.unit, key = x.key or r.key } end
end

-- ------------------------------------------------------------------ shopping lists
-- (owner's ask, 1.40.0) Auctionator's lists: named lists of searches, run in one go; Import / Export in its
-- format ("List name^item^item", one list a line; an item is a name, a "quoted" exact name, or its advanced
-- form name;category;min ilvl;max ilvl;min lvl;max lvl;min crafted;max crafted;min gold;max gold;quality;tier;
-- expansion;quantity). Kept in ForgeLedgerAccount.lists. Exchange with the Forever Crafting window's shopping
-- list (UI.lua) when both are open.
local function lists()
  local a = acct()
  a.lists = a.lists or {}
  return a.lists
end

local function curList() return buy.list and lists()[buy.list] or nil end

-- an item string -> { term, exact, qty, label }
local function parseItem(str)
  local f = {}
  for v in ((str or "") .. ";"):gmatch("([^;]*);") do f[#f + 1] = v end
  local name = f[1] or ""
  local exact = name:match('^"(.*)"$') ~= nil
  local term = exact and name:sub(2, -2) or name
  local qty = tonumber(f[14] or "")
  return { term = term, exact = exact, qty = qty and qty > 0 and qty or nil,
           label = term .. (qty and qty > 0 and ("  x" .. qty) or "") .. (exact and "" or "  (any)") }
end

local function itemString(term, exact, qty)
  local name = exact and ('"' .. term .. '"') or term
  if qty and qty > 0 then return name .. ";;;;;;;;;;;;;" .. qty end
  return name
end

local function exportText(only)
  local out = {}
  for i, l in ipairs(lists()) do
    if not only or only == i then out[#out + 1] = table.concat({ l.name, unpack(l.items) }, "^") end
  end
  return table.concat(out, "\n")
end

local function importText(txt)
  local made, n = 0, 0
  txt = (txt or ""):gsub("\r", "")
  if txt:find("^%s*%*%*") then
    -- Auctionator's older format: **List name, then one item a line
    txt = txt:gsub("\n%*%*", "\0**")
    local out = {}
    for block in (txt .. "\0"):gmatch("%*%*(.-)%z") do
      local name, rest = block:match("^([^\n]*)\n?(.*)$")
      local items = {}
      for it in (rest .. "\n"):gmatch("([^\n]*)\n") do if it:match("%S") then items[#items + 1] = it end end
      out[#out + 1] = (name or "") .. (#items > 0 and ("^" .. table.concat(items, "^")) or "")
    end
    txt = table.concat(out, "\n")
  end
  for line in (txt .. "\n"):gmatch("([^\n]*)\n") do
    if line:match("%S") then
      local parts = {}
      for v in (line .. "^"):gmatch("([^%^]*)%^") do parts[#parts + 1] = v end
      local name = (parts[1] or ""):gsub("^%s+", ""):gsub("%s+$", "")
      if name ~= "" then
        local items = {}
        for i = 2, #parts do if parts[i]:match("%S") then items[#items + 1] = parts[i] end end
        local found
        for _, l in ipairs(lists()) do if l.name == name then found = l end end
        if found then found.items = items else lists()[#lists() + 1] = { name = name, items = items } end
        made, n = made + 1, n + #items
      end
    end
  end
  return made, n
end

-- run every search of a list, one after another, gathering the results
local function runNext()
  local run = buy.run
  if not run then return end
  if #run.queue == 0 then
    buy.run = nil
    buy.results, buy.searching = run.out, false
    buy.full = true
    say(string.format("searched %d items of %s: %d found.", run.total, run.name, #run.out))
    ns.RefreshAuction()
    return
  end
  if not ready() or scanWait() then C_Timer.After(0.3, runNext); return end
  local it = table.remove(run.queue, 1)
  run.cur = it
  if it.qty then buy.qtyFor[it.term:lower()] = it.qty end
  C_AuctionHouse.SendBrowseQuery({ searchString = it.term, filters = {},
    sorts = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } } })
  ns.RefreshAuction()
end

local function runList(l)
  if not ahOpen then say("open the auction house first."); return end
  if not l or #l.items == 0 then say("the list is empty."); return end
  local q = {}
  for _, s in ipairs(l.items) do q[#q + 1] = parseItem(s) end
  buy.run = { queue = q, out = {}, seen = {}, total = #q, name = l.name }
  buy.results, buy.offset, buy.sel, buy.listings, buy.searching = {}, 0, nil, {}, true
  buy.term, buy.cat = nil, nil
  runNext()
end

local function runCollect()
  local run, it = buy.run, buy.run and buy.run.cur
  if not it then return end
  run.cur = nil
  local term = it.term:lower()
  for _, r in ipairs(C_AuctionHouse.GetBrowseResults() or {}) do
    local name, quality, commodity = keyName(r.itemKey)
    local k = r.itemKey.itemID .. ":" .. (r.itemKey.itemLevel or 0)
    if not run.seen[k] and not (it.exact and name and name:lower() ~= term) then
      local x = { key = r.itemKey, id = r.itemKey.itemID, price = r.minPrice, qty = r.totalQuantity,
                  mine = r.containsOwnerItem, name = name, quality = quality, commodity = commodity }
      if passes(x) then run.seen[k] = true; run.out[#run.out + 1] = x end
    end
  end
  buy.results = run.out
  C_Timer.After(0.2, runNext)
end

-- the Forever Crafting window's shopping list <-> a list here (both windows open)
local function fromCrafting()
  local cs = ns.craftShopping
  if not (ns.CraftingShown and ns.CraftingShown()) or not cs then
    say("open the Forever Crafting window (minimap button or /forgeledger) with the shopping list you want first.")
    return
  end
  local items = {}
  for _, x in ipairs(cs.list or {}) do
    local need = math.ceil((x.qty or 0) - 1e-6)
    local have = ns.Owned and ns.Owned(x.id) or 0
    if need - have > 0 and x.src ~= "vendor" and x.src ~= "craft" then
      local name = ns.ItemName(x.id)
      items[#items + 1] = itemString(name, true, need - have)
    end
  end
  local name = "Forever Crafting: " .. (cs.title or "shopping list")
  local found
  for i, l in ipairs(lists()) do if l.name == name then found = i end end
  if found then lists()[found].items = items else lists()[#lists() + 1] = { name = name, items = items }; found = #lists() end
  o().buyLeft, buy.list = "lists", found
  say(string.format("made the list %s: %d items still to buy (vendor and craft-it-yourself reagents left out).", name, #items))
  ns.RefreshAuction()
end

local function toCrafting(l)
  if not l then return end
  if not (ns.SetCraftingList and ns.CraftingShown and ns.CraftingShown()) then
    say("open the Forever Crafting window (minimap button or /forgeledger) first.")
    return
  end
  local items, missing = {}, {}
  for _, s in ipairs(l.items) do
    local it = parseItem(s)
    local id = idOf(it.term)
    if id then items[#items + 1] = { id = id, qty = it.qty or 1, unit = appInfo(id).value or 0, src = "ah" }
    else missing[#missing + 1] = it.term end
  end
  ns.SetCraftingList(l.name, items)
  say(string.format("sent %s to the Forever Crafting window's shopping list (%d items%s).", l.name, #items,
    #missing > 0 and (", unknown names left out: " .. table.concat(missing, ", ")) or ""))
end

StaticPopupDialogs["FORGELEDGER_NEW_LIST"] = {
  text = "Name of the new shopping list:", button1 = ACCEPT or "Accept", button2 = CANCEL or "Cancel",
  hasEditBox = 1, maxLetters = 60,
  OnAccept = function(self)
    local eb = self.editBox or self.EditBox
    local name = eb and eb:GetText() or ""
    name = name:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%^", "")
    if name == "" then return end
    for i, l in ipairs(lists()) do if l.name == name then buy.list = i; ns.RefreshAuction(); return end end
    lists()[#lists() + 1] = { name = name, items = {} }
    buy.list = #lists()
    ns.RefreshAuction()
  end,
  EditBoxOnEnterPressed = function(self)
    local parent = self:GetParent()
    StaticPopupDialogs["FORGELEDGER_NEW_LIST"].OnAccept(parent)
    parent:Hide()
  end,
  timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}

StaticPopupDialogs["FORGELEDGER_DELETE_LIST"] = {
  text = "Delete the shopping list %s?", button1 = YES or "Yes", button2 = NO or "No",
  OnAccept = function(_, data)
    for i, l in ipairs(lists()) do if l == data then table.remove(lists(), i) end end
    buy.list = nil
    ns.RefreshAuction()
  end,
  timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}

-- the Import / Export box
local function ioBox(mode, txt)
  local io = buy.io
  if not io then
    io = CreateFrame("Frame", nil, buy.f, "BackdropTemplate")
    io:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    io:SetBackdropColor(hex(C.bg)); io:SetBackdropBorderColor(hex(C.gold))
    io:SetPoint("CENTER", 0, -20); io:SetSize(560, 330)
    io:SetFrameLevel(buy.f:GetFrameLevel() + 40)
    io:EnableMouse(true)
    io.sec = U.section(io, "")
    io.sec:SetPoint("TOPLEFT", 12, -10); io.sec:SetPoint("RIGHT", -12, 0)
    local bg = panel(io)
    bg:SetPoint("TOPLEFT", 12, -38); bg:SetPoint("BOTTOMRIGHT", -12, 46)
    local sf = CreateFrame("ScrollFrame", nil, bg, "UIPanelScrollFrameTemplate")
    sf:SetPoint("TOPLEFT", 6, -6); sf:SetPoint("BOTTOMRIGHT", -26, 6)
    local eb = CreateFrame("EditBox", nil, sf)
    eb:SetMultiLine(true); eb:SetAutoFocus(false); eb:SetFontObject("GameFontHighlightSmall")
    eb:SetWidth(500)
    eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    sf:SetScrollChild(eb)
    bg:EnableMouse(true)
    bg:SetScript("OnMouseDown", function() eb:SetFocus() end)
    io.eb = eb
    io.go = actionButton(io, "Import", 110, 26, function()
      local made, n = importText(eb:GetText())
      say(made > 0 and string.format("imported %d list%s, %d items.", made, made == 1 and "" or "s", n) or
        "nothing to import: paste lines like  List name^item^item")
      if made > 0 then io:Hide(); o().buyLeft = "lists"; buy.list = nil; ns.RefreshAuction() end
    end, true)
    io.go:SetPoint("BOTTOMRIGHT", -12, 12)
    local close = actionButton(io, "Close", 90, 26, function() io:Hide() end)
    close:SetPoint("RIGHT", io.go, "LEFT", -8, 0)
    io.note = label(io, "", C.muted); io.note:SetPoint("BOTTOMLEFT", 12, 18); io.note:SetPoint("RIGHT", close, "LEFT", -10, 0)
    buy.io = io
  end
  io.sec.title:SetText(mode == "import" and "Import shopping lists" or "Export shopping lists")
  io.go:SetShown(mode == "import")
  io.note:SetText(mode == "import" and "Paste Auctionator's or ForgeLedger's lists (List name^item^item, a line each)."
    or "Ctrl+C copies it (it's selected). Auctionator's Import takes it as it is.")
  io.eb:SetText(txt or "")
  io:Show()
  io.eb:SetFocus()
  if mode == "export" then io.eb:HighlightText() end
end

local function buildBuy(p)
  local f = CreateFrame("Frame", nil, p)
  f:SetAllPoints()
  buy.f = f

  -- the search bar
  buy.box = editBox(f, 340, "Search: name, or \"exact name\"")
  buy.box:SetPoint("TOPLEFT", PAD, -56)
  buy.box:SetJustifyH("LEFT")
  buy.box.hint:ClearAllPoints(); buy.box.hint:SetPoint("LEFT", 9, 0)
  buy.box:SetScript("OnEnterPressed", function() doSearch() end)
  buy.box.onChange = function(self, user)
    -- Auctionator's text fill: complete the name from recent searches and known items, the rest highlighted
    if not user or (self.IsInIMECompositionMode and self:IsInIMECompositionMode()) then return end
    local cur = self:GetText()
    local prev = buy.prev or ""
    buy.prev = cur
    if cur == "" or #cur <= #prev then return end
    local full = complete(cur)
    if full and #full > #cur then
      self:SetText(full)
      buy.prev = cur
      self:SetCursorPosition(#cur)
      self:HighlightText(#cur, #full)
    end
  end
  buy.go = actionButton(f, "Search", 90, 26, function() doSearch() end, true)
  buy.go:SetPoint("LEFT", buy.box, "RIGHT", 8, 0)
  buy.exact = flatButton(f, "Exact name", 100, 26, function() o().exact = not o().exact; ns.RefreshAuction() end)
  buy.exact:SetPoint("LEFT", buy.go, "RIGHT", 8, 0)
  buy.clear = actionButton(f, "Clear", 70, 26, function()
    buy.box:SetText(""); buy.prev = ""; buy.cat = nil; buy.results = {}; buy.sel = nil; ns.RefreshAuction()
  end)
  buy.optBtn = flatButton(f, "Options", 100, 26, function()
    buy.optPanel:SetShown(not buy.optPanel:IsShown())
    ns.RefreshAuction()
  end)
  buy.optBtn:SetPoint("LEFT", buy.exact, "RIGHT", 8, 0)
  buy.clear:SetPoint("LEFT", buy.optBtn, "RIGHT", 8, 0)
  buy.catNote = label(f, "", C.muted)
  buy.catNote:SetPoint("LEFT", buy.clear, "RIGHT", 12, 0); buy.catNote:SetPoint("RIGHT", -PAD, 0)

  -- left: Categories | Recent
  local left = panel(f)
  left:SetPoint("TOPLEFT", PAD, -92); left:SetPoint("BOTTOMLEFT", PAD, PAD)
  left:SetWidth(BUY_LEFT_W)
  left:EnableMouseWheel(true)
  left:SetScript("OnMouseWheel", function(_, d) buy.catOffset = buy.catOffset - d * 3; ns.RefreshAuction() end)
  buy.leftTabs = {}
  local tw = math.floor((BUY_LEFT_W - 2) / 3)
  for k, t in ipairs({ { "cats", "Categories" }, { "recent", "Recent" }, { "lists", "Lists" } }) do
    local b = flatButton(left, t[2], tw, 24, function()
      o().buyLeft = t[1]; buy.catOffset = 0; ns.RefreshAuction()
    end)
    b:SetPoint("TOPLEFT", 1 + (k - 1) * tw, -1)
    b.key = t[1]
    buy.leftTabs[k] = b
  end
  buy.cats = {}
  for k = 1, CAT_ROWS do
    local r = CreateFrame("Button", nil, left)
    r:SetHeight(21)
    r:SetPoint("TOPLEFT", 1, -27 - (k - 1) * 21); r:SetPoint("RIGHT", -1, 0)
    r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    r.sel = tex(r, C.sel, "BORDER"); r.sel:SetAllPoints(); r.sel:Hide()
    r.hl = tex(r, C.hover, "BORDER"); r.hl:SetAllPoints(); r.hl:Hide()
    r.line = tex(r, C.border, "ARTWORK"); r.line:SetPoint("BOTTOMLEFT"); r.line:SetPoint("BOTTOMRIGHT"); r.line:SetHeight(1)
    r.t = text(r, "GameFontHighlightSmall", C.text, 12)
    r.t:SetPoint("LEFT", 8, 0); r.t:SetPoint("RIGHT", -20, 0)
    r.arrow = label(r, "", C.dim); r.arrow:SetPoint("RIGHT", -8, 0)
    r:SetScript("OnEnter", function(self) self.hl:Show() end)
    r:SetScript("OnLeave", function(self) self.hl:Hide() end)
    r:SetScript("OnClick", function(self, button)
      if self.cat then
        local c = self.cat
        if c.has then buy.open[c.key] = not buy.open[c.key] or nil end
        if buy.cat == c.c and not c.has then buy.cat = nil else buy.cat = c.c end
        buy.catName = c.c.name
        doSearch()
      elseif self.recent then
        if button == "RightButton" then
          local list = searches()
          for i = #list, 1, -1 do if list[i] == self.recent then table.remove(list, i) end end
          ns.RefreshAuction()
          return
        end
        buy.box:SetText(self.recent); buy.prev = self.recent
        doSearch(self.recent)
      elseif self.listIdx then
        buy.list = self.listIdx; buy.catOffset = 0; ns.RefreshAuction()
      elseif self.back then
        buy.list = nil; buy.catOffset = 0; ns.RefreshAuction()
      elseif self.item then
        local l = curList()
        if button == "RightButton" and l then
          table.remove(l.items, self.itemIdx)
          ns.RefreshAuction()
          return
        end
        local it = parseItem(self.item)
        if it.qty then buy.qtyFor[it.term:lower()] = it.qty end
        buy.box:SetText(it.exact and ('"' .. it.term .. '"') or it.term); buy.prev = buy.box:GetText()
        doSearch()
      end
    end)
    buy.cats[k] = r
  end
  -- the Lists tab's buttons
  buy.listBtns = {}
  local function lb(label, col, row, fn, tip, accent)
    local w = math.floor((BUY_LEFT_W - 8) / 2)
    local b = actionButton(left, label, w, 22, fn, accent)
    b:SetPoint("BOTTOMLEFT", 3 + (col - 1) * (w + 2), 3 + (row - 1) * 24)
    b:SetScript("OnEnter", function(self)
      self:SetBackdropColor(hex(C.hover))
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT"); GameTooltip:SetText(label)
      GameTooltip:AddLine(tip, 1, 1, 1, true); GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function(self) self:SetBackdropColor(hex(accent and C.sel or C.panel2)); GameTooltip:Hide() end)
    buy.listBtns[#buy.listBtns + 1] = b
    return b
  end
  buy.lbSearch = lb("Search all", 1, 4, function() runList(curList()) end, "Search every item of the open list, one after another.", true)
  buy.lbAdd = lb("Add search", 2, 4, function()
    local l = curList()
    if not l then say("open a list first."); return end
    local t = buy.box:GetText():gsub("^%s+", ""):gsub("%s+$", "")
    local exact = o().exact or t:match('^".*"$') ~= nil
    t = t:gsub('^"(.*)"$', "%1")
    if t == "" and buy.sel then t, exact = buy.sel.name or "", true end
    if t == "" then say("type a search (or pick a result) first."); return end
    local q = tonumber(buy.qty:GetText() or "")
    l.items[#l.items + 1] = itemString(t, exact, buy.sel and buy.sel.commodity and q or bo().qty)
    ns.RefreshAuction()
  end, "Adds the search box's text (or the chosen result, exactly) to the open list. Right-click an item to remove it.")
  lb("New list", 1, 3, function() StaticPopup_Show("FORGELEDGER_NEW_LIST") end, "Makes an empty list.")
  buy.lbDel = lb("Delete", 2, 3, function()
    local l = curList()
    if l then local d = StaticPopup_Show("FORGELEDGER_DELETE_LIST", l.name); if d then d.data = l end end
  end, "Deletes the open list (it asks first).")
  lb("Import", 1, 2, function() ioBox("import", "") end, "Paste lists from Auctionator (its Export) or from here.")
  lb("Export", 2, 2, function() ioBox("export", exportText(buy.list)) end,
    "The open list, or every list when none is open, as text Auctionator can import.")
  buy.lbFrom = lb("From crafting", 1, 1, fromCrafting,
    "Makes a list of what the Forever Crafting window's shopping list still needs from the auction house (open it first).")
  buy.lbTo = lb("To crafting", 2, 1, function() toCrafting(curList()) end,
    "Shows the open list in the Forever Crafting window's shopping list, with its have / need marks (open it first).")

  -- right: results, then the chosen item's listings
  local x = PAD + BUY_LEFT_W + PAD
  local res = panel(f)
  res:SetPoint("TOPLEFT", x, -92); res:SetPoint("TOPRIGHT", -PAD, -92)
  res:SetHeight(24 + BUY_ROWS * 20 + 4)
  res:EnableMouseWheel(true)
  res:SetScript("OnMouseWheel", function(_, d)
    buy.offset = buy.offset - d * 3
    if buy.offset > #buy.results - BUY_ROWS and not buy.full and C_AuctionHouse.RequestMoreBrowseResults then
      C_AuctionHouse.RequestMoreBrowseResults()
    end
    ns.RefreshAuction()
  end)
  local head = CreateFrame("Frame", nil, res)
  head:SetPoint("TOPLEFT", 1, -1); head:SetPoint("TOPRIGHT", -1, -1); head:SetHeight(22)
  local hb = tex(head, C.panel2); hb:SetAllPoints()
  local cx = 0
  buy.heads = sortHeads(head, BUY_COLS, 0, 8, "buySort", { "price", "name", "qty", "fl", "vs" })
  buy.rows = {}
  for k = 1, BUY_ROWS do
    local r = CreateFrame("Button", nil, res)
    r:SetHeight(20)
    r:SetPoint("TOPLEFT", 1, -24 - (k - 1) * 20); r:SetPoint("RIGHT", -1, 0)
    r.bg = tex(r, k % 2 == 0 and C.stripe or C.panel); r.bg:SetAllPoints()
    r.sel = tex(r, C.sel, "BORDER"); r.sel:SetAllPoints(); r.sel:Hide()
    r.hl = tex(r, C.hover, "BORDER"); r.hl:SetAllPoints(); r.hl:Hide()
    r.cells = {}
    local c2 = 0
    for c, col in ipairs(BUY_COLS) do
      local fs = text(r, "GameFontHighlightSmall", C.text)
      fs:SetPoint("LEFT", c2 + 8, 0); fs:SetWidth(col[2] - 16); fs:SetJustifyH(col[3] or "LEFT")
      r.cells[c] = fs
      c2 = c2 + col[2]
    end
    r:SetScript("OnEnter", function(self)
      self.hl:Show()
      if self.r then
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetItemByID(self.r.id)
        GameTooltip:Show()
      end
    end)
    r:SetScript("OnLeave", function(self) self.hl:Hide(); GameTooltip:Hide() end)
    -- the item's icon before its name, as Blizzard's list has
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(16, 16); r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    r.icon:SetPoint("LEFT", BUY_COLS[1][2] + 8, 0)
    r.cells[2]:ClearAllPoints()
    r.cells[2]:SetPoint("LEFT", BUY_COLS[1][2] + 30, 0); r.cells[2]:SetWidth(BUY_COLS[2][2] - 38)
    r:SetScript("OnClick", function(self) if self.r then pickResult(self.r) end end)
    buy.rows[k] = r
  end
  buy.resNote = label(res, "", C.muted); buy.resNote:SetPoint("CENTER", 0, -10)

  -- the chosen item
  local det = CreateFrame("Frame", nil, f)
  det:SetPoint("TOPLEFT", res, "BOTTOMLEFT", 0, -10); det:SetPoint("BOTTOMRIGHT", -PAD, PAD)
  buy.det = det
  buy.icon = det:CreateTexture(nil, "ARTWORK")
  buy.icon:SetSize(28, 28); buy.icon:SetPoint("TOPLEFT", 0, 0); buy.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  buy.name = text(det, "GameFontHighlight", C.text, 14)
  buy.name:SetPoint("LEFT", buy.icon, "RIGHT", 8, 0); buy.name:SetWidth(230)
  buy.qtyL = label(det, "Buy", C.text, 12); buy.qtyL:SetPoint("LEFT", buy.icon, "RIGHT", 250, 0)
  buy.qty = editBox(det, 64, "0")
  buy.qty:SetPoint("LEFT", buy.qtyL, "RIGHT", 8, 0)
  buy.qty:SetNumeric(true)
  buy.qty.onChange = function() ns.RefreshAuction() end
  buy.qty:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  buy.buyBtn = actionButton(det, "Buy", 220, 28, buyCommodity, true)
  buy.buyBtn:SetPoint("LEFT", buy.qty, "RIGHT", 8, 0)
  buy.detNote = label(det, "", C.muted)
  buy.detNote:SetPoint("TOPLEFT", 0, -34); buy.detNote:SetPoint("RIGHT", 0, 0)

  local lst = panel(det)
  lst:SetPoint("TOPLEFT", 0, -52); lst:SetPoint("BOTTOMRIGHT", 0, 0)
  lst:EnableMouseWheel(true)
  lst:SetScript("OnMouseWheel", function(_, d) buy.lOffset = buy.lOffset - d * 3; ns.RefreshAuction() end)
  local lh = CreateFrame("Frame", nil, lst)
  lh:SetPoint("TOPLEFT", 1, -1); lh:SetPoint("TOPRIGHT", -1, -1); lh:SetHeight(22)
  local lhb = tex(lh, C.panel2); lhb:SetAllPoints()
  cx = 0
  for _, col in ipairs(LIST_COLS) do
    local fs = label(lh, col[1]); fs:SetPoint("LEFT", cx + 8, 0); fs:SetWidth(col[2] - 16); fs:SetJustifyH(col[3] or "LEFT")
    cx = cx + col[2]
  end
  buy.lrows = {}
  for k = 1, LIST_ROWS do
    local r = CreateFrame("Button", nil, lst)
    r:SetHeight(20)
    r:SetPoint("TOPLEFT", 1, -24 - (k - 1) * 20); r:SetPoint("RIGHT", -1, 0)
    r.bg = tex(r, k % 2 == 0 and C.stripe or C.panel); r.bg:SetAllPoints()
    r.hl = tex(r, C.hover, "BORDER"); r.hl:SetAllPoints(); r.hl:Hide()
    r.cells = {}
    local c2 = 0
    for c, col in ipairs(LIST_COLS) do
      local fs = text(r, "GameFontHighlightSmall", C.text)
      fs:SetPoint("LEFT", c2 + 8, 0); fs:SetWidth(col[2] - 16); fs:SetJustifyH(col[3] or "LEFT")
      r.cells[c] = fs
      c2 = c2 + col[2]
    end
    r:SetScript("OnEnter", function(self)
      self.hl:Show()
      local x2 = self.x
      if x2 and x2.link then
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT"); GameTooltip:SetHyperlink(x2.link)
        if not x2.mine then GameTooltip:AddLine(" "); GameTooltip:AddLine("Click to buy it (it asks first).", 1, 0.82, 0) end
        GameTooltip:Show()
      end
    end)
    r:SetScript("OnLeave", function(self) self.hl:Hide(); GameTooltip:Hide() end)
    r:SetScript("OnClick", function(self)
      local s = buy.sel
      if not (s and self.x) then return end
      if s.commodity then
        -- buy up to and including this price level
        local n = 0
        for i = 1, buy.lOffset + self.k do
          local y = buy.listings[i]
          if y then n = n + (y.qty or 0) - (y.own or 0) end
        end
        buy.qty:SetText(tostring(n))
      else
        buyItem(self.x)
      end
    end)
    r.k = k
    buy.lrows[k] = r
  end
  buy.lNote = label(lst, "", C.muted); buy.lNote:SetPoint("CENTER", 0, -10)
  buy.lNote:SetWidth(300); buy.lNote:SetWordWrap(true); buy.lNote:SetJustifyH("CENTER")

  -- the options panel, dropping down under the search bar
  local op = CreateFrame("Frame", nil, f, "BackdropTemplate")
  op:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  op:SetBackdropColor(hex(C.bg)); op:SetBackdropBorderColor(hex(C.gold))
  op:SetPoint("TOPLEFT", buy.box, "BOTTOMLEFT", 0, -4)
  op:SetSize(560, 214)
  op:SetFrameLevel(f:GetFrameLevel() + 30)
  op:EnableMouse(true)
  op:Hide()
  buy.optPanel = op
  local sec = U.section(op, "Search options", "applied to every search")
  sec:SetPoint("TOPLEFT", 12, -10); sec:SetPoint("RIGHT", -12, 0)
  local fields = {}
  local function range(title, x, y, minKey, maxKey, isMoney)
    local t = label(op, title, C.text, 12); t:SetPoint("TOPLEFT", x, y)
    local a = editBox(op, 100, "Min"); a:SetPoint("TOPLEFT", x, y - 18)
    local d = label(op, "-", C.muted); d:SetPoint("LEFT", a, "RIGHT", 6, 0)
    local b = editBox(op, 100, "Max"); b:SetPoint("LEFT", a, "RIGHT", 18, 0)
    for _, pair in ipairs({ { a, minKey }, { b, maxKey } }) do
      local box, key = pair[1], pair[2]
      if not isMoney then box:SetNumeric(true) end
      box:SetJustifyH("LEFT"); box.hint:ClearAllPoints(); box.hint:SetPoint("LEFT", 9, 0)
      box.onChange = function(self2, user)
        if not user then return end
        local txt = self2:GetText()
        bo()[key] = (txt ~= "" and (isMoney and parseMoney(txt) or tonumber(txt))) or nil
        ns.RefreshAuction()
      end
      fields[#fields + 1] = { box = box, key = key, money = isMoney }
    end
  end
  range("Required level", 12, -40, "minLvl", "maxLvl")
  range("Item level", 290, -40, "minIlvl", "maxIlvl")
  range("Buyout price (e.g. 1g 50s)", 12, -90, "minPrice", "maxPrice", true)
  local ql = label(op, "Quantity to buy", C.text, 12); ql:SetPoint("TOPLEFT", 290, -90)
  local qb = editBox(op, 100, "1"); qb:SetPoint("TOPLEFT", 290, -108); qb:SetNumeric(true)
  qb:SetJustifyH("LEFT"); qb.hint:ClearAllPoints(); qb.hint:SetPoint("LEFT", 9, 0)
  qb.onChange = function(self2, user) if user then bo().qty = tonumber(self2:GetText()); ns.RefreshAuction() end end
  fields[#fields + 1] = { box = qb, key = "qty" }
  local rl = label(op, "Rarity", C.text, 12); rl:SetPoint("TOPLEFT", 12, -142)
  buy.rarity = {}
  local prev
  for k, r in ipairs(RARITIES) do
    local b = flatButton(op, r[2], 78, 24, function() bo().rarity = r[1]; ns.RefreshAuction() end)
    if prev then b:SetPoint("LEFT", prev, "RIGHT", 4, 0) else b:SetPoint("TOPLEFT", 12, -160) end
    b.q = r[1]
    if r[1] then
      local c = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[r[1]]
      if c then b.label:SetTextColor(c.r, c.g, c.b); b.qc = c end
    end
    buy.rarity[k] = b
    prev = b
  end
  local reset = actionButton(op, "Reset all", 100, 24, function()
    local a = o(); a.buyOpts = {}
    for _, fd in ipairs(fields) do fd.box:SetText("") end
    ns.RefreshAuction()
  end)
  reset:SetPoint("BOTTOMLEFT", 12, 10)
  local go = actionButton(op, "Search", 100, 24, function() op:Hide(); doSearch() end, true)
  go:SetPoint("BOTTOMRIGHT", -12, 10)
  local close = actionButton(op, "Close", 80, 24, function() op:Hide(); ns.RefreshAuction() end)
  close:SetPoint("RIGHT", go, "LEFT", -8, 0)
  op:SetScript("OnShow", function()
    for _, fd in ipairs(fields) do
      local v = bo()[fd.key]
      fd.box:SetText(v and (fd.money and moneyText(v) or tostring(v)) or "")
    end
  end)
end

local function refreshBuy()
  -- left
  local mode = o().buyLeft or "cats"
  for _, b in ipairs(buy.leftTabs) do
    local on = b.key == mode
    b.on = on
    b:SetBackdropColor(hex(on and C.sel or C.panel2)); b:SetBackdropBorderColor(hex(on and C.gold or C.border))
    paint(b.label, on and C.gold or C.text)
  end
  local rows = {}
  local inLists = mode == "lists"
  if mode == "cats" then
    for _, c in ipairs(catRows()) do rows[#rows + 1] = { cat = c } end
  elseif mode == "recent" then
    for _, s in ipairs(searches()) do rows[#rows + 1] = { recent = s } end
  else
    local l = curList()
    if l then
      rows[1] = { back = true, text = "< " .. l.name }
      for i, s in ipairs(l.items) do rows[#rows + 1] = { item = s, itemIdx = i, text = parseItem(s).label } end
    else
      for i, l2 in ipairs(lists()) do rows[#rows + 1] = { listIdx = i, text = l2.name .. "  |cff5c5c63" .. #l2.items .. "|r" } end
    end
  end
  for _, b in ipairs(buy.listBtns) do b:SetShown(inLists) end
  if inLists then
    local l = curList()
    local cs = ns.CraftingShown and ns.CraftingShown()
    buy.lbSearch:SetUsable(l ~= nil and #l.items > 0 and ahOpen and not buy.run)
    buy.lbAdd:SetUsable(l ~= nil); buy.lbDel:SetUsable(l ~= nil)
    -- dimmed, not off, while the crafting window is closed (they say what to open when clicked)
    buy.lbFrom:SetAlpha(cs and 1 or 0.45); buy.lbTo:SetAlpha(cs and l ~= nil and 1 or 0.45)
  end
  local shown = inLists and CAT_ROWS - 5 or CAT_ROWS
  buy.catOffset = math.max(0, math.min(buy.catOffset, #rows - shown))
  for k, r in ipairs(buy.cats) do
    local x = k <= shown and rows[buy.catOffset + k] or nil
    r.cat, r.recent = x and x.cat, x and x.recent
    r.listIdx, r.back, r.item, r.itemIdx = x and x.listIdx, x and x.back, x and x.item, x and x.itemIdx
    if x and x.cat then
      local c = x.cat
      r.t:ClearAllPoints(); r.t:SetPoint("LEFT", 8 + c.depth * 12, 0); r.t:SetPoint("RIGHT", -20, 0)
      r.t:SetText(c.c.name or "?")
      paint(r.t, c.depth == 0 and C.text or C.muted)
      r.arrow:SetText(c.has and (buy.open[c.key] and "-" or "+") or "")
      r.sel:SetShown(buy.cat == c.c)
      r:Show()
    elseif x then
      r.t:ClearAllPoints(); r.t:SetPoint("LEFT", x.item and 16 or 8, 0); r.t:SetPoint("RIGHT", -20, 0)
      r.t:SetText(x.recent or x.text or ""); paint(r.t, x.back and C.gold or C.text)
      r.arrow:SetText(x.listIdx and ">" or ""); r.sel:Hide()
      r:Show()
    else
      r:Hide()
    end
  end
  local nOpt = optsSet()
  buy.optBtn.label:SetText(nOpt > 0 and ("Options (" .. nOpt .. ")") or "Options")
  local optOn = nOpt > 0 or buy.optPanel:IsShown()
  paint(buy.optBtn.label, optOn and C.gold or C.text)
  buy.optBtn:SetBackdropBorderColor(hex(optOn and C.gold or C.border))
  buy.optBtn.on = optOn
  for _, b in ipairs(buy.rarity) do
    local on = b.q == bo().rarity
    b.on = on
    b:SetBackdropColor(hex(on and C.sel or C.panel2)); b:SetBackdropBorderColor(hex(on and C.gold or C.border))
    if not b.qc then paint(b.label, on and C.gold or C.text) end
  end
  paint(buy.exact.label, o().exact and C.gold or C.text)
  buy.exact:SetBackdropBorderColor(hex(o().exact and C.gold or C.border))
  buy.exact.on = o().exact
  buy.catNote:SetText(buy.run and string.format("Searching %s: %d of %d...", buy.run.name,
      buy.run.total - #buy.run.queue, buy.run.total) or
    buy.cat and ("in " .. (buy.catName or "category") .. "  (click it again for all)") or
    (mode == "recent" and "right-click a recent search to remove it" or
    (mode == "lists" and (curList() and "click an item to search it, right-click to remove it" or
      (#lists() == 0 and "no lists yet: New list, or Import Auctionator's" or "click a list to open it")) or "")))

  -- results
  local res = buy.results
  local bst = o().buySort
  if bst then
    local fns = {
      price = function(x) return x.price end,
      name = function(x) return (x.name or keyName(x.key) or ""):lower() end,
      qty = function(x) return x.qty end,
      fl = function(x) return appInfo(x.id).value end,
      vs = function(x)
        local v = appInfo(x.id).value
        return v and v > 0 and x.price and (x.price - v) / v or nil
      end,
    }
    if fns[bst[1]] then res = sorted(res, fns[bst[1]], bst[2]) end
  end
  paintHeads(buy.heads, "buySort")
  buy.offset = math.max(0, math.min(buy.offset, #res - BUY_ROWS))
  for k, r in ipairs(buy.rows) do
    local x = res[buy.offset + k]
    r.r = x
    if x then
      if not x.name then x.name, x.quality = keyName(x.key) end
      local c = r.cells
      c[1]:SetText(x.price and money(x.price) or "-"); paint(c[1], C.gold)
      c[2]:SetText(x.name or ("item " .. x.id)); c[2]:SetTextColor(U.itemColor(x.id))
      r.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(x.id))
      c[3]:SetText(x.qty or ""); paint(c[3], C.text)
      local v = appInfo(x.id).value
      c[4]:SetText(v and money(v) or ""); paint(c[4], C.muted)
      if v and x.price and v > 0 then
        local d = (x.price - v) / v
        c[5]:SetText(string.format("%+.0f%%", d * 100))
        paint(c[5], d <= -0.05 and C.good or (d <= 0.15 and C.text or C.bad))
      else
        c[5]:SetText("")
      end
      r.sel:SetShown(buy.sel ~= nil and buy.sel.id == x.id and buy.sel.key.itemLevel == x.key.itemLevel)
      r:Show()
    else
      r:Hide()
    end
  end
  buy.resNote:SetText(buy.searching and "Searching..." or (#res == 0 and (buy.term and "Nothing found." or
    "Search by name, or pick a category on the left.") or ""))

  -- the chosen item
  local s = buy.sel
  buy.det:SetShown(s ~= nil)
  if not s then return end
  buy.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(s.id))
  buy.name:SetText(s.name or ("item " .. s.id)); buy.name:SetTextColor(U.itemColor(s.id))
  for _, w in ipairs({ buy.qtyL, buy.qty, buy.buyBtn }) do w:SetShown(s.commodity and true or false) end
  local v = appInfo(s.id).value
  if s.commodity then
    local n = tonumber(buy.qty:GetText()) or 0
    local total, top = commodityCost(n)
    local ok = ahOpen and n > 0 and total and total <= GetMoney() and ready()
    buy.buyBtn.label:SetText(total and n > 0 and ("Buy " .. n .. " for " .. money(total)) or "Buy")
    buy.buyBtn:SetUsable(ok and true or false)
    buy.detNote:SetText(total and n > 0 and string.format("%s each on average, up to %s%s", money(total / n), money(top),
      v and ("   ForgeLedger's price " .. money(v)) or "") or
      ("Click a price level to buy everything up to it." .. (v and ("   ForgeLedger's price " .. money(v)) or "")))
  else
    buy.detNote:SetText("Click a listing to buy it." .. (v and ("   ForgeLedger's price " .. money(v)) or ""))
  end
  local L = buy.listings
  buy.lOffset = math.max(0, math.min(buy.lOffset, #L - LIST_ROWS))
  for k, r in ipairs(buy.lrows) do
    local x = L[buy.lOffset + k]
    r.x = x
    if x then
      local c = r.cells
      c[1]:SetText(x.unit and money(x.unit) or ("bid " .. money(x.bid))); paint(c[1], (buy.lOffset + k) == 1 and C.gold or C.text)
      c[2]:SetText(x.qty or 1)
      c[3]:SetText(x.ilvl and x.ilvl > 0 and x.ilvl or ""); paint(c[3], C.muted)
      c[4]:SetText(x.left and ((x.left >= 3600 and math.floor(x.left / 3600) .. " h") or math.max(1, math.floor(x.left / 60)) .. " min")
        or (x.band and BANDS[x.band]) or ""); paint(c[4], C.muted)
      c[5]:SetText(x.mine and "Yours" or ""); paint(c[5], C.good)
      r:Show()
    else
      r:Hide()
    end
  end
  buy.lNote:SetText(not buy.lSearched and (scanWait() and SCAN_NOTE or "Searching...") or (#L == 0 and "None listed." or ""))
end

function ns.OnScanStatus(t)
  if A and A.scanStatus then A.scanStatus:SetText(t or "") end
end

-- the shopping list's reagent clicks search here when this window is open (UI.lua)
function ns.AuctionBuySearch(name)
  if not (A and A:IsShown() and ahOpen) then return false end
  page = "buy"
  buy.box:SetText(name); buy.prev = name
  buy.cat = nil
  doSearch(name)
  return true
end

-- ------------------------------------------------------------------ the window
local PAGES = { { "buy", "Buy" }, { "sell", "Sell" }, { "cancel", "Cancel" } }
local tabs = {}

local function build()
  U = ns.UI
  C, hex, text, tex, panel, flatButton, paint = U.C, U.hex, U.text, U.tex, U.panel, U.flatButton, U.paint
  A = CreateFrame("Frame", "ForgeLedgerAuction", UIParent, "BackdropTemplate")
  A:SetSize(W, H)
  A:SetFrameStrata("HIGH")
  A:SetToplevel(true)
  A:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  A:SetBackdropColor(hex(C.bg)); A:SetBackdropBorderColor(hex(C.border))
  A:EnableMouse(true)
  A:SetMovable(true); A:SetClampedToScreen(true)
  A:Hide()
  local head = CreateFrame("Frame", nil, A)
  head:SetPoint("TOPLEFT"); head:SetPoint("TOPRIGHT"); head:SetHeight(46)
  head:EnableMouse(true)
  head:RegisterForDrag("LeftButton")
  head:SetScript("OnDragStart", function() A:StartMoving() end)
  head:SetScript("OnDragStop", function()
    A:StopMovingOrSizing()
    o().pos = { A:GetLeft(), A:GetTop() }
  end)
  local icon = head:CreateTexture(nil, "ARTWORK")
  icon:SetTexture("Interface\\Icons\\Trade_BlackSmithing")
  icon:SetSize(24, 24); icon:SetPoint("LEFT", PAD + 2, 0); icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  local t = text(head, "GameFontHighlightLarge", C.title, 17)
  t:SetPoint("LEFT", icon, "RIGHT", 8, 0)
  t:SetText("ForgeLedger")
  local prev = t
  for k, pg in ipairs(PAGES) do
    local b = CreateFrame("Button", nil, head)
    b.label = text(b, "GameFontHighlightLarge", C.text, 15)
    b.label:SetPoint("LEFT")
    b.label:SetText(pg[2])
    b:SetSize(b.label:GetStringWidth() + 4, 30)
    b:SetPoint("LEFT", prev, "RIGHT", k == 1 and 24 or 18, 0)
    b:SetScript("OnClick", function()
      page = pg[1]
      if page == "cancel" and ahOpen then C_AuctionHouse.QueryOwnedAuctions({}) end
      ns.RefreshAuction()
    end)
    tabs[pg[1]] = b
    prev = b
  end
  local close = flatButton(head, "x", 28, 28, function() o().open = false; A:Hide() end)
  close:SetPoint("RIGHT", -PAD, 0)
  close:SetScript("OnEnter", function(self)
    self:SetBackdropColor(hex(C.hover))
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM"); GameTooltip:SetText("Close ForgeLedger's auction window")
    GameTooltip:AddLine("Blizzard's auction window comes back, and stays until you open this again with the button at its top left.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  close:SetScript("OnLeave", function(self) self:SetBackdropColor(hex(C.panel2)); GameTooltip:Hide() end)
  -- Blizzard's window for this visit only (as the mail window's switch)
  local wow = flatButton(head, "WoW UI", 64, 28, function() A:Hide() end)
  wow:SetPoint("RIGHT", close, "LEFT", -6, 0)
  -- the whole-house scan (ForgeLedger.lua): status, Scan and Send, moved here from Blizzard's window (1.38.0)
  local sendB = flatButton(head, "Send", 56, 28, function() if ns.Send then ns.Send() end end)
  sendB:SetPoint("RIGHT", wow, "LEFT", -14, 0)
  sendB:SetScript("OnEnter", function(self)
    self:SetBackdropColor(hex(C.hover))
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM"); GameTooltip:SetText("Send to ForgeLedger")
    GameTooltip:AddLine("Reloads the interface, which makes the game save the scans so the app can take them. Logging out does the same.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  sendB:SetScript("OnLeave", function(self) self:SetBackdropColor(hex(C.panel2)); GameTooltip:Hide() end)
  local scanB = flatButton(head, "Scan", 56, 28, function() if ns.Scan then ns.Scan() end end, true)
  scanB:SetPoint("RIGHT", sendB, "LEFT", -6, 0)
  scanB:SetScript("OnEnter", function(self)
    self:SetBackdropColor(hex(C.hover))
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM"); GameTooltip:SetText("Read the whole auction house")
    GameTooltip:AddLine("Happens by itself a few seconds after the auction house opens, then every 15 minutes while it's open (the game allows one read per 15 minutes).", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  scanB:SetScript("OnLeave", function(self) self:SetBackdropColor(hex(C.sel)); GameTooltip:Hide() end)
  -- the browse scan (owner's ask, 1.48.0): no 15-minute limit, cheapest and units of every item
  local browseB = flatButton(head, "Browse", 64, 28, function() if ns.BrowseScan then ns.BrowseScan() end end)
  browseB:SetPoint("RIGHT", scanB, "LEFT", -6, 0)
  browseB:SetScript("OnEnter", function(self)
    self:SetBackdropColor(hex(C.hover))
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM"); GameTooltip:SetText("Browse scan: the latest prices now")
    GameTooltip:AddLine("Pages through every item on this auction house, as Auctionator's scan does. No 15-minute limit, "
      .. "but it only gets each item's cheapest price and how many are listed; the app keeps the price levels above "
      .. "from the last whole-house read. Takes a few minutes; press again to stop. Then Send, so the app gets it.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  browseB:SetScript("OnLeave", function(self) self:SetBackdropColor(hex(C.panel2)); GameTooltip:Hide() end)
  A.scanStatus = text(head, "GameFontHighlightSmall", C.muted)
  A.scanStatus:SetPoint("RIGHT", browseB, "LEFT", -8, 0)
  A.scanStatus:SetWidth(200)
  A.scanStatus:SetJustifyH("RIGHT")
  A.scanStatus:SetWordWrap(true)
  A.scanStatus:SetMaxLines(2)
  local line = tex(A, C.border, "ARTWORK")
  line:SetPoint("TOPLEFT", 0, -46); line:SetPoint("TOPRIGHT", 0, -46); line:SetHeight(1)
  buildSell(A)
  buildCancel(A)
  buildBuy(A)
  -- Space posts on the Sell page (Auctionator's shortcut), unless typing
  A:EnableKeyboard(true)
  A:SetPropagateKeyboardInput(true)
  A:SetScript("OnKeyDown", function(self, key)
    if InCombatLockdown() then return end
    local typing = GetCurrentKeyBoardFocus()
    if page == "sell" and not typing and key == "SPACE" and IsShiftKeyDown() then
      pcall(self.SetPropagateKeyboardInput, self, false)
      selectRel(1)                                    -- skip
    elseif page == "sell" and not typing and key == "BACKSPACE" then
      pcall(self.SetPropagateKeyboardInput, self, false)
      selectRel(-1)                                   -- previous
    elseif key == "SPACE" and page == "sell" and not typing and sell.post.enabled then
      pcall(self.SetPropagateKeyboardInput, self, false)
      post(false)
    elseif key == "SPACE" and page == "cancel" and not typing and ahOpen then
      pcall(self.SetPropagateKeyboardInput, self, false)
      for _, r in ipairs(can.rows) do
        if undercut(r) then cancelAuction(r); break end   -- asks first
      end
    else
      pcall(self.SetPropagateKeyboardInput, self, true)
    end
  end)
  A:SetScript("OnHide", function() GameTooltip:Hide(); pcall(ahUI, true) end)
end

function ns.RefreshAuction()
  if not (A and A:IsShown()) then return end
  for key, b in pairs(tabs) do paint(b.label, key == page and C.gold or C.text) end
  sell.f:SetShown(page == "sell")
  can.f:SetShown(page == "cancel")
  buy.f:SetShown(page == "buy")
  if page == "sell" then refreshSell() elseif page == "buy" then refreshBuy() else refreshCancel() end
end

-- Blizzard's auction window steps aside while ours is open (owner's ask, 1.38.0). Hiding it would close the
-- auction house, so it moves off-screen, held there by a SetPoint hook, as Mail.lua does with the mailbox.
local ahAway, ahHooked, ahIgnore, ahRestore = false, false, false, nil
local function ahSave()
  local p, rel, rp, x, y = AuctionHouseFrame:GetPoint(1)
  if p then ahRestore = { p, rel, rp, x, y } end
end
local function ahMove()
  if InCombatLockdown() and AuctionHouseFrame:IsProtected() then return end
  ahIgnore = true
  AuctionHouseFrame:ClearAllPoints()
  AuctionHouseFrame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 100000, 100000)
  ahIgnore = false
end
ahUI = function(show)
  if not AuctionHouseFrame then return end
  if not ahHooked then
    ahHooked = true
    hooksecurefunc(AuctionHouseFrame, "SetPoint", function()
      if ahAway and not ahIgnore then ahSave(); ahMove() end
    end)
  end
  if show then
    if ahAway then
      ahAway = false
      if ahRestore and not (InCombatLockdown() and AuctionHouseFrame:IsProtected()) then
        ahIgnore = true
        AuctionHouseFrame:ClearAllPoints()
        AuctionHouseFrame:SetPoint(unpack(ahRestore))
        ahIgnore = false
      end
    end
  else
    if not ahAway then ahSave(); ahAway = true end
    ahMove()
  end
end

local function place()
  A:ClearAllPoints()
  local pos = o().pos
  if type(pos) == "table" and pos[1] then
    A:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", pos[1], pos[2])
  elseif AuctionHouseFrame and not ahAway and AuctionHouseFrame:GetLeft() then
    -- where Blizzard's window is, since it steps aside
    A:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", AuctionHouseFrame:GetLeft(), AuctionHouseFrame:GetTop())
  else
    A:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 20, -110)
  end
end

function ns.ShowAuction()
  if not A then build() end
  place()
  sell.dirty = true
  A:Show()
  if ahOpen then pcall(ahUI, false) end
  A.scanStatus:SetText(ns.scanStatus or "")
  if ns.ScanIdle then pcall(ns.ScanIdle) end
  if ahOpen then pcall(C_AuctionHouse.QueryOwnedAuctions, {}) end
  ns.RefreshAuction()
end

-- open it, and say why in chat when it fails (errors in a timer are silent with Lua errors off)
function ns.ShowAuctionSafe()
  local ok, err = xpcall(ns.ShowAuction, function(e) return tostring(e) .. "\n" .. (debugstack and debugstack(2, 4, 0) or "") end)
  if not ok then
    say("the Buy / Sell / Cancel window failed to open: " .. tostring(err))
    if A then A:Hide() end
  end
  return ok
end

-- the button on the auction house that opens the window again after it was closed
local opener
local function makeOpener()
  if opener or not AuctionHouseFrame then return end
  U = U or ns.UI
  opener = U.flatButton(AuctionHouseFrame, "ForgeLedger: Buy / Sell / Cancel", 200, 20, function()
    o().open = true
    ns.ShowAuctionSafe()
  end, true)
  opener:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPLEFT", 8, -3)
  opener:SetFrameLevel(AuctionHouseFrame:GetFrameLevel() + 20)
end

-- ------------------------------------------------------------------ events
local ev = CreateFrame("Frame")
for _, e in ipairs({ "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "PLAYER_INTERACTION_MANAGER_FRAME_SHOW",
                     "PLAYER_INTERACTION_MANAGER_FRAME_HIDE", "BAG_UPDATE_DELAYED", "COMMODITY_SEARCH_RESULTS_UPDATED",
                     "ITEM_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_ADDED", "AUCTION_HOUSE_AUCTION_CREATED", "OWNED_AUCTIONS_UPDATED",
                     "AUCTION_CANCELED", "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "PLAYER_MONEY",
                     "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED", "ITEM_KEY_ITEM_INFO_RECEIVED",
                     "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE", "COMMODITY_PURCHASE_SUCCEEDED",
                     "COMMODITY_PURCHASE_FAILED", "AUCTION_HOUSE_PURCHASE_COMPLETED" }) do
  pcall(ev.RegisterEvent, ev, e)
end
local PI = Enum and Enum.PlayerInteractionType or {}
local pending = false
ev:SetScript("OnEvent", function(_, event, arg, arg2)
  if event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" or event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
    if arg ~= PI.Auctioneer then return end
    event = event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" and "AUCTION_HOUSE_SHOW" or "AUCTION_HOUSE_CLOSED"
  end
  if event == "AUCTION_HOUSE_SHOW" then
    if ahOpen then return end
    ahOpen = true
    C_Timer.After(0, function()
      local ok, err = pcall(makeOpener)
      if not ok then say("couldn't add the ForgeLedger button to the auction house: " .. tostring(err)) end
      if o().open then ns.ShowAuctionSafe() end
    end)
    return
  elseif event == "AUCTION_HOUSE_CLOSED" then
    ahOpen = false
    can.queue, can.current, sell.searchFor = nil, nil, nil
    buy.starting, buy.searching, buy.run = nil, false, nil
    if A then A:Hide() end
    return
  end
  if not (A and A:IsShown()) then return end
  -- the chosen result's listings: whichever kind the game answers with (1.47.0). Whether an item is a commodity is
  -- guessed from its stack size when the game hasn't cached its key yet; a wrong guess used to ignore the answer
  -- and leave "Searching..." up for good on those items.
  if page == "buy" and buy.sel and (event == "COMMODITY_SEARCH_RESULTS_UPDATED" and arg == buy.sel.id
      or event == "ITEM_SEARCH_RESULTS_UPDATED" and type(arg) == "table" and arg.itemID == buy.sel.id) then
    buy.sel.commodity = event == "COMMODITY_SEARCH_RESULTS_UPDATED"
    buy.listings, buy.lSearched = readBuyListings(buy.sel), true
  elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" or event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
    if ns.Browsing and ns.Browsing() then return end      -- the browse scan's pages, not a search here
    if buy.run then runCollect()
    elseif buy.term or buy.cat then readBrowse() end
  elseif event == "ITEM_KEY_ITEM_INFO_RECEIVED" then
    -- names arrive late for items the client hadn't seen
  elseif event == "COMMODITY_PRICE_UPDATED" then
    local st = buy.starting
    if st then
      buy.starting = nil
      local v = appInfo(st.id).value
      local msg = string.format("Buy %d x %s for %s (%s each)?%s", st.n, st.name, money(arg2), money(arg),
        v and string.format("\nForgeLedger's price: %s each.", money(v)) or "")
      if arg2 and arg2 > GetMoney() then say("you don't have " .. money(arg2) .. "."); C_AuctionHouse.CancelCommoditiesPurchase(); return end
      local d = StaticPopup_Show("FORGELEDGER_CONFIRM_BUY", msg)
      if d then d.data = { commodity = true, id = st.id, n = st.n } end
    end
    return
  elseif event == "COMMODITY_PRICE_UNAVAILABLE" then
    if buy.starting then buy.starting = nil; say("that price is gone; the listings changed. Try again.") end
    return
  elseif event == "COMMODITY_PURCHASE_SUCCEEDED" or event == "AUCTION_HOUSE_PURCHASE_COMPLETED" or event == "COMMODITY_PURCHASE_FAILED" then
    if event == "COMMODITY_PURCHASE_FAILED" then say("the purchase failed.") end
    if buy.sel then C_Timer.After(0.5, function() if buy.sel and ahOpen and page == "buy" then pickResult(buy.sel) end end) end
  elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" or event == "ITEM_SEARCH_RESULTS_UPDATED"
      or event == "ITEM_SEARCH_RESULTS_ADDED" then
    -- every page waiting for this item gets the answer, whichever kind it is (1.47.3: the Cancel page's undercut
    -- check used to take it alone, and Sell waited only for the kind it guessed)
    local commodity = event == "COMMODITY_SEARCH_RESULTS_UPDATED"
    local id = commodity and arg or (type(arg) == "table" and arg.itemID)
    local function read() if commodity then return readCommodity(arg) end return readItems(arg) end
    if can.current and can.current.item == id then cancelResults(read()) end
    local e = sell.searchFor
    if e and e.id == id and not sell.searched then sellResults(read()) end
    return
  elseif event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
    if sell.pending and sell.searchFor then search(sell.searchFor, sell.tries) end
    if buy.pending and buy.sel then buy.pending = false; pickResult(buy.sel, true) end
  elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
    sell.dirty = true
    local e, nextKey = sell.sel, sell.nextKey
    sell.nextKey = nil
    C_Timer.After(0.5, function()
      if not (A and A:IsShown()) then return end
      if o().autoNext ~= false and nextKey then
        sell.all = bagItems(); sell.dirty = false
        ns.RefreshAuction()                         -- rebuilds sell.list
        for i, x in ipairs(sell.list or {}) do
          if x.key == nextKey then
            choose(x)
            if i <= sell.offset or i > sell.offset + BAG_ROWS - 1 then sell.offset = math.max(0, i - 3) end
            ns.RefreshAuction()
            return
          end
        end
      end
      if e and sell.sel and sell.sel.key == e.key then search(sell.sel) end
    end)
  elseif event == "OWNED_AUCTIONS_UPDATED" then
    can.rows = ownedRows()
  elseif event == "AUCTION_CANCELED" then
    if ahOpen then C_Timer.After(0.3, function() if ahOpen then C_AuctionHouse.QueryOwnedAuctions({}) end end) end
  elseif event == "BAG_UPDATE_DELAYED" then
    sell.dirty = true
  end
  if pending then return end
  pending = true
  C_Timer.After(0.1, function()
    pending = false
    pcall(ns.RefreshAuction)
  end)
end)
