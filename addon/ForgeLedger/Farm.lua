-- Farming (owner's ask, 1.43.0: Kiwi Farm's features in ForgeLedger, after moving from Auctionator left Kiwi
-- Farm valuing loot at the vendor price; it only reads Auctionator / TSM / Aux / RECrystallize / Goldwright).
-- A session tracker as Kiwi Farm has: gold looted (cash), the value of looted items, quest gold, gold an hour,
-- mobs killed, items looted, XP an hour, instances entered and reset (Forever's 5 an hour and 30 a day), loot
-- in chat with its value; per session, per day, per zone and in total. Items are valued as Kiwi Farm did with
-- its default sources (the higher of the vendor and the auction price), with ForgeLedger's price for the auction.
--
-- Kept in ForgeLedgerAccount.farm (account-wide, as Kiwi Farm's profile): total, days["YYYY/MM/DD"] (30 days),
-- zones[zone]; each a record { cash, items, quests, vendor, mobs, n, xp, dur, loot = { [id] = { n, value } } }.
-- The session is per character, in ForgeLedgerOptions.farm: { s = record, on, paused, last, act, zone, ... }.
-- Kiwi Farm's own history is copied in once while it is loaded (acct().farmKiwi = when).
--
-- Counting (owner's ask, 1.44.0): only between Start and End, both by hand; the clock runs all that time (Pause
-- stops it, and it pauses by itself at every full hour: owner's ask, 1.75.0). End saves the session in ForgeLedgerDB.farm with what the app needs to file it under a grind spot
-- (fl/grind.py): drops with their value then, vendor price and item class, mobs killed by name, sub-zones,
-- gathering / fishing casts and instances. The app takes them like the scans (collect), then they go here.
--
-- Sources (owner's ask, 1.55.0): what each mob, vein, herb, chest or fishing spot dropped, from the loot window
-- (GetLootSourceInfo gives the corpse or node behind every slot), in s.src; see "what dropped what" below.

--
-- Consumables (owner's ask, 1.60.0): what's used up between Start and End is a cost at its price then (spent, used in
-- every record), taken off the total and gold an hour; see "consumables used" below.

local _, ns = ...

local DAYS = 30
local HOUR_MAX, DAY_MAX = 5, 30   -- Forever's instance limits per character
local issecret = issecretvalue or function() return false end
local canaccess = canaccessvalue or function() return true end

-- ------------------------------------------------------------------ item values
-- what an item is worth: the higher of the vendor price and ForgeLedger's auction price (the app's price, else
-- the cheapest listing at the latest in-game read). Poor (gray) items: the vendor price.
local GetInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
function ns.ItemValue(id)
  if not id then return 0, 0, nil end
  local _, _, q, _, _, _, _, _, _, _, sell = GetInfo(id)
  local vendor = sell or 0
  if q == 0 then return vendor, vendor, nil end
  local ah
  local p = ForgeLedgerPrices and ForgeLedgerPrices.items and ForgeLedgerPrices.items[id]
  if p then ah = tonumber(p:match("^([^:]*)")) end
  if not ah and ns.LiveMin then ah = (ns.LiveMin(id)) end
  if not q and C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
  return math.max(vendor, ah or 0), vendor, ah
end

-- the worth of { [id] = count }: total, at vendor. bound = { [id] = how many of them are soulbound }: nobody can buy
-- those, so they're worth what a vendor pays (owner's ask, 1.97.0: an equipped Destiny counted at its auction price)
function ns.WorthOf(counts, bound)
  local total, vend = 0, 0
  for id, n in pairs(counts or {}) do
    local v, vd = ns.ItemValue(id)
    local b = math.min(n, bound and bound[id] or 0)
    total = total + v * (n - b) + vd * b
    vend = vend + vd * n
  end
  return total, vend
end

-- ------------------------------------------------------------------ records
local function newRec() return { cash = 0, items = 0, quests = 0, vendor = 0, mobs = 0, n = 0, xp = 0, dur = 0, spent = 0, loot = {}, used = {} } end

local function store()
  local a = ns.acct and ns.acct() or {}
  local f = a.farm
  if type(f) ~= "table" then f = {}; a.farm = f end
  f.total = f.total or newRec()
  f.days = f.days or {}
  f.zones = f.zones or {}
  return f
end

local function o()
  local opt = ns.opts and ns.opts() or {}
  local f = opt.farm
  if type(f) ~= "table" then f = {}; opt.farm = f end
  f.s = f.s or newRec()
  f.inst = f.inst or {}           -- instances entered: { zone, t, reset }, newest last
  f.dirty = f.dirty or {}         -- [zone] = true while entered and not reset
  if f.meter == nil then f.meter = true end
  if f.notify == nil then f.notify = 0 end
  return f
end

local function dayKey(t) return date("%Y/%m/%d", t or time()) end

local function dayRec()
  local f = store()
  local k = dayKey()
  local r = f.days[k]
  if not r then
    r = newRec(); f.days[k] = r
    local oldest = dayKey(time() - DAYS * 86400)
    for key in pairs(f.days) do if key < oldest then f.days[key] = nil end end
  end
  return r
end

local zoneName = ""
local function zoneRec()
  if zoneName == "" then return nil end
  local f = store()
  f.zones[zoneName] = f.zones[zoneName] or newRec()
  return f.zones[zoneName]
end

local function recs()
  return { o().s, dayRec(), store().total, zoneRec() }
end

-- ------------------------------------------------------------------ the clock
-- time counted so far comes into every record; `last` = up to when it was counted. At every full hour of the session
-- the clock pauses itself, on the hour exactly; Start goes on
local HOUR = 3600
local hourUp
local function credit()
  local f = o()
  local now = time()
  local full
  if f.on and f.last then
    local el = now - f.last
    if el > 0 and el < HOUR then
      local dur = f.s.dur or 0
      local mark = (math.floor(dur / HOUR) + 1) * HOUR
      if dur + el >= mark then el, full = mark - dur, mark / HOUR end
      for _, r in ipairs(recs()) do r.dur = (r.dur or 0) + el end
    end
  end
  f.last = now
  if full then
    f.on, f.paused = false, true
    hourUp(full)
  end
end

-- counting only while a session is on (started by hand)
local function activity()
  local f = o()
  if not f.on then return false end
  credit()
  return f.on                                    -- the hour may have just filled up
end

-- where it happened (sub-zone and zone counts, for the app to name the spot)
local function where()
  local s = o().s
  s.subs, s.zones = s.subs or {}, s.zones or {}
  local sub = GetSubZoneText and GetSubZoneText() or ""
  if sub ~= "" then s.subs[sub] = (s.subs[sub] or 0) + 1 end
  if zoneName ~= "" then s.zones[zoneName] = (s.zones[zoneName] or 0) + 1 end
end

local function refresh()
  if ns.RefreshMeter then ns.RefreshMeter() end
  if ns.RefreshFarmPage then ns.RefreshFarmPage() end
end

function hourUp(n)
  if ns.say then
    ns.say(string.format("farming clock paused at %d hour%s. End saves the session; Start goes on counting.", n, n == 1 and "" or "s"))
  end
  if PlaySound and SOUNDKIT and SOUNDKIT.READY_CHECK then pcall(PlaySound, SOUNDKIT.READY_CHECK, "Master") end
  refresh()
end

local function add(field, amount, id, n, value)
  if not activity() then return end
  for _, r in ipairs(recs()) do
    r[field] = (r[field] or 0) + amount
    if id then
      r.n = (r.n or 0) + n
      r.vendor = (r.vendor or 0) + (value or 0)
      local e = r.loot[id]
      if not e then e = { 0, 0 }; r.loot[id] = e end
      e[1] = e[1] + n
      e[2] = e[2] + amount
    end
  end
  o().s.zone = o().s.zone or (zoneName ~= "" and zoneName or nil)
  where()
  refresh()
end

-- ------------------------------------------------------------------ session control
ns.Farm = {}

function ns.Farm.Start()
  local f = o()
  f.paused = false
  if not f.on then f.on, f.last = true, time(); f.s.start = f.s.start or time()
    if ns.Farm.CountBags then ns.Farm.CountBags() end        -- what you hold now; only what goes from here on counts
  end
  refresh()
end

function ns.Farm.Pause()
  local f = o()
  credit()
  f.on, f.paused = false, true
  refresh()
end

-- the ended session, for the app's Grind spots tab: ForgeLedgerDB.farm (taken by the app like the scans)
local function saveSession(s)
  if not ns.db or ((s.dur or 0) < 60 and (s.n or 0) == 0 and (s.mobs or 0) == 0) then return false end
  local loot = {}
  for id, e in pairs(s.loot or {}) do
    local m = (s.meta or {})[id] or ""
    loot[id] = e[1] .. ":" .. math.floor(e[2] + 0.5) .. ":" .. m
  end
  local used = {}
  for id, e in pairs(s.used or {}) do
    used[id] = e[1] .. ":" .. math.floor(e[2] + 0.5) .. ":" .. ((s.meta or {})[id] or "")
  end
  local d = ns.db()
  d.farm = type(d.farm) == "table" and d.farm or {}
  d.farm[#d.farm + 1] = {
    t0 = s.start or (time() - (s.dur or 0)), t1 = time(), dur = s.dur or 0,
    char = ns.FullName and ns.FullName() or UnitName("player"), faction = UnitFactionGroup("player"),
    level = UnitLevel("player"), cash = s.cash or 0, quests = s.quests or 0, items = s.items or 0,
    vendor = s.vendor or 0, mobs = s.mobs or 0, n = s.n or 0, xp = s.xp or 0, zone = s.zone,
    loot = loot, names = s.names or {}, kills = s.kills or {}, subs = s.subs or {}, zones = s.zones or {},
    casts = s.casts or {}, inst = s.inst or {},
    rares = (function()
      local out = {}
      for id in pairs(s.rares or {}) do out[#out + 1] = id end
      return out
    end)(),
    src = ns.Farm.PackSources and ns.Farm.PackSources(s) or {}, info = s.meta or {},
    reals = s.reals or 0, used = used,
    rolls = ns.Farm.PackRolls and ns.Farm.PackRolls(s) or {},
  }
  while #d.farm > 100 do table.remove(d.farm, 1) end
  return true
end

function ns.Farm.Finish()
  local f = o()
  credit()
  if saveSession(f.s) and ns.say then
    ns.say("farming session saved: the app files it under Grind spots after your next /reload or logout.")
  end
  f.s = newRec()
  if ns.Farm.ForgetSources then ns.Farm.ForgetSources() end
  f.on, f.paused, f.last = false, false, nil
  refresh()
end

function ns.Farm.State()
  local f = o()
  return { on = f.on, paused = f.paused, zone = f.s.zone }
end

function ns.Farm.Session() credit(); return o().s end
function ns.Farm.Zone() return zoneName end

-- a period's record: "session", "today", "week" (7 days), "all"
function ns.Farm.Period(key)
  credit()
  if key == "session" then return o().s end
  local f = store()
  if key == "all" then return f.total end
  if key == "today" then return dayRec() end
  local out = newRec()
  local oldest = dayKey(time() - 6 * 86400)
  for k, r in pairs(f.days) do
    if k >= oldest then
      for _, field in ipairs({ "cash", "items", "quests", "vendor", "mobs", "n", "xp", "dur", "spent" }) do
        out[field] = out[field] + (r[field] or 0)
      end
      for id, e in pairs(r.loot or {}) do
        local x = out.loot[id] or { 0, 0 }
        x[1], x[2] = x[1] + e[1], x[2] + e[2]
        out.loot[id] = x
      end
      for id, e in pairs(r.used or {}) do
        local x = out.used[id] or { 0, 0 }
        x[1], x[2] = x[1] + e[1], x[2] + e[2]
        out.used[id] = x
      end
    end
  end
  return out
end

function ns.Farm.Zones() return store().zones end

-- earned after the consumables used, gold an hour
function ns.Farm.Earned(r)
  local total = (r.cash or 0) + (r.items or 0) + (r.quests or 0) - (r.spent or 0)
  local dur = r.dur or 0
  return total, dur >= 60 and math.floor(total * 3600 / dur) or nil
end

-- ------------------------------------------------------------------ instances
-- Forever lets a character into 5 new instances an hour and 30 a day. An instance counts once a mob dies in
-- it (as Kiwi Farm counts) and again after a reset; logging out resets every instance you're not in.
local inInstance = false
local function isDungeon()
  local _, typ = GetInstanceInfo()
  return typ == "party" or typ == "raid"
end

local function useInstance()
  local f = o()
  if not (inInstance and isDungeon()) or zoneName == "" or f.dirty[zoneName] then return end
  f.dirty[zoneName] = true
  f.inst[#f.inst + 1] = { zone = zoneName, t = time() }
  local cutoff = time() - 86400
  while f.inst[1] and f.inst[1].t < cutoff do table.remove(f.inst, 1) end
end

local function resetZone(zone, t)
  local f = o()
  f.dirty[zone] = nil
  for i = #f.inst, 1, -1 do
    local e = f.inst[i]
    if e.zone == zone and not e.reset then e.reset = t; e.t = t; return end
  end
end

local function resetAll()
  local f = o()
  local t = time()
  for zone in pairs(f.dirty) do
    if not (inInstance and zone == zoneName) then resetZone(zone, t) end
  end
end

-- entered in the last hour, in the last day, seconds until the next hourly slot frees up
function ns.Farm.Instances()
  local f = o()
  local now = time()
  local hour, day, oldest = 0, 0, nil
  for _, e in ipairs(f.inst) do
    if e.t > now - 86400 then day = day + 1 end
    if e.t > now - 3600 then
      hour = hour + 1
      oldest = (not oldest or e.t < oldest) and e.t or oldest
    end
  end
  return hour, day, hour >= HOUR_MAX and oldest and (oldest + 3600 - now) or nil, HOUR_MAX, DAY_MAX
end

function ns.Farm.ResetInstances()
  if ResetInstances then ResetInstances() end
end

-- ------------------------------------------------------------------ Kiwi Farm's history, once
local function importKiwi()
  local a = ns.acct and ns.acct()
  if not a or a.farmKiwi or type(KiwiFarmDB) ~= "table" then return end
  local f = store()
  local function conv(src)
    local r = newRec()
    r.cash, r.items, r.quests = tonumber(src.moneyCash) or 0, tonumber(src.moneyItems) or 0, tonumber(src.moneyQuests) or 0
    r.mobs, r.n, r.dur = tonumber(src.countMobs) or 0, tonumber(src.countItems) or 0, tonumber(src.duration) or 0
    for link, e in pairs(type(src.lootedItems) == "table" and src.lootedItems or {}) do
      local id = tonumber(tostring(link):match("item:(%d+)"))
      if id and type(e) == "table" then
        local x = r.loot[id] or { 0, 0 }
        x[1], x[2] = x[1] + (tonumber(e[2]) or 0), x[2] + (tonumber(e[1]) or 0)
        r.loot[id] = x
      end
    end
    return r
  end
  local function merge(dst, src)
    for _, k in ipairs({ "cash", "items", "quests", "vendor", "mobs", "n", "xp", "dur" }) do dst[k] = (dst[k] or 0) + (src[k] or 0) end
    for id, e in pairs(src.loot) do
      local x = dst.loot[id] or { 0, 0 }
      x[1], x[2] = x[1] + e[1], x[2] + e[2]
      dst.loot[id] = x
    end
  end
  local n = 0
  for _, cfg in pairs(KiwiFarmDB) do
    if type(cfg) == "table" and type(cfg.total) == "table" then
      merge(f.total, conv(cfg.total))
      for key, d in pairs(type(cfg.daily) == "table" and cfg.daily or {}) do
        if type(d) == "table" and type(key) == "string" then
          f.days[key] = f.days[key] or newRec()
          merge(f.days[key], conv(d))
        end
      end
      for zone, z in pairs(type(cfg.zone) == "table" and cfg.zone or {}) do
        if type(z) == "table" then
          f.zones[zone] = f.zones[zone] or newRec()
          merge(f.zones[zone], conv(z))
        end
      end
      n = n + 1
    end
  end
  a.farmKiwi = time()
  if n > 0 and ns.say then ns.say("copied Kiwi Farm's farming history (totals, days and zones). You can turn Kiwi Farm off now.") end
end

-- ------------------------------------------------------------------ events
local function pattern(s)
  s = s:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1")
  s = s:gsub("%%s", "(.+)")
  s = s:gsub("%%d", "(%%d+)")
  return "^" .. s .. "$"
end
local LOOT = {}
for _, g in ipairs({ "LOOT_ITEM_SELF_MULTIPLE", "LOOT_ITEM_PUSHED_SELF_MULTIPLE", "LOOT_ITEM_SELF", "LOOT_ITEM_PUSHED_SELF" }) do
  if _G[g] then LOOT[#LOOT + 1] = pattern(_G[g]) end
end
local RESET_OK = INSTANCE_RESET_SUCCESS and pattern(INSTANCE_RESET_SUCCESS)
local RESET_FAILED = INSTANCE_RESET_FAILED and pattern(INSTANCE_RESET_FAILED)
local function amount(msg, global)
  local s = _G[global]
  if not s then return 0 end
  return tonumber(msg:match((s:gsub("%%d", "(%%d+)")))) or 0
end

-- vendor, mailbox, bank, trade or auction house open: items pushed into the bags then aren't loot
local PI = Enum and Enum.PlayerInteractionType or {}
local BUSY = {}
for _, k in ipairs({ "Merchant", "MailInfo", "Banker", "CharacterBanker", "GuildBanker", "Auctioneer", "TradePartner" }) do
  if PI[k] then BUSY[PI[k]] = true end
end
local busy = {}
local function isBusy() return next(busy) ~= nil end
local enemies, xpWas = {}, nil
local CASTS = { ["Mining"] = true, ["Herb Gathering"] = true, ["Herbalism"] = true, ["Skinning"] = true,
                ["Fishing"] = true, ["Disenchant"] = true, ["Opening"] = true, ["Pick Lock"] = true }

-- for the app: vendor price, item class / subclass and quality, and the name from the link
local function noteItem(id, link, vendor)
  local s = o().s
  s.meta, s.names = s.meta or {}, s.names or {}
  if not vendor then vendor = select(2, ns.ItemValue(id)) end
  local _, _, _, _, _, cls, sub = (C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant)(id)
  s.meta[id] = vendor .. ":" .. (cls or "") .. ":" .. (sub or "") .. ":" .. (select(3, GetInfo(id)) or "")
    .. ":" .. (select(14, GetInfo(id)) or "")          -- how it binds: 1 pickup, 2 equip (1.56.0)
  s.names[id] = link:match("%[(.-)%]") or s.names[id]
end

-- ------------------------------------------------------------------ what dropped what (1.55.0)
-- s.src["kind:id"] = { k = kind, id = creature / object id, name, n = different corpses or nodes, o = times opened
-- (a vein can be mined several times), items = { [item id] = { how many, in how many openings } } }; item 0 = copper.
-- Kinds: mob, skin (skinned or harvested corpse), vein, herb, fish, chest (any other object), item (opened item).
-- Counts what was in the loot window, taken or not. Values the game keeps secret are skipped.
local seen, nodeSeen, guidCast, srcNames = {}, {}, {}, {}
local lastCast, castTarget, castNo = nil, nil, 0
local GATHER_KIND = { ["Mining"] = "vein", ["Herb Gathering"] = "herb", ["Herbalism"] = "herb" }

local function plain(v)
  if v == nil or issecret(v) or not canaccess(v) then return nil end
  return v
end

local function guidParts(guid)
  local typ, _, _, _, _, id = strsplit("-", guid)
  return typ, tonumber(id) or 0
end

local function sourceName(guid, typ, id)
  local key = typ .. id
  if id > 0 and srcNames[key] then return srcNames[key] end
  local ok, name = pcall(function() return UnitNameFromGUID and UnitNameFromGUID(guid) end)
  name = ok and plain(name) or nil
  if type(name) ~= "string" or name == "" or name == UNKNOWNOBJECT then name = nil end
  if name and id > 0 then srcNames[key] = name end
  return name
end

-- creature names by id, for corpses the game no longer names
local function learnUnit(unit)
  local guid = plain(UnitGUID(unit))
  local name = guid and plain(UnitName(unit))
  if not name or name == "" then return end
  local typ, id = guidParts(guid)
  if (typ == "Creature" or typ == "Vehicle") and id > 0 then srcNames[typ .. id] = name end
  -- what the game calls a rare (the app groups them, owner's ask 1.71.0)
  local class = UnitClassification and plain(UnitClassification(unit))
  if typ == "Creature" and id > 0 and (class == "rare" or class == "rareelite") then
    local s = o().s
    if s then s.rares = s.rares or {}; s.rares[id] = true end
  end
end

local function onLootWindow()
  if not (o().on and GetNumLootItems and GetLootSourceInfo) then return end
  local count = plain(GetNumLootItems())
  if not count or count < 1 then return end
  -- { [guid] = { [item id] = how many } }: one window can hold several corpses, and an item several slots
  local per = {}
  for slot = 1, count do
    local id
    local typ = plain(GetLootSlotType and GetLootSlotType(slot))
    if typ == ((Enum and Enum.LootSlotType and Enum.LootSlotType.Money) or LOOT_SLOT_MONEY or 2) then
      id = 0
    else
      local link = plain(GetLootSlotLink(slot))
      id = link and tonumber(link:match("item:(%d+)"))
      if id then noteItem(id, link) end
    end
    if id then
      local src = { GetLootSourceInfo(slot) }
      for i = 1, #src, 2 do
        local guid, n = plain(src[i]), plain(src[i + 1])
        if type(guid) == "string" and type(n) == "number" and n > 0 then
          per[guid] = per[guid] or {}
          per[guid][id] = (per[guid][id] or 0) + n
        end
      end
    end
  end
  local fishing = IsFishingLoot and plain(IsFishingLoot())
  local s = o().s
  s.src = s.src or {}
  for guid, items in pairs(per) do
    -- a gathering cast just before belongs to the one thing it opened; each such cast is a new opening
    if lastCast and not lastCast.used and GetTime() - lastCast.t < 5 then
      lastCast.used = true
      guidCast[guid] = lastCast
    end
    local cast = guidCast[guid]
    local typ, id = guidParts(guid)
    local kind
    if typ == "Creature" or typ == "Vehicle" then
      kind = cast and (cast.name == "Skinning" or GATHER_KIND[cast.name]) and "skin" or "mob"
    elseif typ == "GameObject" then
      kind = fishing and "fish" or (cast and GATHER_KIND[cast.name]) or "chest"
    elseif typ == "Item" then
      kind, id = "item", 0
    end
    if kind then
      local name = sourceName(guid, typ, id) or (typ == "GameObject" and cast and cast.target) or nil
      local key = kind .. ":" .. id
      local e = s.src[key]
      if not e then e = { k = kind, id = id, t = typ, n = 0, o = 0, items = {} }; s.src[key] = e end
      e.name = e.name or name
      if not nodeSeen[kind .. guid] then nodeSeen[kind .. guid] = true; e.n = e.n + 1 end
      local open = guid .. "#" .. (cast and cast.no or 0)
      local had = seen[open]
      if not had then had = {}; seen[open] = had; e.o = e.o + 1 end
      -- LOOT_READY and LOOT_OPENED both come, and a corpse can be opened again: only what's new counts
      for item, n in pairs(items) do
        local was = had[item] or 0
        if n > was then
          local x = e.items[item]
          if not x then x = { 0, 0 }; e.items[item] = x end
          x[1] = x[1] + n - was
          if was == 0 then x[2] = x[2] + 1 end
          had[item] = n
        end
      end
    end
  end
end

-- for the saved session: { "kind|id|name|n|o|item=count=openings;..." }
function ns.Farm.PackSources(s)
  local out = {}
  for _, e in pairs(s.src or {}) do
    local items = {}
    for id, x in pairs(e.items) do items[#items + 1] = id .. "=" .. x[1] .. "=" .. x[2] end
    local name = e.name or srcNames[(e.t or "") .. e.id] or ""
    out[#out + 1] = table.concat({ e.k, e.id, (name:gsub("|", "")), e.n, e.o, table.concat(items, ";") }, "|")
  end
  return out
end

function ns.Farm.ForgetSources()
  wipe(seen); wipe(nodeSeen); wipe(guidCast)
  lastCast = nil
end

-- ------------------------------------------------------------------ rolled drops (1.56.0)
-- Owner's ask: of the gear bosses dropped, how much was won by need or greed. From the group loot history: s.rolls =
-- { { e = encounter, l = list key, id = item, won, state, done } }. Forever files trash drops there too (and two
-- drops can share a list key), so a drop is a boss's only when that encounter was really won (s.bosses).
local function rollDrop(enc, list, drop)
  local link = plain(drop.itemHyperlink)
  local id = type(link) == "string" and tonumber(link:match("item:(%d+)"))
  if not id then return end
  local winner = type(drop.winner) == "table" and drop.winner or nil
  local done = winner ~= nil or plain(drop.allPassed) == true
  local s = o().s
  s.rolls = s.rolls or {}
  local e
  for i = #s.rolls, 1, -1 do
    local r = s.rolls[i]
    if r.e == enc and r.l == list and r.id == id then e = r; break end
  end
  -- open again after it was decided: the same drop from another run
  if e and e.done and not done then e = nil end
  if not e then
    if not o().on then return end
    e = { e = enc, l = list, id = id }
    s.rolls[#s.rolls + 1] = e
    noteItem(id, link)
    local ok, info = pcall(function() return C_LootHistory.GetInfoForEncounter and C_LootHistory.GetInfoForEncounter(enc) end)
    local name = ok and type(info) == "table" and plain(info.encounterName) or nil
    if type(name) == "string" and name ~= "" then e.name = name end
  end
  if done then
    e.done = true
    e.won = winner ~= nil and plain(winner.isSelf) == true
    e.state = winner and plain(winner.state) or nil
  end
end

local function onRoll(enc, list)
  enc, list = plain(enc), plain(list)
  if not (enc and list and C_LootHistory) then return end
  local drops = C_LootHistory.GetSortedDropsForEncounter and C_LootHistory.GetSortedDropsForEncounter(enc)
  if type(drops) == "table" then
    for _, d in ipairs(drops) do
      if plain(d.lootListID or d.lootListKey) == list then rollDrop(enc, list, d) end
    end
  elseif C_LootHistory.GetSortedInfoForDrop then
    local d = C_LootHistory.GetSortedInfoForDrop(enc, list)
    if d then rollDrop(enc, list, d) end
  end
end

-- Tarnished Undermine Reals (owner's ask, 1.57.0): a currency on Forever, so no loot message counts them
local REAL = 3469
local function onCurrency(id, change)
  id, change = plain(id), plain(change)
  if id ~= REAL or type(change) ~= "number" or change <= 0 or not o().on then return end
  o().s.reals = (o().s.reals or 0) + change
end

-- ------------------------------------------------------------------ consumables used (1.60.0)
-- Owner's ask: consumables used while a session counts are a cost at their price then. The bags are counted after
-- every change; fewer of a consumable = used, unless a vendor, mailbox, bank, auction house, trade or profession
-- window is open (or just closed), or something was just deleted or handed in for a quest. An item with charges
-- counts when its last charge goes.
local held                        -- { [item id] = { how many, link } } at the last count; nil = not known
local quiet, crafting = 0, false  -- GetTime() until which fewer items aren't "used"; a profession window is open
local isUsable = {}
local GetSpell = C_Item and C_Item.GetItemSpell or GetItemSpell

-- Consumable (potions, elixirs, flasks, food, scrolls, bandages, oils, stones, explosives); and Demonic Runes (Trade
-- Goods, Other) and Jujus (Quest), which are used too
local function usable(id)
  if isUsable[id] ~= nil then return isUsable[id] end
  local _, _, _, _, _, cls, subc = (C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant)(id)
  if cls == 0 then isUsable[id] = true
  elseif (cls == 7 and subc == 11) or cls == 12 then
    if not GetInfo(id) then return false end            -- the game hasn't loaded it yet: ask again next time
    isUsable[id] = GetSpell ~= nil and GetSpell(id) ~= nil
  else isUsable[id] = false end
  return isUsable[id]
end

local function countBags()
  local out = {}
  for _, bag in ipairs((ns.Containers())) do
    local ok, slots = pcall(C_Container.GetContainerNumSlots, bag)
    for slot = 1, ok and slots or 0 do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID and usable(info.itemID) then
        local e = out[info.itemID]
        if not e then e = { 0, info.hyperlink }; out[info.itemID] = e end
        e[1] = e[1] + (info.stackCount or 1)
      end
    end
  end
  return out
end

function ns.Farm.CountBags() held = countBags() end

local function hush(seconds) quiet = math.max(quiet, GetTime() + seconds) end

local function spend(id, link, n)
  local each, vendor = ns.ItemValue(id)
  if each <= 0 or not activity() then return end        -- conjured food and the like cost nothing
  for _, r in ipairs(recs()) do
    r.spent = (r.spent or 0) + each * n
    r.used = r.used or {}
    local e = r.used[id]
    if not e then e = { 0, 0 }; r.used[id] = e end
    e[1], e[2] = e[1] + n, e[2] + each * n
  end
  if link then noteItem(id, link, vendor) end
  refresh()
end

local function onBags()
  if not o().on then held = nil; return end
  local was = held
  held = countBags()
  if not was or isBusy() or crafting or GetTime() < quiet then return end
  for id, e in pairs(was) do
    local left = held[id] and held[id][1] or 0
    if left < e[1] then spend(id, e[2], e[1] - left) end
  end
end

local function onBoss(id, name)
  id, name = plain(id), plain(name)
  if not (o().on and id) then return end
  local s = o().s
  s.bosses = s.bosses or {}
  s.bosses[id] = type(name) == "string" and name or ""
end

-- for the saved session: { "boss (1/0)|name|item id|won (1/0)|state" }
function ns.Farm.PackRolls(s)
  local out, names = {}, {}
  for _, name in pairs(s.bosses or {}) do if name ~= "" then names[name] = true end end
  for _, r in ipairs(s.rolls or {}) do
    local boss = (s.bosses or {})[r.e]
    local name = (boss ~= nil and boss ~= "" and boss) or r.name or ""
    out[#out + 1] = table.concat({ (boss ~= nil or names[name]) and 1 or 0, (name:gsub("|", "")), r.id,
                                   r.won and 1 or 0, r.state or "" }, "|")
  end
  return out
end

local function onLoot(msg)
  if issecret(msg) or not canaccess(msg) then return end
  for i, p in ipairs(LOOT) do
    local link, n = msg:match(p)
    if link then
      if (i == 2 or i == 4) and isBusy() then return end
      n = tonumber(n) or 1
      local id = tonumber(link:match("item:(%d+)"))
      if not id then return end
      local each, vendor = ns.ItemValue(id)
      if not o().on then return end
      add("items", each * n, id, n, vendor * n)
      noteItem(id, link, vendor)
      local min = o().notify
      if min and min >= 0 and each * n >= min then
        local q = select(3, GetInfo(id))
        if q and q >= 1 and ns.say then
          ns.say(link .. (n > 1 and ("x" .. n) or "") .. "  " .. (each > 0 and ns.Money(each * n) or "no value"))
        end
      end
      return
    end
  end
end

local function onMoney(msg)
  if issecret(msg) or not canaccess(msg) then return end
  local c = amount(msg, "GOLD_AMOUNT") * 10000 + amount(msg, "SILVER_AMOUNT") * 100 + amount(msg, "COPPER_AMOUNT")
  if c > 0 then add("cash", c) end
end

local function onZone()
  credit()
  inInstance = IsInInstance() and true or false
  local z = inInstance and GetInstanceInfo() or GetZoneText()
  if z and z ~= "" then zoneName = z end
  refresh()
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA", "CHAT_MSG_LOOT", "CHAT_MSG_MONEY",
                     "QUEST_TURNED_IN", "CHAT_MSG_SYSTEM", "PLAYER_REGEN_ENABLED", "PLAYER_XP_UPDATE", "PLAYER_LEVEL_UP",
                     "PLAYER_LOGOUT", "UNIT_DIED", "UNIT_COMBAT", "MERCHANT_SHOW", "MERCHANT_CLOSED", "TRADE_SHOW",
                     "TRADE_CLOSED", "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", "PLAYER_INTERACTION_MANAGER_FRAME_HIDE",
                     "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_SENT", "LOOT_READY", "LOOT_OPENED",
                     "PLAYER_TARGET_CHANGED", "UPDATE_MOUSEOVER_UNIT",
                     "CURRENCY_DISPLAY_UPDATE", "LOOT_HISTORY_UPDATE_DROP", "ENCOUNTER_END", "BOSS_KILL",
                     "BAG_UPDATE_DELAYED", "TRADE_SKILL_SHOW", "TRADE_SKILL_CLOSE" }) do
  pcall(ev.RegisterEvent, ev, e)
end
local logout = false
if hooksecurefunc then
  pcall(hooksecurefunc, "Logout", function() logout = true end)
  pcall(hooksecurefunc, "Quit", function() logout = true end)
  pcall(hooksecurefunc, "CancelLogout", function() logout = false end)
  pcall(hooksecurefunc, "DeleteCursorItem", function() hush(2) end)
end

ev:SetScript("OnEvent", function(_, event, a1, a2, a3, _, a5)
  local ok, err = pcall(function()
    if event == "CHAT_MSG_LOOT" then onLoot(a1)
    elseif event == "LOOT_READY" or event == "LOOT_OPENED" then onLootWindow()
    elseif event == "LOOT_HISTORY_UPDATE_DROP" then onRoll(a1, a2)
    elseif event == "CURRENCY_DISPLAY_UPDATE" then onCurrency(a1, a3)
    elseif event == "BAG_UPDATE_DELAYED" then onBags()
    elseif event == "TRADE_SKILL_SHOW" then crafting = true
    elseif event == "TRADE_SKILL_CLOSE" then crafting = false; hush(2)
    elseif event == "BOSS_KILL" then onBoss(a1, a2)
    elseif event == "ENCOUNTER_END" then if plain(a5) == 1 then onBoss(a1, a2) end
    elseif event == "PLAYER_TARGET_CHANGED" then if o().on then learnUnit("target") end
    elseif event == "UPDATE_MOUSEOVER_UNIT" then if o().on then learnUnit("mouseover") end
    elseif event == "UNIT_SPELLCAST_SENT" then
      -- unit, target name, cast, spell: the vein's or herb's name
      if a1 == "player" then castTarget = plain(a2); if castTarget == "" then castTarget = nil end end
    elseif event == "CHAT_MSG_MONEY" then onMoney(a1)
    elseif event == "QUEST_TURNED_IN" then
      hush(2)
      if a3 and not issecret(a3) and a3 > 0 then add("quests", a3) end
    elseif event == "CHAT_MSG_SYSTEM" then
      if issecret(a1) or not canaccess(a1) then return end
      local zone = (RESET_OK and a1:match(RESET_OK)) or (RESET_FAILED and a1:match(RESET_FAILED))
      if zone then resetZone(zone, time()); refresh() end
    elseif event == "UNIT_COMBAT" then
      local guid = UnitGUID(a1)
      if guid and canaccess(guid) and not issecret(guid) and guid ~= UnitGUID("player") and not enemies[guid]
        and UnitThreatSituation and UnitThreatSituation("player", a1) ~= nil then
        enemies[guid] = true
      end
    elseif event == "UNIT_DIED" then
      local guid = a1
      local secret = issecret(guid)
      if secret or not (C_PlayerInfo and C_PlayerInfo.GUIDIsPlayer and C_PlayerInfo.GUIDIsPlayer(guid)) then
        useInstance()
        if inInstance or (not secret and enemies[guid]) then
          if not secret then enemies[guid] = nil end
          if o().on then
            local s = o().s
            local name = not secret and UnitNameFromGUID and UnitNameFromGUID(guid) or nil
            if name and canaccess(name) and not issecret(name) then
              s.kills = s.kills or {}
              s.kills[name] = (s.kills[name] or 0) + 1
            end
            if inInstance and isDungeon() then
              s.inst = s.inst or {}
              s.inst[zoneName] = (s.inst[zoneName] or 0) + 1
            end
          end
          add("mobs", 1)
        end
      end
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
      -- gathering and fishing casts tell the app what kind of farm it was
      if a1 ~= "player" or not o().on or issecret(a3) then return end
      local name = C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(a3) or (GetSpellInfo and GetSpellInfo(a3))
      if name and CASTS[name] then
        local s = o().s
        s.casts = s.casts or {}
        s.casts[name] = (s.casts[name] or 0) + 1
        if name ~= "Fishing" then
          castNo = castNo + 1
          lastCast = { name = name, t = GetTime(), no = castNo, target = castTarget }
        end
      end
    elseif event == "PLAYER_REGEN_ENABLED" then
      wipe(enemies)
    elseif event == "PLAYER_XP_UPDATE" then
      -- after a level-up the bar starts again: what was left of the old level plus the new
      local xp = UnitXP("player")
      if xpWas then
        local gain = xp >= xpWas and (xp - xpWas) or (xp + math.max(0, (o().xpMax or 0) - xpWas))
        if gain > 0 and activity() then for _, r in ipairs(recs()) do r.xp = (r.xp or 0) + gain end end
      end
      xpWas, o().xpMax = xp, UnitXPMax("player")
      refresh()
    elseif event == "PLAYER_LEVEL_UP" then
      refresh()
    elseif event == "MERCHANT_SHOW" then busy.merchant = true
    elseif event == "MERCHANT_CLOSED" then busy.merchant = nil; hush(2)
    elseif event == "TRADE_SHOW" then busy.trade = true
    elseif event == "TRADE_CLOSED" then busy.trade = nil; hush(2)
    elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" then
      if BUSY[a1] then busy[a1] = true end
    elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
      if busy[a1] then hush(2) end
      busy[a1] = nil
    elseif event == "PLAYER_LOGIN" then
      xpWas, o().xpMax = UnitXP("player"), UnitXPMax("player")
      local f = o()
      -- offline time isn't counted
      if f.on then f.last = time() end
      C_Timer.After(6, function() pcall(importKiwi) end)
      C_Timer.NewTicker(1, function() pcall(credit); if ns.RefreshMeter then pcall(ns.RefreshMeter) end end)
      if ns.ShowMeter then C_Timer.After(1, function() pcall(ns.ShowMeter) end) end
    elseif event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
      wipe(busy)
      if event == "PLAYER_ENTERING_WORLD" then           -- the bags fill in over the first moments
        crafting = false
        hush(4)
        C_Timer.After(4, function() held = o().on and countBags() or nil end)
      end
      onZone()
    elseif event == "PLAYER_LOGOUT" then
      credit()
      if logout then resetAll() end
    end
  end)
  if not ok and ns.debug and ns.say then ns.say("farm: " .. tostring(err)) end
end)

-- ------------------------------------------------------------------ the meter (Kiwi Farm's window)
local M
local function hms(s)
  s = math.max(0, math.floor(s or 0))
  return string.format("%d:%02d:%02d", math.floor(s / 3600), math.floor(s / 60) % 60, s % 60)
end
ns.Farm.hms = hms

local LINES = { "Session", "Instances", "Mobs killed", "Items looted", "Gold cash", "Gold items", "Gold quests",
                "Consumables", "Total", "Gold / hour", "XP / hour" }

local function buildMeter()
  local UI = ns.UI
  local C, hex, text = UI.C, UI.hex, UI.text
  M = CreateFrame("Frame", "ForgeLedgerFarmMeter", UIParent, "BackdropTemplate")
  M:SetSize(236, 56 + #LINES * 16)
  M:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
  M:SetBackdropColor(0.055, 0.055, 0.063, 0.88); M:SetBackdropBorderColor(hex(C.border))
  M:SetFrameStrata("MEDIUM")
  M:SetMovable(true); M:SetClampedToScreen(true); M:EnableMouse(true)
  M:RegisterForDrag("LeftButton")
  M:SetScript("OnDragStart", function() M:StartMoving() end)
  M:SetScript("OnDragStop", function()
    M:StopMovingOrSizing()
    local p, _, rp, x, y = M:GetPoint()
    o().pos = { p, rp, x, y }
  end)
  local pos = o().pos
  if pos then M:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4]) else M:SetPoint("TOPRIGHT", -260, -220) end
  local bar = UI.tex(M, C.gold, "ARTWORK"); bar:SetPoint("TOPLEFT", 6, -7); bar:SetSize(3, 16)
  M.title = text(M, "GameFontHighlight", C.title, 13); M.title:SetPoint("LEFT", bar, "RIGHT", 6, 0)
  M.title:SetText("Farming")
  M.zone = text(M, "GameFontHighlightSmall", C.dim); M.zone:SetPoint("TOPLEFT", 10, -29)      -- its own line: the buttons fill the title's
  M.zone:SetWidth(216); M.zone:SetJustifyH("LEFT"); M.zone:SetWordWrap(false)
  local function small(label, w, fn, tip)
    local b = UI.flatButton(M, label, w, 18, fn)
    b:HookScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_TOP"); GameTooltip:SetText(tip); GameTooltip:Show()
    end)
    b:HookScript("OnLeave", function() GameTooltip:Hide() end)
    return b
  end
  M.close = small("×", 18, function() o().meter = false; M:Hide() end, "Hide (/forgeledger farm shows it)")
  M.close:SetPoint("TOPRIGHT", -5, -5)
  M.more = small("…", 18, function() if ns.Toggle then ns.Toggle("farm") end end, "Farming details in the ForgeLedger window")
  M.more:SetPoint("RIGHT", M.close, "LEFT", -3, 0)
  M.finish = small("End", 42, function()
    StaticPopupDialogs.FORGELEDGER_FARM_FINISH = StaticPopupDialogs.FORGELEDGER_FARM_FINISH or {
      text = "End this farming session?\nIt's saved for the app's Grind spots tab.",
      button1 = YES, button2 = NO, timeout = 0, whileDead = true, hideOnEscape = true,
      OnAccept = function() ns.Farm.Finish() end,
    }
    StaticPopup_Show("FORGELEDGER_FARM_FINISH")
  end, "End the session and save it for the app's Grind spots tab")
  M.finish:SetPoint("RIGHT", M.more, "LEFT", -3, 0)
  M.toggle = small("Pause", 42, function()
    if o().on then ns.Farm.Pause() else ns.Farm.Start() end
  end, "Pause or start counting")
  M.toggle:SetPoint("RIGHT", M.finish, "LEFT", -3, 0)
  M.rows = {}
  for i, name in ipairs(LINES) do
    local a = text(M, "GameFontHighlightSmall", C.muted)
    a:SetPoint("TOPLEFT", 10, -46 - (i - 1) * 16)
    a:SetText(name)
    local b = text(M, "GameFontHighlightSmall", C.text)
    b:SetPoint("TOPRIGHT", -10, -46 - (i - 1) * 16)
    b:SetJustifyH("RIGHT")
    M.rows[i] = { a = a, b = b }
  end
  -- Shift-click: reset instances (as Kiwi Farm); right-click: details
  M:SetScript("OnMouseUp", function(_, button)
    if button == "RightButton" then if ns.Toggle then ns.Toggle("farm") end
    elseif button == "LeftButton" and IsShiftKeyDown() then ns.Farm.ResetInstances() end
  end)
  M:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("ForgeLedger farming")
    GameTooltip:AddLine("Shift-click: reset instances. Right-click: details. Drag to move.", 0.8, 0.8, 0.8, true)
    GameTooltip:AddLine("Counts only between Start and End, and pauses at every full hour. Consumables you use are taken off the total and gold an hour.", 0.6, 0.6, 0.6, true)
    GameTooltip:Show()
  end)
  M:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

function ns.RefreshMeter()
  if not (M and M:IsShown()) then return end
  local UI = ns.UI
  local C = UI.C
  local f = o()
  local s = f.s
  local earned, perHour = ns.Farm.Earned(s)
  local hour, day, wait = ns.Farm.Instances()
  local state = f.paused and "  |cff8b8b93paused|r" or (not f.on and "  |cff8b8b93press Start|r") or ""
  M.zone:SetText(s.zone or zoneName or "")
  M.toggle.label:SetText(f.on and "Pause" or "Start")
  local xpLine = "-"
  local lvl, max = UnitLevel("player"), (GetMaxLevelForPlayerExpansion and GetMaxLevelForPlayerExpansion()) or MAX_PLAYER_LEVEL or 60
  if lvl < max and (s.dur or 0) >= 60 and (s.xp or 0) > 0 then
    local xph = math.floor(s.xp * 3600 / s.dur)
    local left = (UnitXPMax("player") or 0) - (UnitXP("player") or 0)
    xpLine = ns.num(xph) .. "  (level in " .. hms(left / xph * 3600):gsub(":%d%d$", "") .. ")"
  end
  local vals = {
    hms(s.dur) .. state,
    string.format("%s%d|r/%d hour  %d/%d day%s", hour >= 5 and "|cffff5a5a" or "|cffe6e6e6", hour, 5, day, 30,
      wait and ("  " .. hms(wait):gsub("^0:", "")) or ""),
    ns.num(s.mobs or 0),
    ns.num(s.n or 0),
    UI.smoney(s.cash or 0),
    UI.smoney(s.items or 0),
    UI.smoney(s.quests or 0),
    UI.smoney(-(s.spent or 0)),
    UI.smoney(earned),
    perHour and UI.smoney(perHour) or "-",
    xpLine,
  }
  for i, r in ipairs(M.rows) do
    r.b:SetText(vals[i])
    UI.paint(r.b, (i == 9 or i == 10) and C.gold or (i == 8 and (s.spent or 0) > 0 and C.bad) or C.text)
  end
end

function ns.ShowMeter(force)
  if force ~= nil then o().meter = force end
  if not o().meter then if M then M:Hide() end; return end
  if not M then buildMeter() end
  M:Show()
  ns.RefreshMeter()
end

-- /forgeledger farm [show | hide | start | pause | finish | notify <gold> | notify off]
function ns.FarmCommand(rest)
  rest = rest or ""
  if rest == "" or rest == "show" then ns.ShowMeter(true)
  elseif rest == "hide" then ns.ShowMeter(false)
  elseif rest == "start" then ns.Farm.Start()
  elseif rest == "pause" then ns.Farm.Pause()
  elseif rest == "finish" or rest == "end" then ns.Farm.Finish()
  elseif rest == "notify off" then o().notify = -1; ns.say("loot isn't announced in chat.")
  elseif rest:match("^notify") then
    local g = tonumber(rest:match("notify%s+([%d%.]+)")) or 0
    o().notify = math.floor(g * 10000)
    ns.say("loot worth " .. (g > 0 and ns.Money(o().notify) or "anything") .. " or more is announced in chat.")
  else
    ns.say("/forgeledger farm show | hide | start | pause | end | notify <gold> | notify off")
  end
end
