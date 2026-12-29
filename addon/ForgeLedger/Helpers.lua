-- The helper panel: TSM's banking, mailing, vendoring and crafting-queue buttons, shown beside the
-- bank, the mailbox, a vendor or the profession window while they're open. Each button starts a short
-- job that runs one step at a time (item moves wait for the slot to unlock, mail for the last command),
-- the way TSM does it on Forever:
--   bank:     take what I need (queue + leveling route, spares included) / put away spare reagents
--   mail:     open all mail / send reagents to the alt who crafts with them
--   vendor:   sell junk / buy the vendor reagents I need
--   crafting: craft the next item in the queue

local _, ns = ...

local C = { bg = { 0.086, 0.086, 0.1 }, border = { 0.17, 0.17, 0.19 }, gold = { 0.96, 0.77, 0 },
            text = { 0.9, 0.9, 0.9 }, muted = { 0.55, 0.55, 0.58 }, sel = { 0.23, 0.19, 0.09 } }
local ctx = { bank = false, mail = false, merchant = false }
local H

-- ------------------------------------------------------------------ bags
local function slotInfo(bag, slot)
  local info = C_Container.GetContainerItemInfo(bag, slot)
  return info
end

local function isReagent(id)
  local r = select(17, (C_Item and C_Item.GetItemInfo or GetItemInfo)(id))
  return r and true or false
end

