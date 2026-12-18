-- The cheapest way to level a profession, from the data the ForgeLedger app writes into Data.lua.
--
-- For every rank cap (75, 150, 225, 300) the app worked out, at today's prices, the best next step from every
-- skill below it: "craft recipe r from skill a to b". Following that chain from the character's own skill gives
-- the same route as the app's Leveling tab. Crafts count the expected misses: orange always gives a point, from
-- yellow to gray the chance falls, (gray - skill) / (gray - yellow), plus 4% per Working Overtime point.

local _, ns = ...

ns.TARGETS = { 75, 150, 225, 300 }

local parsed = {}   -- [line .. ":" .. overtime .. ":" .. target] = { [a] = { r, b } }

-- routes[overtime][target]: the app writes one set per Working Overtime rank (0-5)
local function chain(line, target, ot)
  local key = line .. ":" .. ot .. ":" .. target
  if parsed[key] then return parsed[key] end
  local p = ForgeLedgerData and ForgeLedgerData.profs and ForgeLedgerData.profs[line]
  local byOt = p and p.routes and p.routes[ot]
  local text = type(byOt) == "table" and byOt[target] or nil
  if not text then return nil end
  local out, a = {}, 1
  for cell in (text .. ","):gmatch("([^,]*),") do
    local r, b = cell:match("^(%d+):(%d+)$")
    if r then out[a] = { tonumber(r), tonumber(b) } end
    a = a + 1
  end
  parsed[key] = out
  return out
end

function ns.Chance(skill, rec, overtime)
  local y, x = rec.y, rec.x
  if not (y and x) then return 1 end
  if skill >= x then return 0 end
  if skill < y or x <= y then return 1 end
  local bonus = math.max(0, math.min(5, overtime or 0)) * 0.04
  return math.min(1, (x - skill) / (x - y) + bonus)
end

