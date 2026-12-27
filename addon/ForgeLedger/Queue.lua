-- The crafting queue (per character, ForgeLedgerOptions.queue = { [product item id] = crafts }), and
-- what the character needs: the queue's reagents plus the kept (or last shown) leveling routes'. The
-- bank, mail and vendor helpers (Helpers.lua) and the Queue page work from these.
--
-- Crafting goes through the open profession window, as TSM does on Forever: the window's recipes
-- (C_TradeSkillUI.GetAllRecipeIDs) are matched to the item they make (GetRecipeSchematic), and
-- "Craft next" calls C_TradeSkillUI.CraftRecipe from the button's click. Every successful cast of a
-- queued recipe takes one off the queue, whether it came from the button or the profession window.

local _, ns = ...

local function opts() return ns.opts and ns.opts() or {} end

function ns.Queue()
  local o = opts()
  if type(o.queue) ~= "table" then o.queue = {} end
  return o.queue
end

-- the app's craft row for an item (the most profitable, when several recipes make it)
local byItem
function ns.CraftRow(id)
  if not byItem then
    byItem = {}
    for _, r in ipairs(ForgeLedgerCrafts and ForgeLedgerCrafts.rows or {}) do
      local old = byItem[r.i]
      if not old or (r.pr or -math.huge) > (old.pr or -math.huge) then byItem[r.i] = r end
    end
  end
  return byItem[id]
end

function ns.QueueAdd(id, n)
  local q = ns.Queue()
  q[id] = math.max(0, (q[id] or 0) + (n or 1))
  if q[id] == 0 then q[id] = nil end
  if ns.Refresh then ns.Refresh() end
end

function ns.QueueSet(id, n)
  ns.Queue()[id] = (n and n > 0) and n or nil
  if ns.Refresh then ns.Refresh() end
end

function ns.QueueClear()
  opts().queue = {}
  if ns.Refresh then ns.Refresh() end
end

function ns.BagCount(id)
  if C_Item and C_Item.GetItemCount then return C_Item.GetItemCount(id) or 0 end
  return GetItemCount and GetItemCount(id) or 0
end

-- the last bank count seen for this character
function ns.BankCount(id)
  local me = ns.Me and ns.Me()
  return me and me.bank and me.bank[id] or 0
end