-- empty slots an item can go into: ordinary bags first, the reagent bag for crafting reagents
local function emptySlot(list, id)
  local reagentBag = list == (ns.Containers()) and Constants and Constants.InventoryConstants
    and (Constants.InventoryConstants.NumReagentBagSlots or 0) > 0 and list[#list] or nil
  local function scan(bag)
    local free, family = C_Container.GetContainerNumFreeSlots(bag)
    if not free or free == 0 then return nil end
    if bag == reagentBag then
      if not isReagent(id) then return nil end
    elseif (family or 0) ~= 0 then
      return nil
    end
    for slot = 1, C_Container.GetContainerNumSlots(bag) do
      if not slotInfo(bag, slot) then return bag, slot end
    end
  end
  for _, bag in ipairs(list) do
    if bag ~= reagentBag then
      local b, s = scan(bag)
      if b then return b, s end
    end
  end
  if reagentBag then return scan(reagentBag) end
end

local function stacks(list)
  local out = {}
  for _, bag in ipairs(list) do
    local ok, n = pcall(C_Container.GetContainerNumSlots, bag)
    for slot = 1, ok and n or 0 do
      local info = slotInfo(bag, slot)
      if info and info.itemID then
        out[#out + 1] = { bag = bag, slot = slot, id = info.itemID, n = info.stackCount or 1, info = info }
      end
    end
  end
  return out
end

-- ------------------------------------------------------------------ jobs
-- a job is a list of steps; a step returns true when it's done, false to try again next tick
local job, jobName, wait, jobMail, jobTick = nil, nil, 0, false, 0.2

local function run(name, steps, mail, tick)
  if job then
    if ns.say then ns.say("still busy: " .. jobName .. ".") end
    return
  end
  job, jobName, wait, jobMail, jobTick = steps, name, 0, mail and true or false, tick or 0.2
  ns.RefreshHelper()
end

local runner = CreateFrame("Frame")
runner:SetScript("OnUpdate", function(_, e)
  if not job then return end
  wait = wait - e
  if wait > 0 then return end
  wait = jobTick
  local step = job[1]
  if not step then
    job, jobName = nil, nil
    ns.RefreshHelper()
    return
  end
  local ok, done = pcall(step)
  if not ok then
    if ns.say then ns.say(jobName .. " stopped: " .. tostring(done)) end
    job, jobName = nil, nil
    ClearCursor()
    ns.RefreshHelper()
    return
  end
  if done then table.remove(job, 1) end
end)

local function stop()
  job, jobName, jobMail = nil, nil, false
  ClearCursor()
  pcall(ns.RefreshHelper)
end

-- move `n` of the stack at bag/slot into an empty slot of `to` (split, then place: TSM's way)
local function moveStep(bag, slot, id, n, to)
  return function()
    local info = slotInfo(bag, slot)
    if not info or info.itemID ~= id then return true end        -- gone already
    if info.isLocked then return false end
    local tb, ts = emptySlot(to, id)
    if not tb then error("no free space") end
    C_Container.SplitContainerItem(bag, slot, math.min(n, info.stackCount or n))
    C_Container.PickupContainerItem(tb, ts)
    ClearCursor()
    return true
  end
end

-- ------------------------------------------------------------------ what's short
local function haveOutsideBank(id)
  return ns.BagCount(id) + (ns.InMail and ns.InMail(id) or 0)
end

-- the bank: { [id] = take } short in the bags (and the mail), that the bank holds
local function toTake()
  local out, any = {}, false
  local bank = {}
  local _, bankList = ns.Containers()
  for _, s in ipairs(stacks(bankList)) do bank[s.id] = (bank[s.id] or 0) + s.n end
  for id, e in pairs(ns.Needs()) do
    local short = math.ceil(e.need - 1e-6) - haveOutsideBank(id)
    if short > 0 and (bank[id] or 0) > 0 then out[id] = math.min(short, bank[id]); any = true end
  end
  return any and out or nil, bank
end

-- every item a known craft uses (ForgeLedgerCrafts and the leveling recipes): { [id] = { [line] = true } }
local usesCache
local function reagentUses()
  if usesCache then return usesCache end
  usesCache = {}
  local function add(id, line)
    if not (id and line) then return end
    usesCache[id] = usesCache[id] or {}
    usesCache[id][line] = true
  end
  for _, r in ipairs(ForgeLedgerCrafts and ForgeLedgerCrafts.rows or {}) do
    for _, part in ipairs(ns.Parts(r)) do add(part.id, r.L) end
  end
  for line, p in pairs(ForgeLedgerData and ForgeLedgerData.profs or {}) do
    for _, rec in ipairs(p.recipes or {}) do
      for _, part in ipairs(ns.Parts(rec)) do add(part.id, line) end
    end
  end
  return usesCache
end

-- reagents in the bags beyond what's needed: { stack, ... } (whole stacks, never bound ones)
local function spareReagentStacks()
  local needs = ns.Needs()
  local keep = {}
  for id, e in pairs(needs) do keep[id] = math.ceil(e.need - 1e-6) end
  local out = {}
  for _, s in ipairs(stacks((ns.Containers()))) do
    if reagentUses()[s.id] and not s.info.isBound then
      local k = keep[s.id] or 0
      if k >= s.n then
        keep[s.id] = k - s.n
      else
        keep[s.id] = 0
        if k == 0 then out[#out + 1] = s end
      end
    end
  end
  return out
end

-- the alt who crafts with an item: the same-faction character with the highest skill in a
-- profession that uses it; nil when this character has that skill or better (it keeps them)
local function altFor(id)
  local lines = reagentUses()[id]
  if not lines then return nil end
  local me = ns.Me()
  local mySkill = -1
  for line in pairs(lines) do
    local s = me.profs and me.profs[line]
    if s and s > mySkill then mySkill = s end
  end
  local best, bestSkill = nil, mySkill
  for _, c in pairs(ns.acct().chars) do
    if c ~= me and c.faction == me.faction and c.profs and c.name then
      for line in pairs(lines) do
        local s = c.profs[line]
        if s and s > bestSkill then best, bestSkill = c.name, s end
      end
    end
  end
  return best
end

-- { [alt name] = { stack, ... } } of spare reagents to mail
local function toSend()
  local out, n = {}, 0
  for _, s in ipairs(spareReagentStacks()) do
    local alt = altFor(s.id)
    if alt then
      out[alt] = out[alt] or {}
      table.insert(out[alt], s)
      n = n + 1
    end
  end
  return n > 0 and out or nil, n
end

local function junk()
  local out, value = {}, 0
  for _, s in ipairs(stacks((ns.Containers()))) do
    if s.info.quality == 0 and not s.info.hasNoValue then
      out[#out + 1] = s
      local sell = select(11, (C_Item and C_Item.GetItemInfo or GetItemInfo)(s.id))
      value = value + (sell or 0) * s.n
    end
  end
  return out, value
end

-- vendor reagents short (counting the bank too): { { index, id, n, cost } }
local function toBuy()
  local out, total = {}, 0
  if not GetMerchantNumItems then return out, 0 end
  local needs = ns.Needs()
  for index = 1, GetMerchantNumItems() do
    local id = GetMerchantItemID and GetMerchantItemID(index)
    local e = id and needs[id]
    if e then
      local short = math.ceil(e.need - 1e-6) - haveOutsideBank(id) - ns.BankCount(id)
      if short > 0 then
        local price, stack
        if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
          local info = C_MerchantFrame.GetItemInfo(index)
          price, stack = info and info.price, info and info.stackCount
        else
          local _, _, p, st = GetMerchantItemInfo(index)
          price, stack = p, st
        end
        if price then
          local cost = price / math.max(1, stack or 1) * short
          out[#out + 1] = { index = index, id = id, n = short, cost = cost }
          total = total + cost
        end
      end
    end
  end
  return out, total
end

local function mailWaiting()
  local n = 0
  if not GetInboxNumItems then return 0 end
  for i = 1, GetInboxNumItems() do
    local _, _, _, _, money, cod, _, items = GetInboxHeaderInfo(i)
    if (cod or 0) == 0 and ((money or 0) > 0 or (items or 0) > 0) then n = n + 1 end
  end
  return n
end

-- ------------------------------------------------------------------ actions
local function takeWhatINeed()
  local take = toTake()
  if not take then return end
  local bags, bankList = ns.Containers()
  local steps = {}
  for _, s in ipairs(stacks(bankList)) do
    local want = take[s.id]
    if want and want > 0 then
      local n = math.min(want, s.n)
      take[s.id] = want - n
      steps[#steps + 1] = moveStep(s.bag, s.slot, s.id, n, bags)
    end
  end
  run("taking from the bank", steps)
end

local function putAway()
  local _, bankList = ns.Containers()
  local steps = {}
  for _, s in ipairs(spareReagentStacks()) do
    steps[#steps + 1] = moveStep(s.bag, s.slot, s.id, s.n, bankList)
  end
  run("putting reagents in the bank", steps)
end

-- what was asked of the mailbox and what came back, for finding refused mail (1.89.0): the last LOG lines are saved in
-- ForgeLedgerAccount.mailLog, "time|what|...". The requests are hooked, so other addons' show up too.
local LOG = 300
local mine = false                 -- the request being made is ours
local function mailLog(...)
  local l = ns.acct().mailLog
  if type(l) ~= "table" then l = {}; ns.acct().mailLog = l end
  local parts = { string.format("%.2f", GetTime()) }
  for k = 1, select("#", ...) do parts[#parts + 1] = tostring((select(k, ...))) end
  l[#l + 1] = table.concat(parts, "|")
  while #l > LOG do table.remove(l, 1) end
end
if hooksecurefunc then
  for _, name in ipairs({ "TakeInboxItem", "TakeInboxMoney", "AutoLootMailItem", "DeleteInboxItem", "CheckInbox" }) do
    if _G[name] then
      hooksecurefunc(name, function(i, a)
        pcall(function()
          if name == "CheckInbox" then mailLog(name); return end
          local _, _, sender, subject, money, cod, days, items, read = GetInboxHeaderInfo(i)
          local _, id, _, count = GetInboxItem(i, a or 1)
          mailLog(name, mine and "ours" or "other", i .. "/" .. GetInboxNumItems(), a or "-", id or "-", count or "-",
            money, cod, items, read, days, sender, subject)
        end)
      end)
    end
  end
end

-- take one thing out of mail i: "money", or the attachment in slot `what`. Auction invoices are recorded first, and
-- gold from players as income (not `again`, when a refused request is made once more). Items one at a time, as the
-- game's own Open All does; asked for again, all of the mail at once after marking it read (TSM's way).
local function takeThing(i, what, again)
  local _, _, sender, _, money, _, _, _, _, _, _, canReply = GetInboxHeaderInfo(i)
  ns.TakeInvoice(i)
  if what == "money" and not again and not GetInboxInvoiceInfo(i) and canReply and sender then
    ns.RecordMoney("income", "Money Transfer", money, sender)
  end
  mine = true
  local ok, err = pcall(function()
    if what == "money" then TakeInboxMoney(i)
    elseif again then
      if GetInboxText then GetInboxText(i) end
      AutoLootMailItem(i)
    else TakeInboxItem(i, what) end
  end)
  mine = false
  if not ok then error(err, 0) end
end

-- open (take everything from) each mail that `want(i)` accepts, last first; all of them without it; `only` = just
-- that one. Goes down the list once, a thing at a time, and waits for the answer before the next (1.88.0): looking for
-- the last full mail after every take asked for a mail again while the game still listed it, and the server answers
-- that with "Internal mail database error". From the end down, a mail that disappears doesn't move the ones to come.
local MAIL_WAIT, MAIL_RETRY = 6, 1                      -- s without any answer; pause after a refusal
local mailFailed, mailTaken = false, false              -- MAIL_FAILED / MAIL_SUCCESS since the last request
local function openAll(want, label, only)
  local function bagsFull()
    for _, bag in ipairs((ns.Containers())) do
      local f, family = C_Container.GetContainerNumFreeSlots(bag)
      if (family or 0) == 0 and (f or 0) > 0 then return false end
    end
    return true
  end
  local i = only or GetInboxNumItems()
  local got = {}                           -- what's done with in mail i (taken or refused): the list may lag behind
  local asked                              -- the request being waited for: { what, all = the whole mail at once, t }
  local tries, again, refused = 0, 0, 0
  local listed = GetInboxNumItems()        -- how many the list has once every mail emptied so far has left it
  local function next_() i, tries, asked, got = i - 1, 0, nil, {} end
  local function there(what)
    if what == "money" then return ((select(5, GetInboxHeaderInfo(i))) or 0) > 0 end
    local name, id = GetInboxItem(i, what)
    return (name or id) and true or false
  end
  local function thing()                   -- the next thing to take from mail i
    if not got.money and there("money") then return "money" end
    for a = ATTACHMENTS_MAX_RECEIVE or 16, 1, -1 do
      if not got[a] and there(a) then return a end
    end
  end
  local function finish()
    if refused > 0 and ns.say then
      ns.say(refused .. (refused == 1 and " thing" or " things") .. " in the mail couldn't be taken (the server refused); the rest is done.")
    end
    return true
  end
  run(label or "opening mail", { function()
    if C_Mail and C_Mail.IsCommandPending and C_Mail.IsCommandPending() then return false end
    local now, n = GetTime(), GetInboxNumItems()
    if asked then
      if n < listed then listed = n; next_()                            -- the mail is gone from the list
      elseif not mailFailed and ((mailTaken and not asked.all) or not there(asked.what)) then
        got[asked.what], asked, tries = true, nil, 0
        if not thing() then                                             -- that was the last of it
          if not got.refused then listed = listed - 1 end
          next_()
        end
      elseif mailFailed or now - asked.t > MAIL_WAIT then
        if tries >= 2 then
          refused, tries = refused + 1, 0
          got[asked.what], got.refused = true, true
        else again = now + MAIL_RETRY end
        mailFailed, asked = false, nil
        return false
      else return false end
    end
    if now < again then return false end
    if i > n then i, got, tries = n, {}, 0 end
    while i >= 1 and not (only and i < only) do
      local cod = select(6, GetInboxHeaderInfo(i))
      local what = (cod or 0) == 0 and (next(got) or not want or want(i)) and thing()
      if what then
        if what ~= "money" and bagsFull() then
          if ns.say then ns.say("bags are full; the rest of the mail stays.") end
          return finish()
        end
        tries, mailFailed, mailTaken = tries + 1, false, false
        asked = { what = what, all = tries > 1 and what ~= "money", t = now }
        takeThing(i, what, tries > 1)
        return false
      end
      next_()
    end
    return finish()
  end }, true, 0.05)      -- it waits for the server's answers itself
end

-- steps that mail `list` (bag stacks) to `to`, ATTACHMENTS_MAX_SEND a mail, and `money` with the first
local function mailSteps(steps, to, list, subject, money)
  local maxSend = ATTACHMENTS_MAX_SEND or 12
  local alt = to
  if #list == 0 and (money or 0) > 0 then list = { false } end   -- gold only: one mail, no items
  for first = 1, #list, maxSend do
      local batch = {}
      for k = first, math.min(#list, first + maxSend - 1) do batch[#batch + 1] = list[k] end
      local sent = false
      local cash = first == 1 and (money or 0) or 0
      steps[#steps + 1] = function()
        ClearSendMail()
        for _, s in ipairs(batch) do
          local info = s and slotInfo(s.bag, s.slot)
          if info and info.itemID == s.id and not info.isLocked then
            C_Container.PickupContainerItem(s.bag, s.slot)
            ClickSendMailItemButton()
          end
        end
        return true
      end
      steps[#steps + 1] = function()
        if C_Mail and C_Mail.IsCommandPending and C_Mail.IsCommandPending() then return false end
        if not sent then
          sent = true
          if SetSendMailCOD then SetSendMailCOD(0) end
          SetSendMailMoney(cash)
          SendMail(alt, subject, "")
          ns.sentAt = GetTime()
        end
        return true
      end
      -- the next mail waits for this one to go (MAIL_SEND_SUCCESS clears H.sentAt)
      steps[#steps + 1] = function()
        if ns.sentAt and GetTime() - ns.sentAt < 10 then return false end
        if ns.sentAt then error("the mail didn't go") end
        return true
      end
  end
  return steps
end

local function sendToAlts()
  local plan = toSend()
  if not plan then return end
  local steps = {}
  for alt, list in pairs(plan) do mailSteps(steps, alt, list, "Reagents from ForgeLedger") end
  run("sending reagents", steps, true)
end

-- for the mail window (Mail.lua)
ns.Mailing = {
  open = openAll,                                    -- (want(i), label, only)
  sendReagents = sendToAlts,
  reagentPlan = toSend,                              -- { [alt] = { stack } }, stacks
  send = function(to, list, subject, money, label)   -- bag stacks and/or copper to one character
    run(label or "sending mail", mailSteps({}, to, list, subject, money), true)
  end,
  stacks = stacks,
  busy = function() return jobName end,
  stop = stop,
}

local function sellJunk()
  local list = junk()
  local steps = {}
  for _, s in ipairs(list) do
    steps[#steps + 1] = function()
      local info = slotInfo(s.bag, s.slot)
      if not info or info.itemID ~= s.id then return true end
      if info.isLocked then return false end
      C_Container.UseContainerItem(s.bag, s.slot)
      return true
    end
  end
  run("selling junk", steps)
end

local function buyNeeds()
  local list = toBuy()
  local steps = {}
  for _, b in ipairs(list) do
    steps[#steps + 1] = function()
      local left = b.n
      local maxStack = GetMerchantItemMaxStack and GetMerchantItemMaxStack(b.index) or left
      while left > 0 do
        local n = math.min(left, math.max(1, maxStack))
        BuyMerchantItem(b.index, n)
        left = left - n
      end
      return true
    end
  end
  run("buying reagents", steps)
end

-- ------------------------------------------------------------------ the panel
local function button(parent, onClick)
  local b = CreateFrame("Button", nil, parent, "BackdropTemplate")
  b:SetHeight(24)
  b:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  b:SetBackdropColor(C.sel[1], C.sel[2], C.sel[3])
  b:SetBackdropBorderColor(C.gold[1], C.gold[2], C.gold[3])
  b.label = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  b.label:SetPoint("CENTER")
  b:SetScript("OnClick", function(self) if self.enabled then onClick() end end)
  function b:SetUsable(on)
    self.enabled = on
    self:SetAlpha(on and 1 or 0.45)
  end
  return b
end

local function build()
  H = CreateFrame("Frame", "ForgeLedgerHelper", UIParent, "BackdropTemplate")
  H:SetSize(230, 60)
  H:SetFrameStrata("HIGH")
  H:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  H:SetBackdropColor(C.bg[1], C.bg[2], C.bg[3], 0.96)
  H:SetBackdropBorderColor(C.border[1], C.border[2], C.border[3])
  H:SetMovable(true); H:EnableMouse(true); H:SetClampedToScreen(true)
  H:RegisterForDrag("LeftButton")
  H:SetScript("OnDragStart", function(self) self:StartMoving() end)
  H:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local x, y = self:GetLeft(), self:GetTop()
    ns.opts().helperPos = { x, y }
  end)
  local bar = H:CreateTexture(nil, "ARTWORK")
  bar:SetColorTexture(C.gold[1], C.gold[2], C.gold[3])
  bar:SetPoint("TOPLEFT", 10, -10); bar:SetSize(3, 16)
  H.title = H:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  H.title:SetPoint("LEFT", bar, "RIGHT", 8, 0)
  H.title:SetTextColor(0.95, 0.89, 0.7)
  H.title:SetText("ForgeLedger")
  H.status = H:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  H.status:SetPoint("TOPLEFT", 12, -32); H.status:SetPoint("RIGHT", -12, 0)
  H.status:SetJustifyH("LEFT"); H.status:SetWordWrap(true)
  H.status:SetTextColor(C.muted[1], C.muted[2], C.muted[3])
  H.buttons = {}
  for i = 1, 3 do
    local b = button(H, function() if H.actions[i] then H.actions[i]() end end)
    b:SetPoint("LEFT", 10, 0); b:SetPoint("RIGHT", -10, 0)
    b:SetScript("OnEnter", function(self)
      if not self.tip then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine(self.label:GetText(), 1, 0.82, 0)
      GameTooltip:AddLine(self.tip, 0.8, 0.8, 0.8, true)
      GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    H.buttons[i] = b
  end
  H.actions = {}
  H:Hide()
end

-- where it sits: where it was dragged to, else beside the open window
local function place()
  local pos = ns.opts().helperPos
  H:ClearAllPoints()
  if type(pos) == "table" and pos[1] then
    H:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", pos[1], pos[2])
    return
  end
  local anchor
  for _, name in ipairs({ "BankFrame", "MailFrame", "MerchantFrame", "ProfessionsFrame", "TradeSkillFrame" }) do
    local f = _G[name]
    if f and f.IsShown and f:IsShown() then anchor = f; break end
  end
  if anchor then H:SetPoint("TOPLEFT", anchor, "TOPRIGHT", 12, 0) else H:SetPoint("LEFT", UIParent, "LEFT", 40, 80) end
end

local function rows()
  local out = {}
  if ctx.bank then
    local take = toTake()
    local nTake = 0
    for _, n in pairs(take or {}) do nTake = nTake + n end
    out[#out + 1] = { label = take and ("Take what I need (" .. nTake .. ")") or "Nothing needed from the bank",
      usable = take ~= nil, action = takeWhatINeed,
      tip = "Moves to your bags the reagents your crafting queue and leveling route still need (spares included), "
        .. "after what's in your bags and the mail." }
    local spare = spareReagentStacks()
    out[#out + 1] = { label = #spare > 0 and ("Put away spare reagents (" .. #spare .. " stacks)") or "No spare reagents",
      usable = #spare > 0, action = putAway,
      tip = "Puts into the bank the reagent stacks your queue and route don't need." }
  end
  if ctx.mail and not (ns.MailWindowShown and ns.MailWindowShown()) then
    local n = mailWaiting()
    out[#out + 1] = { label = n > 0 and ("Open all mail (" .. n .. ")") or "No mail to open",
      usable = n > 0, action = function() openAll() end,
      tip = "Takes the gold and items from every mail (not cash on delivery). Auction sales go into your history first." }
    local plan, stacksN = toSend()
    local names = {}
    for alt in pairs(plan or {}) do names[#names + 1] = alt end
    out[#out + 1] = { label = plan and ("Send reagents to " .. table.concat(names, ", ") .. " (" .. stacksN .. ")")
        or "No reagents for your alts",
      usable = plan ~= nil, action = sendToAlts,
      tip = "Mails each spare reagent to the character with the highest skill in a profession that uses it, "
        .. "when that's higher than this character's. What your own queue and route need stays." }
  end
  if ctx.merchant then
    local list, value = junk()
    out[#out + 1] = { label = #list > 0 and ("Sell junk (" .. ns.Money(value) .. ")") or "No junk",
      usable = #list > 0, action = sellJunk, tip = "Sells every gray item in your bags." }
    local buy, total = toBuy()
    local n = 0
    for _, b in ipairs(buy) do n = n + b.n end
    out[#out + 1] = { label = #buy > 0 and ("Buy what I need (" .. n .. ", " .. ns.Money(total) .. ")")
        or "Nothing to buy here",
      usable = #buy > 0, action = buyNeeds,
      tip = "Buys the reagents this vendor sells that your queue and leveling route still need, after your bags, "
        .. "mail and bank." }
  end
  local q = ns.WindowOpen and ns.WindowOpen() and ns.QueueRows and ns.QueueRows() or {}
  local nq = 0
  for _, r in ipairs(q) do nq = nq + r.n end
  if nq > 0 then
    out[#out + 1] = { label = "Craft next in the queue (" .. nq .. " left)",
      usable = true, action = function() ns.CraftNext() end,
      tip = "Crafts the most profitable queued item this profession can make with your bags, as many as are queued. "
        .. "Add crafts on the Crafts page of the ForgeLedger window." }
  end
  return out
end

function ns.RefreshHelper()
  if not H then build() end
  local list = (ns.opts().helper ~= false) and rows() or {}
  if #list == 0 then H:Hide(); return end
  if not H:IsShown() then place() end
  H.status:SetText(job and ("Busy: " .. jobName .. "...") or "")
  local y = job and -50 or -34
  for i, b in ipairs(H.buttons) do
    local r = list[i]
    if r then
      b.label:SetText(r.label)
      b.tip = r.tip
      b:SetUsable(r.usable and not job)
      H.actions[i] = r.action
      b:ClearAllPoints()
      b:SetPoint("TOPLEFT", 10, y); b:SetPoint("RIGHT", -10, 0)
      y = y - 28
      b:Show()
    else
      b:Hide()
    end
  end
  H:SetHeight(-y + 8)
  H:Show()
end
local refreshHelper = ns.RefreshHelper
function ns.RefreshHelper()
  refreshHelper()
  if ns.RefreshMail then pcall(ns.RefreshMail) end
end
ns.RefreshQueueHelper = function() pcall(ns.RefreshHelper) end

-- the mailbox closed (Mail.lua sees the game's frame hide)
function ns.MailClosed()
  if not ctx.mail then return end
  ctx.mail = false
  if jobMail then stop() end
  pcall(ns.RefreshHelper)
end

local f = CreateFrame("Frame")
for _, e in ipairs({ "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "MAIL_SHOW", "MAIL_CLOSED", "MAIL_INBOX_UPDATE",
                     "MAIL_SEND_SUCCESS", "MAIL_SUCCESS", "MAIL_FAILED", "UI_ERROR_MESSAGE", "MERCHANT_SHOW", "MERCHANT_CLOSED", "BAG_UPDATE_DELAYED",
                     "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" }) do
  pcall(f.RegisterEvent, f, e)
end
f:SetScript("OnEvent", function(_, event, arg, arg2)
  if event == "UI_ERROR_MESSAGE" then      -- (type, text): logged while the mailbox is open, nothing else to do
    if ctx.mail then pcall(mailLog, "error", arg, arg2) end
    return
  end
  event = ns.Interaction(event, arg)
  if not event then return end
  if event == "MAIL_SHOW" or event == "MAIL_SUCCESS" or event == "MAIL_FAILED" then
    pcall(mailLog, event, arg, arg2, event == "MAIL_SHOW" and date("%d %H:%M:%S") or nil)
  end
  if event == "BANKFRAME_OPENED" then ctx.bank = true
  elseif event == "BANKFRAME_CLOSED" then ctx.bank = false; if jobName == "taking from the bank" or jobName == "putting reagents in the bank" then stop() end
  elseif event == "MAIL_SHOW" then ctx.mail = true
  elseif event == "MAIL_CLOSED" then ctx.mail = false; if jobMail then stop() end
  elseif event == "MERCHANT_SHOW" then ctx.merchant = true
  elseif event == "MERCHANT_CLOSED" then ctx.merchant = false; if jobName == "selling junk" or jobName == "buying reagents" then stop() end
  elseif event == "MAIL_SEND_SUCCESS" then ns.sentAt = nil
  elseif event == "MAIL_SUCCESS" then mailTaken = true
  elseif event == "MAIL_FAILED" then
    mailFailed = true
    if jobMail and ns.sentAt then ns.sentAt = nil; stop(); ClearSendMail(); if ns.say then ns.say("a mail failed; sending stopped.") end end
  end
  if H and H.pending then return end
  -- once things settle (bag updates come in bursts)
  if H then H.pending = true end
  C_Timer.After(0.3, function()
    if H then H.pending = false end
    pcall(ns.RefreshHelper)
  end)
end)