-- "id:n:unit:src;..." -> { { id, n, unit, src } }
function ns.Parts(rec)
  if rec._parts then return rec._parts end
  local out = {}
  for id, n, unit, src in (rec.p or ""):gmatch("(%d+):([%d%.]+):(%d+):(%a*)") do
    out[#out + 1] = { id = tonumber(id), n = tonumber(n), unit = tonumber(unit), src = src }
  end
  rec._parts = out
  return out
end

function ns.ItemName(id)
  local n = ForgeLedgerData and ForgeLedgerData.items and ForgeLedgerData.items[id]
  if n then return n end
  local name = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or (GetItemInfo and GetItemInfo(id))
  return name or ("Item " .. id)
end

-- Ranks to train on the way: each one lifts the cap of the one before it, so it's needed when that cap is at
-- or above your skill and below the target.
local function ranksNeeded(ranks, start, target)
  local out, prev = {}, 75
  for _, r in ipairs(ranks or {}) do
    if start <= prev and prev < target then
      out[#out + 1] = { name = r.name, at = r.at, cap = r.cap, cost = r.cost, prevCap = prev }
    end
    prev = r.cap
  end
  return out
end

-- -> { steps = { { rec, from, to, crafts, n, cost } }, ranks, shopping = { { id, qty, unit, src } }, reagents,
--      learn, rankFees, total, crafts, stuckAt } or nil, why
function ns.Route(line, start, target, ot)
  local data = ForgeLedgerData
  if not data then return nil, "No data from the ForgeLedger app yet. Open the app, then /reload." end
  local p = data.profs and data.profs[line]
  if not p then return nil, "The app has no leveling data for this profession." end
  ot = math.max(0, math.min(5, ot or data.overtime or 0))
  local ch = chain(line, target, ot)
  if not ch then return nil, "No route to " .. target .. ". Update the ForgeLedger app, then /reload." end
  local steps, a = {}, math.max(1, start)
  local stuckAt
  while a < target do
    local c = ch[a]
    if not c then stuckAt = a; break end
    local rec, b = p.recipes[c[1]], c[2]
    local last = steps[#steps]
    if last and last.rec == rec and last.to == a then
      last.to = b
    else
      last = { rec = rec, from = a, to = b, crafts = 0 }
      steps[#steps + 1] = last
    end
    for s = a, b - 1 do
      local chance = ns.Chance(s, rec, ot)
      last.crafts = last.crafts + (chance > 0 and 1 / chance or 0)
    end
    a = b
  end
  local shop, byId = {}, {}
  local reagents, learn, crafts = 0, 0, 0
  for _, st in ipairs(steps) do
    st.n = math.ceil(st.crafts - 1e-9)
    st.cost = st.crafts * (st.rec.e or 0)
    learn = learn + (st.rec.c or 0)
    crafts = crafts + st.n
    for _, part in ipairs(ns.Parts(st.rec)) do
      local s = byId[part.id]
      if not s then
        s = { id = part.id, qty = 0, unit = part.unit, src = part.src }
        byId[part.id] = s
        shop[#shop + 1] = s
      end
      s.qty = s.qty + part.n * st.n
    end
  end
  for _, s in ipairs(shop) do reagents = reagents + s.qty * s.unit end
  table.sort(shop, function(x, y) return x.qty * x.unit > y.qty * y.unit end)
  local ranks = ranksNeeded(p.ranks, start, target)
  local rankFees = 0
  for _, r in ipairs(ranks) do rankFees = rankFees + (r.cost or 0) end
  return { steps = steps, ranks = ranks, shopping = shop, reagents = reagents, learn = learn, rankFees = rankFees,
           total = reagents + learn + rankFees, crafts = crafts, stuckAt = stuckAt, left = p.left or 0 }
end

-- Working Overtime, from the character's Legacy Professions tree (a trait tree: Blizzard's
-- Constants.LegacyConsts.LEGACY_TREE_PROFESSIONS_ID = 1187; the perk is node 110290, spell 1225451).
-- -> rank 0-5, or nil when the game doesn't say (no Legacy tree yet, or the API changed)
local LEGACY_PROFESSIONS_TREE, OVERTIME_NODE, OVERTIME_SPELL = 1187, 110290, 1225451

local function nodeSpell(configID, info)
  for _, entryID in ipairs(info.entryIDs or {}) do
    local entry = C_Traits.GetEntryInfo(configID, entryID)
    local def = entry and entry.definitionID and C_Traits.GetDefinitionInfo(entry.definitionID)
    if def and def.spellID then return def.spellID end
  end
end

function ns.ReadOvertime()
  if not (C_Traits and C_Traits.GetConfigIDByTreeID and C_Traits.GetNodeInfo) then return nil end
  local ok, rank = pcall(function()
    local tree = (Constants and Constants.LegacyConsts and Constants.LegacyConsts.LEGACY_TREE_PROFESSIONS_ID)
      or LEGACY_PROFESSIONS_TREE
    local configID = C_Traits.GetConfigIDByTreeID(tree)
    if not configID then return nil end
    local info = C_Traits.GetNodeInfo(configID, OVERTIME_NODE)
    if info and info.ID and info.ID ~= 0 and nodeSpell(configID, info) == OVERTIME_SPELL then
      return info.activeRank
    end
    -- the node was renumbered: find the perk by its spell
    for _, nodeID in ipairs(C_Traits.GetTreeNodes(tree) or {}) do
      local n = C_Traits.GetNodeInfo(configID, nodeID)
      if n and nodeSpell(configID, n) == OVERTIME_SPELL then return n.activeRank end
    end
    return 0   -- the tree is there and the perk isn't bought
  end)
  if ok and type(rank) == "number" then return math.max(0, math.min(5, rank)) end
  return nil
end

-- the character's professions: { [skill line] = { name, skill, max } }, and how many of the two
-- primary slots are open. GetProfessions() gives prof1, prof2 (the primary slots, nil when
-- empty), archaeology, fishing, cooking, first aid.
function ns.MyProfessions()
  local out = {}
  if not GetProfessions then return out, 0 end
  local slots = { GetProfessions() }
  local open = (slots[1] and 0 or 1) + (slots[2] and 0 or 1)
  for i = 1, 6 do
    local id = slots[i]
    if id then
      local name, _, level, maxLevel, _, _, line = GetProfessionInfo(id)
      if line then out[line] = { name = name, skill = level or 0, max = maxLevel or 0 } end
    end
  end
  return out, open
end

-- 12345 copper -> "1g 23s" (as the app writes money)
function ns.Money(c)
  c = math.floor((c or 0) + 0.5)
  local g, s, cc = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
  if g > 0 then return string.format("%dg %02ds", g, s) end
  if s > 0 then return string.format("%ds %02dc", s, cc) end
  return cc .. "c"
end
