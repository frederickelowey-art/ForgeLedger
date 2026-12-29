-- The mail window: TSM's mailing screen in the app's style, over the mailbox while it's open.
--   Inbox:    every mail with its items, sender, days left and gold; search; open one (click), all shown,
--             or all sold / bought / cancelled / expired / other. The game shows at most 50 mails and
--             fetches more every 15 s (TSM's Forever timing); "Reload UI" shows the countdown.
--   Send:     recipient (typed, or Recents / Alts / Friends / Guild), optional subject and text, items
--             dropped in (or right-clicked in the bags), postage, gold or cash on delivery.
--   Reagents: what the helper's "send reagents to alts" would mail, per alt (in place of TSM's groups).
--   Other:    mail disenchantables to a character; send gold above a reserve to a banker.
-- "WoW UI" switches back to the game's mailbox (remembered per character); its "ForgeLedger" button
-- switches again. The jobs themselves (opening, sending) are the helper's (Helpers.lua).

local _, ns = ...

local W, H, PAD = 760, 560, 10
local ROW_H, INBOX_ROWS = 22, 15
local SEND_ROW_H = 20
local CHECK_EVERY = 15            -- seconds between inbox checks (TSM on Forever)

local U, C, hex, text, tex, panel, flatButton, paint
local M                            -- the window
local page = "inbox"
local inbox = { offset = 0, search = "" }
local send = { extra = false }
local other = {}
local reag = { offset = 0 }
local lastCheck = 0
local switch                       -- "ForgeLedger" button on the game's mailbox

local function acct()
  local a = ns.acct()
  a.recent = a.recent or {}
  a.mailing = a.mailing or {}
  return a
end

