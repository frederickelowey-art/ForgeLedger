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
local A                                -- the window
local page = "sell"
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

local function search(e)
  sell.results, sell.searched, sell.searchFor = {}, false, e
  local loc = findLoc(e)
  if not loc then return end
  local ok, key = pcall(C_AuctionHouse.GetItemKeyFromItem, loc)
  if not ok or not key then return end
  sell.key = key
  if not ready() then sell.pending = true; return end
  sell.pending = false
  local sorts = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } }
  if e.commodity then
    C_AuctionHouse.SendSearchQuery(key, sorts, true)
  else
    C_AuctionHouse.SendSellSearchQuery(key, sorts, true)
  end
end

local function choose(e)
  sell.sel = e
  sell.userPrice = false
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

local function post(confirmed)
  local e = selected()
  if not (e and ahOpen) then return end
  local qty, p = quantity(), price()
  if not p or p < 1 then say("enter a price first."); return end
  if not qty or qty < 1 then say("enter a quantity first."); return end
  local limit = postLimit(e)
  if qty > limit then qty = limit end
  if qty < 1 then say(e.name .. " is no longer in your bags."); return end
  if not ready() then say("the auction house is busy; try again in a moment."); return end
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
  if not sell.userPrice then setPrice((suggest())) end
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
local VIEWS = { { "prices", "Current prices" }, { "info", "Price info" }, { "history", "Your history" } }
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
        GameTooltip:Show()
      end
    end)
    r:SetScript("OnLeave", function(self) self.hl:Hide(); GameTooltip:Hide() end)
    r:SetScript("OnClick", function(self, button)
      if not self.e then return end
      if button == "RightButton" then setLocked(self.e, not isLocked(self.e.id)) else choose(self.e) end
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
  sell.pick = label(right, "Pick an item on the left. Right-click one to lock it from sale.", C.muted, 13)
  sell.pick:SetPoint("TOPLEFT", 0, -14)

  local y = -52
  local ql = label(right, "Quantity", C.text, 12); ql:SetPoint("TOPLEFT", 0, y - 6)
  sell.qty = editBox(right, 70, "0")
  sell.qty:SetPoint("TOPLEFT", 80, y)
  sell.qty:SetNumeric(true)
  sell.qty.onChange = function() ns.RefreshAuction() end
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
  sell.post:SetPoint("TOPLEFT", 0, y); sell.post:SetPoint("RIGHT", 0, 0)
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
  for _, w in ipairs({ sell.icon, sell.name, sell.sub, sell.lockBtn }) do w:SetShown(e ~= nil) end
  sell.pick:SetShown(e == nil)
  for _, b in ipairs(sell.durs) do
    local on = b.i == o().dur
    b.on = on
    b:SetBackdropColor(hex(on and C.sel or C.panel2)); b:SetBackdropBorderColor(hex(on and C.gold or C.border))
    paint(b.label, on and C.gold or C.text)
  end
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
  sell.sub:SetText(table.concat(bits, "   "))
  sell.lockBtn.label:SetText(locked and "Unlock" or "Lock")
  sell.of:SetText("of " .. limit)

  local p, qty = price(), quantity() or 0
  local dep = deposit(e, qty)
  paint(sell.price, p and C.text or C.bad)
  local _, why = suggest()
  sell.why:SetText(why and not sell.userPrice and why or (sell.userPrice and "your price" or ""))
  setTile(1, dep and money(dep) or "-")
  setTile(2, p and qty > 0 and money(p * qty) or "-", C.gold)
  setTile(3, p and qty > 0 and money(math.floor(p * qty * 0.95)) or "-", C.goldSoft)
  if p and e.value then
    local d = (p - e.value) / e.value
    setTile(4, string.format("%+.0f%%", d * 100), d >= -0.05 and C.good or (d >= -0.25 and C.goldSoft or C.bad))
  else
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
    sell.resNote:SetText(not sell.searched and "Searching..." or (#rows == 0 and "None listed." or ""))
    sell.viewNote:SetText(#rows > 0 and (#rows .. " listings, cheapest first: click one to post at its price") or "")
  else
    sell.resNote:SetText("")
    sell.viewNote:SetText(view == "history" and "posts from this window, sales and purchases from your mail" or
      "ForgeLedger's numbers for this item")
  end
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
  if not ready() then C_Timer.After(0.3, checkNext); return end
  local r = table.remove(q, 1)
  can.current = r
  local sorts = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } }
  C_AuctionHouse.SendSearchQuery(r.key, sorts, true)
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
  for _, col in ipairs(CAN_COLS) do
    local fs = label(head, col[1]); fs:SetPoint("LEFT", x, 0); fs:SetWidth(col[2] - 8); fs:SetJustifyH(col[3] or "LEFT")
    x = x + col[2]
  end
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
    r:SetScript("OnClick", function(self) cancelAuction(self.a) end)
    can.rowsUI[k] = r
  end
  can.empty = label(list, "", C.muted); can.empty:SetPoint("CENTER")
end

local function refreshCancel()
  local rows = can.rows
  can.offset = math.max(0, math.min(can.offset, #rows - CANCEL_ROWS))
  local nUnder = 0
  for _, r in ipairs(rows) do if undercut(r) then nUnder = nUnder + 1 end end
  for k, ui in ipairs(can.rowsUI) do
    local a = rows[can.offset + k]
    ui.a = a
    if a then
      local c = ui.cells
      c[1]:SetText(a.name); c[1]:SetTextColor(U.itemColor(a.item))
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

-- ------------------------------------------------------------------ the window
local PAGES = { { "sell", "Sell" }, { "cancel", "Cancel" } }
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
  local line = tex(A, C.border, "ARTWORK")
  line:SetPoint("TOPLEFT", 0, -46); line:SetPoint("TOPRIGHT", 0, -46); line:SetHeight(1)
  buildSell(A)
  buildCancel(A)
  -- Space posts on the Sell page (Auctionator's shortcut), unless typing
  A:EnableKeyboard(true)
  A:SetPropagateKeyboardInput(true)
  A:SetScript("OnKeyDown", function(self, key)
    if InCombatLockdown() then return end
    if key == "SPACE" and page == "sell" and not GetCurrentKeyBoardFocus() and sell.post.enabled then
      pcall(self.SetPropagateKeyboardInput, self, false)
      post(false)
    else
      pcall(self.SetPropagateKeyboardInput, self, true)
    end
  end)
  A:SetScript("OnHide", function() GameTooltip:Hide() end)
end

function ns.RefreshAuction()
  if not (A and A:IsShown()) then return end
  for key, b in pairs(tabs) do paint(b.label, key == page and C.gold or C.text) end
  sell.f:SetShown(page == "sell")
  can.f:SetShown(page == "cancel")
  if page == "sell" then refreshSell() else refreshCancel() end
end

local function place()
  A:ClearAllPoints()
  local pos = o().pos
  if type(pos) == "table" and pos[1] then
    A:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", pos[1], pos[2])
  elseif AuctionHouseFrame then
    A:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 6, 0)
  else
    A:SetPoint("CENTER")
  end
end

function ns.ShowAuction()
  if not A then build() end
  place()
  sell.dirty = true
  A:Show()
  if ahOpen then pcall(C_AuctionHouse.QueryOwnedAuctions, {}) end
  ns.RefreshAuction()
end

-- open it, and say why in chat when it fails (errors in a timer are silent with Lua errors off)
function ns.ShowAuctionSafe()
  local ok, err = xpcall(ns.ShowAuction, function(e) return tostring(e) .. "\n" .. (debugstack and debugstack(2, 4, 0) or "") end)
  if not ok then
    say("the Sell / Cancel window failed to open: " .. tostring(err))
    if A then A:Hide() end
  end
  return ok
end

-- the button on the auction house that opens the window again after it was closed
local opener
local function makeOpener()
  if opener or not AuctionHouseFrame then return end
  U = U or ns.UI
  opener = U.flatButton(AuctionHouseFrame, "ForgeLedger: Sell / Cancel", 170, 20, function()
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
                     "ITEM_SEARCH_RESULTS_UPDATED", "AUCTION_HOUSE_AUCTION_CREATED", "OWNED_AUCTIONS_UPDATED",
                     "AUCTION_CANCELED", "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "PLAYER_MONEY" }) do
  pcall(ev.RegisterEvent, ev, e)
end
local PI = Enum and Enum.PlayerInteractionType or {}
local pending = false
ev:SetScript("OnEvent", function(_, event, arg)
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
    if A then A:Hide() end
    return
  end
  if not (A and A:IsShown()) then return end
  if event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
    if can.current and can.current.item == arg then cancelResults(readCommodity(arg)); return end
    local e = sell.searchFor
    if e and e.commodity and e.id == arg then sellResults(readCommodity(arg)) end
    return
  elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
    local id = type(arg) == "table" and arg.itemID
    if can.current and can.current.item == id then cancelResults(readItems(arg)); return end
    local e = sell.searchFor
    if e and not e.commodity and e.id == id then sellResults(readItems(arg)) end
    return
  elseif event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
    if sell.pending and sell.searchFor then search(sell.searchFor) end
  elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
    sell.dirty = true
    local e = sell.sel
    if e then C_Timer.After(0.5, function() if sell.sel and sell.sel.key == e.key then search(sell.sel) end end) end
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