-- the queue's rows, most profitable first: { { id, n, row, canMake } }
function ns.QueueRows()
  local out = {}
  for id, n in pairs(ns.Queue()) do
    local row = ns.CraftRow(id)
    local can = math.huge
    for _, part in ipairs(row and ns.Parts(row) or {}) do
      if part.n > 0 then can = math.min(can, math.floor(ns.BagCount(part.id) / part.n)) end
    end
    out[#out + 1] = { id = id, n = n, row = row, canMake = row and (can == math.huge and n or can) or 0 }
  end
  table.sort(out, function(a, b)
    local pa, pb = a.row and a.row.pr or -math.huge, b.row and b.row.pr or -math.huge
    if pa ~= pb then return pa > pb end
    return a.id < b.id
  end)
  return out
end

-- what the character needs in hand: { [id] = { need, unit, src } } for the queue and, per profession,
-- the kept route (or, without one, the route last shown), spares included
function ns.Needs(noRoutes)
  local out = {}
  local function add(id, n, unit, src)
    local e = out[id]
    if not e then e = { need = 0, unit = unit or 0, src = src }; out[id] = e end
    e.need = e.need + n
  end
  for _, q in ipairs(ns.QueueRows()) do
    for _, part in ipairs(q.row and ns.Parts(q.row) or {}) do add(part.id, part.n * q.n, part.unit, part.src) end
  end
  if not noRoutes and ns.Route then
    local mine = ns.MyProfessions()
    local o = opts()
    local ot = ns.ReadOvertime and ns.ReadOvertime() or (ForgeLedgerData and ForgeLedgerData.overtime) or 0
    for line, p in pairs(mine) do
      local lock = ns.Lock and ns.Lock(line, p.skill)
      local plan = lock or (type(o.shown) == "table" and o.shown[line])
      if type(plan) == "table" and plan.steps and (plan.target or 0) > p.skill then
        local route = ns.Route(line, p.skill, plan.target, ot, plan)
        for _, s in ipairs(route and route.shopping or {}) do add(s.id, math.ceil(s.qty - 1e-6), s.unit, s.src) end
      end
    end
  end
  return out
end

-- ------------------------------------------------------------------ the open profession window
local recipeFor = {}     -- [product item id] = recipe spell id, in the open window
local itemFor = {}       -- [recipe spell id] = product item id (kept after the window closes)

local function readWindow()
  wipe(recipeFor)
  if not (C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs) then return end
  local ok, ids = pcall(C_TradeSkillUI.GetAllRecipeIDs)
  if not ok or type(ids) ~= "table" then return end
  for _, spell in ipairs(ids) do
    local info = C_TradeSkillUI.GetRecipeInfo(spell)
    if info and info.learned then
      local okS, sch = pcall(C_TradeSkillUI.GetRecipeSchematic, spell, false)
      local item = okS and sch and sch.outputItemID
      if item then
        recipeFor[item] = spell
        itemFor[spell] = item
      end
    end
  end
end

-- ------------------------------------------------------------------ opening a recipe (owner's ask, 1.62.0)
-- Clicking a recipe on the Leveling page selects it in the profession window, opening the right profession first.
-- C_TradeSkillUI.OpenRecipe is the game's own request (Blizzard's code does the selecting, so its list isn't tainted).
local function openLine()
  local ok, info = pcall(C_TradeSkillUI.GetBaseProfessionInfo)
  return ok and type(info) == "table" and info.professionID or nil
end

ns.OpenLine = openLine

local function windowShown()
  for _, name in ipairs({ "ProfessionsFrame", "TradeSkillFrame" }) do
    local w = _G[name]
    if w and w:IsVisible() then
      return not (w.BookPage and w.BookPage:IsShown())      -- Forever's overview page shows no recipes
    end
  end
  return false
end

-- the recipe's spell in the open window: by its spell, what it makes, or its name
local function findRecipe(rec)
  local ok, ids = pcall(C_TradeSkillUI.GetAllRecipeIDs)
  if not ok or type(ids) ~= "table" then return rec.s, nil end
  local named, namedInfo
  for _, spell in ipairs(ids) do
    local info = C_TradeSkillUI.GetRecipeInfo(spell)
    if spell == rec.s then return spell, info end
    if info and info.name == rec.n and not named then named, namedInfo = spell, info end
  end
  if named then return named, namedInfo end
  local made = rec.i and rec.i > 0 and recipeFor[rec.i]
  return made or rec.s, made and C_TradeSkillUI.GetRecipeInfo(made) or nil
end

local function selectRecipe(rec)
  local api = C_TradeSkillUI
  local spell, info = findRecipe(rec)
  if info and not info.learned and ns.say then
    ns.say(rec.n .. ": not learned yet" .. ((rec.h or "") ~= "" and (" (" .. rec.h .. ")") or "") .. ".")
  end
  if spell and api.OpenRecipe then
    -- Forever's window sits on no expansion line, and the game then holds the answer back until the next list
    -- update (found by EllesmereUI); choosing the recipe's own line first opens it at once
    pcall(function()
      if api.GetProfessionChildSkillLineID and api.SetProfessionChildSkillLineID and api.GetProfessionInfoByRecipeID
         and api.GetProfessionChildSkillLineID() == 0 then
        local own = api.GetProfessionInfoByRecipeID(spell)
        local line = own and own.parentProfessionID and own.professionID
        if line and line ~= 0 then api.SetProfessionChildSkillLineID(line) end
      end
    end)
    if pcall(api.OpenRecipe, spell) then return end
  end
  -- no such request, or an unknown recipe: type its name in the window's search box
  local w = ProfessionsFrame
  local box = w and w.CraftingPage and w.CraftingPage.RecipeList and w.CraftingPage.RecipeList.SearchBox
  if box and pcall(box.SetText, box, rec.n) then return end
  if ns.say then ns.say("couldn't find " .. rec.n .. " in the profession window.") end
end

local opening = 0
function ns.OpenRecipe(line, rec)
  if not (rec and C_TradeSkillUI) then return end
  local mine = ns.MyProfessions()[line]
  if not mine then
    if ns.say then ns.say("this character doesn't have the profession for " .. rec.n .. ".") end
    return
  end
  opening = opening + 1
  if windowShown() and openLine() == line then return selectRecipe(rec) end
  if InCombatLockdown and InCombatLockdown() then
    if ns.say then ns.say("can't open the profession window in combat.") end
    return
  end
  if not C_TradeSkillUI.OpenTradeSkill or not pcall(C_TradeSkillUI.OpenTradeSkill, line) then
    if ns.say then ns.say("open " .. (mine.name or "the profession") .. " first, then click " .. rec.n .. " again.") end
    return
  end
  -- the recipes arrive a moment after the window
  local this, tries = opening, 0
  local function wait()
    if this ~= opening then return end        -- another recipe was clicked meanwhile
    tries = tries + 1
    local ok, ids = pcall(C_TradeSkillUI.GetAllRecipeIDs)
    if windowShown() and openLine() == line and ok and type(ids) == "table" and #ids > 0 then return selectRecipe(rec) end
    if tries < 15 then C_Timer.After(0.2, wait)
    elseif ns.say then ns.say("open " .. (mine.name or "the profession") .. " first, then click " .. rec.n .. " again.") end
  end
  C_Timer.After(0.2, wait)
end

function ns.WindowOpen()
  return next(recipeFor) ~= nil
end

-- craft the most profitable queued item this window can make with what's in the bags. Must run
-- from a click (the game wants a key or mouse press for each craft call).
function ns.CraftNext()
  if not ns.WindowOpen() then
    if ns.say then ns.say("open the profession window first.") end
    return
  end
  for _, q in ipairs(ns.QueueRows()) do
    local spell = recipeFor[q.id]
    if spell then
      local info = C_TradeSkillUI.GetRecipeInfo(spell)
      local can = info and info.numAvailable or q.canMake
      local n = math.min(q.n, can or 0)
      if n > 0 then
        C_TradeSkillUI.CraftRecipe(spell, n)
        return
      end
    end
  end
  if ns.say then ns.say("nothing in the queue can be made here right now (another profession, or reagents missing).") end
end

local f = CreateFrame("Frame")
for _, e in ipairs({ "TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_CLOSE", "UNIT_SPELLCAST_SUCCEEDED" }) do
  pcall(f.RegisterEvent, f, e)
end
f:SetScript("OnEvent", function(_, event, unit, _, spell)
  pcall(function()
    if event == "TRADE_SKILL_SHOW" or event == "TRADE_SKILL_LIST_UPDATE" then
      readWindow()
      if ns.RefreshQueueHelper then ns.RefreshQueueHelper() end
    elseif event == "TRADE_SKILL_CLOSE" then
      wipe(recipeFor)
      if ns.RefreshQueueHelper then ns.RefreshQueueHelper() end
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" and unit == "player" then
      local item = itemFor[spell]
      local q = ns.Queue()
      if item and q[item] then
        q[item] = q[item] - 1
        if q[item] <= 0 then q[item] = nil end
        C_Timer.After(0.3, function()
          if ns.Refresh then ns.Refresh() end
          if ns.RefreshQueueHelper then ns.RefreshQueueHelper() end
        end)
      end
    end
  end)
end)