-- ------------------------------------------------------------------ mail types (TSM's rules)
local function plain(fmt) return fmt and (fmt:gsub("%%s", "")) or nil end
local CANCELLED = plain(AUCTION_REMOVED_MAIL_SUBJECT)
local EXPIRED = plain(AUCTION_EXPIRED_MAIL_SUBJECT)
local function has(s, t) return t and t ~= "" and s:find(t, 1, true) ~= nil end

-- "sold", "bought", "cancelled", "expired" or "other"; nil for letters with nothing to take,
-- cash on delivery and GM mail
local function mailType(i)
  local kind = GetInboxInvoiceInfo(i)
  if kind == "seller" then return "sold" end
  if kind == "buyer" then return "bought" end
  local _, _, _, subject, money, cod, _, items, _, _, _, _, isGM = GetInboxHeaderInfo(i)
  if isGM or (cod or 0) > 0 or ((money or 0) == 0 and (items or 0) == 0) then return nil end
  subject = subject or ""
  if has(subject, CANCELLED) then return "cancelled" end
  if has(subject, EXPIRED) then return "expired" end
  return "other"
end
ns.MailType = mailType

-- one mail: { i, sender, subject, money, cod, days, items = { {name, id, count, quality, icon} },
-- count, type, find (lower-case text to search) }
local function mailInfo(i)
  local _, _, sender, subject, money, cod, days, nItems = GetInboxHeaderInfo(i)
  local m = { i = i, sender = sender or "", subject = subject or "", money = money or 0, cod = cod or 0,
              days = days or 0, items = {}, count = 0, type = mailType(i) }
  if (nItems or 0) > 0 then
    for a = 1, ATTACHMENTS_MAX_RECEIVE or 16 do
      local name, id, icon, count, quality = GetInboxItem(i, a)
      if name or id then
        m.items[#m.items + 1] = { name = name or ("item " .. tostring(id)), id = id, count = count or 1,
                                  quality = quality, icon = icon }
        m.count = m.count + (count or 1)
      end
    end
  end
  local names = {}
  for _, it in ipairs(m.items) do names[#names + 1] = it.name end
  m.find = (m.sender .. " " .. m.subject .. " " .. table.concat(names, " ")):lower()
  return m
end

local function inboxList()
  local shown, total = 0, 0
  if GetInboxNumItems then shown, total = GetInboxNumItems() end
  local out = {}
  local q = inbox.search:lower()
  for i = 1, shown or 0 do
    local m = mailInfo(i)
    if q == "" or m.find:find(q, 1, true) then out[#out + 1] = m end
  end
  return out, shown or 0, total or shown or 0
end

-- ------------------------------------------------------------------ small widgets
local function editBox(parent, w, h, hint)
  local b = CreateFrame("EditBox", nil, parent, "BackdropTemplate")
  b:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  b:SetBackdropColor(hex(C.panel2)); b:SetBackdropBorderColor(hex(C.border))
  b:SetSize(w, h or 26)
  b:SetFontObject("GameFontHighlightSmall")
  b:SetTextInsets(8, 8, 0, 0)
  b:SetAutoFocus(false)
  b.hint = text(b, "GameFontHighlightSmall", C.dim)
  b.hint:SetPoint("LEFT", 9, 0)
  b.hint:SetText(hint or "")
  b:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  b:SetScript("OnEnterPressed", function(self) self:ClearFocus(); if self.onEnter then self.onEnter(self) end end)
  b:SetScript("OnEditFocusGained", function(self) self:SetBackdropBorderColor(hex(C.gold)) end)
  b:SetScript("OnEditFocusLost", function(self) self:SetBackdropBorderColor(hex(C.border)) end)
  b:SetScript("OnTextChanged", function(self, user)
    self.hint:SetShown(self:GetText() == "")
    if self.onChange then self.onChange(self, user) end
  end)
  return b
end

local function label(parent, s, color, size)
  local fs = text(parent, "GameFontHighlightSmall", color or C.muted, size)
  fs:SetText(s)
  return fs
end

-- a button that greys out
local function actionButton(parent, s, w, h, onClick, accent)
  local b = flatButton(parent, s, w, h or 26, function(self) if self.enabled ~= false then onClick(self) end end, accent)
  function b:SetUsable(on)
    self.enabled = on
    self:SetAlpha(on and 1 or 0.45)
  end
  return b
end

-- "12g 50s", "12.5" (gold), "1,000" -> copper; nil if unreadable
local function parseMoney(s)
  s = (s or ""):lower():gsub(",", ""):gsub("%s", "")
  if s == "" then return 0 end
  local n = tonumber(s)
  if n then return math.floor(n * 10000 + 0.5) end
  local g, sv, c = s:match("(%d+)g"), s:match("(%d+)s"), s:match("(%d+)c")
  if not (g or sv or c) then return nil end
  return (tonumber(g) or 0) * 10000 + (tonumber(sv) or 0) * 100 + (tonumber(c) or 0)
end

local function expires(days)
  if days >= 1 then
    local d = math.floor(days)
    return d .. (d == 1 and " day" or " days"), days < 3 and C.goldSoft or C.muted
  end
  return math.max(0, math.floor(days * 24)) .. " hr", C.bad
end

-- ------------------------------------------------------------------ recipients
local function me() return ns.FullName and ns.FullName() or UnitName("player") end

local function recents()
  local out = {}
  for name, t in pairs(acct().recent) do out[#out + 1] = { name, t } end
  table.sort(out, function(a, b) return a[2] > b[2] end)
  local names = {}
  for k = 1, math.min(#out, 20) do names[k] = out[k][1] end
  return names
end

-- characters TSM knows ("s@Name Surname - Horde - PvP@..." keys), remembered so they stay after TSM goes
local function tsmCharacters()
  local known = acct()
  known.known = known.known or {}
  if type(TradeSkillMasterDB) == "table" then
    for key in pairs(TradeSkillMasterDB) do
      local name, faction = type(key) == "string" and key:match("^s@(.-) %- (%a+) %- ")
      if name and name ~= "" then known.known[name] = faction end
    end
  end
  return known.known
end

-- every character of yours: logged in with the addon, the app's character list (Settings), and TSM's
local function alts()
  local seen, mine, faction = {}, me(), UnitFactionGroup("player")
  for _, c in pairs(acct().chars or {}) do
    if c.name then seen[c.name] = c.faction or seen[c.name] or true end
  end
  for _, name in ipairs(type(ForgeLedgerCharacters) == "table" and ForgeLedgerCharacters or {}) do
    if seen[name] == nil then seen[name] = true end
  end
  for name, f in pairs(tsmCharacters()) do
    if seen[name] == nil or seen[name] == true then seen[name] = f end
  end
  local out = {}
  for name, f in pairs(seen) do
    if name ~= mine and (f == true or f == faction) then out[#out + 1] = name end
  end
  table.sort(out)
  return out
end

local function short(name) return Ambiguate and Ambiguate(name, "mail") or name end

-- the friends list, plus Battle.net friends playing Forever right now (their current character: the game
-- only says which character a Battle.net friend is on while they're online)
local function friends()
  local seen, out = {}, {}
  local function add(name)
    if name and name ~= "" and not seen[name] then seen[name] = true; out[#out + 1] = name end
  end
  if C_FriendList and C_FriendList.GetNumFriends then
    for i = 1, C_FriendList.GetNumFriends() or 0 do
      local info = C_FriendList.GetFriendInfoByIndex(i)
      if info and info.name then add(short(info.name)) end
    end
  end
  pcall(function()
    local faction = UnitFactionGroup("player")
    for i = 1, BNGetNumFriends() or 0 do
      for j = 1, C_BattleNet.GetFriendNumGameAccounts(i) or 0 do
        local g = C_BattleNet.GetFriendGameAccountInfo(i, j)
        if g and g.clientProgram == BNET_CLIENT_WOW and g.isOnline ~= false and g.characterName
           and (not g.wowProjectID or g.wowProjectID == WOW_PROJECT_ID)
           and (not g.factionName or g.factionName == faction) then
          add(g.characterName)
        end
      end
    end
  end)
  table.sort(out)
  return out
end

local function guild()
  local out, mine = {}, me()
  if IsInGuild and IsInGuild() and GetNumGuildMembers then
    for i = 1, GetNumGuildMembers() or 0 do
      local name = GetGuildRosterInfo(i)
      if name then
        name = short(name)
        if name ~= mine then out[#out + 1] = name end
      end
    end
  end
  table.sort(out)
  return out
end

local CATS = { { "Recents", recents }, { "Alts", alts }, { "Friends", friends }, { "Guild", guild } }
local menu, sub, catcher
local SUB_ROWS = 14

local function hideMenu()
  if menu then menu:Hide(); sub:Hide(); catcher:Hide() end
end

local function showSub(row, source)
  sub.source, sub.list, sub.offset = source, source(), 0
  sub:ClearAllPoints()
  sub:SetPoint("TOPLEFT", row, "TOPRIGHT", 4, 4)
  sub:Refresh()
  sub:Show()
end

local function buildMenu()
  catcher = CreateFrame("Frame", nil, UIParent)
  catcher:SetAllPoints(UIParent)
  catcher:SetFrameStrata("FULLSCREEN")
  catcher:EnableMouse(true)
  catcher:SetScript("OnMouseDown", hideMenu)
  catcher:Hide()
  menu = panel(UIParent)
  menu:SetFrameStrata("FULLSCREEN_DIALOG")
  menu:SetBackdropBorderColor(hex(C.gold))
  menu:SetHeight(#CATS * 22 + 8)
  menu.rows = {}
  for k, cat in ipairs(CATS) do
    local r = CreateFrame("Button", nil, menu)
    r:SetHeight(22)
    r:SetPoint("TOPLEFT", 4, -4 - (k - 1) * 22); r:SetPoint("RIGHT", -4, 0)
    r.hl = tex(r, C.hover); r.hl:SetAllPoints(); r.hl:Hide()
    r.label = text(r, "GameFontHighlight", C.text)
    r.label:SetPoint("LEFT", 8, 0)
    r.label:SetText(cat[1] .. "  >")
    r:SetScript("OnEnter", function(self) self.hl:Show(); showSub(self, cat[2]) end)
    r:SetScript("OnLeave", function(self) self.hl:Hide() end)
    r:SetScript("OnClick", function(self) showSub(self, cat[2]) end)
    menu.rows[k] = r
  end
  sub = panel(UIParent)
  sub:SetFrameStrata("FULLSCREEN_DIALOG")
  sub:SetBackdropBorderColor(hex(C.gold))
  sub:SetWidth(200)
  sub:EnableMouseWheel(true)
  sub.rows = {}
  for k = 1, SUB_ROWS do
    local r = CreateFrame("Button", nil, sub)
    r:SetHeight(20)
    r:SetPoint("TOPLEFT", 4, -4 - (k - 1) * 20); r:SetPoint("RIGHT", -4, 0)
    r.hl = tex(r, C.hover); r.hl:SetAllPoints(); r.hl:Hide()
    r.label = text(r, "GameFontHighlightSmall", C.text)
    r.label:SetPoint("LEFT", 8, 0); r.label:SetPoint("RIGHT", -8, 0)
    r:SetScript("OnEnter", function(self) if self.name then self.hl:Show() end end)
    r:SetScript("OnLeave", function(self) self.hl:Hide() end)
    r:SetScript("OnClick", function(self)
      if not self.name then return end
      local box = menu.box
      hideMenu()
      box:SetText(self.name)
      box:SetCursorPosition(0)
    end)
    sub.rows[k] = r
  end
  function sub:Refresh()
    local list = self.list or {}
    self.offset = math.max(0, math.min(self.offset, #list - SUB_ROWS))
    local n = math.max(1, math.min(#list, SUB_ROWS))
    for k, r in ipairs(self.rows) do
      local name = list[self.offset + k]
      r.name = name
      if k == 1 and #list == 0 then
        r.label:SetText("none"); paint(r.label, C.dim); r:Show()
      elseif name then
        r.label:SetText(name); paint(r.label, C.text); r:Show()
      else
        r:Hide()
      end
    end
    self:SetHeight(n * 20 + 8)
  end
  sub:SetScript("OnMouseWheel", function(self, d) self.offset = self.offset - d * 3; self:Refresh() end)
  -- the friends list and guild roster arrive a moment after they're asked for: show them when they do
  for _, e in ipairs({ "FRIENDLIST_UPDATE", "BN_FRIEND_INFO_CHANGED", "GUILD_ROSTER_UPDATE" }) do
    pcall(sub.RegisterEvent, sub, e)
  end
  sub:SetScript("OnEvent", function(self)
    if self:IsShown() and self.source then self.list = self.source(); self:Refresh() end
  end)
  hideMenu()
end

local function openMenu(box)
  if not menu then buildMenu() end
  if menu:IsShown() and menu.box == box then hideMenu(); return end
  if C_FriendList and C_FriendList.ShowFriends then pcall(C_FriendList.ShowFriends) end
  if C_GuildInfo and C_GuildInfo.GuildRoster then pcall(C_GuildInfo.GuildRoster) end
  menu.box = box
  menu:ClearAllPoints()
  menu:SetPoint("TOPLEFT", box, "BOTTOMLEFT", 0, -2)
  menu:SetWidth(math.min(box:GetWidth(), 220))
  catcher:Show(); menu:Show(); sub:Hide()
end

local function recipientBox(parent, w)
  local box = editBox(parent, w, 26, "Enter recipient name")
  box:SetTextInsets(8, 28, 0, 0)
  local arrow = CreateFrame("Button", nil, box)
  arrow:SetSize(22, 22)
  arrow:SetPoint("RIGHT", -3, 0)
  local t = arrow:CreateTexture(nil, "ARTWORK")
  t:SetTexture("Interface\\Buttons\\Arrow-Down-Up")
  t:SetSize(14, 14); t:SetPoint("CENTER", 0, -3)
  arrow:SetScript("OnClick", function() openMenu(box) end)
  box:HookScript("OnHide", function() if menu and menu.box == box then hideMenu() end end)
  return box
end

-- ------------------------------------------------------------------ the game's mailbox underneath
-- MailFrame stays open (hiding it closes the mailbox), so it's moved off the screen while this window is
-- up, and put back after (TSM's way: a hook on its SetPoint sends it away again when the game places it).
local away, ignore, hooked, restore = false, false, false, nil

local function savePoint()
  local p, rel, rp, x, y = MailFrame:GetPoint(1)
  if p then restore = { p, rel, rp, x, y } end
end

local function moveAway()
  if InCombatLockdown() and MailFrame:IsProtected() then return end
  ignore = true
  MailFrame:ClearAllPoints()
  MailFrame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 100000, 100000)
  ignore = false
end

local function defaultUI(show)
  if not MailFrame then return end
  if not hooked then
    hooked = true
    hooksecurefunc(MailFrame, "SetPoint", function()
      if away and not ignore then savePoint(); moveAway() end
    end)
  end
  MailFrame:SetAlpha(1)
  if show then
    if away then
      away = false
      if restore and not (InCombatLockdown() and MailFrame:IsProtected()) then
        ignore = true
        MailFrame:ClearAllPoints()
        MailFrame:SetPoint(unpack(restore))
        ignore = false
      end
    end
  else
    if not away then savePoint(); away = true end
    moveAway()
  end
  if switch then switch:SetShown(show and MailFrame:IsShown()) end
end

-- which of the game's tabs is active: Send for our Send page, so right-clicking a bag item attaches it
local function defaultTab(n)
  if MailFrameTab_OnClick then pcall(MailFrameTab_OnClick, nil, n) end
end

-- ------------------------------------------------------------------ Inbox
local IN_COLS = { { "Items", 380 }, { "From", 150 }, { "Expires", 80, "RIGHT" }, { "Gold", 100, "RIGHT" } }

local function inboxCells(row)
  local x = 8
  row.cells = {}
  for k, col in ipairs(IN_COLS) do
    local fs = text(row, "GameFontHighlightSmall", C.text)
    fs:SetPoint("LEFT", x + (k == 1 and 22 or 0), 0)
    fs:SetWidth(col[2] - (k == 1 and 26 or 8))
    fs:SetJustifyH(col[3] or "LEFT")
    row.cells[k] = fs
    x = x + col[2]
  end
  row.icon = row:CreateTexture(nil, "ARTWORK")
  row.icon:SetSize(16, 16); row.icon:SetPoint("LEFT", 6, 0)
  row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
end

local function openWhere(want, what)
  if ns.Mailing.busy() then ns.say("still busy: " .. ns.Mailing.busy() .. "."); return end
  ns.Mailing.open(want, what)
end

local function buildInbox(p)
  local f = CreateFrame("Frame", nil, p)
  f:SetAllPoints()
  inbox.f = f
  local search = editBox(f, W - 2 * PAD - 160, 26, "Search items, senders and subjects in the mailbox")
  search:SetPoint("TOPLEFT", PAD, -56)
  search.onChange = function(self) inbox.search = self:GetText(); inbox.offset = 0; ns.RefreshMail() end
  local reload = actionButton(f, "Reload UI", 150, 26, function() ReloadUI() end)
  reload:SetPoint("LEFT", search, "RIGHT", 10, 0)
  paint(reload.label, C.gold)
  reload:SetScript("OnEnter", function(self)
    self:SetBackdropColor(hex(C.hover))
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
    GameTooltip:AddLine("Reload UI", 1, 0.82, 0)
    GameTooltip:AddLine("The game shows at most 50 mails and fetches more when it checks the inbox (every "
      .. CHECK_EVERY .. " s here; the number counts down). A reload fetches them now, and also sends your "
      .. "scans and crafts to the app.", 0.8, 0.8, 0.8, true)
    GameTooltip:Show()
  end)
  reload:SetScript("OnLeave", function(self) self:SetBackdropColor(hex(C.panel2)); GameTooltip:Hide() end)
  inbox.reload = reload

  local list = panel(f)
  list:SetPoint("TOPLEFT", PAD, -90); list:SetPoint("RIGHT", -PAD, 0)
  list:SetHeight(24 + INBOX_ROWS * ROW_H + 4)
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, d) inbox.offset = inbox.offset - d * 3; ns.RefreshMail() end)
  local head = CreateFrame("Frame", nil, list)
  head:SetPoint("TOPLEFT", 1, -1); head:SetPoint("TOPRIGHT", -1, -1); head:SetHeight(22)
  local hb = tex(head, C.panel2); hb:SetAllPoints()
  local x = 8
  for _, col in ipairs(IN_COLS) do
    local fs = label(head, col[1], C.muted)
    fs:SetPoint("LEFT", x, 0); fs:SetWidth(col[2] - 8); fs:SetJustifyH(col[3] or "LEFT")
    x = x + col[2]
  end
  inbox.rows = {}
  for k = 1, INBOX_ROWS do
    local r = CreateFrame("Button", nil, list)
    r:SetHeight(ROW_H)
    r:SetPoint("TOPLEFT", 1, -24 - (k - 1) * ROW_H); r:SetPoint("RIGHT", -1, 0)
    r.bg = tex(r, k % 2 == 0 and C.stripe or C.panel); r.bg:SetAllPoints()
    r.hl = tex(r, C.hover, "BORDER"); r.hl:SetAllPoints(); r.hl:Hide()
    inboxCells(r)
    r:SetScript("OnEnter", function(self)
      self.hl:Show()
      local m = self.m
      if not m then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine(m.subject ~= "" and m.subject or "(no subject)", 1, 0.82, 0)
      GameTooltip:AddLine("From " .. m.sender, 0.8, 0.8, 0.8)
      for _, it in ipairs(m.items) do
        local c = it.quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[it.quality]
        GameTooltip:AddDoubleLine(it.name, "x" .. it.count, c and c.r or 1, c and c.g or 1, c and c.b or 1, 1, 1, 1)
      end
      if m.money > 0 then GameTooltip:AddDoubleLine("Gold", ns.Money(m.money), 0.8, 0.8, 0.8, 1, 1, 1) end
      if m.cod > 0 then GameTooltip:AddDoubleLine("Cash on delivery", ns.Money(m.cod), 1, 0.35, 0.35, 1, 1, 1) end
      GameTooltip:AddLine(m.cod > 0 and "Cash on delivery: open it in the WoW UI to pay."
        or "Click to take everything from this mail.", 0.55, 0.55, 0.58, true)
      GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function(self) self.hl:Hide(); GameTooltip:Hide() end)
    r:SetScript("OnClick", function(self)
      local m = self.m
      if not m or ns.Mailing.busy() then return end
      ns.Mailing.open(nil, "opening mail", m.i)
    end)
    inbox.rows[k] = r
  end
  inbox.empty = label(list, "", C.muted)
  inbox.empty:SetPoint("CENTER", 0, -10)

  local sum = panel(f)
  sum:SetPoint("TOPLEFT", list, "BOTTOMLEFT", 0, -6); sum:SetPoint("RIGHT", -PAD, 0)
  sum:SetHeight(26)
  inbox.sum = text(sum, "GameFontHighlightSmall", C.text)
  inbox.sum:SetPoint("CENTER")
  local open = actionButton(f, "Open Mail", 10, 26, function()
    local q = inbox.search:lower()
    openWhere(function(i) return q == "" or mailInfo(i).find:find(q, 1, true) ~= nil end, "opening mail")
  end, true)
  open:SetPoint("TOPLEFT", sum, "BOTTOMLEFT", 0, -6); open:SetPoint("RIGHT", -PAD, 0)
  inbox.open = open
  inbox.kinds = {}
  local kinds = { { "sold", "All Sold" }, { "bought", "All Bought" }, { "cancelled", "All Cancelled" },
                  { "expired", "All Expired" }, { "other", "All Other" } }
  local bw = (W - 2 * PAD - 4 * 6) / #kinds
  for k, kind in ipairs(kinds) do
    local b = actionButton(f, kind[2], bw, 26, function()
      openWhere(function(i) return mailType(i) == kind[1] end, "opening " .. kind[2]:lower():gsub("^all ", "") .. " mail")
    end)
    b:SetPoint("TOPLEFT", open, "BOTTOMLEFT", (k - 1) * (bw + 6), -6)
    b.kind, b.text = kind[1], kind[2]
    inbox.kinds[k] = b
  end
end

local function refreshInbox()
  local list, shown, total = inboxList()
  inbox.offset = math.max(0, math.min(inbox.offset, #list - INBOX_ROWS))
  for k, r in ipairs(inbox.rows) do
    local m = list[inbox.offset + k]
    r.m = m
    if m then
      local first = m.items[1]
      local what
      if first then
        what = first.name .. (first.count > 1 and (" x" .. first.count) or "")
        if #m.items > 1 then what = what .. "  |cff8b8b93+" .. (#m.items - 1) .. " more|r" end
        r.cells[1]:SetTextColor(U.itemColor(first.id))
        r.icon:SetTexture(first.icon); r.icon:Show()
      else
        what = m.subject ~= "" and m.subject or "(no subject)"
        paint(r.cells[1], C.muted)
        r.icon:SetTexture(m.money > 0 and "Interface\\Icons\\INV_Misc_Coin_01" or "Interface\\Icons\\INV_Letter_15")
        r.icon:Show()
      end
      r.cells[1]:SetText(what)
      r.cells[2]:SetText(m.sender)
      local ex, exc = expires(m.days)
      r.cells[3]:SetText(ex); paint(r.cells[3], exc)
      if m.cod > 0 then
        r.cells[4]:SetText("COD " .. ns.Money(m.cod)); paint(r.cells[4], C.bad)
      elseif m.money > 0 then
        r.cells[4]:SetText(ns.Money(m.money)); paint(r.cells[4], C.goldSoft)
      else
        r.cells[4]:SetText("-"); paint(r.cells[4], C.dim)
      end
      r:Show()
    else
      r:Hide()
    end
  end
  inbox.empty:SetText(#list == 0 and (shown == 0 and "No mail." or "No mail matches the search.") or "")
  local items, gold = 0, 0
  for _, m in ipairs(list) do items = items + m.count; gold = gold + m.money end
  local more = total > shown and string.format("   |cffe8b64c+%d more on the server|r", total - shown) or ""
  inbox.sum:SetText(string.format("|cfff5c400%d/%d|r Mail      |cfff5c400%d|r Items      Gold: |cffe8b64c%s|r%s",
    #list, shown, items, ns.Money(gold), more))
  local busy = ns.Mailing.busy()
  local counts = {}
  for i = 1, shown do
    local t = mailType(i)
    if t then counts[t] = (counts[t] or 0) + 1 end
  end
  local any = 0
  for _, m in ipairs(list) do if m.type then any = any + 1 end end
  inbox.open.label:SetText(busy and ("Busy: " .. busy .. "...") or (any > 0 and ("Open Mail (" .. any .. ")") or "Open Mail"))
  inbox.open:SetUsable(not busy and any > 0)
  for _, b in ipairs(inbox.kinds) do
    local n = counts[b.kind] or 0
    b.label:SetText(n > 0 and (b.text .. " (" .. n .. ")") or b.text)
    b:SetUsable(not busy and n > 0)
  end
end

-- ------------------------------------------------------------------ Send
local function sendItems()
  local out = {}
  for i = 1, ATTACHMENTS_MAX_SEND or 12 do
    local name, id, icon, count, quality = GetSendMailItem(i)
    if name or id then out[#out + 1] = { i = i, name = name or ("item " .. tostring(id)), id = id, icon = icon,
                                         count = count or 1, quality = quality } end
  end
  return out
end

local function attachCursor()
  if GetCursorInfo() == "item" then ClickSendMailItemButton() end
end

local function clearSend()
  ClearSendMail()
  send.gold:SetText(""); send.subject:SetText(""); send.body:SetText("")
  send.cod = false
  ns.RefreshMail()
end

local function doSend()
  local to = (send.to:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if to == "" then ns.say("enter a recipient."); return end
  local money = parseMoney(send.gold:GetText())
  if not money then ns.say("couldn't read the gold amount (write it like 12g 50s, or 12.5)."); return end
  local items = sendItems()
  if #items == 0 and money == 0 then ns.say("attach an item or add gold first."); return end
  local cod = send.cod and #items > 0
  if not cod and money + (GetSendMailPrice() or 0) > GetMoney() then ns.say("you don't have that much gold."); return end
  if SetSendMailCOD then SetSendMailCOD(cod and money or 0) end
  SetSendMailMoney(cod and 0 or money)
  local subject = send.subject:GetText() or ""
  if subject == "" then
    subject = items[1] and (items[1].name .. (items[1].count > 1 and (" (" .. items[1].count .. ")") or "")) or "Gold"
  end
  send.pending = true
  SendMail(to, subject, send.body:GetText() or "")
end

local function layoutSend()
  local top = send.extra and -176 or -106
  send.subject:SetShown(send.extra); send.body:SetShown(send.extra)
  send.list:ClearAllPoints()
  send.list:SetPoint("TOPLEFT", PAD, top); send.list:SetPoint("BOTTOMRIGHT", -PAD, 86)
  send.more.label:SetText(send.extra and "-  Hide subject & description" or "+  Add subject & description (optional)")
end

local function buildSend(p)
  local f = CreateFrame("Frame", nil, p)
  f:SetAllPoints()
  send.f = f
  local l = label(f, "Recipient", C.text, 12)
  l:SetPoint("TOPLEFT", PAD, -54)
  send.to = recipientBox(f, 360)
  send.to:SetPoint("TOPLEFT", PAD, -72)
  send.more = flatButton(f, "", 300, 26, function() send.extra = not send.extra; layoutSend() end)
  send.more:SetBackdropColor(0, 0, 0, 0); send.more:SetBackdropBorderColor(0, 0, 0, 0)
  send.more:SetScript("OnEnter", nil); send.more:SetScript("OnLeave", nil)
  send.more:SetPoint("LEFT", send.to, "RIGHT", 16, 0)
  paint(send.more.label, C.gold)
  send.subject = editBox(f, W - 2 * PAD, 26, "Subject")
  send.subject:SetPoint("TOPLEFT", PAD, -106)
  send.subject:SetMaxLetters(64)
  send.body = editBox(f, W - 2 * PAD, 36, "Description")
  send.body:SetPoint("TOPLEFT", PAD, -136)
  send.body:SetMultiLine(true)
  send.body:SetTextInsets(8, 8, 6, 6)
  send.body.hint:ClearAllPoints(); send.body.hint:SetPoint("TOPLEFT", 9, -7)
  send.body:SetMaxLetters(500)

  local list = panel(f)
  send.list = list
  list:EnableMouse(true)
  list:SetScript("OnReceiveDrag", attachCursor)
  list:SetScript("OnMouseUp", attachCursor)
  local head = CreateFrame("Frame", nil, list)
  head:SetPoint("TOPLEFT", 1, -1); head:SetPoint("TOPRIGHT", -1, -1); head:SetHeight(22)
  local hb = tex(head, C.panel2); hb:SetAllPoints()
  local a = label(head, "Items"); a:SetPoint("LEFT", 8, 0)
  local b = label(head, "Amount"); b:SetPoint("RIGHT", -10, 0)
  send.rows = {}
  for k = 1, ATTACHMENTS_MAX_SEND or 12 do
    local r = CreateFrame("Button", nil, list)
    r:SetHeight(SEND_ROW_H)
    r:SetPoint("TOPLEFT", 1, -24 - (k - 1) * SEND_ROW_H); r:SetPoint("RIGHT", -1, 0)
    r.hl = tex(r, C.hover, "BORDER"); r.hl:SetAllPoints(); r.hl:Hide()
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(16, 16); r.icon:SetPoint("LEFT", 6, 0); r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    r.name = text(r, "GameFontHighlightSmall", C.text)
    r.name:SetPoint("LEFT", 28, 0); r.name:SetWidth(W - 160)
    r.n = text(r, "GameFontHighlightSmall", C.text)
    r.n:SetPoint("RIGHT", -10, 0); r.n:SetJustifyH("RIGHT")
    r:SetScript("OnEnter", function(self)
      self.hl:Show()
      if self.it and self.it.id then U.itemTooltip(self, self.it.id); GameTooltip:AddLine("Click to take it out.", 0.55, 0.55, 0.58); GameTooltip:Show() end
    end)
    r:SetScript("OnLeave", function(self) self.hl:Hide(); GameTooltip:Hide() end)
    r:SetScript("OnClick", function(self)
      if GetCursorInfo() == "item" then attachCursor(); return end
      if self.it then ClickSendMailItemButton(self.it.i, true) end
    end)
    r:SetScript("OnReceiveDrag", attachCursor)
    send.rows[k] = r
  end
  send.drop = label(list, "Drag & drop an item in to attach (or right-click it in your bags)", C.muted, 12)
  send.drop:SetPoint("CENTER", 0, 0)
  local foot = CreateFrame("Frame", nil, list)
  foot:SetPoint("BOTTOMLEFT", 1, 1); foot:SetPoint("BOTTOMRIGHT", -1, 1); foot:SetHeight(22)
  local fb = tex(foot, C.panel2); fb:SetAllPoints()
  send.postage = label(foot, "", C.text)
  send.postage:SetPoint("LEFT", 12, 0)

  local g = label(f, "Gold", C.text, 12)
  g:SetPoint("BOTTOMLEFT", PAD, 58)
  send.gold = editBox(f, 150, 26, "0")
  send.gold:SetPoint("LEFT", g, "RIGHT", 12, 0)
  send.gold:SetJustifyH("RIGHT")
  send.gold.onChange = function() ns.RefreshMail() end
  local cod = CreateFrame("Button", nil, f, "BackdropTemplate")
  cod:SetSize(16, 16)
  cod:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  cod:SetBackdropColor(hex(C.panel2)); cod:SetBackdropBorderColor(hex(C.border))
  cod:SetPoint("LEFT", send.gold, "RIGHT", 18, 0)
  cod.check = cod:CreateTexture(nil, "ARTWORK")
  cod.check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
  cod.check:SetPoint("CENTER"); cod.check:SetSize(20, 20)
  cod:SetScript("OnClick", function(self)
    if self.enabled == false then return end
    send.cod = not send.cod; ns.RefreshMail()
  end)
  send.codBox = cod
  send.codLabel = label(f, "Make COD", C.text, 12)
  send.codLabel:SetPoint("LEFT", cod, "RIGHT", 8, 0)
  send.button = actionButton(f, "Send Mail", W - 2 * PAD - 120, 28, doSend, true)
  send.button:SetPoint("BOTTOMLEFT", PAD, 14)
  local clear = actionButton(f, "Clear All", 110, 28, clearSend)
  clear:SetPoint("BOTTOMRIGHT", -PAD, 14)
  paint(clear.label, C.gold)
  layoutSend()
end

local function refreshSend()
  local items = sendItems()
  for k, r in ipairs(send.rows) do
    local it = items[k]
    r.it = it
    if it then
      r.icon:SetTexture(it.icon)
      r.name:SetText(it.name); r.name:SetTextColor(U.itemColor(it.id))
      r.n:SetText(it.count)
      r:Show()
    else
      r:Hide()
    end
  end
  send.drop:SetShown(#items == 0)
  send.postage:SetText("Total Postage: " .. ns.Money(GetSendMailPrice() or 0))
  if #items == 0 then send.cod = false end
  send.codBox.enabled = #items > 0
  send.codBox:SetAlpha(#items > 0 and 1 or 0.45); send.codLabel:SetAlpha(#items > 0 and 1 or 0.45)
  send.codBox.check:SetShown(send.cod)
  local money = parseMoney(send.gold:GetText())
  paint(send.gold, money and C.text or C.bad)
  local busy = ns.Mailing.busy()
  local what = send.cod and money and money > 0 and (" (COD " .. ns.Money(money) .. ")")
    or (money and money > 0 and (" (" .. ns.Money(money) .. ")") or "")
  send.button.label:SetText(busy and ("Busy: " .. busy .. "...") or ("Send Mail" .. what))
  send.button:SetUsable(not busy and money ~= nil and (#items > 0 or (money or 0) > 0))
end

-- ------------------------------------------------------------------ Reagents (the helper's plan)
local REAG_ROWS = 15

local function reagentRows()
  local plan, n = ns.Mailing.reagentPlan()
  local out = {}
  local alts_ = {}
  for alt in pairs(plan or {}) do alts_[#alts_ + 1] = alt end
  table.sort(alts_)
  for _, alt in ipairs(alts_) do
    local byId, order = {}, {}
    for _, s in ipairs(plan[alt]) do
      if not byId[s.id] then byId[s.id] = 0; order[#order + 1] = s.id end
      byId[s.id] = byId[s.id] + s.n
    end
    out[#out + 1] = { alt = alt, stacks = #plan[alt] }
    for _, id in ipairs(order) do out[#out + 1] = { id = id, n = byId[id] } end
  end
  return out, n or 0
end

local function buildReagents(p)
  local f = CreateFrame("Frame", nil, p)
  f:SetAllPoints()
  reag.f = f
  local s = U.section(f, "Send reagents to alts")
  s:SetPoint("TOPLEFT", PAD, -56); s:SetPoint("RIGHT", -PAD, 0)
  local d = label(f, "Each spare reagent goes to the same-faction character with the highest skill in a profession "
    .. "that uses it, when that's higher than this character's. What your crafting queue and leveling route need stays.",
    C.muted)
  d:SetPoint("TOPLEFT", PAD, -82); d:SetPoint("RIGHT", -PAD, 0)
  d:SetWordWrap(true)
  local list = panel(f)
  list:SetPoint("TOPLEFT", PAD, -116); list:SetPoint("RIGHT", -PAD, 0)
  list:SetHeight(REAG_ROWS * 22 + 8)
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, dd) reag.offset = reag.offset - dd * 3; ns.RefreshMail() end)
  reag.rows = {}
  for k = 1, REAG_ROWS do
    local r = CreateFrame("Button", nil, list)
    r:SetHeight(22)
    r:SetPoint("TOPLEFT", 1, -4 - (k - 1) * 22); r:SetPoint("RIGHT", -1, 0)
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(16, 16); r.icon:SetPoint("LEFT", 22, 0); r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    r.name = text(r, "GameFontHighlightSmall", C.text)
    r.n = text(r, "GameFontHighlightSmall", C.text)
    r.n:SetPoint("RIGHT", -10, 0); r.n:SetJustifyH("RIGHT")
    r:SetScript("OnEnter", function(self) if self.id then U.itemTooltip(self, self.id) end end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    reag.rows[k] = r
  end
  reag.empty = label(list, "", C.muted)
  reag.empty:SetPoint("CENTER")
  reag.button = actionButton(f, "Send reagents", W - 2 * PAD, 28, function()
    if ns.Mailing.busy() then return end
    ns.Mailing.sendReagents()
  end, true)
  reag.button:SetPoint("TOPLEFT", list, "BOTTOMLEFT", 0, -10)
end

local function refreshReagents()
  local rows, n = reagentRows()
  reag.offset = math.max(0, math.min(reag.offset, #rows - REAG_ROWS))
  for k, r in ipairs(reag.rows) do
    local e = rows[reag.offset + k]
    r.id = e and e.id
    r.name:ClearAllPoints()
    if not e then
      r:Hide()
    elseif e.alt then
      r.icon:Hide()
      r.name:SetPoint("LEFT", 8, 0)
      r.name:SetText(e.alt); paint(r.name, C.title)
      r.n:SetText(e.stacks .. (e.stacks == 1 and " stack" or " stacks")); paint(r.n, C.muted)
      r:Show()
    else
      local name = (C_Item and C_Item.GetItemInfo and C_Item.GetItemInfo(e.id)) or (ns.ItemName and ns.ItemName(e.id)) or ("item " .. e.id)
      r.icon:SetTexture(C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(e.id)); r.icon:Show()
      r.name:SetPoint("LEFT", 44, 0)
      r.name:SetText(name); r.name:SetTextColor(U.itemColor(e.id))
      r.n:SetText("x" .. e.n); paint(r.n, C.text)
      r:Show()
    end
  end
  reag.empty:SetText(#rows == 0 and "Nothing to send: no spare reagent has an alt with a higher skill that uses it." or "")
  local busy = ns.Mailing.busy()
  local alts_ = 0
  for _, e in ipairs(rows) do if e.alt then alts_ = alts_ + 1 end end
  reag.button.label:SetText(busy and ("Busy: " .. busy .. "...")
    or (n > 0 and string.format("Send reagents (%d stacks to %d %s)", n, alts_, alts_ == 1 and "character" or "characters")
    or "Send reagents"))
  reag.button:SetUsable(not busy and n > 0)
end

-- ------------------------------------------------------------------ Other
local BAD_SLOTS = { [""] = true, INVTYPE_BODY = true, INVTYPE_TABARD = true, INVTYPE_BAG = true,
                    INVTYPE_QUIVER = true, INVTYPE_AMMO = true, INVTYPE_NON_EQUIP_IGNORE = true }

-- bag stacks that can be disenchanted: uncommon to epic weapons and armor, not bound
local function disenchantables()
  local out = {}
  for _, s in ipairs(ns.Mailing.stacks((ns.Containers()))) do
    local q = s.info.quality or -1
    if q >= 2 and q <= 4 and not s.info.isBound then
      local _, _, _, equipLoc, _, classID = (C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant)(s.id)
      if (classID == 2 or classID == 4) and not BAD_SLOTS[equipLoc or ""] then out[#out + 1] = s end
    end
  end
  return out
end

local POSTAGE = 30                 -- copper for a mail with no items

local function excessGold()
  local reserve = parseMoney(other.reserve:GetText())
  if not reserve then return nil end
  return math.max(0, GetMoney() - reserve - POSTAGE)
end

local function buildOther(p)
  local f = CreateFrame("Frame", nil, p)
  f:SetAllPoints()
  other.f = f
  local s1 = U.section(f, "Mail Disenchantables")
  s1:SetPoint("TOPLEFT", PAD, -58); s1:SetPoint("RIGHT", -PAD, 0)
  local d1 = label(f, "Quickly mail every disenchantable item in your bags (uncommon to epic weapons and armor, "
    .. "not bound) to a character.", C.muted)
  d1:SetPoint("TOPLEFT", PAD, -84); d1:SetPoint("RIGHT", -PAD, 0); d1:SetWordWrap(true)
  local r1 = label(f, "Recipient", C.text, 12)
  r1:SetPoint("TOPLEFT", PAD, -112)
  other.de = recipientBox(f, 480)
  other.de:SetPoint("TOPLEFT", PAD, -130)
  other.de:SetText(acct().mailing.de or "")
  other.de.onChange = function(self) acct().mailing.de = self:GetText(); ns.RefreshMail() end
  other.deButton = actionButton(f, "Send Disenchantables", W - 2 * PAD - 480 - 10, 26, function()
    local to = other.de:GetText()
    if to == "" or ns.Mailing.busy() then return end
    ns.Mailing.send(to, disenchantables(), "ForgeLedger: Disenchantables", 0, "sending disenchantables")
  end)
  other.deButton:SetPoint("LEFT", other.de, "RIGHT", 10, 0)

  local s2 = U.section(f, "Send Excess Gold to Banker")
  s2:SetPoint("TOPLEFT", PAD, -186); s2:SetPoint("RIGHT", -PAD, 0)
  local d2 = label(f, "Quickly mail all your gold above a reserve to a character.", C.muted)
  d2:SetPoint("TOPLEFT", PAD, -212)
  local r2 = label(f, "Recipient", C.text, 12)
  r2:SetPoint("TOPLEFT", PAD, -240)
  other.bank = recipientBox(f, 400)
  other.bank:SetPoint("TOPLEFT", PAD, -258)
  other.bank:SetText(acct().mailing.gold or "")
  other.bank.onChange = function(self) acct().mailing.gold = self:GetText(); ns.RefreshMail() end
  local r3 = label(f, "Reserve", C.text, 12)
  r3:SetPoint("TOPLEFT", PAD + 410, -240)
  other.reserve = editBox(f, 150, 26, "0")
  other.reserve:SetPoint("TOPLEFT", PAD + 410, -258)
  other.reserve:SetJustifyH("RIGHT")
  other.reserve:SetText(acct().mailing.reserve or "1000g")
  other.reserve.onChange = function(self) acct().mailing.reserve = self:GetText(); ns.RefreshMail() end
  other.goldButton = actionButton(f, "Send Gold", W - 2 * PAD - 570, 26, function()
    local to, amount = other.bank:GetText(), excessGold()
    if to == "" or not amount or amount <= 0 or ns.Mailing.busy() then return end
    ns.Mailing.send(to, {}, "ForgeLedger: Excess Gold", amount, "sending gold")
  end)
  other.goldButton:SetPoint("LEFT", other.reserve, "RIGHT", 10, 0)
  other.note = label(f, "", C.dim)
  other.note:SetPoint("TOPLEFT", PAD, -296); other.note:SetPoint("RIGHT", -PAD, 0); other.note:SetWordWrap(true)
end

local function refreshOther()
  local busy = ns.Mailing.busy()
  local de = disenchantables()
  other.deButton.label:SetText(#de > 0 and ("Send Disenchantables (" .. #de .. ")") or "No Disenchantables")
  other.deButton:SetUsable(not busy and #de > 0 and other.de:GetText() ~= "")
  local amount = excessGold()
  paint(other.reserve, amount and C.text or C.bad)
  other.goldButton.label:SetText(amount and amount > 0 and ("Send " .. ns.Money(amount)) or "Send Gold")
  other.goldButton:SetUsable(not busy and amount ~= nil and amount > 0 and other.bank:GetText() ~= "")
  other.note:SetText(busy and ("Busy: " .. busy .. "...") or
    ("You have " .. ns.Money(GetMoney()) .. ". Reserve takes gold like 1000g, 12g 50s or 12.5."))
end

-- ------------------------------------------------------------------ the window
local PAGES = { { "inbox", "Inbox" }, { "send", "Send" }, { "reagents", "Reagents" }, { "other", "Other" } }
local tabs = {}

local function build()
  U = ns.UI
  C, hex, text, tex, panel, flatButton, paint = U.C, U.hex, U.text, U.tex, U.panel, U.flatButton, U.paint
  M = CreateFrame("Frame", "ForgeLedgerMail", UIParent, "BackdropTemplate")
  M:SetSize(W, H)
  M:SetFrameStrata("HIGH")
  M:SetToplevel(true)
  M:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  M:SetBackdropColor(hex(C.bg)); M:SetBackdropBorderColor(hex(C.border))
  M:EnableMouse(true)
  M:Hide()
  local head = CreateFrame("Frame", nil, M)
  head:SetPoint("TOPLEFT", 0, 0); head:SetPoint("TOPRIGHT", 0, 0); head:SetHeight(46)
  -- drag the header to move the window; where it's left is remembered (account-wide)
  M:SetMovable(true); M:SetClampedToScreen(true)
  head:EnableMouse(true)
  head:RegisterForDrag("LeftButton")
  head:SetScript("OnDragStart", function() M:StartMoving() end)
  head:SetScript("OnDragStop", function()
    M:StopMovingOrSizing()
    acct().mailing.pos = { M:GetLeft(), M:GetTop() }
  end)
  local icon = head:CreateTexture(nil, "ARTWORK")
  icon:SetTexture("Interface\\Icons\\Trade_BlackSmithing")
  icon:SetSize(24, 24); icon:SetPoint("LEFT", PAD + 2, 0)
  icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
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
    b:SetScript("OnClick", function() page = pg[1]; ns.RefreshMail() end)
    b:SetScript("OnEnter", function(self) if page ~= pg[1] then paint(self.label, C.title) end end)
    b:SetScript("OnLeave", function(self) paint(self.label, page == pg[1] and C.gold or C.text) end)
    tabs[pg[1]] = b
    prev = b
  end
  local close = flatButton(head, "x", 28, 28, function()
    pcall(HideUIPanel, MailFrame)
    if MailFrame and MailFrame:IsShown() then pcall(CloseMail) end
    M:Hide()
  end)
  close:SetPoint("RIGHT", -PAD, 0)
  local wow = flatButton(head, "WoW UI", 90, 28, function()
    M:Hide()        -- this visit only: the next mailbox opens this window again (owner's ask)
    defaultUI(true)
    defaultTab(1)
    pcall(ns.RefreshHelper)
  end)
  wow:SetPoint("RIGHT", close, "LEFT", -8, 0)
  local line = tex(M, C.border, "ARTWORK")
  line:SetPoint("TOPLEFT", 0, -46); line:SetPoint("TOPRIGHT", 0, -46); line:SetHeight(1)
  buildInbox(M)
  buildSend(M)
  buildReagents(M)
  buildOther(M)
  -- the inbox check and the countdown on "Reload UI"
  local tick = 0
  M:SetScript("OnUpdate", function(_, e)
    tick = tick + e
    if tick < 1 then return end
    tick = 0
    local now = GetTime()
    -- not while mail is being opened or sent (TSM holds its check back too): it's due again right after
    if now - lastCheck >= CHECK_EVERY and not ns.Mailing.busy()
       and not (C_Mail and C_Mail.IsCommandPending and C_Mail.IsCommandPending()) then
      lastCheck = now
      if CheckInbox then CheckInbox() end
    end
    inbox.reload.label:SetText(string.format("Reload UI (%02d)", math.max(0, math.ceil(CHECK_EVERY - (now - lastCheck)))))
  end)
  M:SetScript("OnHide", function() GameTooltip:Hide(); hideMenu() end)

  -- the game's mailbox gets a button back to this window
  if MailFrame then
    switch = flatButton(MailFrame, "ForgeLedger", 96, 22, function()
      ns.ShowMail()
    end, true)
    switch:SetPoint("BOTTOMRIGHT", MailFrame, "TOPRIGHT", 0, 4)
    switch:Hide()
    -- whatever closes the mailbox (walking away, Escape, the game) hides the game's frame: follow it
    MailFrame:HookScript("OnHide", function()
      if M:IsShown() then M:Hide() end
      defaultUI(true)
      if switch then switch:Hide() end
      if ns.MailClosed then pcall(ns.MailClosed) end
    end)
  end
end

function ns.MailWindowShown() return M ~= nil and M:IsShown() end

function ns.RefreshMail()
  if not (M and M:IsShown()) then return end
  for key, b in pairs(tabs) do paint(b.label, key == page and C.gold or C.text) end
  inbox.f:SetShown(page == "inbox")
  send.f:SetShown(page == "send")
  reag.f:SetShown(page == "reagents")
  other.f:SetShown(page == "other")
  if page ~= M.lastPage then
    defaultTab(page == "send" and 2 or 1)
    M.lastPage = page
  end
  if page == "inbox" then refreshInbox()
  elseif page == "send" then refreshSend()
  elseif page == "reagents" then refreshReagents()
  else refreshOther() end
end

function ns.ShowMail()
  if not M then build() end
  if not (MailFrame and MailFrame:IsShown()) then return end
  M:ClearAllPoints()
  local pos = acct().mailing.pos
  if type(pos) == "table" and pos[1] then
    M:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", pos[1], pos[2])
  elseif not away and MailFrame:GetLeft() then
    -- first time: where the game's mailbox is
    local k = MailFrame:GetEffectiveScale() / M:GetEffectiveScale()
    M:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", MailFrame:GetLeft() * k, MailFrame:GetTop() * k)
  else
    M:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 20, -100)
  end
  defaultUI(false)
  M.lastPage = nil
  M:Show()
  ns.RefreshMail()
  pcall(ns.RefreshHelper)
end

-- ------------------------------------------------------------------ events
local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", "PLAYER_INTERACTION_MANAGER_FRAME_HIDE", "MAIL_SHOW", "MAIL_CLOSED", "MAIL_INBOX_UPDATE", "MAIL_SEND_INFO_UPDATE", "MAIL_SEND_SUCCESS",
                     "MAIL_FAILED", "BAG_UPDATE_DELAYED", "PLAYER_MONEY", "PLAYER_LOGIN" }) do
  pcall(ev.RegisterEvent, ev, e)
end
local pending = false
local function closed()
  if M then M:Hide() end
  defaultUI(true)
  if switch then switch:Hide() end
end

ev:SetScript("OnEvent", function(_, event, arg)
  event = ns.Interaction(event, arg)
  if not event then return end
  if event == "PLAYER_LOGIN" then
    -- remember who was mailed, for Recents (any mail: this window, the game's, or a job)
    hooksecurefunc("SendMail", function(to)
      if type(to) ~= "string" or to == "" then return end
      local r = acct().recent
      r[to] = time()
      local n, oldest, oldT = 0, nil, nil
      for name, t in pairs(r) do
        n = n + 1
        if not oldT or t < oldT then oldest, oldT = name, t end
      end
      if n > 30 then r[oldest] = nil end
    end)
    return
  end
  if event == "MAIL_SHOW" then
    if M and M:IsShown() then return end     -- MAIL_SHOW and the interaction event can both come
    lastCheck = GetTime()
    if not M then build() end
    -- after the game has shown its mailbox (its own MAIL_SHOW handler may run after this one)
    ns.opts().mailUI = nil      -- the old remembered "WoW UI" choice: this window always opens now
    C_Timer.After(0, function()
      page = "inbox"
      ns.ShowMail()
    end)
    return
  elseif event == "MAIL_CLOSED" then
    closed()
    return
  elseif event == "MAIL_SEND_SUCCESS" and send.pending then
    send.pending = false
    if send.f then send.gold:SetText(""); send.subject:SetText(""); send.body:SetText(""); send.cod = false end
  elseif event == "MAIL_FAILED" then
    send.pending = false
  end
  if pending or not (M and M:IsShown()) then return end
  pending = true
  C_Timer.After(0.1, function()
    pending = false
    pcall(ns.RefreshMail)
  end)
end)
