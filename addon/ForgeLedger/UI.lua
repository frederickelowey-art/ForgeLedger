-- The ForgeLedger window: dark panels with gold accents like the desktop app. A shopping list on the left, the
-- page in the middle, icon navigation on the right. Pages: Leveling (the cheapest route from the character's
-- own skill at today's prices) and Scans (the whole-auction-house reads for the app).

local _, ns = ...

-- ---------------------------------------------------------------- palette (the app's fl/ui.py)
local function hex(h) return tonumber(h:sub(2, 3), 16) / 255, tonumber(h:sub(4, 5), 16) / 255, tonumber(h:sub(6, 7), 16) / 255 end
local C = {
  bg = "#0e0e10", panel = "#16161a", panel2 = "#1d1d22", stripe = "#1a1a1e", hover = "#24242a",
  border = "#2b2b31", sel = "#3a3018", text = "#e6e6e6", muted = "#8b8b93", dim = "#5c5c63",
  gold = "#f5c400", goldSoft = "#e8b64c", title = "#f3e2b3", good = "#4cd964", bad = "#ff5a5a",
  orange = "#ff8040", yellow = "#ffff00", green = "#40c040", gray = "#808080",
}
local CHIP = {
  [171] = "#9b59f0", [164] = "#f08c00", [333] = "#c77dff", [202] = "#a0a0a0", [165] = "#b07040",
  [197] = "#ff7eb6", [186] = "#22b8cf", [185] = "#e0c040", [129] = "#e05050",
}
local ORDER = { 171, 164, 333, 202, 165, 197, 186, 185, 129 }

local W, H = 1080, 680
local LEFT_W, NAV_W, PAD = 250, 86, 8
local ROW_H, ROWS, SHOP_ROWS = 22, 14, 20
local CENTER_W = W - LEFT_W - NAV_W - 4 * PAD

local F                       -- the window
local state = { page = "leveling", line = nil, from = nil, target = 300, offset = 0, shopOffset = 0, sel = nil }
local route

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

-- ---------------------------------------------------------------- left panel: shopping list
local left = {}

-- how many of an item are in the character's bags
local function inBags(id)
  if C_Item and C_Item.GetItemCount then return C_Item.GetItemCount(id) or 0 end
  if GetItemCount then return GetItemCount(id) or 0 end
  return 0
end

-- in the bags plus bought on the auction house and still in the mail
local function owned(id)
  return inBags(id) + (ns.InMail and ns.InMail(id) or 0)
end

-- search the auction house for an item, as typing its name in the Buy tab's search bar would
local function searchAH(id)
  local name = (C_Item and C_Item.GetItemInfo and C_Item.GetItemInfo(id)) or ns.ItemName(id)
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
        GameTooltip:AddLine(string.format("Have %d of %d", (self.bags or 0) + (self.mail or 0), self.need or 0), 1, 0.82, 0)
        GameTooltip:AddLine(string.format("In your bags: %d", self.bags or 0), 0.8, 0.8, 0.8)
        if (self.mail or 0) > 0 then
          GameTooltip:AddLine(string.format("Bought, in the mail: %d", self.mail), 0.8, 0.8, 0.8)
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

function ns.RefreshLeft()
  if not left.frame then return end
  local list, title, sub = {}, "Shopping list", ""
  if route then
    local st = state.sel and route.steps[state.sel]
    if st then
      title = st.rec.n
      sub = string.format("%d-%d · ×%d crafts · %s  (click again for all)", st.from, st.to, st.n, ns.Money(st.cost))
      for _, part in ipairs(ns.Parts(st.rec)) do
        list[#list + 1] = { id = part.id, qty = part.n * st.n, unit = part.unit, src = part.src }
      end
    else
      list = route.shopping
      sub = "Everything for the route · " .. ns.Money(route.reagents)
    end
  end
  left.title:SetText(title)
  left.sub:SetText(sub)
  local done = 0
  for _, s in ipairs(list) do
    if owned(s.id) >= math.ceil(s.qty - 1e-6) then done = done + 1 end
  end
  left.section.sub:SetText(#list > 0 and (#list .. " kinds · " .. done .. " done") or "")
  state.shopOffset = math.max(0, math.min(state.shopOffset, #list - SHOP_ROWS))
  for i, r in ipairs(left.rows) do
    local s = list[i + state.shopOffset]
    if s then
      r.id = s.id
      local need = math.ceil(s.qty - 1e-6)   -- expected crafts can be fractional; buy whole items
      r.bags, r.mail = inBags(s.id), (ns.InMail and ns.InMail(s.id) or 0)
      local have = r.bags + r.mail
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
      r.src:SetText(s.src == "vendor" and "Vend" or s.src == "craft" and "Make" or "AH")
      r.cost:SetText(ns.Money(s.qty * s.unit))
      r.bg:SetShown((i + state.shopOffset) % 2 == 0)
      r:Show()
    else
      r:Hide()
    end
  end
  local foot = ""
  if route and route.left > 0 then
    foot = "Left out: " .. route.left .. " recipes (plan not on the AH or a vendor, a cooldown, or no price)."
  end
  left.foot:SetText(foot)
end

-- ---------------------------------------------------------------- leveling page
local lv = {}
local COLS = { { "Skill", 66, "LEFT" }, { "Recipe", 176, "LEFT" }, { "Crafts", 46, "RIGHT" }, { "Or.", 34, "RIGHT" },
               { "Ye.", 34, "RIGHT" }, { "Gr.", 34, "RIGHT" }, { "Gy.", 34, "RIGHT" }, { "Learn from", 146, "LEFT" },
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
        c[3]:SetText("×" .. st.n); paint(c[3], C.text)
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
  local from = state.from or (mine[state.line] and mine[state.line].skill) or 1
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
  route, why = ns.Route(state.line, from, state.target, ot)
  lv.ot:SetText(ot .. "/5")
  -- the chance is multiplied: x1.20 at 5/5
  lv.otWhere:SetText(otSource == "Legacy tree" and string.format("×%.2f", 1 + ot * 0.04)
    or string.format("×%.2f (app)", 1 + ot * 0.04))
  if not route then
    lv.note:SetText(why or "")
    for _, t in ipairs(lv.tiles) do t:Set("-", C.muted) end
  else
    lv.note:SetText(string.format("From %d to %d at the app's prices (%s). Orange always gives a point; from yellow "
      .. "to gray the chance falls, so Crafts counts the expected misses. Click a step for its reagents.",
      from, state.target, data.prices and data.prices > 0 and ("prices " .. ago(data.prices)) or "no prices"))
    local name = data.profs[state.line].name
    local reached = route.steps[#route.steps] and route.steps[#route.steps].to or from
    lv.tiles[1]:Set(ns.Money(route.total), C.goldSoft, name .. " " .. from .. "-" .. reached)
    lv.tiles[2]:Set(ns.Money(route.reagents), C.text, #route.shopping .. " kinds of reagent")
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
  navButton(navP, "leveling", "Leveling", "Interface\\Icons\\INV_Misc_Book_09", -8)
  navButton(navP, "scans", "Scans", "Interface\\Icons\\INV_Misc_Coin_02", -76)
  local center = panel(body)
  center:SetPoint("TOPLEFT", l, "TOPRIGHT", PAD, 0)
  center:SetPoint("BOTTOMRIGHT", navP, "BOTTOMLEFT", -PAD, 0)
  buildLeveling(center)
  buildScans(center)
  F:SetScript("OnShow", function() ns.Refresh() end)
end

function ns.Refresh()
  if not (F and F:IsShown()) then return end
  local d = ForgeLedgerData
  F.prices:SetText(d and d.prices and d.prices > 0 and ("Prices " .. ago(d.prices)) or "No prices from the app yet")
  for key, b in pairs(nav) do
    local on = key == state.page
    b.bg:SetShown(on); b.bar:SetShown(on)
    paint(b.label, on and C.gold or C.muted)
    b.icon:SetDesaturated(not on)
  end
  lv.frame:SetShown(state.page == "leveling")
  sc.frame:SetShown(state.page == "scans")
  left.frame:SetShown(state.page == "leveling")
  if state.page == "leveling" then ns.RefreshLeveling() else ns.RefreshScans() end
end

ns.OnScan = function() if state.page == "scans" then ns.Refresh() end end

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
end)

local ev = CreateFrame("Frame")
ev:RegisterEvent("SKILL_LINES_CHANGED")
-- Legacy tree changes (Working Overtime bought or reset); pcall in case an event is missing here
for _, e in ipairs({ "TRAIT_CONFIG_UPDATED", "TRAIT_TREE_CHANGED", "TRAIT_NODE_CHANGED" }) do
  pcall(ev.RegisterEvent, ev, e)
end
ev:RegisterEvent("BAG_UPDATE_DELAYED")   -- bags changed: redo the shopping list's check marks
ev:SetScript("OnEvent", function(_, event)
  if not (F and F:IsShown() and state.page == "leveling") then return end
  if event == "BAG_UPDATE_DELAYED" then ns.RefreshLeft() else ns.Refresh() end
end)
