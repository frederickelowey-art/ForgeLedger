-- The ForgeLedger window: dark panels with gold accents like the desktop app. A shopping list on the left, the
-- page in the middle, icon navigation on the right. Pages: Crafts (the app's Crafts tab), Leveling (the
-- cheapest route from the character's own skill at today's prices) and Scans (the whole-house reads).

local _, ns = ...

-- ---------------------------------------------------------------- palette (the app's fl/ui.py)
local function hex(h) return tonumber(h:sub(2, 3), 16) / 255, tonumber(h:sub(4, 5), 16) / 255, tonumber(h:sub(6, 7), 16) / 255 end
local C = {
  bg = "#0e0e10", panel = "#16161a", panel2 = "#1d1d22", stripe = "#1a1a1e", hover = "#24242a",
  border = "#2b2b31", sel = "#3a3018", text = "#e6e6e6", muted = "#8b8b93", dim = "#5c5c63",
  gold = "#f5c400", goldSoft = "#e8b64c", title = "#f3e2b3", good = "#4cd964", bad = "#ff5a5a",
  deal = "#7fd67f", dealBg = "#1b2419", big = "#ffd84a", bigBg = "#262a14",   -- Arbitrage highlights (1.50.0)
  orange = "#ff8040", yellow = "#ffff00", green = "#40c040", gray = "#808080",
}
local CHIP = {
  [171] = "#9b59f0", [164] = "#f08c00", [333] = "#c77dff", [202] = "#a0a0a0", [165] = "#b07040",
  [197] = "#ff7eb6", [186] = "#22b8cf", [185] = "#e0c040", [129] = "#e05050",
}
local ORDER = { 171, 164, 333, 202, 165, 197, 186, 185, 129 }
local NAMES = { [171] = "Alchemy", [164] = "Blacksmithing", [333] = "Enchanting", [202] = "Engineering",
                [165] = "Leatherworking", [197] = "Tailoring", [186] = "Mining", [185] = "Cooking", [129] = "First Aid" }

local W, H = 1080, 680
local LEFT_W, NAV_W, PAD = 250, 86, 8
local ROW_H, ROWS, SHOP_ROWS = 22, 14, 20
local CENTER_W = W - LEFT_W - NAV_W - 4 * PAD

local F                       -- the window
local state = { page = "leveling", line = nil, from = nil, target = 300, offset = 0, shopOffset = 0, sel = nil }
local route
local cr = {}                 -- the Crafts page (built further down; the left panel reads it)

-- money with a sign (losses are negative)
local function smoney(c)
  if not c then return "-" end
  if c < 0 then return "-" .. ns.Money(-c) end
  return ns.Money(c)
end

local function tex(parent, color, layer)
  local t = parent:CreateTexture(nil, layer or "BACKGROUND")
  t:SetColorTexture(hex(color))
  return t
end

local function text(parent, template, color, size)
  local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontHighlight")
  if size then
    local font, _, flags = fs:GetFont()
    fs:SetFont(font, size, flags)
  end
  fs:SetTextColor(hex(color or C.text))
  fs:SetJustifyH("LEFT")
  fs:SetWordWrap(false)
  return fs
end

local function paint(fs, color) fs:SetTextColor(hex(color)) end

local function panel(parent)
  local f = CreateFrame("Frame", nil, parent, "BackdropTemplate")
  f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  f:SetBackdropColor(hex(C.panel))
  f:SetBackdropBorderColor(hex(C.border))
  return f
end

-- a section header with a gold bar on the left
local function section(parent, title, sub)
  local f = CreateFrame("Frame", nil, parent)
  f:SetHeight(20)
  local bar = tex(f, C.gold, "ARTWORK")
  bar:SetPoint("TOPLEFT"); bar:SetSize(3, 18)
  f.title = text(f, "GameFontHighlight", C.title, 13)
  f.title:SetPoint("LEFT", bar, "RIGHT", 8, 0)
  f.title:SetText(title)
  f.sub = text(f, "GameFontHighlightSmall", C.muted)
  f.sub:SetPoint("LEFT", f.title, "RIGHT", 8, 0)
  f.sub:SetText(sub or "")
  return f
end

local function flatButton(parent, label, w, h, onClick, accent)
  local b = CreateFrame("Button", nil, parent, "BackdropTemplate")
  b:SetSize(w, h or 24)
  b:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  b:SetBackdropColor(hex(accent and C.sel or C.panel2))
  b:SetBackdropBorderColor(hex(accent and C.gold or C.border))
  b.label = text(b, "GameFontHighlightSmall", accent and C.gold or C.text)
  b.label:SetPoint("CENTER")
  b.label:SetText(label)
  b:SetScript("OnEnter", function(self) self:SetBackdropColor(hex(C.hover)) end)
  b:SetScript("OnLeave", function(self) self:SetBackdropColor(hex(self.on and C.sel or (accent and C.sel or C.panel2))) end)
  b:SetScript("OnClick", onClick)
  return b
end

-- a filter chip: colored square + label; gold border when on
local function chip(parent, label, color, onClick)
  local b = flatButton(parent, "", 10, 24, onClick)
  b.square = tex(b, color or C.gold, "ARTWORK")
  b.square:SetSize(8, 8)
  b.square:SetPoint("LEFT", 9, 0)
  b.label:ClearAllPoints()
  b.label:SetPoint("LEFT", b.square, "RIGHT", 7, 0)
  function b:SetLabel(t)
    self.label:SetText(t)
    self:SetWidth(self.label:GetStringWidth() + 34)
  end
  function b:SetOn(on)
    self.on = on
    self:SetBackdropColor(hex(on and C.sel or C.panel2))
    self:SetBackdropBorderColor(hex(on and C.gold or C.border))
    paint(self.label, on and C.text or C.muted)
  end
  b:SetLabel(label)
  return b
end

local function tile(parent, caption)
  local f = CreateFrame("Frame", nil, parent, "BackdropTemplate")
  f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  f:SetBackdropColor(hex(C.panel2))
  f:SetBackdropBorderColor(hex(C.border))
  f:SetHeight(58)
  f.value = text(f, "GameFontHighlightLarge", C.text, 18)
  f.value:SetPoint("TOPLEFT", 12, -10)
  f.caption = text(f, "GameFontHighlightSmall", C.muted)
  f.caption:SetPoint("TOPLEFT", f.value, "BOTTOMLEFT", 0, -5)
  f.caption:SetText(caption)
  function f:Set(v, color, cap)
    self.value:SetText(v); paint(self.value, color or C.text)
    if cap then self.caption:SetText(cap) end
  end
  return f
end

local function ago(t)
  if not t or t == 0 then return "never" end
  local s = time() - t
  if s < 90 then return "just now" end
  if s < 5400 then return math.floor(s / 60 + 0.5) .. " min ago" end
  if s < 172800 then return math.floor(s / 3600 + 0.5) .. " h ago" end
  return math.floor(s / 86400 + 0.5) .. " days ago"
end

local function itemColor(id)
  local q = id and id > 0 and C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(id)
  local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
  if c then return c.r, c.g, c.b end
  return hex(C.text)
end

local function itemTooltip(owner, id)
  if not id or id <= 0 then return end
  GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
  GameTooltip:SetItemByID(id)
  GameTooltip:Show()
end

-- the look, for the other windows (Mail.lua)
ns.UI = { C = C, hex = hex, tex = tex, text = text, paint = paint, panel = panel, section = section,
          flatButton = flatButton, itemColor = itemColor, itemTooltip = itemTooltip, smoney = smoney }

-- ---------------------------------------------------------------- left panel: shopping list
local left = {}

-- how many of an item are in the character's bags
local function inBags(id)
  if C_Item and C_Item.GetItemCount then return C_Item.GetItemCount(id) or 0 end
  if GetItemCount then return GetItemCount(id) or 0 end
  return 0
end

-- in the bags, bought on the auction house and still in the mail, and in the bank (as last seen)
local function owned(id)
  return inBags(id) + (ns.InMail and ns.InMail(id) or 0) + (ns.BankCount and ns.BankCount(id) or 0)
end

ns.Owned = owned

-- search the auction house for an item, as typing its name in the Buy tab's search bar would
local function searchAH(id)
  local name = (C_Item and C_Item.GetItemInfo and C_Item.GetItemInfo(id)) or ns.ItemName(id)
  if ns.AuctionBuySearch and ns.AuctionBuySearch(name) then return end
  local ah = AuctionHouseFrame
  if not (ah and ah:IsShown() and ah.SearchBar) then
    if ns.say then ns.say("open the auction house first, then click " .. name .. " again.") end
    return
  end
  local ok = pcall(function()
    if ah.SetDisplayMode and AuctionHouseFrameDisplayMode and AuctionHouseFrameDisplayMode.Buy then
      ah:SetDisplayMode(AuctionHouseFrameDisplayMode.Buy)   -- the search bar only shows on Buy
    end
    ah.SearchBar:SetSearchText(name)
    ah.SearchBar:StartSearch()
  end)
  if not ok and ns.say then ns.say("couldn't search the auction house for " .. name .. ".") end
end

local function buildLeft(parent)
  local p = panel(parent)
  left.frame = p
  left.title = text(p, "GameFontHighlightLarge", C.title, 17)
  left.title:SetPoint("TOPLEFT", 14, -14)
  left.title:SetWidth(LEFT_W - 28)
  -- spare reagents for bad luck on the leveling route (click to change)
  left.spare = flatButton(p, "", 72, 18, function()
    local cur, nxt = ns.Spare(), ns.SPARE[1]
    for i, v in ipairs(ns.SPARE) do
      if v == cur then nxt = ns.SPARE[i % #ns.SPARE + 1] end
    end
    ns.opts().spare = nxt
    ns.Refresh()
  end)
  left.spare:SetPoint("TOPRIGHT", -12, -62)
  left.spare:SetScript("OnEnter", function(self)
    self:SetBackdropColor(hex(C.hover))
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Spare reagents", 1, 0.82, 0)
    GameTooltip:AddLine("From yellow up a craft can miss, so the number of crafts is luck. Auto buys the "
      .. "average each step takes plus a slight buffer (half the usual swing), enough for about 86% of steps. A percentage "
      .. "buys enough to finish that often. Orange steps never need spares. Click to change.", 0.8, 0.8, 0.8, true)
    GameTooltip:Show()
  end)
  left.spare:HookScript("OnLeave", function() GameTooltip:Hide() end)
  -- Crafts page: queue the chosen craft (or every craft that sells this session)
  left.action = flatButton(p, "", 72, 18, function()
    if left.onAction then left.onAction() end
  end, true)
  left.action:SetPoint("TOPRIGHT", -12, -62)
  left.action:SetScript("OnEnter", function(self)
    self:SetBackdropColor(hex(C.hover))
    if not self.tip then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine(self.label:GetText(), 1, 0.82, 0)
    GameTooltip:AddLine(self.tip, 0.8, 0.8, 0.8, true)
    GameTooltip:Show()
  end)
  left.action:HookScript("OnLeave", function() GameTooltip:Hide() end)
  left.sub = text(p, "GameFontHighlightSmall", C.muted)
  left.sub:SetPoint("TOPLEFT", left.title, "BOTTOMLEFT", 0, -4)
  left.sub:SetWidth(LEFT_W - 28)
  left.section = section(p, "Reagents", "")
  left.section:SetPoint("TOPLEFT", 14, -62)
  left.section:SetPoint("RIGHT", -14, 0)
  left.rows = {}
  for i = 1, SHOP_ROWS do
    local r = CreateFrame("Button", nil, p)
    r:SetHeight(ROW_H)
    r:SetPoint("TOPLEFT", 10, -88 - (i - 1) * ROW_H)
    r:SetPoint("RIGHT", -10, 0)
    r.bg = tex(r, C.stripe)
    r.bg:SetAllPoints()
    -- a check mark once the bags hold all of it
    r.check = r:CreateTexture(nil, "OVERLAY")
    r.check:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")
    r.check:SetSize(14, 14)
    r.check:SetPoint("LEFT", 2, 0)
    r.qty = text(r, "GameFontHighlightSmall", C.muted)
    r.qty:SetPoint("LEFT", 16, 0); r.qty:SetWidth(44); r.qty:SetJustifyH("RIGHT")
    r.name = text(r, "GameFontHighlightSmall", C.text)
    r.name:SetPoint("LEFT", r.qty, "RIGHT", 5, 0); r.name:SetWidth(84)
    r.src = text(r, "GameFontHighlightSmall", C.dim)
    r.src:SetPoint("LEFT", r.name, "RIGHT", 3, 0); r.src:SetWidth(34)
    r.cost = text(r, "GameFontHighlightSmall", C.text)
    r.cost:SetPoint("RIGHT", -4, 0); r.cost:SetJustifyH("RIGHT")
    r:SetScript("OnEnter", function(self)
      itemTooltip(self, self.id)
      if self.id and GameTooltip:IsOwned(self) then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(string.format("Have %d of %d", (self.bags or 0) + (self.mail or 0) + (self.bank or 0),
          self.need or 0), 1, 0.82, 0)
        GameTooltip:AddLine(string.format("In your bags: %d", self.bags or 0), 0.8, 0.8, 0.8)
        if (self.mail or 0) > 0 then
          GameTooltip:AddLine(string.format("Bought, in the mail: %d", self.mail), 0.8, 0.8, 0.8)
        end
        if (self.bank or 0) > 0 then
          GameTooltip:AddLine(string.format("In the bank: %d (the bank helper takes them out)", self.bank), 0.8, 0.8, 0.8)
        end
        GameTooltip:AddLine("Click to search the auction house for it.", 0.6, 0.6, 0.6)
        GameTooltip:Show()
      end
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r:SetScript("OnClick", function(self) if self.id then searchAH(self.id) end end)
    left.rows[i] = r
  end
  left.foot = text(p, "GameFontHighlightSmall", C.dim)
  left.foot:SetPoint("BOTTOMLEFT", 14, 12)
  left.foot:SetWidth(LEFT_W - 28)
  left.foot:SetWordWrap(true)
  p:EnableMouseWheel(true)
  p:SetScript("OnMouseWheel", function(_, d)
    state.shopOffset = math.max(0, state.shopOffset - d * 3)
    ns.RefreshLeft()
  end)
  return p
end

-- the Crafts page's left panel: the chosen craft's reagents for this session's batch, or with
-- nothing chosen the reagents for everything worth making this session (Make > 0)
local function craftsLeft()
  local list, title, sub, foot = {}, "Session shopping list", "", ""
  local rec = state.csel
  if rec then
    local n = (rec.mk or 0) > 0 and rec.mk or 1
    left.action.label:SetText("Queue " .. n)
    left.action.tip = "Adds " .. n .. " " .. rec.n .. " to the crafting queue (Queue page). Craft them from the "
      .. "button beside the profession window."
    left.onAction = function() ns.QueueAdd(rec.i, n); if ns.say then ns.say("queued " .. n .. " " .. rec.n .. ".") end end
    title = rec.n
    sub = string.format("Profit %s a craft · %s", smoney(rec.pr),
      (rec.mk or 0) > 0 and ("make " .. rec.mk .. " this session") or "none sell in the trade window")
    for _, part in ipairs(ns.Parts(rec)) do
      list[#list + 1] = { id = part.id, qty = part.n * n, unit = part.unit, src = part.src }
    end
    local bits = { "Cost " .. smoney(rec.c) .. " · sells for " .. smoney(rec.s) .. " each." }
    if rec.su then
      bits[#bits + 1] = "Plan " .. ns.Money(rec.su) .. (rec.be and (", paid off after " .. math.ceil(rec.be) .. " crafts") or "")
        .. (rec.pa and " (on the AH)." or ".")
    end
    if rec.ls then bits[#bits + 1] = rec.ls .. " listed now." end
    foot = table.concat(bits, " ") .. "  Click it again for the session list."
  else
    local byId, total = {}, 0
    for _, r in ipairs(cr.list or {}) do
      if (r.mk or 0) > 0 and (r.pr or 0) > 0 then
        for _, part in ipairs(ns.Parts(r)) do
          local e = byId[part.id]
          if not e then
            e = { id = part.id, qty = 0, unit = part.unit, src = part.src }
            byId[part.id] = e
            list[#list + 1] = e
          end
          e.qty = e.qty + part.n * r.mk
          total = total + part.n * r.mk * part.unit
        end
      end
    end
    table.sort(list, function(a, b) return a.qty * a.unit > b.qty * b.unit end)
    sub = #list > 0 and ("What sells this session, the crafts shown · " .. ns.Money(total))
      or "Nothing shown sells this session."
    left.action.label:SetText("Queue all")
    left.action.tip = "Adds every craft shown that's profitable and sells this session (Make) to the crafting queue."
    left.onAction = function()
      local n = 0
      for _, r in ipairs(cr.list or {}) do
        if (r.mk or 0) > 0 and (r.pr or 0) > 0 then ns.QueueAdd(r.i, r.mk); n = n + 1 end
      end
      if ns.say then ns.say("queued " .. n .. " crafts.") end
    end
    foot = "Make = what sells in the trade window, as on the app's Plan page."
  end
  return list, title, sub, foot
end

function ns.RefreshLeft()
  if not left.frame then return end
  local list, title, sub = {}, "Shopping list", ""
  local cfoot
  if state.page == "crafts" then
    list, title, sub, cfoot = craftsLeft()
  end
  left.spare:SetShown(state.page == "leveling" and route ~= nil)
  left.action:SetShown(state.page == "crafts" or state.page == "queue")
  if state.page == "queue" then
    list, title, sub, cfoot = ns.QueueLeft()
  end
  local spare = ns.Spare()
  left.spare.label:SetText(spare == "auto" and "Spare: auto" or spare > 0 and string.format("Spare: %d%%", spare) or "Spare: none")
  if state.page == "crafts" or state.page == "queue" then
    -- the Crafts or Queue page's list, from above
  elseif route then
    local st = state.sel and route.steps[state.sel]
    if st then
      title = st.rec.n
      sub = string.format("%d-%d · ×%d crafts%s · %s  (click again for all)", st.from, st.to, st.n,
        st.spare > 0 and (" +" .. st.spare .. " spare") or "", ns.Money(st.cost))
      for _, part in ipairs(ns.Parts(st.rec)) do
        list[#list + 1] = { id = part.id, qty = part.n * (st.n + st.spare), unit = part.unit, src = part.src }
      end
    else
      list = route.shopping
      sub = "Everything for the route · " .. ns.Money(route.reagents)
        .. (route.spareCost > 0 and (" (spares " .. ns.Money(route.spareCost) .. ")") or "")
    end
  end
  -- a list sent from the auction window's Lists (owner's ask, 1.40.0) takes the panel until cleared
  local imp = ns.acct and ns.acct().craftList
  if imp and imp.items and #imp.items > 0 then
    list, title = imp.items, imp.name or "Auction list"
    sub = "From the auction window's Lists · " .. #imp.items .. " items"
    cfoot = "Sent from ForgeLedger's auction window. Clear it (button above) to get this page's own list back."
    left.spare:Hide()
    left.action:Show()
    left.action.label:SetText("Clear")
    left.action.tip = "Takes the auction list away; the page's own shopping list comes back."
    left.onAction = function() ns.acct().craftList = nil; ns.RefreshLeft() end
  end
  -- what the auction window's "From crafting" takes
  ns.craftShopping = { title = title, list = list }
  left.title:SetText(title)
  left.sub:SetText(sub)
  local done = 0
  for _, s in ipairs(list) do
    if owned(s.id) >= math.ceil(s.qty - 1e-6) then done = done + 1 end
  end
  left.section.sub:SetText(#list > 0 and (done .. "/" .. #list .. " done") or "")
  state.shopOffset = math.max(0, math.min(state.shopOffset, #list - SHOP_ROWS))
  for i, r in ipairs(left.rows) do
    local s = list[i + state.shopOffset]
    if s then
      r.id = s.id
      local need = math.ceil(s.qty - 1e-6)   -- expected crafts can be fractional; buy whole items
      r.bags, r.mail = inBags(s.id), (ns.InMail and ns.InMail(s.id) or 0)
      r.bank = ns.BankCount and ns.BankCount(s.id) or 0
      local have = r.bags + r.mail + r.bank
      r.need = need
      r.check:SetShown(have >= need)
      if have >= need then
        r.qty:SetText(need .. "×"); r.qty:SetTextColor(hex(C.good))
      elseif have > 0 then
        r.qty:SetText(have .. "/" .. need); r.qty:SetTextColor(hex(C.goldSoft))
      else
        r.qty:SetText(need .. "×"); r.qty:SetTextColor(hex(C.muted))
      end
      r.name:SetText(ns.ItemName(s.id))
      r.name:SetTextColor(itemColor(s.id))
      r.src:SetText(have < need and r.bank > 0 and (r.bags + r.mail) < need and "Bank"
        or s.src == "vendor" and "Vend" or s.src == "craft" and "Make" or s.src == "none" and "-" or "AH")
      r.cost:SetText((s.unit or 0) > 0 and ns.Money(s.qty * s.unit) or "no price")
      r.bg:SetShown((i + state.shopOffset) % 2 == 0)
      r:Show()
    else
      r:Hide()
    end
  end
  local foot = ""
  if cfoot then
    foot = cfoot
  elseif route and route.left > 0 then
    foot = "Left out: " .. route.left .. " recipes (plan not on the AH or a vendor, a cooldown, or no price)."
  end
  left.foot:SetText(foot)
end

-- the auction window's Lists send one here (account-wide, until cleared)
function ns.SetCraftingList(name, items)
  ns.acct().craftList = { name = name, items = items }
  state.shopOffset = 0
  ns.RefreshLeft()
end

function ns.CraftingShown() return F ~= nil and F:IsShown() end

-- ---------------------------------------------------------------- leveling page
local lv = {}
local COLS = { { "Skill", 66, "LEFT" }, { "Recipe", 176, "LEFT" }, { "Crafts", 58, "RIGHT" }, { "Or.", 34, "RIGHT" },
               { "Ye.", 34, "RIGHT" }, { "Gr.", 34, "RIGHT" }, { "Gy.", 34, "RIGHT" }, { "Learn from", 134, "LEFT" },
               { "Reagents", 70, "RIGHT" } }

local function placeCells(row, fontTemplate)
  row.cells = {}
  local x = 8
  for i, col in ipairs(COLS) do
    local fs = text(row, fontTemplate or "GameFontHighlightSmall", C.text)
    fs:SetPoint("LEFT", x, 0)
    fs:SetWidth(col[2])
    fs:SetJustifyH(col[3])
    row.cells[i] = fs
    x = x + col[2] + 6
  end
end

local function buildLeveling(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetAllPoints()
  lv.frame = p
  local title = text(p, "GameFontHighlightLarge", C.title, 17)
  title:SetPoint("TOPLEFT", 16, -14)
  title:SetText("Cheapest way to level")
  lv.keep = flatButton(p, "Keep this route", 112, 22, function()
    if not route then return end
    if route.locked then
      ns.Unlock(state.line)
    else
      ns.KeepNow(state.line, route, state.target, state.shownFrom)
    end
    state.sel, state.offset = nil, 0
    ns.Refresh()
  end)
  lv.keep:SetPoint("TOPRIGHT", -16, -12)
  lv.keep:SetScript("OnEnter", function(self)
    self:SetBackdropColor(hex(C.hover))
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    if route and route.locked then
      GameTooltip:AddLine("Let this route go", 1, 0.82, 0)
      GameTooltip:AddLine("Go back to the cheapest route at the app's latest prices.", 0.8, 0.8, 0.8, true)
    else
      GameTooltip:AddLine("Keep this route", 1, 0.82, 0)
      GameTooltip:AddLine("New prices from the app won't change it. A route is also kept by itself once you buy "
        .. "one of its reagents or gain a point while it's shown; it's let go at the target.", 0.8, 0.8, 0.8, true)
    end
    GameTooltip:Show()
  end)
  lv.keep:HookScript("OnLeave", function() GameTooltip:Hide() end)
  lv.note = text(p, "GameFontHighlightSmall", C.muted)
  lv.note:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
  lv.note:SetPoint("RIGHT", -16, 0)
  lv.note:SetWordWrap(true)
  lv.note:SetHeight(26)
  lv.note:SetJustifyV("TOP")

  lv.chips = {}
  local prev
  for i, line in ipairs(ORDER) do
    local c = chip(p, "", CHIP[line], function()
      state.line, state.from, state.sel, state.offset, state.shopOffset = line, nil, nil, 0, 0
      ns.Refresh()
    end)
    c.line = line
    c:SetPoint("TOPLEFT", 16, -64)    -- placed for real in layoutChips
    lv.chips[i] = c
  end

  local fromLabel = text(p, "GameFontHighlightSmall", C.muted)
  fromLabel:SetPoint("TOPLEFT", 16, -132)
  fromLabel:SetText("From skill")
  local box = CreateFrame("EditBox", nil, p, "BackdropTemplate")
  box:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  box:SetBackdropColor(hex(C.panel2)); box:SetBackdropBorderColor(hex(C.border))
  box:SetSize(46, 22)
  box:SetPoint("LEFT", fromLabel, "RIGHT", 8, 0)
  box:SetFontObject("GameFontHighlightSmall")
  box:SetTextInsets(6, 6, 0, 0)
  box:SetAutoFocus(false)
  box:SetNumeric(true)
  box:SetMaxLetters(3)
  box:SetScript("OnEnterPressed", function(self)
    state.from = math.max(1, math.min(299, tonumber(self:GetText()) or 1))
    state.sel, state.offset = nil, 0
    self:ClearFocus()
    ns.Refresh()
  end)
  box:SetScript("OnEscapePressed", function(self) self:ClearFocus(); ns.Refresh() end)
  lv.from = box
  local toLabel = text(p, "GameFontHighlightSmall", C.muted)
  toLabel:SetPoint("LEFT", box, "RIGHT", 14, 0)
  toLabel:SetText("to")
  lv.targets = {}
  prev = toLabel
  for i, t in ipairs(ns.TARGETS) do
    local c = chip(p, tostring(t), C.gold, function()
      state.target, state.sel, state.offset = t, nil, 0
      ns.Refresh()
    end)
    c.target = t
    c:SetPoint("LEFT", prev, "RIGHT", i == 1 and 8 or 6, 0)
    lv.targets[i] = c
    prev = c
  end
  lv.mine = flatButton(p, "My skill", 70, 24, function()
    state.from, state.sel, state.offset = nil, nil, 0
    ns.Refresh()
  end)
  lv.mine:SetPoint("LEFT", prev, "RIGHT", 14, 0)
  -- Working Overtime: the character's rank, read from the Legacy tree
  local otLabel = text(p, "GameFontHighlightSmall", C.muted)
  otLabel:SetPoint("LEFT", lv.mine, "RIGHT", 16, 0)
  otLabel:SetText("Working Overtime")
  lv.ot = text(p, "GameFontHighlight", C.goldSoft, 13)
  lv.ot:SetPoint("LEFT", otLabel, "RIGHT", 8, 0)
  lv.otWhere = text(p, "GameFontHighlightSmall", C.dim)
  lv.otWhere:SetPoint("LEFT", lv.ot, "RIGHT", 8, 0)

  lv.tiles = {}
  local tw = (CENTER_W - 32 - 3 * 8) / 4
  for i, cap in ipairs({ "Total", "Reagents", "Recipes and ranks", "Crafts" }) do
    local t = tile(p, cap)
    t:SetWidth(tw)
    t:SetPoint("TOPLEFT", 16 + (i - 1) * (tw + 8), -166)
    lv.tiles[i] = t
  end

  local head = CreateFrame("Frame", nil, p)
  head:SetHeight(20)
  head:SetPoint("TOPLEFT", 8, -236)
  head:SetPoint("RIGHT", -8, 0)
  placeCells(head)
  for i, col in ipairs(COLS) do head.cells[i]:SetText(col[1]); paint(head.cells[i], C.muted) end
  local line = tex(head, C.border, "ARTWORK")
  line:SetPoint("BOTTOMLEFT"); line:SetPoint("BOTTOMRIGHT"); line:SetHeight(1)

  lv.rows = {}
  for i = 1, ROWS do
    local r = CreateFrame("Button", nil, p)
    r:SetHeight(ROW_H)
    r:SetPoint("TOPLEFT", 8, -258 - (i - 1) * ROW_H)
    r:SetPoint("RIGHT", -8, 0)
    r.bg = tex(r, C.stripe)
    r.bg:SetAllPoints()
    r.bar = tex(r, C.gold, "ARTWORK")
    r.bar:SetPoint("LEFT", 2, 0); r.bar:SetSize(3, 16)
    placeCells(r)
    r.section = text(r, "GameFontHighlight", C.title, 13)
    r.section:SetPoint("LEFT", 12, 0)
    r.sub = text(r, "GameFontHighlightSmall", C.muted)
    r.sub:SetPoint("LEFT", r.section, "RIGHT", 8, 0)
    r:SetScript("OnClick", function(self)
      if self.step then
        state.sel = state.sel ~= self.step and self.step or nil
        state.shopOffset = 0
        ns.RefreshTable(); ns.RefreshLeft()
      end
    end)
    r:SetScript("OnEnter", function(self)
      if self.step then
        self.bg:SetColorTexture(hex(C.hover)); self.bg:Show()
        itemTooltip(self, route and route.steps[self.step] and route.steps[self.step].rec.i)
      end
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide(); ns.RefreshTable() end)
    -- the recipe's name (owner's ask, 1.62.0): opens it in the profession window
    local b = CreateFrame("Button", nil, r)
    b:SetPoint("TOPLEFT", r.cells[2], "TOPLEFT", 0, 4)
    b:SetPoint("BOTTOMRIGHT", r.cells[2], "BOTTOMRIGHT", 0, -4)
    b:SetScript("OnClick", function()
      local st = r.step and route and route.steps[r.step]
      if not st then return end
      state.sel, state.shopOffset = r.step, 0
      ns.RefreshTable(); ns.RefreshLeft()
      ns.OpenRecipe(state.line, st.rec)
    end)
    b:SetScript("OnEnter", function()
      if not r.step then return end
      r:GetScript("OnEnter")(r)
      paint(r.cells[2], C.gold)
      if not GameTooltip:IsOwned(r) then
        GameTooltip:SetOwner(r, "ANCHOR_RIGHT")
        GameTooltip:SetText(route.steps[r.step].rec.n)
      end
      GameTooltip:AddLine("Click to open it in your crafting window.", 0.6, 0.6, 0.6)
      GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide(); ns.RefreshTable() end)
    r.open = b
    lv.rows[i] = r
  end
  p:EnableMouseWheel(true)
  p:SetScript("OnMouseWheel", function(_, d)
    state.offset = math.max(0, state.offset - d * 3)
    ns.RefreshTable()
  end)
  lv.foot = text(p, "GameFontHighlightSmall", C.dim)
  lv.foot:SetPoint("BOTTOMRIGHT", -14, 10)
  lv.foot:SetJustifyH("RIGHT")
  lv.foot:SetText("Skill-up levels: Zephras · Trainer fees: What's Training addon · Prices: ForgeLedger app")
  return p
end

-- table rows: rank sections interleaved where the route passes their cap
local function tableRows()
  local out = {}
  if not route then return out end
  local ranks, ri = route.ranks, 1
  for i, st in ipairs(route.steps) do
    while ranks[ri] and st.to > ranks[ri].prevCap do
      out[#out + 1] = { rank = ranks[ri] }
      ri = ri + 1
    end
    out[#out + 1] = { step = i }
  end
  while ranks[ri] do out[#out + 1] = { rank = ranks[ri] }; ri = ri + 1 end
  if route.stuckAt then out[#out + 1] = { stuck = route.stuckAt } end
  return out
end

function ns.RefreshTable()
  if not lv.rows then return end
  local rows = tableRows()
  state.offset = math.max(0, math.min(state.offset, #rows - ROWS))
  local stripe = 0
  for i, r in ipairs(lv.rows) do
    local item = rows[i + state.offset]
    r.step = nil
    r.open:SetShown(item ~= nil and item.step ~= nil)
    for _, c in ipairs(r.cells) do c:SetText("") end
    r.section:SetText(""); r.sub:SetText("")
    r.bar:Hide()
    r.bg:SetColorTexture(hex(C.stripe))
    r.bg:Hide()
    if not item then
      r:Hide()
    else
      r:Show()
      if item.rank then
        local k = item.rank
        r.bar:Show()
        r.section:SetText(k.name)
        paint(r.section, C.title)
        r.sub:SetText(string.format("train at %d, raises the cap from %d to %d · %s", k.at or 0, k.prevCap, k.cap,
          (k.cost or 0) > 0 and ns.Money(k.cost) or "fee not listed"))
      elseif item.stuck then
        r.section:SetText("Stops at " .. item.stuck)
        paint(r.section, C.bad)
        r.sub:SetText("no recipe you can get raises the skill further")
      else
        local st = route.steps[item.step]
        local rec = st.rec
        r.step = item.step
        stripe = stripe + 1
        if state.sel == item.step then
          r.bg:SetColorTexture(hex(C.sel)); r.bg:Show()
        elseif stripe % 2 == 0 then
          r.bg:Show()
        end
        local c = r.cells
        c[1]:SetText(st.from .. "-" .. st.to); paint(c[1], C.text)
        c[2]:SetText(rec.n); c[2]:SetTextColor(itemColor(rec.i))
        c[3]:SetText("×" .. st.n .. (st.spare > 0 and (" +" .. st.spare) or "")); paint(c[3], C.text)
        local colors = { { "o", C.orange }, { "y", C.yellow }, { "g", C.green }, { "x", C.gray } }
        for j, k in ipairs(colors) do
          c[3 + j]:SetText(rec[k[1]] and tostring(rec[k[1]]) or "-")
          paint(c[3 + j], k[2])
        end
        c[8]:SetText((rec.h or "") .. ((rec.c or 0) > 0 and (" · " .. ns.Money(rec.c)) or ""))
        paint(c[8], (rec.c or 0) == 0 and C.good or C.muted)
        c[9]:SetText(ns.Money(st.cost)); paint(c[9], C.text)
      end
    end
  end
end

-- profession chips flow left to right and wrap (two rows fit above the skill controls)
local function layoutChips()
  local x, y = 16, -64
  for _, c in ipairs(lv.chips) do
    if c:IsShown() then
      local w = c:GetWidth()
      if x + w > CENTER_W - 16 and x > 16 then x, y = 16, y - 30 end
      c:ClearAllPoints()
      c:SetPoint("TOPLEFT", x, y)
      x = x + w + 6
    end
  end
end

-- a profession chip shows when the app has data for it and the character knows it; every one
-- shows while a primary slot is open (the character could still pick any of them up)
local function shown(line, mine, open, data)
  if not (data and data.profs and data.profs[line]) then return false end
  return open > 0 or mine[line] ~= nil
end

function ns.RefreshLeveling()
  local mine, open = ns.MyProfessions()
  local data = ForgeLedgerData
  -- default profession: one the character has, highest skill first
  if not state.line or not shown(state.line, mine, open, data) then
    local best
    for _, line in ipairs(ORDER) do
      if mine[line] and data and data.profs and data.profs[line] and line ~= 186 and
         (not best or mine[line].skill > mine[best].skill) then
        best = line
      end
    end
    if not best then
      for _, line in ipairs(ORDER) do
        if shown(line, mine, open, data) then best = line; break end
      end
    end
    state.line = best or 171
  end
  for _, c in ipairs(lv.chips) do
    local m = mine[c.line]
    local name = (data and data.profs and data.profs[c.line] and data.profs[c.line].name) or (m and m.name) or "?"
    c:SetLabel(m and (name .. "  " .. m.skill) or name)
    c:SetOn(c.line == state.line)
    c:SetShown(shown(c.line, mine, open, data))
  end
  layoutChips()
  local skill = mine[state.line] and mine[state.line].skill
  local lock = ns.Lock(state.line, skill)
  -- a kept route: its target, unless another one was picked
  if lock and state.lockedLine ~= state.line then
    state.lockedLine, state.target = state.line, lock.target
  end
  local from = state.from or skill or 1
  from = math.max(1, math.min(299, from))
  if state.target <= from then
    for _, t in ipairs(ns.TARGETS) do
      if t > from then state.target = t; break end
    end
  end
  if not lv.from:HasFocus() then lv.from:SetText(tostring(from)) end
  for _, c in ipairs(lv.targets) do c:SetOn(c.target == state.target) end
  local why
  -- Working Overtime: the character's own rank from its Legacy tree; the app's setting if unreadable
  local ot, otSource = ns.ReadOvertime(), "Legacy tree"
  if not ot then ot, otSource = data and data.overtime or 0, "app setting" end
  local live
  if lock and lock.target == state.target then
    route, why = ns.Route(state.line, from, state.target, ot, lock)
    live = ns.Route(state.line, from, state.target, ot)
  else
    route, why = ns.Route(state.line, from, state.target, ot)
    -- shown from the character's own skill: remembered, so starting on it keeps it
    if route and not state.from and skill then ns.Shown(state.line, route, state.target, from) end
  end
  state.shownFrom = from
  lv.keep:SetShown(route ~= nil)
  lv.keep.label:SetText(route and route.locked and "Unlock route" or "Keep this route")
  lv.keep:SetBackdropBorderColor(hex(route and route.locked and C.gold or C.border))
  lv.ot:SetText(ot .. "/5")
  -- the chance is multiplied: x1.20 at 5/5, while the app's tracker finds that the talent works
  lv.otWhere:SetText(data and data.otWorks and string.format("counted, x%.2f", 1 + 0.04 * ot) or "not counted")
  if not route then
    lv.note:SetText(why or "")
    for _, t in ipairs(lv.tiles) do t:Set("-", C.muted) end
  else
    if route.locked then
      local diff = live and (live.total - route.total)
      local cmp = ""
      if live and math.abs(diff) >= 100 then
        cmp = diff < 0 and (" Today's cheapest route costs " .. ns.Money(-diff) .. " less (for reagents you don't have yet).")
          or (" It's still cheaper than today's route by " .. ns.Money(diff) .. ".")
      end
      lv.note:SetText(string.format("Kept route (%s, %s): followed at the prices then; new prices won't change it.%s",
        route.locked.why or "kept", route.locked.t and ago(route.locked.t) or "", cmp))
    else
      lv.note:SetText(string.format("From %d to %d at the app's prices (%s). Orange always gives a point; from yellow "
        .. "to gray the chance falls, so Crafts counts the expected misses (+ spares). Click a step for its reagents, its name to open it in your crafting window.",
        from, state.target, data.prices and data.prices > 0 and ("prices " .. ago(data.prices)) or "no prices"))
    end
    local name = data.profs[state.line].name
    local reached = route.steps[#route.steps] and route.steps[#route.steps].to or from
    lv.tiles[1]:Set(ns.Money(route.total), C.goldSoft, name .. " " .. from .. "-" .. reached)
    lv.tiles[2]:Set(ns.Money(route.reagents), C.text, #route.shopping .. " kinds of reagent"
      .. (route.spareCost > 0 and (" · spares " .. ns.Money(route.spareCost)) or ""))
    lv.tiles[3]:Set(ns.Money(route.learn + route.rankFees), C.text,
      "recipes " .. ns.Money(route.learn) .. " · ranks " .. ns.Money(route.rankFees))
    lv.tiles[4]:Set(ns.num and ns.num(route.crafts) or tostring(route.crafts), C.text, #route.steps .. " steps")
  end
  ns.RefreshTable()
  ns.RefreshLeft()
end

-- ---------------------------------------------------------------- scans page
local sc = {}

local function buildScans(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetAllPoints()
  sc.frame = p
  local title = text(p, "GameFontHighlightLarge", C.title, 17)
  title:SetPoint("TOPLEFT", 16, -14)
  title:SetText("Auction house scans")
  local note = text(p, "GameFontHighlightSmall", C.muted)
  note:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
  note:SetPoint("RIGHT", -16, 0)
  note:SetWordWrap(true)
  note:SetJustifyV("TOP")
  note:SetHeight(60)
  note:SetText("At the auction house ForgeLedger reads every auction (the game allows one read every 15 minutes) and "
    .. "keeps each item's prices for the desktop app. The game saves them when you log out or press Send (a quick "
    .. "reload); the app then collects them by itself and deletes them from the game folder.")
  local s = section(p, "Status", "")
  s:SetPoint("TOPLEFT", 16, -100)
  s:SetPoint("RIGHT", -16, 0)
  sc.lines = {}
  for i = 1, 5 do
    local fs = text(p, "GameFontHighlight", C.text, 12)
    fs:SetPoint("TOPLEFT", 20, -130 - (i - 1) * 22)
    fs:SetPoint("RIGHT", -16, 0)
    sc.lines[i] = fs
  end
  local scan = flatButton(p, "Scan now", 90, 26, function() if ns.Scan then ns.Scan() end; ns.Refresh() end, true)
  scan:SetPoint("TOPLEFT", 20, -250)
  local send = flatButton(p, "Send to app", 100, 26, function() if ns.Send then ns.Send() end end)
  send:SetPoint("LEFT", scan, "RIGHT", 8, 0)
  sc.auto = chip(p, "Read by itself at the auction house", C.good, function()
    local o = ns.opts(); o.autoScan = not o.autoScan; ns.Refresh()
  end)
  sc.auto:SetPoint("LEFT", send, "RIGHT", 16, 0)
  return p
end

function ns.RefreshScans()
  if not sc.frame or not ns.ScanState then return end
  local s = ns.ScanState()
  local l = sc.lines
  if s.reading then
    l[1]:SetText(string.format("Reading %s of %s auctions...", ns.num(s.reading.at), ns.num(s.reading.n)))
  elseif s.lastRead > 0 then
    l[1]:SetText("Last read: " .. date("%H:%M", s.lastRead) .. " (" .. ago(s.lastRead) .. ")")
  else
    l[1]:SetText("No read this session yet.")
  end
  l[2]:SetText(s.pending > 0 and (s.pending .. " scan" .. (s.pending == 1 and "" or "s") ..
    " waiting for the app: log out, or press Send.") or "Nothing waiting for the app.")
  paint(l[2], s.pending > 0 and C.goldSoft or C.muted)
  l[3]:SetText(s.others and ("Reads " .. s.others .. "'s whole-house scans instead of asking for its own.") or
    (s.auto and "Reads the house by itself when you open the auction house, then every 15 minutes." or
     "Reads only when you press Scan now."))
  paint(l[3], C.muted)
  l[4]:SetText(s.open and "The auction house is open." or "Open the auction house to scan.")
  paint(l[4], s.open and C.good or C.muted)
  local d = ForgeLedgerData
  l[5]:SetText(d and ("Leveling data from the app: written " .. ago(d.made) .. ".") or
    "No leveling data from the app yet: open the app, then /reload.")
  paint(l[5], C.muted)
  sc.auto:SetOn(s.auto)
end

-- ---------------------------------------------------------------- market page
-- (owner's ask, 1.42.0) Search the auction house's items and prices anywhere, away from it: the latest
-- in-game read (ForgeLedgerAccount.cheapest: cheapest + up to 8 price levels per item), the app's prices
-- (ForgeLedgerPrices) and the daily lows (ns.Daily + ForgeLedgerHistory). Names from the reads (acct names),
-- the app (ForgeLedgerNames) and the game's item cache. Looking only: buying needs the auction house.
local mk = { offset = 0, sort = "sold", desc = true, search = "", listed = true, selling = false }
local MCOLS = { { "Item", 232, "LEFT", "name" }, { "Cheapest", 76, "RIGHT", "price" }, { "Listed", 46, "RIGHT", "units" },
                { "Seen", 58, "RIGHT", "seen" }, { "ForgeLedger", 76, "RIGHT", "value" },
                { "Sold/day", 50, "RIGHT", "sold" }, { "21-day low", 76, "RIGHT", "low" } }
local MROWS = 19

local function appPrice(id)
  local P = ForgeLedgerPrices and ForgeLedgerPrices.items
  local s = P and P[id]
  if not s then return {} end
  local f = {}
  for v in (s .. ":"):gmatch("([^:]*):") do f[#f + 1] = v end
  return { value = tonumber(f[1]), min = tonumber(f[2]), sold = tonumber(f[3]), avg = tonumber(f[4]),
           recent = tonumber(f[5]) }
end

-- per day the lowest of the in-game record and the app's history, newest first
local function dailyLows(id)
  local days = {}
  local function put(day, unit, qty, src)
    day, unit = tonumber(day), tonumber(unit)
    if not (day and unit) then return end
    local cur = days[day]
    if not cur or unit < cur.unit then days[day] = { day = day, unit = unit, qty = tonumber(qty) or 0, src = src } end
  end
  for d, u, q in ((ns.Daily and ns.Daily(id)) or ""):gmatch("(%d+):(%d+):(%d+)") do put(d, u, q, "in game") end
  local h = ForgeLedgerHistory and ForgeLedgerHistory[id]
  for d, u, q, src in (h or ""):gmatch("(%d+):(%d+):(%d+):(%a)") do put(d, u, q, src == "o" and "app scans" or "Umbral") end
  local out = {}
  for _, x in pairs(days) do out[#out + 1] = x end
  table.sort(out, function(a, b) return a.day > b.day end)
  while #out > 21 do table.remove(out) end
  return out
end

-- every item with a price and a name
local function marketItems()
  local a = ns.acct and ns.acct() or {}
  local c = a.cheapest and a.cheapest.items or {}
  local P = ForgeLedgerPrices and ForgeLedgerPrices.items or {}
  local names, N = a.names or {}, ForgeLedgerNames or {}
  local ids, out = {}, {}
  for id in pairs(c) do ids[id] = true end
  for id in pairs(P) do ids[id] = true end
  local appAt = ForgeLedgerPrices and ForgeLedgerPrices.prices or 0
  local lastRead = a.cheapest and a.cheapest.t or 0
  for id in pairs(ids) do
    local name = names[id] or N[id] or
      (C_Item.IsItemDataCachedByID and C_Item.IsItemDataCachedByID(id) and C_Item.GetItemInfo(id)) or nil
    if name then
      local x = { id = id, name = name, lname = name:lower(), app = appPrice(id) }
      local g = c[id]
      local gu, gn, gt = (g or ""):match("^(%d+):(%d+):(%d+)")
      gu, gn, gt = tonumber(gu), tonumber(gn), tonumber(gt)
      -- the newer of the in-game read and the app's scan
      if gt and (gt >= appAt or not x.app.min) then
        x.price, x.units, x.seen, x.src = gu, gn, gt, "in game"
      elseif x.app.min then
        x.price, x.seen, x.src = x.app.min, appAt, "app"
      end
      x.listed = x.price ~= nil and ((x.src == "in game" and gt == lastRead) or (x.src == "app" and appAt >= lastRead))
      out[#out + 1] = x
    end
  end
  return out
end

local function buildMarket(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetAllPoints()
  mk.frame = p
  local title = text(p, "GameFontHighlightLarge", C.title, 17)
  title:SetPoint("TOPLEFT", 16, -14)
  title:SetText("Auction house prices")
  mk.note = text(p, "GameFontHighlightSmall", C.muted)
  mk.note:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
  mk.note:SetPoint("RIGHT", -16, 0)
  mk.note:SetWordWrap(true); mk.note:SetHeight(26); mk.note:SetJustifyV("TOP")

  local box = CreateFrame("EditBox", nil, p, "BackdropTemplate")
  box:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  box:SetBackdropColor(hex(C.panel2)); box:SetBackdropBorderColor(hex(C.gold))
  box:SetSize(260, 26)
  box:SetPoint("TOPLEFT", 16, -70)
  box:SetFontObject("GameFontHighlight")
  box:SetTextInsets(8, 8, 0, 0)
  box:SetAutoFocus(false)
  box.hint = text(box, "GameFontHighlightSmall", C.dim)
  box.hint:SetPoint("LEFT", 8, 0); box.hint:SetText("Search items (\"quotes\" = exact name)")
  box:SetScript("OnTextChanged", function(self)
    mk.search = (self:GetText() or ""):lower()
    self.hint:SetShown(self:GetText() == "")
    mk.offset = 0
    ns.RefreshMarket()
  end)
  box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  mk.box = box
  mk.listedChip = chip(p, "Listed at the last scan", C.good, function() mk.listed = not mk.listed; mk.offset = 0; ns.RefreshMarket() end)
  mk.listedChip:SetPoint("LEFT", box, "RIGHT", 10, 0)
  mk.sellChip = chip(p, "Sells daily", C.gold, function() mk.selling = not mk.selling; mk.offset = 0; ns.RefreshMarket() end)
  mk.sellChip:SetPoint("LEFT", mk.listedChip, "RIGHT", 6, 0)

  local head = CreateFrame("Frame", nil, p)
  head:SetHeight(20)
  head:SetPoint("TOPLEFT", 8, -108); head:SetPoint("RIGHT", -8, 0)
  mk.heads = {}
  local x = 8
  for i, col in ipairs(MCOLS) do
    local b = CreateFrame("Button", nil, head)
    b:SetPoint("LEFT", x, 0); b:SetSize(col[2], 20)
    b.fs = text(b, "GameFontHighlightSmall", C.muted)
    b.fs:SetAllPoints(); b.fs:SetJustifyH(col[3])
    b.col = col
    b:SetScript("OnClick", function()
      if mk.sort == col[4] then mk.desc = not mk.desc
      else mk.sort, mk.desc = col[4], col[4] == "units" or col[4] == "sold" or col[4] == "seen" end
      mk.offset = 0
      ns.RefreshMarket()
    end)
    mk.heads[i] = b
    x = x + col[2] + 6
  end
  local line = tex(head, C.border, "ARTWORK")
  line:SetPoint("BOTTOMLEFT"); line:SetPoint("BOTTOMRIGHT"); line:SetHeight(1)

  mk.rows = {}
  for i = 1, MROWS do
    local r = CreateFrame("Button", nil, p)
    r:SetHeight(ROW_H)
    r:SetPoint("TOPLEFT", 8, -130 - (i - 1) * ROW_H)
    r:SetPoint("RIGHT", -8, 0)
    r.bg = tex(r, C.stripe); r.bg:SetAllPoints()
    r.sel = tex(r, C.sel); r.sel:SetAllPoints(); r.sel:Hide()
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(16, 16); r.icon:SetPoint("LEFT", 8, 0); r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    r.cells = {}
    local cx = 8
    for k, col in ipairs(MCOLS) do
      local fs = text(r, "GameFontHighlightSmall", C.text)
      if k == 1 then fs:SetPoint("LEFT", cx + 22, 0); fs:SetWidth(col[2] - 22)
      else fs:SetPoint("LEFT", cx, 0); fs:SetWidth(col[2]) end
      fs:SetJustifyH(col[3])
      r.cells[k] = fs
      cx = cx + col[2] + 6
    end
    r:RegisterForClicks("LeftButtonUp")
    r:SetScript("OnClick", function(self)
      if not self.x then return end
      if IsModifiedClick("CHATLINK") then
        local _, link = C_Item.GetItemInfo(self.x.id)
        if link and ChatEdit_InsertLink then ChatEdit_InsertLink(link) end
        return
      end
      mk.sel = self.x.id
      ns.RefreshMarket()
    end)
    r:SetScript("OnEnter", function(self)
      if self.x then self.bg:SetColorTexture(hex(C.hover)); self.bg:Show(); itemTooltip(self, self.x.id) end
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide(); ns.RefreshMarket() end)
    mk.rows[i] = r
  end
  p:EnableMouseWheel(true)
  p:SetScript("OnMouseWheel", function(_, d)
    mk.offset = math.max(0, mk.offset - d * 3)
    ns.RefreshMarket()
  end)
  mk.foot = text(p, "GameFontHighlightSmall", C.dim)
  mk.foot:SetPoint("BOTTOMLEFT", 14, 10); mk.foot:SetPoint("BOTTOMRIGHT", -14, 10)
  mk.foot:SetJustifyH("RIGHT")
  return p
end

-- the chosen item, in the left panel's place
local function buildMarketDetail(parent, slot)
  local d = panel(parent)
  d:SetAllPoints(slot)
  d:Hide()
  mk.detail = d
  d.icon = d:CreateTexture(nil, "ARTWORK")
  d.icon:SetSize(32, 32); d.icon:SetPoint("TOPLEFT", 12, -12); d.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  d.name = text(d, "GameFontHighlight", C.text, 14)
  d.name:SetPoint("TOPLEFT", d.icon, "TOPRIGHT", 8, -1); d.name:SetPoint("RIGHT", -10, 0); d.name:SetWordWrap(true)
  d.sub = text(d, "GameFontHighlightSmall", C.dim)
  d.sub:SetPoint("BOTTOMLEFT", d.icon, "BOTTOMRIGHT", 8, 1)
  d.lines = {}
  for i = 1, 30 do
    local l = CreateFrame("Frame", nil, d)
    l:SetHeight(16)
    l:SetPoint("TOPLEFT", 12, -56 - (i - 1) * 17); l:SetPoint("RIGHT", -12, 0)
    l.a = text(l, "GameFontHighlightSmall", C.muted); l.a:SetPoint("LEFT")
    l.b = text(l, "GameFontHighlightSmall", C.text); l.b:SetPoint("RIGHT"); l.b:SetJustifyH("RIGHT")
    l.bar = tex(l, C.gold, "ARTWORK"); l.bar:SetPoint("LEFT"); l.bar:SetSize(3, 14)
    d.lines[i] = l
  end
  d.ah = flatButton(d, "Search it on the auction house", LEFT_W - 24, 24, function()
    local x = mk.selX
    if x and ns.AuctionBuySearch and ns.AuctionBuySearch(x.name) then return end
    if x and AuctionHouseFrame and AuctionHouseFrame:IsShown() and AuctionHouseFrame.SearchBar then
      AuctionHouseFrame.SearchBar:SetSearchText(x.name); AuctionHouseFrame.SearchBar:StartSearch()
    end
  end, true)
  d.ah:SetPoint("BOTTOMLEFT", 12, 12)
  d.empty = text(d, "GameFontHighlightSmall", C.muted)
  d.empty:SetPoint("TOPLEFT", 14, -16); d.empty:SetPoint("RIGHT", -14, 0); d.empty:SetWordWrap(true)
  d.empty:SetText("Pick an item to see its listings at the last scan and its daily lows.\n\n"
    .. "Prices come from the last whole-house read in game and the app's scans, so they're as fresh as "
    .. "those; buying still needs the auction house.\n\nShift-click a row to link the item in chat.")
end

local function renderDetail()
  local d = mk.detail
  local x = mk.selX
  for _, l in ipairs(d.lines) do l:Hide() end
  d.icon:SetShown(x ~= nil); d.name:SetShown(x ~= nil); d.sub:SetShown(x ~= nil); d.empty:SetShown(x == nil)
  d.ah:SetShown(x ~= nil and AuctionHouseFrame ~= nil and AuctionHouseFrame:IsShown())
  if not x then return end
  d.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(x.id) or 134400)
  d.name:SetText(x.name); d.name:SetTextColor(itemColor(x.id))
  d.sub:SetText("Item " .. x.id)
  local out = {}
  local function head(t) out[#out + 1] = { t, nil, true } end
  local function row(a, b, color) out[#out + 1] = { a, b, false, color } end
  local a = ns.acct and ns.acct() or {}
  local c = a.cheapest or {}
  head("Right now")
  local g = c.items and c.items[x.id]
  local gu, gn, gt = (g or ""):match("^(%d+):(%d+):(%d+)")
  if gu then row("In-game read, " .. ago(tonumber(gt)), smoney(tonumber(gu)) .. "  x" .. gn,
    tonumber(gt) == c.t and C.text or C.muted) end
  if g and tonumber(gt) ~= c.t then row("Not listed at the last read", ago(c.t), C.muted) end
  local appAt = ForgeLedgerPrices and ForgeLedgerPrices.prices
  if x.app.min then row("App's scan, " .. ago(appAt), smoney(x.app.min)) end
  if x.app.value then row("ForgeLedger's price", smoney(x.app.value), C.gold) end
  if x.app.recent then row("Recent average", smoney(x.app.recent)) end
  if x.app.sold then row("Sold a day", tostring(x.app.sold)) end
  if x.app.avg then row("Average sale", smoney(x.app.avg)) end
  local ladder = c.ladder and c.ladder[x.id]
  if ladder and ladder ~= "" then
    head("Listings at the last read")
    local cum = 0
    for u, n, au in ladder:gmatch("(%d+):(%d+):(%d+)") do
      cum = cum + tonumber(n)
      row(n .. " in " .. au .. " auction" .. (au == "1" and "" or "s") .. "  (" .. cum .. ")", smoney(tonumber(u)), C.text)
    end
  end
  local days = dailyLows(x.id)
  if #days > 0 then
    local lo, hi, sum = nil, nil, 0
    for _, e in ipairs(days) do
      lo = (not lo or e.unit < lo) and e.unit or lo
      hi = (not hi or e.unit > hi) and e.unit or hi
      sum = sum + e.unit
    end
    head("Daily lows, " .. #days .. " days")
    row("Low / average / high", smoney(lo) .. " / " .. smoney(math.floor(sum / #days + 0.5)) .. " / " .. smoney(hi))
    for _, e in ipairs(days) do
      row(date("!%a %d %b", e.day) .. "  |cff5c5c63" .. e.src .. "|r", smoney(e.unit), C.muted)
    end
  end
  local maxLines = #d.lines - 1
  for i, e in ipairs(out) do
    if i > maxLines then break end
    local l = d.lines[i]
    l:Show()
    l.bar:SetShown(e[3])
    l.a:ClearAllPoints(); l.a:SetPoint("LEFT", e[3] and 10 or 0, 0)
    l.a:SetText(e[1]); paint(l.a, e[3] and C.title or (e[4] or C.muted))
    l.b:SetText(e[2] or ""); paint(l.b, e[4] or C.text)
  end
end

-- ---------------------------------------------------------------- arbitrage page
-- (owner's ask, 1.46.0) The app's Arbitrage tab in game: ForgeLedgerArb (Data.lua) holds every trade between
-- your faction's house and the neutral (Blackwater) one, both ways; this page only filters and sorts them.
-- Clicking a row searches the open auction house for it (the auction window's Buy page, else Blizzard's).
local ab = { offset = 0, sort = "profit", desc = true, route = "all", measured = true, steady = true, min1g = true }
local ACOLS = { { "Item", 164, "LEFT", "name" }, { "Sell on", 62, "LEFT", "route" }, { "Buy at", 64, "RIGHT", "buy" },
                { "Sell at", 64, "RIGHT", "sell" }, { "Margin", 60, "RIGHT", "each" }, { "Units", 38, "RIGHT", "n" },
                { "Profit", 66, "RIGHT", "profit" }, { "Sells/day", 74, "RIGHT", "perDay" },
                { "vs low", 46, "RIGHT", "stable" } }
local AROWS = 18

local function arbTrades()
  local out = {}
  local data = ForgeLedgerArb
  if not (data and data.rows) then return out end
  for _, s in ipairs(data.rows) do
    local f = { strsplit(":", s) }
    local id = tonumber(f[1])
    if id then
      local x = { id = id, route = f[2], n = tonumber(f[3]) or 0, buy = tonumber(f[4]), top = tonumber(f[5]),
                  sell = tonumber(f[6]), net = tonumber(f[7]), profit = tonumber(f[8]) or 0,
                  perDay = tonumber(f[9]), measured = f[10] == "1", stable = tonumber(f[11]),
                  deal = tonumber(f[12]) or 0, dip = tonumber(f[13]), spread = tonumber(f[14]),
                  seen = tonumber(f[15]) }      -- in how many scans sales were seen (1.91.0); nil = not our own count
      x.each = (x.net and x.buy) and (x.net - x.buy) or nil
      -- route: first letter where to buy, second where to sell (h = your faction's house, n = neutral); "hh" / "nn"
      -- are same-house trades (1.51.0)
      local mine = UnitFactionGroup("player") or "Horde"
      x.buyHouse = x.route:sub(1, 1) == "n" and "Neutral" or mine
      x.sellHouse = x.route:sub(2, 2) == "n" and "Neutral" or mine
      x.same = x.buyHouse == x.sellHouse
      x.name = (ForgeLedgerNames and ForgeLedgerNames[id]) or ns.ItemName(id) or ("Item " .. id)
      out[#out + 1] = x
    end
  end
  return out
end

local function arbSearch(x)
  if not x then return end
  if ns.FlipIntent then ns.FlipIntent(x.id, x.route) end   -- a purchase of it soon after is a flip (1.49.0)
  if ns.AuctionBuySearch and ns.AuctionBuySearch(x.name) then return end
  local ah = AuctionHouseFrame
  if not (ah and ah:IsShown() and ah.SearchBar) then return end
  pcall(function()
    if ah.SetDisplayMode and AuctionHouseFrameDisplayMode and AuctionHouseFrameDisplayMode.Buy then
      ah:SetDisplayMode(AuctionHouseFrameDisplayMode.Buy)
    end
    ah.SearchBar:SetSearchText(x.name)
    ah.SearchBar:StartSearch()
  end)
end

local function ahOpen() return AuctionHouseFrame ~= nil and AuctionHouseFrame:IsShown() end

local function buildArb(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetAllPoints()
  ab.frame = p
  local title = text(p, "GameFontHighlightLarge", C.title, 17)
  title:SetPoint("TOPLEFT", 16, -14)
  title:SetText("Arbitrage")
  ab.note = text(p, "GameFontHighlightSmall", C.muted)
  ab.note:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
  ab.note:SetPoint("RIGHT", -16, 0)
  ab.note:SetWordWrap(true); ab.note:SetHeight(26); ab.note:SetJustifyV("TOP")

  local function route(key)
    return function() ab.route = key; ab.offset = 0; ab.list = nil; ns.RefreshArb() end
  end
  ab.chips = {}
  local prev
  for _, c in ipairs({ { "all", "All", C.gold }, { "hn", "To Neutral", C.goldSoft },
                       { "nh", "To Horde", C.good }, { "same", "Same house", C.title } }) do
    local b = chip(p, c[2], c[3], route(c[1]))
    b.key = c[1]
    if prev then b:SetPoint("LEFT", prev, "RIGHT", 6, 0) else b:SetPoint("TOPLEFT", 16, -70) end
    ab.chips[#ab.chips + 1] = b
    prev = b
  end
  ab.chips[3]:SetLabel("To " .. (UnitFactionGroup("player") or "Horde"))
  local function flag(key)
    return function() ab[key] = not ab[key]; ab.offset = 0; ab.list = nil; ns.RefreshArb() end
  end
  ab.measuredChip = chip(p, "Sales measured", C.good, flag("measured"))
  ab.measuredChip:SetPoint("TOPLEFT", 16, -100)      -- a row of their own: one row ran over the edge (1.91.0)
  ab.steadyChip = chip(p, "Steady price", C.goldSoft, flag("steady"))
  ab.steadyChip:SetPoint("LEFT", ab.measuredChip, "RIGHT", 6, 0)
  ab.minChip = chip(p, "1g+ profit", C.gold, flag("min1g"))
  ab.minChip:SetPoint("LEFT", ab.steadyChip, "RIGHT", 6, 0)
  ab.dealChip = chip(p, "Deals only", C.big, flag("deals"))
  ab.dealChip:SetPoint("LEFT", ab.minChip, "RIGHT", 6, 0)

  local head = CreateFrame("Frame", nil, p)
  head:SetHeight(20)
  head:SetPoint("TOPLEFT", 8, -132); head:SetPoint("RIGHT", -8, 0)
  ab.heads = {}
  local x = 8
  for i, col in ipairs(ACOLS) do
    local b = CreateFrame("Button", nil, head)
    b:SetPoint("LEFT", x, 0); b:SetSize(col[2], 20)
    b.fs = text(b, "GameFontHighlightSmall", C.muted)
    b.fs:SetAllPoints(); b.fs:SetJustifyH(col[3])
    b.col = col
    b:SetScript("OnClick", function()
      if ab.sort == col[4] then ab.desc = not ab.desc
      else ab.sort, ab.desc = col[4], col[4] ~= "name" and col[4] ~= "route" and col[4] ~= "stable" end
      ab.offset = 0; ab.list = nil
      ns.RefreshArb()
    end)
    ab.heads[i] = b
    x = x + col[2] + 6
  end
  local line = tex(head, C.border, "ARTWORK")
  line:SetPoint("BOTTOMLEFT"); line:SetPoint("BOTTOMRIGHT"); line:SetHeight(1)

  ab.rows = {}
  for i = 1, AROWS do
    local r = CreateFrame("Button", nil, p)
    r:SetHeight(ROW_H)
    r:SetPoint("TOPLEFT", 8, -154 - (i - 1) * ROW_H)
    r:SetPoint("RIGHT", -8, 0)
    r.bg = tex(r, C.stripe); r.bg:SetAllPoints()
    r.sel = tex(r, C.sel); r.sel:SetAllPoints(); r.sel:Hide()
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(16, 16); r.icon:SetPoint("LEFT", 8, 0); r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    r.cells = {}
    local cx = 8
    for k, col in ipairs(ACOLS) do
      local fs = text(r, "GameFontHighlightSmall", C.text)
      if k == 1 then fs:SetPoint("LEFT", cx + 22, 0); fs:SetWidth(col[2] - 22)
      else fs:SetPoint("LEFT", cx, 0); fs:SetWidth(col[2]) end
      fs:SetJustifyH(col[3])
      r.cells[k] = fs
      cx = cx + col[2] + 6
    end
    r:RegisterForClicks("LeftButtonUp")
    r:SetScript("OnClick", function(self)
      if not self.x then return end
      if IsModifiedClick("CHATLINK") then
        local _, link = C_Item.GetItemInfo(self.x.id)
        if link and ChatEdit_InsertLink then ChatEdit_InsertLink(link) end
        return
      end
      ab.sel = self.x.id .. self.x.route
      arbSearch(self.x)             -- fills the open auction house's search (owner's ask)
      ns.RefreshArb()
    end)
    r:SetScript("OnEnter", function(self)
      if self.x then self.bg:SetColorTexture(hex(C.hover)); self.bg:Show(); itemTooltip(self, self.x.id) end
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide(); ns.RefreshArb() end)
    ab.rows[i] = r
  end
  p:EnableMouseWheel(true)
  p:SetScript("OnMouseWheel", function(_, d)
    ab.offset = math.max(0, ab.offset - d * 3)
    ns.RefreshArb()
  end)
  ab.foot = text(p, "GameFontHighlightSmall", C.dim)
  ab.foot:SetPoint("BOTTOMLEFT", 14, 10); ab.foot:SetPoint("BOTTOMRIGHT", -14, 10)
  ab.foot:SetJustifyH("RIGHT")
  return p
end

-- the chosen trade, in the left panel's place
local function buildArbDetail(parent, slot)
  local d = panel(parent)
  d:SetAllPoints(slot)
  d:Hide()
  ab.detail = d
  d.icon = d:CreateTexture(nil, "ARTWORK")
  d.icon:SetSize(32, 32); d.icon:SetPoint("TOPLEFT", 12, -12); d.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  d.name = text(d, "GameFontHighlight", C.text, 14)
  d.name:SetPoint("TOPLEFT", d.icon, "TOPRIGHT", 8, -1); d.name:SetPoint("RIGHT", -10, 0); d.name:SetWordWrap(true)
  d.sub = text(d, "GameFontHighlightSmall", C.dim)
  d.sub:SetPoint("BOTTOMLEFT", d.icon, "BOTTOMRIGHT", 8, 1)
  d.lines = {}
  for i = 1, 19 do
    local l = CreateFrame("Frame", nil, d)
    l:SetHeight(16)
    l:SetPoint("TOPLEFT", 12, -56 - (i - 1) * 17); l:SetPoint("RIGHT", -12, 0)
    l.a = text(l, "GameFontHighlightSmall", C.muted); l.a:SetPoint("LEFT")
    l.b = text(l, "GameFontHighlightSmall", C.text); l.b:SetPoint("RIGHT"); l.b:SetJustifyH("RIGHT")
    l.bar = tex(l, C.gold, "ARTWORK"); l.bar:SetPoint("LEFT"); l.bar:SetSize(3, 14)
    d.lines[i] = l
  end
  d.here = text(d, "GameFontHighlightSmall", C.goldSoft)
  d.here:SetPoint("BOTTOMLEFT", 14, 46); d.here:SetPoint("RIGHT", -14, 0); d.here:SetWordWrap(true)
  d.ah = flatButton(d, "Search it on the auction house", LEFT_W - 24, 24, function() arbSearch(ab.selX) end, true)
  d.ah:SetPoint("BOTTOMLEFT", 12, 12)
  d.empty = text(d, "GameFontHighlightSmall", C.muted)
  d.empty:SetPoint("TOPLEFT", 14, -16); d.empty:SetPoint("RIGHT", -14, 0); d.empty:SetWordWrap(true)
  d.empty:SetText("Click a trade to see it here. With the auction house open, clicking an item searches for it there.\n\n"
    .. "Buy on one house while it costs less than the other house's cheapest after its cut (15% neutral, 5% yours) "
    .. "and the deposits you'd expect to lose, at most what sells there in a day. The neutral house is in Booty Bay, "
    .. "Gadgetzan and Everlook.\n\nShift-click a row to link the item in chat.")
end

local function renderArbDetail()
  local d = ab.detail
  local x = ab.selX
  for _, l in ipairs(d.lines) do l:Hide() end
  d.icon:SetShown(x ~= nil); d.name:SetShown(x ~= nil); d.sub:SetShown(x ~= nil); d.empty:SetShown(x == nil)
  d.ah:SetShown(x ~= nil and ahOpen())
  d.here:SetShown(false)
  if not x then return end
  d.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(x.id) or 134400)
  d.name:SetText(x.name); d.name:SetTextColor(itemColor(x.id))
  d.sub:SetText("Buy on " .. x.buyHouse .. ", sell on " .. x.sellHouse)
  local cut = x.sellHouse == "Neutral" and 0.15 or 0.05
  local out = {}
  local function head(t) out[#out + 1] = { t, nil, true } end
  local function row(a, b, color) out[#out + 1] = { a, b, false, color } end
  head("Buy on " .. x.buyHouse)
  row("Units", tostring(x.n))
  if x.buy then row("Average price", smoney(math.floor(x.buy + 0.5))) end
  if x.top then row("Buy up to", smoney(x.top), C.goldSoft) end
  if x.buy then row("Spend", smoney(math.floor(x.buy * x.n + 0.5))) end
  head("Sell on " .. x.sellHouse)
  if x.sell then row(x.same and "Post at (next price up)" or "Post at (its cheapest)", smoney(x.sell), C.goldSoft) end
  if x.sell then row(string.format("After the %d%% cut", cut * 100), smoney(math.floor(x.sell * (1 - cut) + 0.5))) end
  if x.net then row("Net each (lost deposits off)", smoney(math.floor(x.net + 0.5))) end
  row("Sells a day on " .. x.sellHouse, x.seen and x.seen > 0 and not x.measured and (x.seen .. " seen, no rate") or x.perDay and string.format(x.perDay < 10 and "%.1f" or "%.0f", x.perDay) or "not measured",
    x.measured and C.text or C.dim)
  if x.stable then row("vs its 7-day low", string.format("%+d%%", math.floor((x.stable - 1) * 100 + 0.5))) end
  head("Result")
  if x.deal > 0 then
    row(x.deal == 2 and "Big deal" or "Deal", x.spread and string.format("sells at x%.2f", x.spread) or "",
      x.deal == 2 and C.big or C.deal)
  end
  if x.dip then
    row("Cheapest vs usual low here", string.format("%+d%%", math.floor((x.dip - 1) * 100 + 0.5)),
      x.dip <= 0.7 and C.good or C.text)
  end
  if x.each then row("Margin each", smoney(math.floor(x.each + 0.5)), C.good) end
  row("Profit", smoney(math.floor(x.profit + 0.5)), C.good)
  for i, e in ipairs(out) do
    if i > #d.lines then break end
    local l = d.lines[i]
    l:Show()
    l.bar:SetShown(e[3])
    l.a:ClearAllPoints(); l.a:SetPoint("LEFT", e[3] and 10 or 0, 0)
    l.a:SetText(e[1]); paint(l.a, e[3] and C.title or (e[4] or C.muted))
    l.b:SetText(e[2] or ""); paint(l.b, e[4] or C.text)
  end
  if ahOpen() then
    local neutral = ns.AtNeutral and ns.AtNeutral()
    local buyHere = (x.buyHouse == "Neutral") == (neutral and true or false)
    if x.same then
      d.here:SetText(buyHere and ("Buy here up to " .. (x.top and smoney(x.top) or "-") .. ", then post here at " ..
        (x.sell and smoney(x.sell) or "-") .. ".") or ("This trade is on the " .. (x.buyHouse == "Neutral" and
        "neutral" or "faction") .. " house, not this one."))
    else
    d.here:SetText(buyHere and ("You're at the " .. (neutral and "neutral" or "faction") .. " house: buy here, up to " ..
      (x.top and smoney(x.top) or "-") .. ".") or ("You're at the " .. (neutral and "neutral" or "faction") ..
      " house: post here at " .. (x.sell and smoney(x.sell) or "-") .. " (check the current cheapest)."))
    end
    d.here:Show()
  end
end

function ns.RefreshArb()
  if not ab.frame or not ab.frame:IsShown() then return end
  if not ab.all then ab.all, ab.list = arbTrades(), nil end
  local all = ab.all
  local data = ForgeLedgerArb or {}
  local steady = data.steady or 1.25
  if not ab.list then
    local list = {}
    for _, x in ipairs(all) do
      local ok = ab.route == "all" or x.route == ab.route or (ab.route == "same" and x.same)
      if ok and ab.measured and not x.measured then ok = false end
      if ok and ab.steady and not (x.stable and x.stable <= steady) then ok = false end
      if ok and ab.min1g and x.profit < 10000 then ok = false end
      if ok and ab.deals and x.deal == 0 then ok = false end
      if ok then list[#list + 1] = x end
    end
    local key = ab.sort
    table.sort(list, function(a, b)
      local va, vb = a[key], b[key]
      if key == "name" or key == "route" then va, vb = tostring(va or ""):lower(), tostring(vb or ""):lower()
      else va, vb = va or -math.huge, vb or -math.huge end
      if va == vb then return a.profit > b.profit end
      if ab.desc then return va > vb end
      return va < vb
    end)
    ab.list = list
  end
  local list = ab.list
  for _, b in ipairs(ab.heads) do
    local on = b.col[4] == ab.sort
    b.fs:SetText(b.col[1] .. (on and (ab.desc and " v" or " ^") or "")); paint(b.fs, on and C.gold or C.muted)
  end
  for _, b in ipairs(ab.chips) do b:SetOn(b.key == ab.route) end
  ab.measuredChip:SetOn(ab.measured); ab.steadyChip:SetOn(ab.steady); ab.minChip:SetOn(ab.min1g); ab.dealChip:SetOn(ab.deals)
  ab.offset = math.max(0, math.min(ab.offset, #list - AROWS))
  ab.selX = nil
  if ab.sel then for _, x in ipairs(all) do if x.id .. x.route == ab.sel then ab.selX = x end end end
  local total = 0
  for _, x in ipairs(list) do total = total + x.profit end
  for i, r in ipairs(ab.rows) do
    local x = list[ab.offset + i]
    r.x = x
    if x then
      r:Show()
      -- deals tinted green, big deals yellow (1.50.0, as in the app)
      local tint = x.deal == 2 and C.bigBg or (x.deal == 1 and C.dealBg or nil)
      r.bg:SetColorTexture(hex(tint or C.stripe)); r.bg:SetShown(tint ~= nil or i % 2 == 0)
      r.sel:SetShown(x.id .. x.route == ab.sel)
      r.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(x.id) or 134400)
      local c = r.cells
      c[1]:SetText(x.name); c[1]:SetTextColor(itemColor(x.id))
      c[2]:SetText(x.same and (x.sellHouse .. " (same)") or x.sellHouse)
      paint(c[2], x.same and C.title or (x.route == "hn" and C.goldSoft or C.good))
      c[3]:SetText(x.buy and smoney(math.floor(x.buy + 0.5)) or "-"); paint(c[3], C.text)
      c[4]:SetText(x.sell and smoney(x.sell) or "-"); paint(c[4], C.text)
      c[5]:SetText(x.each and smoney(math.floor(x.each + 0.5)) or "-"); paint(c[5], C.good)
      c[6]:SetText(tostring(x.n)); paint(c[6], C.text)
      c[7]:SetText(smoney(math.floor(x.profit + 0.5)))
      paint(c[7], x.deal == 2 and C.big or C.good)
      c[8]:SetText(x.seen and x.seen > 0 and not x.measured and (x.seen .. " seen") or x.perDay and string.format(x.perDay < 10 and "%.1f" or "%.0f", x.perDay) or "no data")
      paint(c[8], x.measured and C.text or C.dim)
      local st = x.stable
      c[9]:SetText(st and string.format("%+d%%", math.floor((st - 1) * 100 + 0.5)) or "-")
      paint(c[9], not st and C.dim or (st <= steady and C.good or (st > 1.5 and C.bad or C.goldSoft)))
    else
      r:Hide()
    end
  end
  if not data.rows then
    ab.note:SetText("No trades from the app yet. The app writes them with its prices; /reload after it has the "
      .. "neutral house's prices (they come with its price updates).")
  else
    ab.note:SetText("Your house's prices " .. ago(data.horde ~= 0 and data.horde or nil) .. ", the neutral house's "
      .. ago(data.neutral ~= 0 and data.neutral or nil) .. ". Neutral sales measured over "
      .. string.format("%.0f", data.hours or 0) .. " h of scans. \"1 seen\" = too few sales for a daily rate (3 scans with a sale needed). Click an item to search the open auction house.")
  end
  ab.foot:SetText(string.format("%d of %d trades  ·  %s profit if all sell  ·  travel and posting time not counted",
    #list, #all, smoney(math.floor(total + 0.5))))
  renderArbDetail()
end

function ns.RefreshMarket()
  if not mk.frame or not mk.frame:IsShown() then return end
  -- the item list is rebuilt only when the data, search, filters or sort change (not on hover or scroll)
  if not mk.all then mk.all, mk.key = marketItems(), nil end
  local all = mk.all
  local appAt = ForgeLedgerPrices and ForgeLedgerPrices.prices or 0
  local key = table.concat({ mk.search, tostring(mk.listed), tostring(mk.selling), mk.sort, tostring(mk.desc) }, "|")
  if mk.key ~= key then
    mk.key = key
    mk.list = nil
  end
  local list = mk.list or {}
  if not mk.list then
  local q = mk.search
  local exact = q:match('^"(.*)"$')
  for _, x in ipairs(all) do
    local ok = (q == "") or (exact and x.lname == exact) or (not exact and x.lname:find(q, 1, true))
    if ok and mk.listed and not x.listed then ok = false end
    if ok and mk.selling and not (x.app.sold and x.app.sold >= 1) then ok = false end
    if ok then list[#list + 1] = x end
  end
  local sortKey = mk.sort
  local function val(x)
    local key = sortKey
    if key == "name" then return x.lname end
    if key == "price" then return x.price end
    if key == "units" then return x.units end
    if key == "seen" then return x.seen end
    if key == "value" then return x.app.value end
    if key == "sold" then return x.app.sold end
    if key == "low" then
      if x.low == nil then
        local days = dailyLows(x.id)
        local lo = false
        for _, e in ipairs(days) do if not lo or e.unit < lo then lo = e.unit end end
        x.low = lo
      end
      return x.low or nil
    end
  end
  local v = {}
  for _, x in ipairs(list) do v[x] = val(x) end
  table.sort(list, function(a, b)
    local va, vb = v[a], v[b]
    if va == nil and vb == nil then return a.lname < b.lname end
    if va == nil then return false end
    if vb == nil then return true end
    if va == vb then return a.lname < b.lname end
    if mk.desc then return va > vb end
    return va < vb
  end)
  mk.list = list
  end
  for _, b in ipairs(mk.heads) do
    local on = b.col[4] == mk.sort
    b.fs:SetText(b.col[1] .. (on and (mk.desc and " v" or " ^") or "")); paint(b.fs, on and C.gold or C.muted)
  end
  mk.listedChip:SetOn(mk.listed); mk.sellChip:SetOn(mk.selling)
  mk.offset = math.max(0, math.min(mk.offset, #list - MROWS))
  mk.selX = nil
  if mk.sel then for _, x in ipairs(all) do if x.id == mk.sel then mk.selX = x end end end
  for i, r in ipairs(mk.rows) do
    local x = list[mk.offset + i]
    r.x = x
    if x then
      r:Show()
      r.bg:SetColorTexture(hex(C.stripe)); r.bg:SetShown(i % 2 == 0)
      r.sel:SetShown(x.id == mk.sel)
      r.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(x.id) or 134400)
      local c = r.cells
      c[1]:SetText(x.name); c[1]:SetTextColor(itemColor(x.id))
      c[2]:SetText(x.price and smoney(x.price) or "-"); paint(c[2], x.listed and C.goldSoft or C.muted)
      c[3]:SetText(x.units and tostring(x.units) or "-"); paint(c[3], C.text)
      c[4]:SetText(x.seen and (ago(x.seen):gsub(" ago", "")) or "-"); paint(c[4], C.muted)
      c[5]:SetText(x.app.value and smoney(x.app.value) or "-"); paint(c[5], C.text)
      c[6]:SetText(x.app.sold and tostring(x.app.sold) or "-"); paint(c[6], C.text)
      local low = x.low
      if low == nil then
        local lo = false
        for _, e in ipairs(dailyLows(x.id)) do if not lo or e.unit < lo then lo = e.unit end end
        x.low, low = lo, lo
      end
      c[7]:SetText(low and smoney(low) or "-"); paint(c[7], C.muted)
    else
      r:Hide()
    end
  end
  local a = ns.acct and ns.acct() or {}
  local lastRead = a.cheapest and a.cheapest.t
  mk.note:SetText("Every item seen on the auction house, at its last scan: the in-game read (" .. ago(lastRead) ..
    ") or the app's (" .. ago(appAt ~= 0 and appAt or nil) .. "), whichever is newer. Searching works anywhere; buying needs the auction house.")
  mk.foot:SetText(string.format("%d of %d items", #list, #all) ..
    ((ForgeLedgerPrices and ForgeLedgerPrices.umbral) and "  ·  Sales data by Umbral Market" or ""))
  renderDetail()
end

-- ---------------------------------------------------------------- crafts page
-- The app's Crafts tab: every craft with its profit after the cut and lost deposits, the hour's
-- profit capped by what sells (Gold/hr), what to make this session, and how fast it sells. The
-- app works all of it out (ForgeLedgerCrafts in Data.lua); this page filters and sorts it.
local CCOLS = { { "#", 26, "RIGHT", "rank" }, { "Item", 168, "LEFT", "item" }, { "Req.", 32, "RIGHT", "req" },
                { "Cost", 54, "RIGHT", "cost" }, { "Sell", 54, "RIGHT", "sell" }, { "Profit", 54, "RIGHT", "profit" },
                { "Gold/hr", 54, "RIGHT", "gph" }, { "Make", 34, "RIGHT", "make" }, { "Profit/day", 58, "RIGHT", "pday" },
                { "Sold/day", 46, "RIGHT", "sold" }, { "Sells in", 44, "RIGHT", "hours" } }
local CKEY = { rank = "pr", item = "n", req = "r", cost = "c", sell = "s", profit = "pr", gph = "gh", make = "mk",
               pday = "pd", sold = "sd", hours = "h" }
local FILTERS = { { "profit", "Profitable" }, { "learn", "Can learn" }, { "known", "Known" }, { "selling", "Selling" },
                  { "quick", "Quick sale" }, { "grind", "Grindable" } }
state.csort, state.cdesc, state.coffset = "profit", true, 0
state.cfilter = { profit = true, learn = true }
state.csearch = ""


local function sellsIn(h)
  if not h then return "-", C.dim end
  local t = h < 1 / 60 and "<1 m" or h < 1 and (math.floor(h * 60 + 0.5) .. " m") or h < 48 and (math.floor(h + 0.5) .. " h")
    or (math.floor(h / 24 + 0.5) .. " d")
  return t, h <= 6 and C.good or h <= 48 and C.text or C.bad
end

local function craftCells(row)
  row.cells = {}
  local x = 8
  for i, col in ipairs(CCOLS) do
    local fs = text(row, "GameFontHighlightSmall", C.text)
    fs:SetPoint("LEFT", x, 0); fs:SetWidth(col[2]); fs:SetJustifyH(col[3])
    row.cells[i] = fs
    row.cells[i].x, row.cells[i].w = x, col[2]
    x = x + col[2] + 6
  end
end

local function buildCrafts(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetAllPoints()
  cr.frame = p
  local title = text(p, "GameFontHighlightLarge", C.title, 17)
  title:SetPoint("TOPLEFT", 16, -14)
  title:SetText("Best crafts")
  cr.note = text(p, "GameFontHighlightSmall", C.muted)
  cr.note:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
  cr.note:SetPoint("RIGHT", -16, 0)
  cr.note:SetWordWrap(true); cr.note:SetHeight(26); cr.note:SetJustifyV("TOP")

  cr.chips = {}
  for i, line in ipairs(ORDER) do
    local c = chip(p, "", CHIP[line], function()
      state.cprofs[line] = not state.cprofs[line] or nil
      state.csel, state.coffset = nil, 0
      ns.Refresh()
    end)
    c.line = line
    c:SetPoint("TOPLEFT", 16, -64)
    cr.chips[i] = c
  end

  cr.filters = {}
  local prev
  for i, f in ipairs(FILTERS) do
    local c = chip(p, f[2], C.gold, function()
      state.cfilter[f[1]] = not state.cfilter[f[1]] or nil
      state.csel, state.coffset = nil, 0
      ns.Refresh()
    end)
    c.key = f[1]
    if prev then c:SetPoint("LEFT", prev, "RIGHT", 6, 0) else c:SetPoint("TOPLEFT", 16, -130) end
    cr.filters[i] = c
    prev = c
  end
  local box = CreateFrame("EditBox", nil, p, "BackdropTemplate")
  box:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  box:SetBackdropColor(hex(C.panel2)); box:SetBackdropBorderColor(hex(C.border))
  box:SetSize(120, 24)
  box:SetPoint("TOPRIGHT", -16, -130)
  box:SetFontObject("GameFontHighlightSmall")
  box:SetTextInsets(8, 8, 0, 0)
  box:SetAutoFocus(false)
  box.hint = text(box, "GameFontHighlightSmall", C.dim)
  box.hint:SetPoint("LEFT", 8, 0); box.hint:SetText("Search")
  box:SetScript("OnTextChanged", function(self)
    state.csearch = (self:GetText() or ""):lower()
    self.hint:SetShown(self:GetText() == "")
    state.csel, state.coffset = nil, 0
    ns.RefreshCrafts()
  end)
  box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  cr.search = box

  cr.tiles = {}
  local tw = (CENTER_W - 32 - 3 * 8) / 4
  for i, cap in ipairs({ "Profitable crafts", "Best profit / craft", "Best gold / hour", "Best profit / day" }) do
    local t = tile(p, cap)
    t:SetWidth(tw)
    t.caption:SetWidth(tw - 24)   -- a long craft name is cut short, not run past the tile
    t:SetPoint("TOPLEFT", 16 + (i - 1) * (tw + 8), -166)
    cr.tiles[i] = t
  end

  -- the header: click a column to sort by it, again to flip the order
  local head = CreateFrame("Frame", nil, p)
  head:SetHeight(20)
  head:SetPoint("TOPLEFT", 8, -236); head:SetPoint("RIGHT", -8, 0)
  craftCells(head)
  cr.head = head
  for i, col in ipairs(CCOLS) do
    head.cells[i]:SetText(col[1]); paint(head.cells[i], C.muted)
    local b = CreateFrame("Button", nil, head)
    b:SetPoint("LEFT", head.cells[i].x, 0); b:SetSize(col[2], 20)
    b:SetScript("OnClick", function()
      if state.csort == col[4] then state.cdesc = not state.cdesc
      else state.csort, state.cdesc = col[4], col[4] ~= "item" and col[4] ~= "req" and col[4] ~= "hours" end
      state.coffset = 0
      ns.RefreshCrafts()
    end)
  end
  local line = tex(head, C.border, "ARTWORK")
  line:SetPoint("BOTTOMLEFT"); line:SetPoint("BOTTOMRIGHT"); line:SetHeight(1)

  cr.rows = {}
  for i = 1, ROWS do
    local r = CreateFrame("Button", nil, p)
    r:SetHeight(ROW_H)
    r:SetPoint("TOPLEFT", 8, -258 - (i - 1) * ROW_H)
    r:SetPoint("RIGHT", -8, 0)
    r.bg = tex(r, C.stripe); r.bg:SetAllPoints()
    craftCells(r)
    r:SetScript("OnClick", function(self)
      if self.rec then
        state.csel = state.csel ~= self.rec and self.rec or nil
        state.shopOffset = 0
        ns.RefreshCrafts(); ns.RefreshLeft()
      end
    end)
    r:SetScript("OnEnter", function(self)
      if self.rec then
        self.bg:SetColorTexture(hex(C.hover)); self.bg:Show()
        itemTooltip(self, self.rec.i)
      end
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide(); ns.RefreshCrafts() end)
    cr.rows[i] = r
  end
  p:EnableMouseWheel(true)
  p:SetScript("OnMouseWheel", function(_, d)
    state.coffset = math.max(0, state.coffset - d * 3)
    ns.RefreshCrafts()
  end)
  cr.foot = text(p, "GameFontHighlightSmall", C.dim)
  cr.foot:SetPoint("BOTTOMRIGHT", -14, 10)
  cr.foot:SetJustifyH("RIGHT")
  return p
end

-- the crafts the filters, chips and search let through, sorted
local function shownCrafts()
  local data = ForgeLedgerCrafts
  if not (data and data.rows) then return {} end
  local mine = ns.MyProfessions()
  local f, q = state.cfilter, state.csearch
  local out = {}
  for _, r in ipairs(data.rows) do
    local ok = state.cprofs and state.cprofs[r.L]
      and (not f.profit or (r.pr or 0) > 0)
      and (not f.learn or (mine[r.L] and mine[r.L].skill >= (r.r or 0)))
      and (not f.known or r.k)
      and (not f.selling or (r.sd or 0) > 0)
      and (not f.quick or r.qk)
      and (not f.grind or r.gr)
      and (q == "" or r.n:lower():find(q, 1, true))
    if ok then out[#out + 1] = r end
  end
  local key, desc = CKEY[state.csort] or "pr", state.cdesc
  table.sort(out, function(a, b)
    local x, y = a[key], b[key]
    if x == nil and y == nil then return (a.pr or 0) > (b.pr or 0) end
    if x == nil then return false end
    if y == nil then return true end
    if x == y then return a.n < b.n end
    if desc then return x > y end
    return x < y
  end)
  return out
end

function ns.RefreshCrafts()
  if not cr.rows then return end
  local list = shownCrafts()
  cr.list = list
  state.coffset = math.max(0, math.min(state.coffset, #list - ROWS))
  for i, r in ipairs(cr.rows) do
    local rec = list[i + state.coffset]
    r.rec = rec
    r.bg:SetColorTexture(hex(C.stripe)); r.bg:Hide()
    for _, c in ipairs(r.cells) do c:SetText("") end
    if not rec then
      r:Hide()
    else
      r:Show()
      if state.csel == rec then r.bg:SetColorTexture(hex(C.sel)); r.bg:Show()
      elseif (i + state.coffset) % 2 == 0 then r.bg:Show() end
      local c = r.cells
      c[1]:SetText((i + state.coffset) .. "."); paint(c[1], CHIP[rec.L] or C.dim)
      c[2]:SetText(rec.n .. ((rec.q or 1) ~= 1 and ("  ×" .. rec.q) or "")); c[2]:SetTextColor(itemColor(rec.i))
      c[3]:SetText(rec.r and tostring(rec.r) or "-"); paint(c[3], C.text)
      c[4]:SetText(smoney(rec.c)); paint(c[4], rec.c and C.text or C.dim)
      c[5]:SetText(smoney(rec.s)); paint(c[5], rec.s and C.text or C.dim)
      c[6]:SetText(smoney(rec.pr)); paint(c[6], not rec.pr and C.dim or rec.pr > 0 and C.good or C.bad)
      c[7]:SetText((rec.gh or 0) > 0 and smoney(rec.gh) or "-"); paint(c[7], (rec.gh or 0) > 0 and C.good or C.dim)
      c[8]:SetText(rec.mk and tostring(rec.mk) or "-"); paint(c[8], rec.mk and C.text or C.dim)
      c[9]:SetText(rec.pd and smoney(rec.pd) or "-"); paint(c[9], not rec.pd and C.dim or rec.pd > 0 and C.good or C.bad)
      c[10]:SetText(rec.sd and (rec.sd < 10 and string.format("%.1f", rec.sd) or string.format("%d", rec.sd)) or "-")
      paint(c[10], not rec.sd and C.dim or rec.sd >= 1 and C.good or rec.sd > 0 and C.text or C.bad)
      local si, scol = sellsIn(rec.h)
      c[11]:SetText(si); paint(c[11], scol)
    end
  end
  -- the header shows which column sorts, and which way
  for i, col in ipairs(CCOLS) do
    local on = col[4] == state.csort
    cr.head.cells[i]:SetText(col[1] .. (on and (state.cdesc and " v" or " ^") or ""))
    paint(cr.head.cells[i], on and C.gold or C.muted)
  end
end

local function layoutCraftChips()
  local x, y = 16, -64
  for _, c in ipairs(cr.chips) do
    if c:IsShown() then
      local w = c:GetWidth()
      if x + w > CENTER_W - 16 and x > 16 then x, y = 16, y - 30 end
      c:ClearAllPoints(); c:SetPoint("TOPLEFT", x, y)
      x = x + w + 6
    end
  end
end

function ns.RefreshCraftsPage()
  local data = ForgeLedgerCrafts
  local mine, open = ns.MyProfessions()
  -- professions: the character's own, or every one while a primary slot is open; on at first
  -- for the ones the character has
  if not state.cprofs then
    state.cprofs = {}
    for _, line in ipairs(ORDER) do
      if mine[line] then state.cprofs[line] = true end
    end
    if not next(state.cprofs) then for _, line in ipairs(ORDER) do state.cprofs[line] = true end end
  end
  for _, c in ipairs(cr.chips) do
    local m = mine[c.line]
    local name = NAMES[c.line] or (m and m.name) or "?"
    c:SetLabel(m and (name .. "  " .. m.skill) or name)
    c:SetOn(state.cprofs[c.line] and true or false)
    c:SetShown(open > 0 or m ~= nil)
  end
  layoutCraftChips()
  for _, c in ipairs(cr.filters) do c:SetOn(state.cfilter[c.key] and true or false) end
  if not (data and data.rows) then
    cr.note:SetText("No crafts from the ForgeLedger app yet. Update the app, open it, then /reload.")
    for _, t in ipairs(cr.tiles) do t:Set("-", C.muted) end
    cr.foot:SetText("")
    ns.RefreshCrafts()
    return
  end
  cr.note:SetText(string.format("At the app's prices (%s). Profit is after the auction house cut and the deposits "
    .. "you can expect to lose; Gold/hr and Make stop at what sells in %d h at %d%% of the sales. Click a craft "
    .. "for its reagents.", data.prices and data.prices > 0 and ago(data.prices) or "no prices",
    math.floor((data.tradeHours or 8) + 0.5), math.floor((data.share or 0.5) * 100 + 0.5)))
  ns.RefreshCrafts()
  local list = cr.list or {}
  local nProfit, best, bestGph, bestDay = 0, nil, nil, nil
  for _, r in ipairs(list) do
    if (r.pr or 0) > 0 then
      nProfit = nProfit + 1
      if not best or r.pr > best.pr then best = r end
    end
    if (r.gh or 0) > 0 and (not bestGph or r.gh > bestGph.gh) then bestGph = r end
    if (r.pd or 0) > 0 and (not bestDay or r.pd > bestDay.pd) then bestDay = r end
  end
  cr.tiles[1]:Set(tostring(nProfit), nProfit > 0 and C.good or C.text, "Profitable of " .. #list .. " shown")
  cr.tiles[2]:Set(best and smoney(best.pr) or "-", best and C.good or C.dim, best and best.n or "Best profit / craft")
  cr.tiles[3]:Set(bestGph and smoney(bestGph.gh) or "-", bestGph and C.good or C.dim,
    bestGph and bestGph.n or "Best gold / hour")
  cr.tiles[4]:Set(bestDay and smoney(bestDay.pd) or "-", bestDay and C.good or C.dim,
    bestDay and bestDay.n or "Best profit / day")
  cr.foot:SetText((data.umbral and "Sales data by Umbral Market (umbralmarket.com) · " or "")
    .. "Prices and sales: ForgeLedger app")
end

-- ---------------------------------------------------------------- queue page
-- TSM's crafting queue: what to craft, how many the bags can make now, and the profit. Crafting is
-- done from the helper beside the profession window (Craft next); every craft takes one off.
local qu = {}
local QCOLS = { { "Item", 190, "LEFT" }, { "Profession", 96, "LEFT" }, { "Queued", 50, "RIGHT" },
                { "Can make", 60, "RIGHT" }, { "Profit each", 70, "RIGHT" }, { "Profit", 70, "RIGHT" },
                { "Cost", 70, "RIGHT" } }
state.qoffset = 0

local function queueCells(row)
  row.cells = {}
  local x = 8
  for i, col in ipairs(QCOLS) do
    local fs = text(row, "GameFontHighlightSmall", C.text)
    fs:SetPoint("LEFT", x, 0); fs:SetWidth(col[2]); fs:SetJustifyH(col[3])
    row.cells[i] = fs
    x = x + col[2] + 6
  end
end

-- the left panel on the Queue page: the queue's reagents (or the chosen row's)
function ns.QueueLeft()
  local list, total = {}, 0
  local rows = ns.QueueRows()
  local sel = state.qsel and ns.Queue()[state.qsel] and state.qsel or nil
  local byId = {}
  for _, q in ipairs(rows) do
    if q.row and (not sel or q.id == sel) then
      for _, part in ipairs(ns.Parts(q.row)) do
        local e = byId[part.id]
        if not e then
          e = { id = part.id, qty = 0, unit = part.unit, src = part.src }
          byId[part.id] = e
          list[#list + 1] = e
        end
        e.qty = e.qty + part.n * q.n
        total = total + part.n * q.n * part.unit
      end
    end
  end
  table.sort(list, function(a, b) return a.qty * a.unit > b.qty * b.unit end)
  local title = sel and ns.ItemName(sel) or "Queue shopping list"
  left.action.label:SetText("Clear")
  left.action.tip = sel and "Takes this craft off the queue." or "Empties the crafting queue."
  left.onAction = function()
    if sel then ns.QueueSet(sel, nil); state.qsel = nil else ns.QueueClear() end
  end
  return list, title, #list > 0 and ("Everything for the queue · " .. ns.Money(total)) or "The queue is empty.",
    "Have = bags, the mail and the bank. Click a reagent to search the auction house."
end

local function buildQueue(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetAllPoints()
  qu.frame = p
  local title = text(p, "GameFontHighlightLarge", C.title, 17)
  title:SetPoint("TOPLEFT", 16, -14)
  title:SetText("Crafting queue")
  qu.note = text(p, "GameFontHighlightSmall", C.muted)
  qu.note:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
  qu.note:SetPoint("RIGHT", -16, 0)
  qu.note:SetWordWrap(true); qu.note:SetHeight(40); qu.note:SetJustifyV("TOP")
  qu.note:SetText("Add crafts on the Crafts page (Queue on the left panel). Open the profession window and press "
    .. "Craft next on the ForgeLedger helper beside it; each craft comes off the queue. At the bank, mailbox or a "
    .. "vendor the helper takes out, buys or sends what the queue still needs. Right-click a row for one less, "
    .. "shift-right-click to remove it.")

  qu.tiles = {}
  local tw = (CENTER_W - 32 - 3 * 8) / 4
  for i, cap in ipairs({ "Crafts queued", "Can make now", "Expected profit", "Reagents still to get" }) do
    local t = tile(p, cap)
    t:SetWidth(tw)
    t.caption:SetWidth(tw - 24)
    t:SetPoint("TOPLEFT", 16 + (i - 1) * (tw + 8), -80)
    qu.tiles[i] = t
  end

  local head = CreateFrame("Frame", nil, p)
  head:SetHeight(20)
  head:SetPoint("TOPLEFT", 8, -154); head:SetPoint("RIGHT", -8, 0)
  queueCells(head)
  for i, col in ipairs(QCOLS) do head.cells[i]:SetText(col[1]); paint(head.cells[i], C.muted) end
  local line = tex(head, C.border, "ARTWORK")
  line:SetPoint("BOTTOMLEFT"); line:SetPoint("BOTTOMRIGHT"); line:SetHeight(1)

  qu.rows = {}
  for i = 1, ROWS + 3 do
    local r = CreateFrame("Button", nil, p)
    r:SetHeight(ROW_H)
    r:SetPoint("TOPLEFT", 8, -176 - (i - 1) * ROW_H)
    r:SetPoint("RIGHT", -8, 0)
    r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    r.bg = tex(r, C.stripe); r.bg:SetAllPoints()
    queueCells(r)
    r:SetScript("OnClick", function(self, button)
      if not self.id then return end
      if button == "RightButton" then
        if IsShiftKeyDown() then ns.QueueSet(self.id, nil) else ns.QueueAdd(self.id, -1) end
      else
        state.qsel = state.qsel ~= self.id and self.id or nil
        state.shopOffset = 0
        ns.Refresh()
      end
    end)
    r:SetScript("OnEnter", function(self)
      if self.id then self.bg:SetColorTexture(hex(C.hover)); self.bg:Show(); itemTooltip(self, self.id) end
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide(); ns.RefreshQueue() end)
    qu.rows[i] = r
  end
  p:EnableMouseWheel(true)
  p:SetScript("OnMouseWheel", function(_, d)
    state.qoffset = math.max(0, state.qoffset - d * 3)
    ns.RefreshQueue()
  end)
  qu.foot = text(p, "GameFontHighlightSmall", C.dim)
  qu.foot:SetPoint("BOTTOMRIGHT", -14, 10)
  qu.foot:SetJustifyH("RIGHT")
  qu.foot:SetText("Crafting: the helper beside the profession window · Prices: ForgeLedger app")
  return p
end

function ns.RefreshQueue()
  if not qu.rows then return end
  local rows = ns.QueueRows()
  local total, can, profit = 0, 0, 0
  for _, q in ipairs(rows) do
    total = total + q.n
    can = can + math.min(q.n, q.canMake or 0)
    profit = profit + (q.row and q.row.pr or 0) * q.n
  end
  local short, kinds = 0, 0
  for id, e in pairs(ns.Needs(true)) do
    local miss = math.ceil(e.need - 1e-6) - owned(id)
    if miss > 0 then short = short + miss * (e.unit or 0); kinds = kinds + 1 end
  end
  qu.tiles[1]:Set(tostring(total), C.text, #rows .. " kinds of craft")
  qu.tiles[2]:Set(tostring(can), can > 0 and C.good or C.text, "with what's in your bags")
  qu.tiles[3]:Set(smoney(profit), profit > 0 and C.good or C.text, "after the AH cut and lost deposits")
  qu.tiles[4]:Set(ns.Money(short), kinds > 0 and C.goldSoft or C.good,
    kinds > 0 and (kinds .. " kinds missing") or "you have everything")
  state.qoffset = math.max(0, math.min(state.qoffset, #rows - #qu.rows))
  for i, r in ipairs(qu.rows) do
    local q = rows[i + state.qoffset]
    r.id = q and q.id
    if not q then
      r:Hide()
    else
      r:Show()
      local c, row = r.cells, q.row
      c[1]:SetText(row and row.n or ns.ItemName(q.id)); c[1]:SetTextColor(itemColor(q.id))
      c[2]:SetText(row and NAMES[row.L] or "-"); paint(c[2], C.muted)
      c[3]:SetText(tostring(q.n)); paint(c[3], C.text)
      c[4]:SetText(tostring(math.min(q.n, q.canMake or 0))); paint(c[4], (q.canMake or 0) >= q.n and C.good or C.goldSoft)
      c[5]:SetText(row and smoney(row.pr) or "-"); paint(c[5], row and (row.pr or 0) > 0 and C.good or C.bad)
      c[6]:SetText(row and smoney((row.pr or 0) * q.n) or "-"); paint(c[6], row and (row.pr or 0) > 0 and C.good or C.bad)
      c[7]:SetText(row and ns.Money((row.c or 0) * q.n) or "-"); paint(c[7], C.text)
      r.bg:SetColorTexture(hex(state.qsel == q.id and C.sel or C.stripe))
      r.bg:SetShown(state.qsel == q.id or i % 2 == 0)
    end
  end
end

-- ---------------------------------------------------------------- farm page
-- (owner's ask, 1.43.0) Kiwi Farm's statistics (Farm.lua): the session, today, 7 days or everything; what was
-- looted and what it's worth; zones; instances; and what the bags and the bank are worth now.
local fm = { period = "session", offset = 0 }
local FROWS = 13
local FCOLS = { { "Item", 300, "LEFT" }, { "Looted", 60, "RIGHT" }, { "Each", 90, "RIGHT" }, { "Worth", 100, "RIGHT" } }
local PERIODS = { { "session", "This session" }, { "today", "Today" }, { "week", "7 days" }, { "all", "All time" } }

local function worthNow()
  local c = ns.Me and ns.Me() or {}
  local bags = ns.WorthOf and ns.WorthOf(c.bags, c.bagsBound) or 0
  local bank = ns.WorthOf and ns.WorthOf(c.bank, c.bankBound) or 0
  local w = c.worth or {}
  return bags, bank, w.bankT
end

local function buildFarm(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetAllPoints()
  p:Hide()
  fm.frame = p
  local title = text(p, "GameFontHighlightLarge", C.title, 17)
  title:SetPoint("TOPLEFT", 16, -14)
  title:SetText("Farming")
  fm.note = text(p, "GameFontHighlightSmall", C.muted)
  fm.note:SetPoint("LEFT", title, "RIGHT", 12, -1); fm.note:SetPoint("RIGHT", -16, 0)

  fm.chips = {}
  local prev
  for _, e in ipairs(PERIODS) do
    local c = chip(p, e[2], C.gold, function() fm.period = e[1]; fm.offset = 0; ns.RefreshFarmPage() end)
    if prev then c:SetPoint("LEFT", prev, "RIGHT", 6, 0) else c:SetPoint("TOPLEFT", 16, -44) end
    c.key = e[1]
    fm.chips[#fm.chips + 1] = c
    prev = c
  end
  fm.meter = flatButton(p, "Meter", 64, 24, function()
    local f = ns.opts and ns.opts().farm
    if ns.ShowMeter then ns.ShowMeter(not (f and f.meter)) end
    ns.RefreshFarmPage()
  end)
  fm.meter:SetPoint("TOPRIGHT", -16, -44)
  fm.finish = flatButton(p, "End", 64, 24, function()
    StaticPopupDialogs.FORGELEDGER_FARM_FINISH = StaticPopupDialogs.FORGELEDGER_FARM_FINISH or {
      text = "End this farming session?\nIt's saved for the app's Grind spots tab.",
      button1 = YES, button2 = NO, timeout = 0, whileDead = true, hideOnEscape = true,
      OnAccept = function() ns.Farm.Finish() end,
    }
    StaticPopup_Show("FORGELEDGER_FARM_FINISH")
  end)
  fm.finish:SetPoint("RIGHT", fm.meter, "LEFT", -6, 0)
  fm.toggle = flatButton(p, "Start", 64, 24, function()
    if ns.Farm.State().on then ns.Farm.Pause() else ns.Farm.Start() end
  end, true)
  fm.toggle:SetPoint("RIGHT", fm.finish, "LEFT", -6, 0)

  local tw = math.floor((CENTER_W - 32 - 3 * 8) / 4)
  fm.tiles = {}
  for i, cap in ipairs({ "Earned", "Gold an hour", "Items in bags", "Items in bank" }) do
    local t = tile(p, cap)
    t:SetWidth(tw)
    t:SetPoint("TOPLEFT", 16 + (i - 1) * (tw + 8), -78)
    fm.tiles[i] = t
  end
  fm.sum1 = text(p, "GameFontHighlightSmall", C.text)
  fm.sum1:SetPoint("TOPLEFT", 16, -146); fm.sum1:SetPoint("RIGHT", -16, 0)
  fm.sum2 = text(p, "GameFontHighlightSmall", C.muted)
  fm.sum2:SetPoint("TOPLEFT", 16, -164); fm.sum2:SetPoint("RIGHT", -16, 0)

  local sec = section(p, "Looted", "")
  sec:SetPoint("TOPLEFT", 16, -186); sec:SetPoint("RIGHT", -16, 0)
  fm.sec = sec
  local head = CreateFrame("Frame", nil, p)
  head:SetHeight(20)
  head:SetPoint("TOPLEFT", 8, -210); head:SetPoint("RIGHT", -8, 0)
  local x = 8
  for _, col in ipairs(FCOLS) do
    local fs = text(head, "GameFontHighlightSmall", C.muted)
    fs:SetPoint("LEFT", x, 0); fs:SetWidth(col[2]); fs:SetJustifyH(col[3]); fs:SetText(col[1])
    x = x + col[2] + 6
  end
  local line = tex(head, C.border, "ARTWORK")
  line:SetPoint("BOTTOMLEFT"); line:SetPoint("BOTTOMRIGHT"); line:SetHeight(1)
  fm.rows = {}
  for i = 1, FROWS do
    local r = CreateFrame("Button", nil, p)
    r:SetHeight(ROW_H)
    r:SetPoint("TOPLEFT", 8, -232 - (i - 1) * ROW_H); r:SetPoint("RIGHT", -8, 0)
    r.bg = tex(r, C.stripe); r.bg:SetAllPoints()
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(16, 16); r.icon:SetPoint("LEFT", 8, 0); r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    r.cells = {}
    local cx = 8
    for k, col in ipairs(FCOLS) do
      local fs = text(r, "GameFontHighlightSmall", C.text)
      if k == 1 then fs:SetPoint("LEFT", cx + 22, 0); fs:SetWidth(col[2] - 22)
      else fs:SetPoint("LEFT", cx, 0); fs:SetWidth(col[2]) end
      fs:SetJustifyH(col[3])
      r.cells[k] = fs
      cx = cx + col[2] + 6
    end
    r:SetScript("OnClick", function(self)
      if self.id and IsModifiedClick("CHATLINK") then
        local _, link = C_Item.GetItemInfo(self.id)
        if link and ChatEdit_InsertLink then ChatEdit_InsertLink(link) end
      end
    end)
    r:SetScript("OnEnter", function(self) if self.id then itemTooltip(self, self.id) end end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    fm.rows[i] = r
  end
  p:EnableMouseWheel(true)
  p:SetScript("OnMouseWheel", function(_, d)
    fm.offset = math.max(0, fm.offset - d * 3)
    ns.RefreshFarmPage()
  end)
  fm.foot = text(p, "GameFontHighlightSmall", C.dim)
  fm.foot:SetPoint("BOTTOMLEFT", 14, 10); fm.foot:SetPoint("BOTTOMRIGHT", -14, 10)
  fm.foot:SetWordWrap(true); fm.foot:SetHeight(28); fm.foot:SetJustifyV("BOTTOM")
  return p
end

-- the left panel on this page: instances, zones, what the bags and the bank hold
local function buildFarmLeft(parent, slot)
  local d = panel(parent)
  d:SetAllPoints(slot)
  d:Hide()
  fm.left = d
  d.lines = {}
  for i = 1, 33 do
    local l = CreateFrame("Button", nil, d)
    l:SetHeight(16)
    l:SetPoint("TOPLEFT", 12, -12 - (i - 1) * 17); l:SetPoint("RIGHT", -12, 0)
    l.a = text(l, "GameFontHighlightSmall", C.muted); l.a:SetPoint("LEFT"); l.a:SetWidth(LEFT_W - 110)
    l.b = text(l, "GameFontHighlightSmall", C.text); l.b:SetPoint("RIGHT"); l.b:SetJustifyH("RIGHT")
    l.bar = tex(l, C.gold, "ARTWORK"); l.bar:SetPoint("LEFT"); l.bar:SetSize(3, 14)
    l:SetScript("OnEnter", function(self) if self.id then itemTooltip(self, self.id) end end)
    l:SetScript("OnLeave", function() GameTooltip:Hide() end)
    d.lines[i] = l
  end
  d.reset = flatButton(d, "Reset instances", LEFT_W - 24, 24, function() ns.Farm.ResetInstances() end, true)
  d.reset:SetPoint("BOTTOMLEFT", 12, 12)
end

local function renderFarmLeft()
  local d = fm.left
  local out = {}
  local function head(t) out[#out + 1] = { t, nil, true } end
  local function row(a, b, color, id) out[#out + 1] = { a, b, false, color, id } end
  local hour, day, wait, hmax, dmax = ns.Farm.Instances()
  head("Instances")
  row("This hour", hour .. " / " .. hmax, hour >= hmax and C.bad or C.text)
  row("Today (24 h)", day .. " / " .. dmax, day >= dmax and C.bad or C.text)
  if wait then row("Next one in", ns.Farm.hms(wait)) end
  head("Zones, all time")
  local zones = {}
  for name, r in pairs(ns.Farm.Zones()) do
    local e, ph = ns.Farm.Earned(r)
    zones[#zones + 1] = { name = name, e = e, ph = ph }
  end
  table.sort(zones, function(a, b) return a.e > b.e end)
  if #zones == 0 then row("Nothing farmed yet", "", C.dim) end
  for i = 1, math.min(7, #zones) do
    local z = zones[i]
    row(z.name, smoney(z.e) .. (z.ph and ("  |cff8b8b93" .. smoney(z.ph) .. "/h|r") or ""))
  end
  local c = ns.Me and ns.Me() or {}
  local items = {}
  for id, n in pairs(c.bags or {}) do
    local v = ns.WorthOf({ [id] = n }, c.bagsBound)
    if v > 0 then items[#items + 1] = { id = id, n = n, v = v } end
  end
  table.sort(items, function(a, b) return a.v > b.v end)
  head("Worth most in your bags")
  if #items == 0 then row("Nothing of value", "", C.dim) end
  for i = 1, math.min(10, #items) do
    local e = items[i]
    local name = C_Item.GetItemNameByID and C_Item.GetItemNameByID(e.id) or ns.ItemName(e.id)
    row((name or ("Item " .. e.id)) .. (e.n > 1 and ("  x" .. e.n) or ""), smoney(e.v), nil, e.id)
  end
  for i, l in ipairs(d.lines) do
    local e = out[i]
    l:SetShown(e ~= nil)
    if e then
      l.id = e[5]
      l.bar:SetShown(e[3])
      l.a:ClearAllPoints(); l.a:SetPoint("LEFT", e[3] and 10 or 0, 0)
      l.a:SetText(e[1]); paint(l.a, e[3] and C.title or (e[4] or C.muted))
      if e[5] then l.a:SetTextColor(itemColor(e[5])) end
      l.b:SetText(e[2] or ""); paint(l.b, e[4] or C.text)
    end
  end
end

function ns.RefreshFarmPage()
  if not (fm.frame and fm.frame:IsShown()) or not ns.Farm then return end
  local st = ns.Farm.State()
  fm.toggle.label:SetText(st.on and "Pause" or "Start")
  local f = ns.opts and ns.opts().farm
  fm.meter.label:SetText(f and f.meter and "Hide meter" or "Meter")
  fm.meter:SetWidth(f and f.meter and 84 or 64)
  for _, c in ipairs(fm.chips) do c:SetOn(c.key == fm.period) end
  fm.note:SetText(st.paused and "Paused" or (not st.on and "Press Start to count a session; End saves it for the app's Grind spots tab")
    or ("Counting in " .. (ns.Farm.Zone() ~= "" and ns.Farm.Zone() or "this zone")))
  local r = ns.Farm.Period(fm.period)
  local earned, ph = ns.Farm.Earned(r)
  fm.tiles[1]:Set(smoney(earned), C.gold, "Earned, " .. ns.Farm.hms(r.dur or 0):gsub(":%d%d$", "") .. " farming")
  fm.tiles[2]:Set(ph and smoney(ph) or "-", ph and C.gold or C.dim)
  local bags, bank, bankT = worthNow()
  fm.tiles[3]:Set(smoney(bags), C.text, "Items in bags, worth now")
  fm.tiles[4]:Set(bankT and smoney(bank) or "-", bankT and C.text or C.dim,
    bankT and ("Items in bank, as of " .. ago(bankT)) or "Bank: open it once")
  fm.sum1:SetText(string.format("Gold looted %s   ·   Items %s   ·   Quests %s   ·   Consumables used %s   ·   Items at the vendor %s",
    smoney(r.cash or 0), smoney(r.items or 0), smoney(r.quests or 0), smoney(-(r.spent or 0)), smoney(r.vendor or 0)))
  local xph = (r.dur or 0) >= 60 and (r.xp or 0) > 0 and math.floor(r.xp * 3600 / r.dur) or nil
  fm.sum2:SetText(string.format("%s mobs killed   ·   %s items looted%s", ns.num(r.mobs or 0), ns.num(r.n or 0),
    xph and ("   ·   " .. ns.num(xph) .. " XP an hour") or ""))
  local list = {}
  for id, e in pairs(r.loot or {}) do list[#list + 1] = { id = id, n = e[1], v = e[2] } end
  table.sort(list, function(a, b) if a.v ~= b.v then return a.v > b.v end return a.n > b.n end)
  fm.sec.sub:SetText(#list .. " kinds of item")
  -- what was used up, as costs under the loot (1.60.0)
  local costs = {}
  for id, e in pairs(r.used or {}) do costs[#costs + 1] = { id = id, n = e[1], v = -e[2], used = true } end
  table.sort(costs, function(a, b) return a.v < b.v end)
  for _, e in ipairs(costs) do list[#list + 1] = e end
  fm.offset = math.max(0, math.min(fm.offset, #list - FROWS))
  for i, row in ipairs(fm.rows) do
    local e = list[fm.offset + i]
    row.id = e and e.id
    row.bg:SetShown(i % 2 == 0)
    if e then
      row:Show()
      row.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(e.id) or 134400)
      local name = C_Item.GetItemNameByID and C_Item.GetItemNameByID(e.id) or ns.ItemName(e.id) or ("Item " .. e.id)
      row.cells[1]:SetText(name .. (e.used and "  |cff8b8b93used|r" or "")); row.cells[1]:SetTextColor(itemColor(e.id))
      row.cells[2]:SetText(ns.num(e.n))
      row.cells[3]:SetText(e.n > 0 and smoney(math.floor(e.v / e.n + 0.5)) or "-")
      row.cells[4]:SetText(smoney(e.v)); paint(row.cells[4], e.used and C.bad or C.gold)
    else
      row:Hide()
    end
  end
  fm.foot:SetText("Items are worth the higher of the vendor price and ForgeLedger's auction price (gray items: the vendor's), "
    .. "as Kiwi Farm valued them. Consumables used while counting are taken off at the same prices. Bags and bank use the same prices, soulbound items the vendor's. Shift-click a row to link it; /forgeledger farm for options.")
  renderFarmLeft()
end

-- ---------------------------------------------------------------- window
local nav = {}

local function navButton(parent, key, label, icon, y)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(NAV_W - 2, 64)
  b:SetPoint("TOP", 0, y)
  b.bg = tex(b, C.hover)
  b.bg:SetAllPoints()
  b.bar = tex(b, C.gold, "ARTWORK")
  b.bar:SetPoint("LEFT"); b.bar:SetSize(3, 64)
  b.icon = b:CreateTexture(nil, "ARTWORK")
  b.icon:SetTexture(icon)
  b.icon:SetSize(26, 26)
  b.icon:SetPoint("TOP", 0, -10)
  b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  b.label = text(b, "GameFontHighlightSmall", C.muted)
  b.label:SetPoint("TOP", b.icon, "BOTTOM", 0, -6)
  b.label:SetJustifyH("CENTER")
  b.label:SetText(label)
  b:SetScript("OnClick", function() state.page = key; ns.Refresh() end)
  nav[key] = b
  return b
end

local function build()
  F = CreateFrame("Frame", "ForgeLedgerFrame", UIParent, "BackdropTemplate")
  F:SetSize(W, H)
  F:SetPoint("CENTER")
  F:SetFrameStrata("HIGH")
  F:SetToplevel(true)
  F:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  F:SetBackdropColor(hex(C.bg)); F:SetBackdropBorderColor(hex(C.border))
  F:SetMovable(true); F:SetClampedToScreen(true); F:EnableMouse(true)
  F:Hide()
  tinsert(UISpecialFrames, "ForgeLedgerFrame")   -- Escape closes it

  local head = panel(F)
  head:SetPoint("TOPLEFT", PAD, -PAD); head:SetPoint("TOPRIGHT", -PAD, -PAD)
  head:SetHeight(48)
  head:EnableMouse(true)
  head:RegisterForDrag("LeftButton")
  head:SetScript("OnDragStart", function() F:StartMoving() end)
  head:SetScript("OnDragStop", function() F:StopMovingOrSizing() end)
  local icon = head:CreateTexture(nil, "ARTWORK")
  icon:SetTexture("Interface\\Icons\\Trade_BlackSmithing")
  icon:SetSize(30, 30); icon:SetPoint("LEFT", 12, 0)
  icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  local t = text(head, "GameFontHighlightLarge", C.title, 18)
  t:SetPoint("LEFT", icon, "RIGHT", 10, 0)
  t:SetText("Forever Crafting")
  local sub = text(head, "GameFontHighlightSmall", C.dim)
  sub:SetPoint("LEFT", t, "RIGHT", 10, -1)
  sub:SetText("ForgeLedger")
  F.prices = text(head, "GameFontHighlightSmall", C.text)
  local close = flatButton(head, "×", 30, 30, function() F:Hide() end)
  close.label:SetFont(close.label:GetFont(), 18)
  close:SetPoint("RIGHT", -9, 0)
  F.prices:SetPoint("RIGHT", close, "LEFT", -14, 0)

  local body = CreateFrame("Frame", nil, F)
  body:SetPoint("TOPLEFT", head, "BOTTOMLEFT", 0, -PAD)
  body:SetPoint("BOTTOMRIGHT", -PAD, PAD)

  local l = buildLeft(body)
  l:SetPoint("TOPLEFT"); l:SetPoint("BOTTOMLEFT"); l:SetWidth(LEFT_W)
  local navP = panel(body)
  navP:SetPoint("TOPRIGHT"); navP:SetPoint("BOTTOMRIGHT"); navP:SetWidth(NAV_W)
  navButton(navP, "crafts", "Crafts", "Interface\\Icons\\INV_Hammer_20", -8)
  navButton(navP, "leveling", "Leveling", "Interface\\Icons\\INV_Misc_Book_09", -76)
  navButton(navP, "queue", "Queue", "Interface\\Icons\\INV_Misc_Note_01", -144)
  navButton(navP, "market", "Market", "Interface\\Icons\\INV_Misc_Coin_17", -212)
  navButton(navP, "farm", "Farm", "Interface\\Icons\\INV_Misc_Bag_10", -280)
  navButton(navP, "arbitrage", "Arbitrage", "Interface\\Icons\\INV_Misc_Coin_04", -348)
  navButton(navP, "routes", "Ore routes", "Interface\\Icons\\INV_Pick_02", -416)
  navButton(navP, "scans", "Scans", "Interface\\Icons\\INV_Misc_Coin_02", -484)
  local center = panel(body)
  center:SetPoint("TOPLEFT", l, "TOPRIGHT", PAD, 0)
  center:SetPoint("BOTTOMRIGHT", navP, "BOTTOMLEFT", -PAD, 0)
  buildCrafts(center)
  buildLeveling(center)
  buildScans(center)
  buildQueue(center)
  buildMarket(center)
  buildMarketDetail(body, l)
  buildFarm(center)
  buildFarmLeft(body, l)
  buildArb(center)
  buildArbDetail(body, l)
  if ns.BuildRoutesPage then ns.BuildRoutesPage(body, l, center) end      -- Minimap.lua, over the left panel and the page
  F:SetScript("OnShow", function() ns.Refresh() end)
end

-- the gold you carry, what the items in the bags and the bank are worth (owner's ask, 1.43.0; "Bags" alone read as
-- gold, 1.90.0), then how fresh the app's prices are
local function headerLine()
  local d = ForgeLedgerData
  local bags, bank, bankT = worthNow()
  F.prices:SetText("|cff8b8b93Gold|r " .. smoney(GetMoney()) .. "   |cff8b8b93Items in bags|r " .. smoney(bags) .. "   |cff8b8b93Items in bank|r " .. (bankT and smoney(bank) or "-") .. "      " ..
    (d and d.prices and d.prices > 0 and ("Prices " .. ago(d.prices)) or "No prices from the app yet"))
end

function ns.Refresh()
  if not (F and F:IsShown()) then return end
  headerLine()
  for key, b in pairs(nav) do
    local on = key == state.page
    b.bg:SetShown(on); b.bar:SetShown(on)
    paint(b.label, on and C.gold or C.muted)
    b.icon:SetDesaturated(not on)
  end
  cr.frame:SetShown(state.page == "crafts")
  lv.frame:SetShown(state.page == "leveling")
  sc.frame:SetShown(state.page == "scans")
  qu.frame:SetShown(state.page == "queue")
  mk.frame:SetShown(state.page == "market")
  mk.detail:SetShown(state.page == "market")
  fm.frame:SetShown(state.page == "farm")
  fm.left:SetShown(state.page == "farm")
  ab.frame:SetShown(state.page == "arbitrage")
  ab.detail:SetShown(state.page == "arbitrage")
  left.frame:SetShown(state.page ~= "scans" and state.page ~= "market" and state.page ~= "farm" and state.page ~= "arbitrage"
    and state.page ~= "routes")
  if ns.ShowRoutesPage then ns.ShowRoutesPage(state.page == "routes") end
  if state.page == "crafts" then
    ns.RefreshCraftsPage(); ns.RefreshLeft()
  elseif state.page == "leveling" then
    ns.RefreshLeveling()
  elseif state.page == "queue" then
    ns.RefreshQueue(); ns.RefreshLeft()
  elseif state.page == "market" then
    mk.all = nil
    ns.RefreshMarket()
  elseif state.page == "farm" then
    ns.RefreshFarmPage()
  elseif state.page == "arbitrage" then
    ab.all = nil
    ns.RefreshArb()
  elseif state.page ~= "routes" then
    ns.RefreshScans()
  end
end

local moneyEv = CreateFrame("Frame")
moneyEv:RegisterEvent("PLAYER_MONEY")
moneyEv:SetScript("OnEvent", function() if F and F:IsShown() then headerLine() end end)

-- the Arbitrage page's "buy here / post here" line and search button follow the auction house opening and closing
local abEv = CreateFrame("Frame")
abEv:RegisterEvent("AUCTION_HOUSE_SHOW")
abEv:RegisterEvent("AUCTION_HOUSE_CLOSED")
abEv:SetScript("OnEvent", function()
  if F and F:IsShown() and state.page == "arbitrage" then C_Timer.After(0.2, ns.RefreshArb) end
end)

ns.OnScan = function() if state.page == "scans" or state.page == "market" then ns.Refresh() end end

function ns.Toggle(page)
  if not F then build() end
  -- a second press closes it: any page for the plain toggle, that page for a page's own key
  if F:IsShown() and (not page or state.page == page) then F:Hide(); return end
  if page then state.page = page end
  F:Show(); ns.Refresh()
end

-- the reading progress, while the Scans page is open
local ticker = CreateFrame("Frame")
local acc = 0
ticker:SetScript("OnUpdate", function(_, e)
  acc = acc + e
  if acc < 0.5 then return end
  acc = 0
  if F and F:IsShown() and state.page == "scans" then ns.RefreshScans() end
  if F and F:IsShown() and state.page == "farm" then ns.RefreshFarmPage() end
end)

local ev = CreateFrame("Frame")
ev:RegisterEvent("SKILL_LINES_CHANGED")
-- Legacy tree changes (Working Overtime bought or reset); pcall in case an event is missing here
for _, e in ipairs({ "TRAIT_CONFIG_UPDATED", "TRAIT_TREE_CHANGED", "TRAIT_NODE_CHANGED" }) do
  pcall(ev.RegisterEvent, ev, e)
end
ev:RegisterEvent("BAG_UPDATE_DELAYED")   -- bags changed: redo the shopping list's check marks
ev:SetScript("OnEvent", function(_, event)
  if not (F and F:IsShown() and state.page ~= "scans" and state.page ~= "market" and state.page ~= "arbitrage"
    and state.page ~= "routes") then return end
  if state.page == "farm" then ns.Refresh(); return end
  if event == "BAG_UPDATE_DELAYED" then
    if state.page == "queue" then ns.RefreshQueue() end
    ns.RefreshLeft()
  else
    ns.Refresh()
  end
end)

-- ---------------------------------------------------------------- the Skill up panel in the profession window
-- (owner's ask, 1.64.0) In place of EllesmereUI's: a frame on Blizzard's own recipe page, redrawn after the page's Init
-- (hooksecurefunc: it runs whenever a recipe is shown), as EllesmereUI does it. Theirs keeps the skill and the recipe's
-- colour from when the list was built (100% shown on a yellow recipe) and leaves Working Overtime out; here both are read
-- afresh. Their panel is made invisible while this one shows, and the percentages on their recipe rows are rewritten.
-- Levels and cost per craft: Data.lua's ForgeLedgerLevels ("spell:yellow:gray:copper;..."). /forgeledger skillup = off.
do
  local PAD_X, BOTTOM, FULL, COMPACT = 28, 52, 106, 46      -- from the page's sides and bottom ("Track Recipe" sits there)
  local SEG = { C.orange, "#ffd100", C.green, C.gray }
  local form, box, current, listBox
  local levels
  local rowText = setmetatable({}, { __mode = "k" })        -- [recipe row] = EllesmereUI's percentage on it
  local writing = false

  local function levelsOf(spell)
    if not levels then
      levels = {}
      for id, y, x, each in (ForgeLedgerLevels or ""):gmatch("(%d+):(%d+):(%d+):(%d*)") do
        levels[tonumber(id)] = { y = tonumber(y), x = tonumber(x), each = tonumber(each) }
      end
    end
    return levels[spell]
  end

  local function own()                                      -- the character's own window, not a link or the guild's
    for _, f in ipairs({ "IsTradeSkillLinked", "IsTradeSkillGuild", "IsNPCCrafting" }) do
      local fn = C_TradeSkillUI[f]
      if fn then
        local ok, yes = pcall(fn)
        if ok and yes then return false end
      end
    end
    return true
  end

  -- a recipe of the open profession: { skill, max, y, g, x, p = chance, base = without the talent, ot, each, info }
  local function chanceOf(spell)
    local lv = spell and levelsOf(spell)
    local line = lv and ns.OpenLine()
    local mine = line and ns.MyProfessions()[line]
    if not mine or not own() then return nil end
    local info = C_TradeSkillUI.GetRecipeInfo(spell)
    local r = { skill = mine.skill, max = mine.max, y = lv.y, x = lv.x, each = lv.each, info = info }
    r.g = math.floor((r.y + r.x) / 2)
    -- a racial bonus counts towards some recipes' colours: used only where the game's colour needs it
    local d = info and info.relativeDifficulty
    local function fits(s)
      if d == 0 then return s < r.y elseif d == 3 then return s >= r.x end
      return s >= r.y and s < r.x
    end
    local at = r.skill
    if d and (mine.bonus or 0) ~= 0 and not fits(at) and fits(at + mine.bonus) then at = at + mine.bonus end
    r.at, r.agrees = at, d == nil or fits(at)
    r.ot = ns.ReadOvertime() or 0
    r.base, r.p = ns.Chance(at, r, 0), ns.Chance(at, r, r.ot)
    if r.max > 0 and r.skill >= r.max then r.capped, r.base, r.p = true, 0, 0 end
    return r
  end

  local function colorOf(r)
    if r.p <= 0 then return SEG[4] end
    return r.at < r.y and SEG[1] or r.at < r.g and SEG[2] or SEG[3]
  end

  local function percent(p)                                 -- never 100% for a craft that can miss
    local n = math.floor(p * 100 + 0.5)
    return (p < 1 and math.min(n, 99) or n) .. "%"
  end

  -- EllesmereUI's panel and its one-line version on the page, known by their parts
  local function theirs(k)
    local s = type(k) == "table" and k ~= box and k.skill
    if type(s) ~= "table" then return false end
    return (s.segs and s.marks and s.you and true) or (s.GetText and s.GetParent and s:GetParent() == k and not k.Init) or false
  end

  local function hideTheirs(hide)
    for _, k in ipairs({ form:GetChildren() }) do
      if not k:IsForbidden() and theirs(k) then k:SetAlpha(hide and 0 or 1) end
    end
  end

  -- the room above the panel's place: down to the lowest reagent or text over it (other addons' lines too)
  local function room()
    local es, base = form:GetEffectiveScale(), form:GetBottom()
    if not (base and es and es > 0) then return 0 end
    local edge, low = base + BOTTOM, nil
    local function take(region)
      local b, t = region:GetBottom(), region:GetTop()
      if not (b and t) then return end
      local s = region:GetEffectiveScale() / es
      if t * s > edge and (not low or b * s < low) then low = b * s end
    end
    local function look(f, depth)
      if f == box or f:IsForbidden() or not f:IsVisible() or theirs(f) then return end
      for _, r in ipairs({ f:GetRegions() }) do
        if r.GetText and r:IsVisible() and (r:GetText() or "") ~= "" then take(r) end
      end
      if depth < 3 then
        for _, k in ipairs({ f:GetChildren() }) do look(k, depth + 1) end
      end
    end
    look(form, 0)
    if form.reagentSlotPool and form.reagentSlotPool.EnumerateActive then
      for slot in form.reagentSlotPool:EnumerateActive() do if slot:IsVisible() then take(slot) end end
    end
    return low and (low - 10 - edge) or FULL
  end

  local function build()
    box = panel(form)
    box:SetBackdropColor(0, 0, 0, 0.25)
    box:SetPoint("BOTTOMLEFT", PAD_X, BOTTOM); box:SetPoint("BOTTOMRIGHT", -PAD_X, BOTTOM)
    box.head = text(box, "GameFontHighlightSmall", C.muted, 10)
    box.head:SetPoint("TOPLEFT", 12, -10); box.head:SetText("SKILL UP")
    box.from = text(box, "GameFontHighlightSmall", C.dim, 10)
    box.from:SetPoint("TOPRIGHT", -12, -10); box.from:SetText("ForgeLedger")
    box.you = text(box, "GameFontHighlight", C.text, 12)
    box.chance = text(box, "GameFontHighlight", C.text, 12)
    box.bar = CreateFrame("Frame", nil, box); box.bar:SetHeight(8)
    box.segs, box.marks = {}, {}
    for i = 1, 4 do
      box.segs[i] = tex(box.bar, SEG[i], "ARTWORK"); box.segs[i]:SetAlpha(0.85); box.segs[i]:SetHeight(8)
      if i > 1 then box.marks[i] = text(box, "GameFontHighlightSmall", C.muted, 10) end
    end
    box.here = tex(box.bar, "#ffffff", "OVERLAY"); box.here:SetSize(2, 14)
    box.foot = text(box, "GameFontHighlightSmall", C.muted, 10)
    box.foot:SetPoint("BOTTOMLEFT", 12, 9); box.foot:SetPoint("BOTTOMRIGHT", -12, 9)
    box:EnableMouse(true)
    box:SetScript("OnEnter", function(self)
      local r = self.r
      if not r then return end
      GameTooltip:SetOwner(self, "ANCHOR_TOP")
      GameTooltip:AddLine("Skill-up chance", 1, 0.82, 0)
      local function two(a, b) GameTooltip:AddDoubleLine(a, b, 0.8, 0.8, 0.8, 1, 1, 1) end
      two("From the levels at skill " .. r.at, percent(r.base))
      if r.ot > 0 then
        two("Working Overtime " .. r.ot .. "/5", ForgeLedgerData and ForgeLedgerData.otWorks
          and string.format("counted, x%.2f", 1 + 0.04 * r.ot) or "not counted")
      end
      if r.p > 0 then two("Crafts for the next point, on average", string.format("%.2f", 1 / r.p)) end
      if (r.each or 0) > 0 then two("Reagents per craft", ns.Money(r.each)) end
      if not r.agrees and not r.capped then
        GameTooltip:AddLine("The game's colour for this recipe doesn't match its levels at your skill. The chance shown "
          .. "goes by the levels.", 1, 0.5, 0.25, true)
      end
      GameTooltip:AddLine("Levels: Zephras. /forgeledger skillup turns this off.", 0.5, 0.5, 0.5, true)
      GameTooltip:Show()
    end)
    box:SetScript("OnLeave", function() GameTooltip:Hide() end)
  end

  local function draw(r, compact)
    box.r = r
    box:SetHeight(compact and COMPACT or FULL)
    box.head:SetShown(not compact); box.from:SetShown(not compact); box.foot:SetShown(not compact)
    local y = compact and -8 or -27
    box.you:ClearAllPoints(); box.you:SetPoint("TOPLEFT", 12, y)
    box.chance:ClearAllPoints(); box.chance:SetPoint("TOPRIGHT", -12, y)
    box.you:SetText("You: " .. r.skill .. (r.at ~= r.skill and (" (" .. r.at .. " with your bonus)") or ""))
    box.chance:SetText(r.capped and "at the skill cap" or (percent(r.p) .. " chance"))
    paint(box.chance, colorOf(r))
    -- the bar: as much orange as yellow and green together, a little gray at the end
    local w = form:GetWidth() - 2 * PAD_X - 24
    box.bar:ClearAllPoints(); box.bar:SetPoint("TOPLEFT", 12, y - 21); box.bar:SetWidth(w)
    local lo = math.max(1, r.y - (r.x - r.y))
    local hi = r.x + math.max(5, math.floor((r.x - lo) * 0.1))
    local function at(v) return (math.max(lo, math.min(hi, v)) - lo) / (hi - lo) * w end
    local edges = { lo, r.y, r.g, r.x, hi }
    for i = 1, 4 do
      box.segs[i]:ClearAllPoints()
      box.segs[i]:SetPoint("LEFT", at(edges[i]), 0)
      box.segs[i]:SetWidth(math.max(1, at(edges[i + 1]) - at(edges[i])))
      if i > 1 then
        box.marks[i]:SetShown(not compact)
        box.marks[i]:SetText(edges[i])
        box.marks[i]:ClearAllPoints(); box.marks[i]:SetPoint("TOP", box.bar, "BOTTOMLEFT", at(edges[i]), -4)
      end
    end
    box.here:ClearAllPoints(); box.here:SetPoint("CENTER", box.bar, "LEFT", at(r.at), 0)
    local foot
    if r.capped then foot = "Train the next rank to gain points again"
    elseif r.p <= 0 then foot = "Gray: no more points from this recipe"
    else
      foot = string.format("%.2f crafts a point", 1 / r.p)
      if (r.each or 0) > 0 then foot = foot .. " · about " .. ns.Money(r.each / r.p) end
      if r.p > r.base then foot = percent(r.base) .. " + Working Overtime " .. r.ot .. "/5 · " .. foot end
    end
    box.foot:SetText(foot)
    box:Show()
  end

  -- EllesmereUI's percentages on the recipe rows, with the same numbers as the panel
  local function fixRow(btn, fs)
    local node = btn.GetElementData and btn:GetElementData()
    local data = node and node.GetData and node:GetData()
    local info = data and data.recipeInfo
    if not info or ns.opts().skillup == false then return end
    if Professions and Professions.GetHighestLearnedRecipe then info = Professions.GetHighestLearnedRecipe(info) or info end
    local r = chanceOf(info.recipeID)
    if not r then return end
    writing = true
    fs:SetText(percent(r.p))
    writing = false
    paint(fs, colorOf(r))
  end

  local function fixRows()
    if not (listBox and listBox:IsVisible() and listBox.ForEachFrame) then return end
    listBox:ForEachFrame(function(btn)
      if btn:IsForbidden() or not btn.Label then return end
      if not rowText[btn] then
        for _, fs in ipairs({ btn:GetRegions() }) do
          if fs.GetText and fs ~= btn.Label and fs ~= btn.Count and (fs:GetText() or ""):match("^%d+%%$") then
            rowText[btn] = fs
            hooksecurefunc(fs, "SetText", function(self, t)
              if not writing and type(t) == "string" and t:match("^%d+%%$") then pcall(fixRow, btn, self) end
            end)
          end
        end
      end
      local fs = rowText[btn]
      if fs and (fs:GetText() or "") ~= "" then fixRow(btn, fs) end
    end)
  end

  local function refresh()
    if not form then return end
    local ok, err = pcall(function()
      local r = form:IsVisible() and current and ns.opts().skillup ~= false and chanceOf(current) or nil
      if r then
        if not box then build() end
        local free = room()
        if free >= COMPACT then draw(r, free < FULL) else box:Hide() end
      elseif box then box:Hide() end
      hideTheirs(r ~= nil)            -- a recipe we have no levels for keeps theirs
      fixRows()
    end)
    if not ok then
      if box then box:Hide() end
      pcall(hideTheirs, false)
      if ns.debug then ns.say("skill up: " .. tostring(err)) end
    end
  end

  -- once a frame at most, and again a moment later: other addons add their lines after the recipe shows
  local queued = false
  local function soon()
    if queued then return end
    queued = true
    C_Timer.After(0, function() refresh() end)
    C_Timer.After(0.15, function() queued = false; refresh() end)
  end
  ns.RefreshSkillUp = soon

  local events = CreateFrame("Frame")
  local function install()
    local page = ProfessionsFrame and ProfessionsFrame.CraftingPage
    if form or not (page and page.SchematicForm and page.SchematicForm.Init) then return end
    form = page.SchematicForm
    listBox = page.RecipeList and page.RecipeList.ScrollBox
    hooksecurefunc(form, "Init", function(_, info)
      current = type(info) == "table" and info.recipeID or nil
      soon()
    end)
    form:HookScript("OnShow", soon)
    form:HookScript("OnSizeChanged", soon)
    if listBox and ScrollUtil and ScrollUtil.AddInitializedFrameCallback then
      ScrollUtil.AddInitializedFrameCallback(listBox, soon, nil, false)
    end
    for _, e in ipairs({ "SKILL_LINES_CHANGED", "TRADE_SKILL_LIST_UPDATE", "TRAIT_CONFIG_UPDATED" }) do
      pcall(events.RegisterEvent, events, e)
    end
  end
  events:RegisterEvent("ADDON_LOADED")
  events:SetScript("OnEvent", function(self, event, name)
    if event ~= "ADDON_LOADED" then
      if form:IsVisible() then soon() end
    elseif name == "Blizzard_Professions" or name == "ForgeLedger" then
      pcall(install)
      if form then self:UnregisterEvent("ADDON_LOADED") end
    end
  end)
end
