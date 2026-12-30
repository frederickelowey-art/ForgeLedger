-- The minimap button (left-click: the window; right-click: the Scans page; drag: move it round the minimap)
-- and the entry in the game's addon menu. It's a named button on the minimap like other addons' buttons, so
-- minimap button collectors (EllesmereUI's flyout) gather it with the rest.

local _, ns = ...

local function opts()
  ForgeLedgerOptions = ForgeLedgerOptions or {}
  return ForgeLedgerOptions
end

local b = CreateFrame("Button", "ForgeLedgerMinimapButton", Minimap)
b:SetSize(31, 31)
b:SetFrameStrata("MEDIUM")
b:SetFrameLevel(8)
b:RegisterForClicks("AnyUp")
b:RegisterForDrag("LeftButton")
b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

local bg = b:CreateTexture(nil, "BACKGROUND")
bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
bg:SetSize(24, 24)
bg:SetPoint("CENTER", 0, 1)
local icon = b:CreateTexture(nil, "ARTWORK")
icon:SetTexture("Interface\\Icons\\Trade_BlackSmithing")
icon:SetSize(18, 18)
icon:SetPoint("CENTER", 0, 1)
icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
b.icon = icon
local border = b:CreateTexture(nil, "OVERLAY")
border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
border:SetSize(53, 53)
border:SetPoint("TOPLEFT")

local function place(angle)
  local a = math.rad(angle or 200)
  local x, y = math.cos(a), math.sin(a)
  local r = (Minimap:GetWidth() / 2) + 5
  local shape = GetMinimapShape and GetMinimapShape() or "ROUND"
  if shape == "SQUARE" then
    local d = math.sqrt(2) * r - 10
    x, y = math.max(-r, math.min(x * d, r)), math.max(-r, math.min(y * d, r))
  else
    x, y = x * r, y * r
  end
  b:ClearAllPoints()
  b:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

local function follow()
  local mx, my = Minimap:GetCenter()
  local scale = Minimap:GetEffectiveScale()
  local cx, cy = GetCursorPosition()
  local angle = math.deg(math.atan2(cy / scale - my, cx / scale - mx)) % 360
  opts().minimapAngle = angle
  place(angle)
end

b:SetScript("OnDragStart", function(self)
  -- a collector may have taken the button off the minimap ring; only drag it while it's ours to place
  if self:GetParent() ~= Minimap then return end
  self:SetScript("OnUpdate", follow)
end)
b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
b:SetScript("OnClick", function(_, button)
  if button == "RightButton" then ns.Toggle("scans") else ns.Toggle() end
end)
b:SetScript("OnEnter", function(self)
  GameTooltip:SetOwner(self, "ANCHOR_LEFT")
  GameTooltip:SetText("ForgeLedger")
  GameTooltip:AddLine("Left-click: cheapest way to level", 1, 1, 1)
  GameTooltip:AddLine("Right-click: auction house scans", 1, 1, 1)
  local w = ns.waiting and ns.waiting() or ""
  if w ~= "" then GameTooltip:AddLine(w, 0.91, 0.71, 0.30, true) end
  GameTooltip:Show()
end)
b:SetScript("OnLeave", function() GameTooltip:Hide() end)

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function()
  place(opts().minimapAngle)
  if opts().hideMinimap then b:Hide() end
end)

-- the game's addon menu (AddonCompartmentFunc in the .toc)
function ForgeLedger_OnAddonCompartmentClick(_, button)
  if button == "RightButton" then ns.Toggle("scans") else ns.Toggle() end
end

-- key bindings (Bindings.xml): Options > Keybindings > AddOns > ForgeLedger
BINDING_HEADER_FORGELEDGER = "ForgeLedger"
BINDING_NAME_FORGELEDGER_TOGGLE = "Open or close ForgeLedger"
BINDING_NAME_FORGELEDGER_SCANS = "Open ForgeLedger's Scans page"

function ForgeLedger_Toggle(page)
  ns.Toggle(page)
end

-- ---------------------------------------------------------------- ore spots on the minimap
-- (owner's ask, 1.65.0) Where you have mined before: ForeverGather's own list of your finds, copied at every login, and
-- every vein mined since. Kept in ForgeLedgerAccount.ore = {[map id] = {"x:y:times:last:name", ...}} (x, y = 0-1 on that
-- map). The app adds what players saw in Forever (ForgeLedgerOres in Data.lua, fl/orespots.py). ForeverGather's optional
-- data package is read only for zones Classic doesn't have (zoneSpots). They are places a vein has
-- been, not veins that are up now. The game draws its Find Minerals dots on the map itself, under every addon frame, so a
-- spot is only a frame in its ore's colour with nothing inside it: the dot always shows through (owner's ask, 1.65.1).
-- Shown to characters with Mining. /forgeledger ore = off.
do
  local MINING = { [2575] = true, [2576] = true, [3564] = true, [10248] = true }
  local SAME = 0.0022 * 0.0022                 -- one vein: within 0.22% of the map (ForeverGather's rule)
  local PIN, MAX = 20, 80
  local ORES = { { "truesilver", 7911, 0.78, 0.66, 1 }, { "dark iron", 11370, 1, 0.35, 0.24 },
                 { "copper", 2770, 0.90, 0.52, 0.28 }, { "tin ", 2771, 0.80, 0.80, 0.68 }, { "silver", 2775, 0.92, 0.95, 1 },
                 { "gold", 2776, 1, 0.82, 0 }, { "iron", 2772, 0.68, 0.62, 0.58 }, { "mithril", 3858, 0.45, 0.76, 1 },
                 { "thorium", 10620, 0.25, 0.90, 0.65 } }
  local spots, near, pins = nil, {}, {}
  local canvas, casting
  local slow, fast = 0, 0

  local function secret(v) return issecretvalue and issecretvalue(v) or false end

  local function store()
    ForgeLedgerAccount = ForgeLedgerAccount or {}
    ForgeLedgerAccount.ore = ForgeLedgerAccount.ore or {}
    return ForgeLedgerAccount.ore
  end

  local function split(row)
    local x, y, n, t, name = row:match("^([^:]*):([^:]*):(%d*):(%d*):(.*)$")
    return tonumber(x), tonumber(y), tonumber(n) or 1, tonumber(t) or 0, name
  end

  local oreNames = {}                          -- [vein name] = its row in ORES, false for none
  local function oreOf(name)
    local o = oreNames[name]
    if o == nil then
      local low = name:lower()
      o = false
      for _, r in ipairs(ORES) do
        if low:find(r[1], 1, true) then o = r; break end
      end
      oreNames[name] = o
    end
    if o then return o[2], o end
  end

  -- add a spot, or bring the one already there up to date; mined = by you just now
  local function keep(map, x, y, name, times, last, mined)
    local rows = store()[map]
    if not rows then rows = {}; store()[map] = rows end
    for i, row in ipairs(rows) do
      local ox, oy, n, t, oname = split(row)
      if ox and oname == name and (ox - x) ^ 2 + (oy - y) ^ 2 < SAME then
        if mined and last - t > 120 then n = n + 1 end    -- a vein takes several swings
        rows[i] = string.format("%.5f:%.5f:%d:%d:%s", ox, oy, n, math.max(t, last), name)
        return
      end
    end
    rows[#rows + 1] = string.format("%.5f:%.5f:%d:%d:%s", x, y, times, last, name)
    spots = nil
  end

  local function copyForeverGather()
    local db = ForeverGatherUnifiedDB
    local nodes = type(db) == "table" and type(db.gather) == "table" and db.gather.nodes
    if type(nodes) ~= "table" then return end
    for map, list in pairs(nodes) do
      map = tonumber(map)
      if map and type(list) == "table" then
        for _, n in pairs(list) do
          if type(n) == "table" and n.kind == "ore" and type(n.x) == "number" and type(n.y) == "number"
            and type(n.name) == "string" then
            keep(map, n.x, n.y, n.name, tonumber(n.visits) or 1, tonumber(n.last) or 0)
          end
        end
      end
    end
  end

  -- a place on a map as yards north and west on its continent, so spots across a zone border show too
  local function world(map, x, y)
    if not (C_Map.GetWorldPosFromMapPos and CreateVector2D) then return nil end
    local ok, land, pos = pcall(C_Map.GetWorldPosFromMapPos, map, CreateVector2D(x, y))
    if not ok or not land or not pos then return nil end
    local north, west = pos:GetXY()
    return land, north, west
  end

  local function spot(map, x, y, times, last, name)
    local s = { map = map, x = x, y = y, times = times, last = last, name = name }
    s.item, s.ore = oreOf(name)
    s.land, s.north, s.west = world(map, x, y)
    return s
  end

  local function mySpots()
    if spots then return spots end
    spots = {}
    for map, rows in pairs(store()) do
      for _, row in ipairs(rows) do
        local x, y, n, t, name = split(row)
        if x and y then spots[#spots + 1] = spot(map, x, y, n, t, name) end
      end
    end
    return spots
  end

  -- finds the nearest of the places added to it, up to NEAR yards away
  local NEAR = 25
  local function finder(map)
    local w, h = C_Map.GetMapWorldSize(map)
    if not w or not h or w <= 0 or h <= 0 then w, h = 4000, 2667 end
    local cells, f = {}, {}
    function f.add(p)
      local k = math.floor(p.x * w / NEAR) * 4096 + math.floor(p.y * h / NEAR)
      cells[k] = cells[k] or {}
      table.insert(cells[k], p)
    end
    function f.near(x, y, yards)
      local cx, cy = math.floor(x * w / NEAR), math.floor(y * h / NEAR)
      local best, at = (yards or NEAR) ^ 2, nil
      for i = cx - 1, cx + 1 do
        for j = cy - 1, cy + 1 do
          for _, p in ipairs(cells[i * 4096 + j] or {}) do
            local d = ((p.x - x) * w) ^ 2 + ((p.y - y) * h) ^ 2
            if d <= best then best, at = d, p end
          end
        end
      end
      return at
    end
    return f
  end

  local function addKind(kinds, name)
    for _, k in ipairs(kinds) do if k == name then return end end
    kinds[#kinds + 1] = name
  end

  -- the recorded places of a zone, Forever only (owner's rule, 1.95.0: nothing from Classic): your own finds, what players
  -- saw in Forever (ForgeLedgerOres, from ForeverDB), and ForeverGather's package in the zones Classic doesn't have. In
  -- the others that package is seeded with Classic's places, so it isn't read there.
  -- Everything within ONE yards is one place (owner's ask: squares stood two and three deep): your finds are where you
  -- stood, others where the vein was, and the package lists small and rich thorium apart. The first one names it.
  local ONLY_FOREVER = { [2482] = true, [2521] = true, [2548] = true, [2652] = true }  -- Hyjal, Riverglades, Shen'dralas, Zephras Isle
  local ONE = 25
  local places = {}                            -- [map id] = { of = mySpots() then, list }
  local function zoneSpots(map)
    local mine = mySpots()
    if places[map] and places[map].of == mine then return places[map].list end
    local out, known = {}, finder(map)
    local function add(x, y, times, last, kinds)
      local key = string.format("%d:%.5f:%.5f", map, x, y)
      local s = known.near(x, y, ONE)
      if s then
        s.times, s.last = s.times + times, math.max(s.last, last)
        s.keys[#s.keys + 1] = key
      else
        s = spot(map, x, y, times, last, kinds[1])
        s.kinds, s.keys = {}, { key }
        out[#out + 1] = s
        known.add(s)
      end
      for _, k in ipairs(kinds) do addKind(s.kinds, k) end
    end
    for _, s in ipairs(mine) do
      if s.map == map then add(s.x, s.y, s.times, s.last, { s.name }) end
    end
    local o = ForgeLedgerOres
    for x, y, ks in (type(o) == "table" and o.source == "ForeverDB" and o.zones[map] or ""):gmatch("(%d+):(%d+):([%d,]+)") do
      local kinds = {}
      for k in ks:gmatch("%d+") do kinds[#kinds + 1] = o.names[tonumber(k)] end
      add(x / 10000, y / 10000, 0, 0, kinds)
    end
    local p = ForeverGatherCommunityData
    local theirs = ONLY_FOREVER[map] and type(p) == "table" and p.schema == 1 and type(p.zones) == "table"
      and (p.zones[map] or p.zones[tostring(map)])
    for _, n in ipairs(type(theirs) == "table" and theirs or {}) do
      if type(n) == "table" and n.kind == "ore" and type(n.x) == "number" and type(n.y) == "number"
        and type(n.name) == "string" then
        add(n.x, n.y, 0, 0, { n.name })
      end
    end
    places[map] = { of = mine, list = out }
    return out
  end

  -- spots the player chose to leave out (owner's ask, 1.68.0): off the routes and off the minimap.
  -- ForgeLedgerAccount.oreIgnore = { types = {[vein name] = true}, spots = {["map:x:y"] = true} }
  local function ignores()
    ForgeLedgerAccount = ForgeLedgerAccount or {}
    local g = ForgeLedgerAccount.oreIgnore
    if not g then g = {}; ForgeLedgerAccount.oreIgnore = g end
    g.types, g.spots = g.types or {}, g.spots or {}
    return g
  end
  -- a place joined from several counts as left out when one of them was
  local function skipped(s)
    local list = ignores().spots
    for _, k in ipairs(s.keys) do if list[k] then return true end end
    return false
  end
  local function skip(s, on)
    for _, k in ipairs(s.keys) do ignores().spots[k] = on or nil end
  end
  -- the vein a place is shown as: its first kind you haven't ignored, with its item and colours; nil when you ignore all
  -- it can be (1.85.0: ignoring Mithril hid places where Dark Iron comes up too)
  local function lead(s)
    local types = ignores().types
    if not types[s.name] then return s.name, s.item, s.ore end
    for _, k in ipairs(s.kinds or {}) do
      if not types[k] then return k, oreOf(k) end
    end
  end
  local function others(s, name)               -- what else it can be, as text
    local out = {}
    for _, k in ipairs(s.kinds or {}) do
      if k ~= name then out[#out + 1] = k .. (ignores().types[k] and " (ignored)" or "") end
    end
    return #out > 0 and table.concat(out, ", ") or nil
  end
  local function ignored(s)
    return skipped(s) or not lead(s)
  end

  function ns.OreCount() return #mySpots() end

  local function where()
    local map = C_Map.GetBestMapForUnit("player")
    local pos = map and C_Map.GetPlayerMapPosition(map, "player")
    if not pos then return nil end             -- dungeons give no position
    local x, y = pos:GetXY()
    if not x or not y or secret(x) or (x == 0 and y == 0) then return nil end
    return map, x, y
  end

  local me = {}
  local function locate()
    local map, x, y = where()
    if not map then me.map = nil; return false end
    me.map, me.x, me.y = map, x, y
    me.land, me.north, me.west = world(map, x, y)
    me.w, me.h = C_Map.GetMapWorldSize(map)
    return true
  end

  -- yards east and north of you, nil when it can't be told (another continent)
  local function offset(s)
    if s.land and me.land then
      if s.land ~= me.land then return nil end
      return me.west - s.west, s.north - me.north
    end
    if s.map ~= me.map or not me.w or not me.h then return nil end
    return (s.x - me.x) * me.w, (me.y - s.y) * me.h
  end

  local function pinOf(i)
    local f = pins[i]
    if f then return f end
    f = CreateFrame("Frame", nil, canvas)
    f:SetSize(PIN, PIN)
    f.edge = {}
    for j, e in ipairs({ { "TOPLEFT", "TOPRIGHT" }, { "BOTTOMLEFT", "BOTTOMRIGHT" }, { "TOPLEFT", "BOTTOMLEFT" },
                         { "TOPRIGHT", "BOTTOMRIGHT" } }) do
      local t = f:CreateTexture(nil, "OVERLAY")
      t:SetPoint(e[1]); t:SetPoint(e[2])
      if j <= 2 then t:SetHeight(2) else t:SetWidth(2) end
      f.edge[j] = t
    end
    -- hovering only: clicks and pings go to the minimap
    f:EnableMouse(true)
    if f.SetMouseClickEnabled then f:SetMouseClickEnabled(false) end
    if f.SetPropagateMouseMotion then pcall(f.SetPropagateMouseMotion, f, true) end
    f:SetScript("OnEnter", function(self)
      local s = self.spot
      if not s then return end
      GameTooltip:SetOwner(self, "ANCHOR_LEFT")
      local name, item, ore = lead(s)
      if not name then name, item, ore = s.name, s.item, s.ore end
      GameTooltip:SetText(name, ore and ore[3] or 1, ore and ore[4] or 1, ore and ore[5] or 1)
      local also = others(s, name)
      if also then GameTooltip:AddLine("Can also be: " .. also, 0.7, 0.7, 0.7, true) end
      if s.times > 0 then
        local ago = s.last > 0 and time() - s.last
        -- no count: ForeverGather's counts every swing
        GameTooltip:AddLine(ago and "Last mined " .. (ago < 3600 and math.max(1, math.floor(ago / 60)) .. " min ago"
          or ago < 172800 and math.floor(ago / 3600) .. " h ago" or math.floor(ago / 86400) .. " days ago")
          or "Mined before", 1, 1, 1)
      else
        GameTooltip:AddLine("Seen by other players in Forever" .. (ONLY_FOREVER[s.map] and "" or " (ForeverDB.net)"), 1, 1, 1)
      end
      if s.also and #s.also > 0 then
        GameTooltip:AddLine("Also under this square: " .. table.concat(s.also, ", "), 0.7, 0.7, 0.7, true)
      end
      local value = item and ns.ItemValue and ns.ItemValue(item) or 0
      if value > 0 then GameTooltip:AddLine("Ore: " .. ns.Money(value) .. " each", 0.96, 0.77, 0) end
      GameTooltip:AddLine("A recorded spot. The vein may not be up now.", 0.5, 0.5, 0.5, true)
      GameTooltip:Show()
    end)
    f:SetScript("OnLeave", function(self) if GameTooltip:GetOwner() == self then GameTooltip:Hide() end end)
    pins[i] = f
    return f
  end

  local function hideFrom(i)
    for j = i, #pins do pins[j]:Hide() end
  end

  local function dress(f, s)
    local _, _, o = lead(s)
    if f.spot == s and f.ore == o then return end
    f.spot, f.ore = s, o
    for _, t in ipairs(f.edge) do
      if o then t:SetColorTexture(o[3], o[4], o[5], 0.9) else t:SetColorTexture(1, 1, 1, 0.9) end
    end
  end

  -- your finds in the other zones, joined the same way
  local others_ = {}
  local function beside()
    local mine = mySpots()
    if others_.of ~= mine or others_.map ~= me.map then
      others_ = { of = mine, map = me.map, list = {} }
      local seen = { [me.map] = true }
      for _, m in ipairs(mine) do
        if not seen[m.map] then
          seen[m.map] = true
          for _, s in ipairs(zoneSpots(m.map)) do
            if s.times > 0 then others_.list[#others_.list + 1] = s end
          end
        end
      end
    end
    return others_.list
  end

  -- the spots the minimap could show in the next moments
  local function gather()
    wipe(near)
    if opts().ore == false or not ns.MyProfessions()[186] or not locate() then return end
    local view = C_Minimap and C_Minimap.GetViewRadius and C_Minimap.GetViewRadius()
    if not view or view <= 0 then return end
    local reach = (view * 1.5 + 40) ^ 2        -- a square map's corners are 1.41 x as far
    -- squares that would stand on one another are one, your own finds first; the tooltip names the others
    local apart = PIN * view / math.max(1, Minimap:GetWidth() / 2)
    for _, s in ipairs(zoneSpots(me.map)) do
      local e, n = offset(s)
      if e and e * e + n * n < reach and not ignored(s) then
        local under
        for _, o in ipairs(near) do
          if math.abs(o.e - e) < apart and math.abs(o.n - n) < apart then under = o; break end
        end
        if under then under.also[#under.also + 1] = lead(s)
        elseif #near < MAX then
          s.e, s.n, s.also = e, n, {}
          near[#near + 1] = s
        end
      end
    end
    for _, z in ipairs(beside()) do            -- your finds across the border
      local e, n = offset(z)
      if e and e * e + n * n < reach and not ignored(z) and #near < MAX then
        local free = true
        for _, o in ipairs(near) do free = free and not (math.abs(o.e - e) < apart and math.abs(o.n - n) < apart) end
        if free then z.e, z.n, z.also = e, n, {}; near[#near + 1] = z end
      end
    end
  end

  local function draw()
    if #near == 0 or not Minimap:IsVisible() or not locate() then hideFrom(1); return end
    local view = C_Minimap.GetViewRadius()
    if not view or view <= 0 then hideFrom(1); return end
    local half = Minimap:GetWidth() / 2
    local scale = half / view
    local cs, sn
    if GetCVar("rotateMinimap") == "1" then
      local facing = GetPlayerFacing()
      if not facing or secret(facing) then hideFrom(1); return end
      cs, sn = math.cos(facing), math.sin(facing)
    end
    local round = (GetMinimapShape and GetMinimapShape() or "ROUND") ~= "SQUARE"
    local inset = select(3, Minimap:GetHitRectInsets()) or 0      -- EllesmereUI's crop of the top and bottom
    local edge = half - PIN / 2
    local used = 0
    for _, s in ipairs(near) do
      local e, n = offset(s)
      if e then
        local x, y = e * scale, n * scale
        if cs then x, y = x * cs + y * sn, y * cs - x * sn end
        local inside
        if round then inside = x * x + y * y <= edge * edge
        else inside = math.abs(x) <= edge and math.abs(y) <= edge - math.max(0, inset) end
        if inside then
          used = used + 1
          local f = pinOf(used)
          dress(f, s)
          f:ClearAllPoints()
          f:SetPoint("CENTER", canvas, "CENTER", x, y)
          f:Show()
        end
      end
    end
    hideFrom(used + 1)
  end

  local function guard(fn)
    local ok, err = pcall(fn)
    if not ok then
      wipe(near)
      hideFrom(1)
      if ns.debug then ns.say("ore spots: " .. tostring(err)) end
    end
  end

  -- the range of Find Minerals as a circle round you (owner's ask, 1.66.0), while that tracking is on. Blizzard gives no
  -- figure: 185 yards is what GatherPath and Farm Route Planner use on Forever (100, the first try, was far too small for
  -- the owner, 1.66.1). It can be measured:
  -- /forgeledger range here, with the mouse on a dot that has just appeared. Drawn from short lines, so it stays thin at
  -- any size and can be cut off at a square map's edge.
  local RANGE, SEGMENTS, FIND_MINERALS = 185, 120, 2580
  local ring, drawn = {}, nil

  local function rangeYards()
    return tonumber(ForgeLedgerAccount and ForgeLedgerAccount.oreRange) or RANGE
  end

  local tracking = false
  local function readTracking()
    local count = C_Minimap and C_Minimap.GetNumTrackingTypes and C_Minimap.GetNumTrackingTypes() or 0
    for i = 1, count do
      local t = C_Minimap.GetTrackingInfo(i)
      if type(t) == "table" and not secret(t.spellID) and t.spellID == FIND_MINERALS then
        tracking = not secret(t.active) and t.active and true or false
        return
      end
    end
    tracking = false
  end

  local function hideRing()
    drawn = nil
    for _, l in ipairs(ring) do l:Hide() end
  end

  local function drawRing()
    local view = C_Minimap and C_Minimap.GetViewRadius and C_Minimap.GetViewRadius()
    if opts().range == false or not tracking or not view or view <= 0 then
      if drawn then hideRing() end
      return
    end
    local half = Minimap:GetWidth() / 2
    local r = rangeYards() / view * half
    local round = (GetMinimapShape and GetMinimapShape() or "ROUND") ~= "SQUARE"
    local tall = half - math.max(0, (select(3, Minimap:GetHitRectInsets())) or 0)
    local key = string.format("%.1f:%.1f:%.1f:%s", r, half, tall, tostring(round))
    if key == drawn then return end
    local function inside(x, y)
      if round then return x * x + y * y <= half * half end
      return math.abs(x) <= half and math.abs(y) <= tall
    end
    for i = 1, SEGMENTS do
      local l = ring[i]
      if not l then
        l = canvas:CreateLine(nil, "BACKGROUND")
        l:SetThickness(1.5)
        l:SetColorTexture(0.96, 0.77, 0, 0.6)
        ring[i] = l
      end
      local a, b = (i - 1) / SEGMENTS * 2 * math.pi, i / SEGMENTS * 2 * math.pi
      local x1, y1, x2, y2 = r * math.cos(a), r * math.sin(a), r * math.cos(b), r * math.sin(b)
      if inside(x1, y1) and inside(x2, y2) then
        l:SetStartPoint("CENTER", canvas, x1, y1)
        l:SetEndPoint("CENTER", canvas, x2, y2)
        l:Show()
      else
        l:Hide()
      end
    end
    drawn = key
  end

  local function guardRing(fn)
    local ok, err = pcall(fn)
    if not ok then
      tracking = false
      pcall(hideRing)
      if ns.debug then ns.say("range circle: " .. tostring(err)) end
    end
  end

  -- /forgeledger range [yards | here | reset]; without a word: on / off
  function ns.OreRange(arg)
    local set = tonumber(arg)
    if arg == "here" then
      local view = C_Minimap and C_Minimap.GetViewRadius and C_Minimap.GetViewRadius()
      local cx, cy = Minimap:GetCenter()
      if not view or not cx or not Minimap:IsMouseOver() then
        ns.say("put the mouse on a dot on the minimap first, then press Enter on /forgeledger range here.")
        return
      end
      local mx, my = GetCursorPosition()
      local s = Minimap:GetEffectiveScale()
      set = math.sqrt((mx / s - cx) ^ 2 + (my / s - cy) ^ 2) / (Minimap:GetWidth() / 2) * view
    elseif arg == "reset" then
      set = RANGE
    elseif arg ~= "" and not set then
      ns.say("/forgeledger range (on / off) | range 185 (yards) | range here (mouse on a dot) | range reset.")
      return
    end
    if set then
      if set < 20 or set > 400 then
        ns.say(string.format("%.0f yards can't be right (20 to 400). Nothing changed.", set))
        return
      end
      ForgeLedgerAccount = ForgeLedgerAccount or {}
      ForgeLedgerAccount.oreRange = math.floor(set + 0.5)
      opts().range = true
    else
      opts().range = opts().range == false
    end
    ns.say("the Find Minerals circle is " .. (opts().range and "on, at " .. rangeYards() .. " yards" or "off") .. ".")
    if canvas then guardRing(readTracking); guardRing(drawRing) end
    if opts().range and not tracking then ns.say("it shows while Find Minerals is on.") end
  end

  -- ---------------------------------------------------------------- farming routes (owner's ask, 1.67.0)
  -- A loop per zone you pick that passes within sight of every recorded spot you haven't ignored: Find Minerals shows veins
  -- from afar, so the loop only has to come within WITHIN yards (the owner's figure, 1.68.0). Short tours of the spots, and of a few places
  -- that see them all (nearest next, then 2-opt and moving single stops), lose stops, the biggest saving first, and are
  -- pulled in between the veins (1.74.0) while every spot stays in sight. They may run over themselves. Straight lines: the game gives addons no terrain. Kept in ForgeLedgerAccount.oreRoutes[map] =
  -- { on, pts = "x:y;x:y...", len, spots, within, sig }; a route only changes when you rebuild it.
  local WITHIN, ROUTE = 180, { 1, 0.42, 0.80 }
  local RIDE = 450                               -- ... and a vein seen past painted ground counts when it's at most this far to ride (1.83.0:
                                                 -- 180 sent routes into alcoves whose veins show from the road)
  local PLANNER = 4                              -- raised when routes get better, so older ones offer Rebuild

  local function routes()
    ForgeLedgerAccount = ForgeLedgerAccount or {}
    ForgeLedgerAccount.oreRoutes = ForgeLedgerAccount.oreRoutes or {}
    return ForgeLedgerAccount.oreRoutes
  end

  -- what you painted on the map: unpathable areas (owner's ask, 1.72.0) and where the route should go (1.73.0). The map as a
  -- grid COLS wide, kept in ForgeLedgerAccount.oreBlocked / oreRoads[map] = "256|row:from-to;row:from-to..." (1.72.0's
  -- had 128 columns and no number in front)
  local COLS = 256
  local SAVED = { block = "oreBlocked", road = "oreRoads", danger = "oreDanger" }      -- danger: 1.81.0
  local areas = {}                               -- [map] = { rows, block / road = { [row * COLS + column] = true }, n, sum = { block, road } }

  local function setCell(a, kind, i, on)
    if (a[kind][i] or false) == on then return false end
    if on and kind ~= "block" and a.block[i] then return false end       -- nothing goes over unpathable (owner's ask, 1.82.0)
    a[kind][i] = on or nil
    a.n[kind], a.sum[kind] = a.n[kind] + (on and 1 or -1), a.sum[kind] + (on and 1 or -1) * i * i
    if on then                                   -- a place is one of them: unpathable, else the last painted
      for other in pairs(SAVED) do if other ~= kind then setCell(a, other, i, false) end end
    end
    return true
  end

  local function area(map)
    if areas[map] then return areas[map] end
    local w, h = C_Map.GetMapWorldSize(map)
    if not w or not h or w <= 0 or h <= 0 then return nil end
    local a = { rows = math.max(1, math.floor(COLS * h / w + 0.5)), block = {}, road = {}, danger = {},
      n = { block = 0, road = 0, danger = 0 }, sum = { block = 0, road = 0, danger = 0 } }
    for kind, name in pairs(SAVED) do
      local saved = ForgeLedgerAccount and ForgeLedgerAccount[name] and ForgeLedgerAccount[name][map] or ""
      local k = COLS / (tonumber(saved:match("^(%d+)|")) or 128)
      for row, from, to in saved:gmatch("(%d+):(%d+)%-(%d+)") do
        for y = tonumber(row) * k, math.min(a.rows, (tonumber(row) + 1) * k) - 1 do
          for x = tonumber(from) * k, math.min(COLS, (tonumber(to) + 1) * k) - 1 do setCell(a, kind, y * COLS + x, true) end
        end
      end
    end
    areas[map] = a
    return a
  end

  local function eachRun(a, kind, fn)            -- fn(row, first column, last column) for every painted stretch
    if a.n[kind] == 0 then return end
    local cells = a[kind]
    for row = 0, a.rows - 1 do
      local from
      for c = 0, COLS do
        local on = c < COLS and cells[row * COLS + c]
        if on and not from then from = c elseif not on and from then fn(row, from, c - 1); from = nil end
      end
    end
  end

  local function saveArea(map)
    local a = area(map)
    if not a then return end
    ForgeLedgerAccount = ForgeLedgerAccount or {}
    for kind, name in pairs(SAVED) do
      local out = {}
      eachRun(a, kind, function(row, from, to) out[#out + 1] = row .. ":" .. from .. "-" .. to end)
      ForgeLedgerAccount[name] = ForgeLedgerAccount[name] or {}
      ForgeLedgerAccount[name][map] = #out > 0 and COLS .. "|" .. table.concat(out, ";") or nil
    end
  end

  -- ways you drew on the map (owner's ask, 1.77.0): "oneway" = through here, but not back (off a ledge); "travel" = straight
  -- from one end to the other, both ways (a tunnel, a bridge). They cross unpathable ground, and count as the straight ride.
  -- ForgeLedgerAccount.oreLinks[map] = "oneway:x1:y1:x2:y2;travel:..."
  local linked = {}                              -- [map] = { from = the text it was read from, { kind, x1, y1, x2, y2 }... }
  local function links(map)
    local text = ForgeLedgerAccount and ForgeLedgerAccount.oreLinks and ForgeLedgerAccount.oreLinks[map] or ""
    if linked[map] and linked[map].from == text then return linked[map] end
    local out = { from = text }
    for kind, x1, y1, x2, y2 in text:gmatch("(%a+):([%d%.]+):([%d%.]+):([%d%.]+):([%d%.]+)") do
      out[#out + 1] = { kind = kind, x1 = tonumber(x1), y1 = tonumber(y1), x2 = tonumber(x2), y2 = tonumber(y2) }
    end
    linked[map] = out
    return out
  end

  local function saveLinks(map, list)
    local out = {}
    for i, l in ipairs(list) do out[i] = string.format("%s:%.5f:%.5f:%.5f:%.5f", l.kind, l.x1, l.y1, l.x2, l.y2) end
    ForgeLedgerAccount = ForgeLedgerAccount or {}
    ForgeLedgerAccount.oreLinks = ForgeLedgerAccount.oreLinks or {}
    ForgeLedgerAccount.oreLinks[map] = #out > 0 and table.concat(out, ";") or nil
  end

  -- the ones a route is for, and a mark that changes when they do
  local function active(map)
    local out, sum = {}, 0
    for _, s in ipairs(zoneSpots(map)) do
      if not ignored(s) then
        out[#out + 1] = s
        sum = sum + s.x * 7919 + s.y * 104729
      end
    end
    local a, ways, drawnWays = area(map), links(map), 0
    for _, l in ipairs(ways) do
      drawnWays = drawnWays + l.x1 * 7919 + l.y1 * 104729 + l.x2 * 15013 + l.y2 * 27644 + (l.kind == "oneway" and 1 or 2)
    end
    return out, string.format("%d:%.2f", #out, sum) .. (#ways > 0 and string.format("/%d:%.2f", #ways, drawnWays) or "") .. (a and a.n.block + a.n.road > 0
      and string.format(":%d:%.0f:%d:%.0f", a.n.block, a.sum.block, a.n.road, a.sum.road) or "")
      .. (a and a.n.danger > 0 and string.format("!%d:%.0f", a.n.danger, a.sum.danger) or "")
  end

  -- twice the area inside a loop; the sign says which way round it goes
  local function around(t)
    local a = 0
    for i = 1, #t do
      local p, q = t[i], t[i % #t + 1]
      a = a + p.x * q.y - q.x * p.y
    end
    return a
  end

  local function flat(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end

  -- how far a place is from the line between two stops
  local function off(p, a, b)
    local vx, vy = b.x - a.x, b.y - a.y
    local l = vx * vx + vy * vy
    local t = l == 0 and 0 or math.max(0, math.min(1, ((p.x - a.x) * vx + (p.y - a.y) * vy) / l))
    return math.sqrt((p.x - a.x - t * vx) ^ 2 + (p.y - a.y - t * vy) ^ 2)
  end

  -- long work is spread over frames
  local began, spent, share = 0, 0, 8            -- when this frame's part began, ms worked in all, ms a frame
  local function breathe()
    local ms = debugprofilestop() - began
    if ms > share then spent = spent + ms; coroutine.yield() end
  end

  -- ways over a painted map, while a route is worked out; nil when nothing's painted, and then every way is the straight
  -- line. net = { W = weight of every cell (false = unpathable; a border of those all round saves checking the edges),
  -- S = cells in a row of W, rows, cw, ch (a cell in yards), roads, targets = the stops, raw, legs }. With a painted route,
  -- a yard off it counts as OFFROAD yards.
  -- Where you painted danger (owner's ask, 1.81.0) a yard counts as DANGER: fights cost time, so routes go round when that's
  -- shorter. net.risk = 1 for such a cell and 0 for others, net.calm = the weights without danger, net.weighted = not all 1.
  local OFFROAD, DANGER = 4, 3
  local net
  local function makeNet(a, w, h, ways)
    local S = COLS + 2
    local W, roads = {}, a.n.road > 0
    local risk, calm = a.n.danger > 0 and {} or nil, a.n.danger > 0 and {} or nil
    local open = {}                              -- the same without the painted route and the one-way lines: what can be ridden
    for i = 1, S * (a.rows + 2) do W[i], open[i] = false, false; if risk then risk[i], calm[i] = false, false end end
    for row = 0, a.rows - 1 do
      for c = 0, COLS - 1 do
        local i = row * COLS + c
        if not a.block[i] then
          local k, w = (row + 1) * S + c + 2, roads and not a.road[i] and OFFROAD or 1
          W[k], open[k] = w, 1
          if risk then
            risk[k], calm[k] = a.danger[i] and 1 or 0, w
            if a.danger[i] then W[k] = w * DANGER end
          end
        end
      end
    end
    return { W = W, S = S, rows = a.rows, cw = w / COLS, ch = h / a.rows, roads = roads, targets = {}, raw = {}, legs = {},
      ways = ways, out = {}, into = {}, open = open, views = {},
      risk = risk, calm = calm, weighted = roads or risk ~= nil }
  end

  local function cellAt(x, y)
    return (math.max(0, math.min(net.rows - 1, math.floor(y / net.ch))) + 1) * net.S
      + math.max(0, math.min(COLS - 1, math.floor(x / net.cw))) + 2
  end
  local function middle(i)
    local c = (i - 1) % net.S
    return { x = (c - 0.5) * net.cw, y = ((i - 1 - c) / net.S - 0.5) * net.ch }
  end

  -- the ways you drew, as steps from cell to cell: net.out[cell] = { { to, cost, kind } }, net.into the other way
  local function layWays(w, h)
    local W = net.W
    local function open(p)                       -- its cell, else the nearest unpainted one within 60 yards
      local i = cellAt(p.x, p.y)
      if W[i] then return i end
      local least, at
      local rx, ry = math.ceil(60 / net.cw), math.ceil(60 / net.ch)
      for y = -ry, ry do
        for x = -rx, rx do
          local q = { x = p.x + x * net.cw, y = p.y + y * net.ch }
          if q.x >= 0 and q.y >= 0 and q.x < COLS * net.cw and q.y < net.rows * net.ch then
            local j, d = cellAt(q.x, q.y), flat(p, q)
            if W[j] and d <= 60 and (not least or d < least) then least, at = d, j end
          end
        end
      end
      return at
    end
    local ends = {}
    for k, l in ipairs(net.ways) do ends[k] = { { x = l.x1 * w, y = l.y1 * h }, { x = l.x2 * w, y = l.y2 * h } } end
    for k, l in ipairs(net.ways) do              -- no other way over a one-way line than along it
      if l.kind == "oneway" then
        local a, b = ends[k][1], ends[k][2]
        local n = math.ceil(flat(a, b) / math.min(net.cw, net.ch) * 2)
        for i = 1, n - 1 do
          local q = { x = a.x + (b.x - a.x) * i / n, y = a.y + (b.y - a.y) * i / n }
          if flat(q, a) > 1.5 * net.cw and flat(q, b) > 1.5 * net.cw then W[cellAt(q.x, q.y)] = false end
        end
      end
    end
    local function add(i, j, kind)
      local cost = math.max(1, math.floor(flat(middle(i), middle(j)) / net.cw * 10 + 0.5))
      net.out[i], net.into[j] = net.out[i] or {}, net.into[j] or {}
      table.insert(net.out[i], { j, cost, kind })
      table.insert(net.into[j], { i, cost, kind })
    end
    for k, l in ipairs(net.ways) do
      local i, j = open(ends[k][1]), open(ends[k][2])
      if i and j and i ~= j then
        add(i, j, l.kind)
        if l.kind == "oneway" then net.directed = true else add(j, i, l.kind) end
      end
    end
  end

  -- what a straight line costs, in yards (more off the painted route); nil when it crosses something unpathable
  local function straight(a, b, W)               -- through every cell the line crosses, however short the piece
    W = W or net.W
    local S = net.S
    local x, y = a.x / net.cw, a.y / net.ch
    local dx, dy = b.x / net.cw - x, b.y / net.ch - y
    local c, row = math.max(0, math.min(COLS - 1, math.floor(x))), math.max(0, math.min(net.rows - 1, math.floor(y)))
    local i = (row + 1) * S + c + 2
    local sx, sy = dx > 0 and 1 or -1, dy > 0 and 1 or -1
    local ex, ey = dx ~= 0 and math.abs(1 / dx) or math.huge, dy ~= 0 and math.abs(1 / dy) or math.huge
    local tx = dx ~= 0 and (dx > 0 and c + 1 - x or x - c) * ex or math.huge
    local ty = dy ~= 0 and (dy > 0 and row + 1 - y or y - row) * ey or math.huge
    local t, sum = 0, 0
    while true do
      local v = W[i]
      if not v then return nil end
      local to = math.min(tx, ty, 1)
      sum = sum + v * (to - t)
      if to >= 1 - 1e-9 then return flat(a, b) * sum end
      t = to
      if tx <= ty then i, tx = i + sx, tx + ex else i, ty = i + sy * S, ty + ey end
    end
  end

  -- every cell that can be reached from one
  local function reach(start, ways)
    local W, S = net.W, net.S
    local seen, list, k = { [start] = true }, { start }, 1
    while list[k] do
      if k % 500 == 0 then breathe() end
      local i = list[k]
      for _, j in ipairs({ i + 1, i - 1, i + S, i - S }) do
        if W[j] and not seen[j] then seen[j] = true; list[#list + 1] = j end
      end
      for _, l in ipairs(ways[i] or {}) do
        if W[l[1]] and not seen[l[1]] then seen[l[1]] = true; list[#list + 1] = l[1] end
      end
      k = k + 1
    end
    return seen
  end

  local function ground(start)                   -- ... and got back from
    local there = reach(start, net.out)
    if not net.directed then return there end
    local back, both = reach(start, net.into), {}
    for i in pairs(there) do if back[i] then both[i] = true end end
    return both
  end

  -- the cheapest ways over the grid from a stop to all the others: net.raw[a][b] = { cost, the cells from b back to a,
  -- link = { [n] = kind: the nth was reached along a way you drew } }
  local best, from = {}, {}
  local function explore(a)
    local W, S = net.W, net.S
    local total, start = #W, cellAt(a.x, a.y)
    for i = 1, total do best[i] = math.huge end
    local wanted, left = {}, 0
    for _, t in ipairs(net.targets) do
      local i = cellAt(t.x, t.y)
      if not wanted[i] then wanted[i] = true; left = left + 1 end
    end
    best[start], from[start] = 0, start
    local lists, d, last, done = { [0] = { start } }, 0, 0, 0
    local best, from, outs = best, from, net.out
    local near = { 1, -1, S, -S }
    local slant, side1, side2 = { S + 1, S - 1, 1 - S, -S - 1 }, { S, S, -S, -S }, { 1, -1, 1, -1 }
    while d <= last and left > 0 do
      local list = lists[d]
      if list then
        lists[d] = nil
        for _, i in ipairs(list) do
          if best[i] == d then
            done = done + 1
            if done % 200 == 0 then breathe() end
            if wanted[i] then wanted[i] = nil; left = left - 1 end
            local v = W[i]
            local ways = outs[i]
            for x = 1, ways and #ways or 0 do
              local j, nd = ways[x][1], d + ways[x][2]
              if nd < best[j] then
                best[j], from[j] = nd, -i        -- below 0: along a drawn way
                local to = lists[nd]
                if to then to[#to + 1] = j else lists[nd] = { j } end
                if nd > last then last = nd end
              end
            end
            for k = 1, 4 do
              local j = i + near[k]
              local w = W[j]
              if w then
                local nd = d + 5 * (v + w)
                if nd < best[j] then
                  best[j], from[j] = nd, i
                  local to = lists[nd]
                  if to then to[#to + 1] = j else lists[nd] = { j } end
                  if nd > last then last = nd end
                end
              end
              j = i + slant[k]                   -- not diagonally past an unpathable corner
              w = W[j]
              if w and best[j] > d + 7 * (v + w) and W[i + side1[k]] and W[i + side2[k]] then
                local nd = d + 7 * (v + w)
                if nd < best[j] then
                  best[j], from[j] = nd, i
                  local to = lists[nd]
                  if to then to[#to + 1] = j else lists[nd] = { j } end
                  if nd > last then last = nd end
                end
              end
            end
          end
        end
      end
      d = d + 1
    end
    local out = {}
    for _, t in ipairs(net.targets) do
      local i = cellAt(t.x, t.y)
      if best[i] < math.huge then
        local path = { cost = best[i] / 10 * net.cw, link = {}, i }
        while i ~= start do
          local before = from[i]
          if before < 0 then
            before = -before
            for _, l in ipairs(net.out[before]) do if l[1] == i then path.link[#path] = l[3] end end
          end
          i = before
          path[#path + 1] = i
        end
        out[t] = path
      end
    end
    net.raw[a] = out
  end

  -- the way from one stop to the next: its corners, and what it costs
  local function leg(a, b)
    local known = net.legs[a] and net.legs[a][b]
    if known then return known end
    breathe()
    local way
    local line = straight(a, b)
    if a == b or line and (not net.weighted or line <= flat(a, b) * 1.0001) then
      way = { a, b, len = line or 0 }
    else
      if not net.raw[a] then explore(a) end
      local raw = net.raw[a][b]
      if not raw then
        way = { a, b, len = 1e6 + flat(a, b) }
      else
        local path, cost = { a }, { 0 }
        for k = #raw, 1, -1 do
          path[#path + 1] = middle(raw[k])
          path[#path].link = raw.link[k - 1]     -- a drawn way starts here, to the next
        end
        path[#path + 1] = b
        for k = 2, #path do
          local p, q = path[k - 1], path[k]
          cost[k] = cost[k - 1] + (p.link and flat(p, q) or straight(p, q) or 1e6)
        end
        way = { a, len = 0 }                     -- pulled tight where that costs no more
        local k = 1
        while k < #path do
          local j, paid = k + 1, cost[k + 1] - cost[k]
          while j < #path and not path[k].link and not path[j].link do
            local c = straight(path[k], path[j + 1])
            if not c or c > (cost[j + 1] - cost[k]) * 1.001 then break end
            j, paid = j + 1, c
          end
          breathe()
          way[#way + 1] = path[j]
          way.len = way.len + paid
          k = j
        end
        if line and line <= way.len then way = { a, b, len = line } end
      end
    end
    net.legs[a] = net.legs[a] or {}
    net.legs[a][b] = way
    if #net.ways == 0 then                       -- the same back
      local back = { len = way.len }
      for i = #way, 1, -1 do back[#back + 1] = way[i] end
      net.legs[b] = net.legs[b] or {}
      net.legs[b][a] = back
    end
    return way
  end

  local function dist(a, b) return net and leg(a, b).len or flat(a, b) end

  -- the same, quicker and a little too long: for comparing many orders of the stops
  local function rough(a, b)
    if not net then return flat(a, b) end
    local known = net.legs[a] and net.legs[a][b]
    if known then return known.len end
    local line = straight(a, b)
    if line and (not net.weighted or line <= flat(a, b) * 1.0001) then return leg(a, b).len end
    if line and not net.roads then return line end         -- through danger: the way round it is worked out later
    if not net.directed and net.raw[b] and net.raw[b][a] then return net.raw[b][a].cost end
    if not net.raw[a] then explore(a) end
    return net.raw[a][b] and net.raw[a][b].cost or 1e6 + flat(a, b)
  end

  -- which cells a spot is any use from (owner's ask, 1.80.0): a vein behind a painted ridge shows on the minimap, but it's a
  -- long way round to it. So it counts only from where it can be ridden to within RIDE yards: straight, or round what's
  -- painted, or down a one-way skip (never along a travel line: you can't land). net.views[p] = { [cell] = true }, or nothing
  -- when no paint is near, and then distance alone decides. False when the spot itself can't be ridden to.
  local function view(p, land, within)
    local open, S, cw, ch = net.open, net.S, net.cw, net.ch
    breathe()
    local x1, x2 = math.max(0, math.floor((p.x - within) / cw)), math.min(COLS - 1, math.floor((p.x + within) / cw))
    local y1, y2 = math.max(0, math.floor((p.y - within) / ch)), math.min(net.rows - 1, math.floor((p.y + within) / ch))
    local start, least, paint = cellAt(p.x, p.y), nil, false
    local todo, left = {}, 0                     -- the cells in range: once all are reached the rest is of no use
    if not land[start] then start = nil end
    for row = y1, y2 do
      for c = x1, x2 do
        local i = (row + 1) * S + c + 2
        if not open[i] then paint = true
        elseif ((c + 0.5) * cw - p.x) ^ 2 + ((row + 0.5) * ch - p.y) ^ 2 <= (within + cw) ^ 2 then
          todo[i] = true; left = left + 1
        end
        if not start or least then               -- painted over: from the nearest ground beside it, 30 yards at most
          local d = ((c + 0.5) * cw - p.x) ^ 2 + ((row + 0.5) * ch - p.y) ^ 2
          if land[i] and d <= 900 and (not least or d < least) then least, start = d, i end
        end
      end
    end
    if not start then return false end
    if not paint then return nil end
    local from = least and middle(start) or p
    local seen, done, far, limit = {}, {}, { [start] = 0 }, RIDE / cw * 10
    local lists, d = { [0] = { start } }, 0
    local near, slant = { 1, -1, S, -S }, { S + 1, S - 1, 1 - S, -S - 1 }
    local side1, side2 = { S, S, -S, -S }, { 1, -1, 1, -1 }
    local function to(j, nd)
      if nd <= limit and nd < (far[j] or math.huge) then
        far[j] = nd
        if lists[nd] then table.insert(lists[nd], j) else lists[nd] = { j } end
      end
    end
    while d <= limit and left > 0 do
      if d % 40 == 0 then breathe() end
      for _, i in ipairs(lists[d] or {}) do
        if far[i] == d and not done[i] then
          done[i] = true
          if todo[i] then seen[i] = true; left = left - 1 end
          for k = 1, 4 do
            local j = i + near[k]
            if open[j] then to(j, d + 10) end
            j = i + slant[k]
            if open[j] and open[i + side1[k]] and open[i + side2[k]] then to(j, d + 14) end
          end
          for _, l in ipairs(net.into[i] or {}) do if l[3] == "oneway" then to(l[1], d + l[2]) end end
        end
      end
      d = d + 1
    end
    for row = y1, y2 do                          -- the grid's ways are a little too long: straight lines count whole
      breathe()
      for c = x1, x2 do
        local i = (row + 1) * S + c + 2
        if open[i] and not seen[i] then
          local q = { x = (c + 0.5) * cw, y = (row + 0.5) * ch }
          if flat(q, from) <= within + cw and straight(q, from, open) then seen[i] = true end
        end
      end
    end
    return seen
  end

  -- is a place in sight, and to be got to, from somewhere on a straight stretch? link = the way you drew it runs along:
  -- nothing counts from a travel line, where you're on a flying mount (owner's ask, 1.80.0)
  local function covers(p, a, b, within, link)
    if link == "travel" or off(p, a, b) > within then return false end
    local seen = net and net.views[p]
    if not seen then return true end
    local vx, vy = b.x - a.x, b.y - a.y          -- the part of it within range, cell by cell
    local l = vx * vx + vy * vy
    local t1, t2 = 0, 0
    if l > 0 then
      local mid = ((p.x - a.x) * vx + (p.y - a.y) * vy) / l
      local gap = (a.x + mid * vx - p.x) ^ 2 + (a.y + mid * vy - p.y) ^ 2
      local half = math.sqrt(math.max(0, within * within - gap) / l)
      t1, t2 = math.max(0, mid - half), math.min(1, mid + half)
    end
    local cw, ch, S = net.cw, net.ch, net.S
    local x, y = (a.x + t1 * vx) / cw, (a.y + t1 * vy) / ch
    local dx, dy = (t2 - t1) * vx / cw, (t2 - t1) * vy / ch
    local c, row = math.max(0, math.min(COLS - 1, math.floor(x))), math.max(0, math.min(net.rows - 1, math.floor(y)))
    local i = (row + 1) * S + c + 2
    if seen[i] then return true end
    local sx, sy = dx > 0 and 1 or -1, dy > 0 and S or -S
    local ex, ey = dx ~= 0 and math.abs(1 / dx) or math.huge, dy ~= 0 and math.abs(1 / dy) or math.huge
    local tx = dx ~= 0 and (dx > 0 and c + 1 - x or x - c) * ex or math.huge
    local ty = dy ~= 0 and (dy > 0 and row + 1 - y or y - row) * ey or math.huge
    while tx < 1 or ty < 1 do
      if tx <= ty then i, tx = i + sx, tx + ex else i, ty = i + sy, ty + ey end
      if seen[i] then return true end
    end
    return false
  end

  -- is a place within sight of the way between two stops?
  local function inSight(p, a, b, within)
    if not net then return off(p, a, b) <= within end
    local way = leg(a, b)
    if flat(p, a) + flat(p, b) > way.len + 2 * within + 1 then return false end      -- too far from any way that long
    for i = 1, #way - 1 do if covers(p, way[i], way[i + 1], within, way[i].link) then return true end end
    return false
  end

  -- where to stand for every place: on the painted route when that's within sight of it; else the place itself, or the
  -- ground beside it when it's painted over. -> the places that can be ridden to, a stop for each
  local function standing(places, within)
    if not net then return places, places end
    local W, S = net.W, net.S
    local function nearest(p, land, road, view)
      breathe()
      local least, at
      local x1, x2 = math.max(0, math.floor((p.x - within) / net.cw)), math.min(COLS - 1, math.floor((p.x + within) / net.cw))
      for row = math.max(0, math.floor((p.y - within) / net.ch)), math.min(net.rows - 1, math.floor((p.y + within) / net.ch)) do
        for c = x1, x2 do
          local i = (row + 1) * S + c + 2
          if W[i] and (not land or land[i]) and (not road or W[i] == 1) and (not view or view[i]) then
            local d = ((c + 0.5) * net.cw - p.x) ^ 2 + ((row + 0.5) * net.ch - p.y) ^ 2
            if d <= within * within and (not least or d < least) then least, at = d, i end
          end
        end
      end
      return at
    end
    -- painting can cut the zone in parts: the one with the most places counts
    local parts, main = {}, nil
    for _, p in ipairs(places) do
      local i = cellAt(p.x, p.y)
      if not W[i] then i = nearest(p) end
      local mine
      for _, part in ipairs(parts) do if i and part.land[i] then mine = part end end
      if i and not mine then mine = { land = ground(i), n = 0 }; parts[#parts + 1] = mine end
      if mine then
        mine.n = mine.n + 1
        if not main or mine.n > main.n then main = mine end
      end
    end
    -- the ground that can be reached without going through danger: the part of it with the most spots
    local safe
    if net.risk and main then
      local whole, some = net.W, {}
      for i = 1, #whole do some[i] = whole[i] and net.risk[i] == 0 and whole[i] end
      net.W = some                               -- (what reach() goes over)
      local most, tried = 0, {}
      for _, p in ipairs(places) do
        local i = cellAt(p.x, p.y)
        if some[i] and main.land[i] then
          local mine
          for _, part in ipairs(tried) do if part.land[i] then mine = part end end
          if not mine then mine = { land = ground(i), n = 0 }; tried[#tried + 1] = mine end
          mine.n = mine.n + 1
          if mine.n > most then most, safe = mine.n, mine.land end
        end
      end
      net.W = whole
      net.safe, net.risky = safe or {}, {}       -- risky[spot]: only from danger, or behind it
    end
    local seen, stand = {}, {}
    for _, p in ipairs(main and places or {}) do
      local sight = view(p, main.land, within)
      local q
      if sight ~= false then
        net.views[p] = sight
        local i = net.roads and nearest(p, main.land, true, sight)
        q = i and middle(i)
        if net.risk then                         -- from safe ground when it's in sight from there
          local own = net.safe[cellAt(p.x, p.y)] and p
          local calm = own or nearest(p, net.safe, false, sight)
          if not calm then net.risky[p] = true elseif not q then q = own or middle(calm) end
        end
        q = q or main.land[cellAt(p.x, p.y)] and p
        if not q then
          i = nearest(p, main.land, false, sight)
          q = i and middle(i)
        end
      end
      if q then seen[#seen + 1] = p; stand[#stand + 1] = q end
    end
    net.land = main and main.land
    return seen, stand
  end

  local function loopLength(t)
    local sum = 0
    for i = 1, #t do sum = sum + dist(t[i], t[i % #t + 1]) end
    return sum
  end

  local function improve(t)
    local n, sqrt = #t, math.sqrt
    local last, size = {}, {}                    -- a stop's way to the next, as measured last
    local changed, rounds = true, 0
    while changed and rounds < 40 do
      changed, rounds = false, rounds + 1
      for i = 1, n - 2 do                        -- 2-opt: uncross two lines
        breathe()
        local a, b, ab
        for j = i + 2, n do
          if not (i == 1 and j == n) then
            local c, d = t[j], t[j % n + 1]
            if not ab then
              a, b = t[i], t[i + 1]
              ab = rough(a, b) - 0.01
            end
            local cd = last[c] == d and size[c]
            if not cd then
              cd = rough(c, d)
              last[c], size[c] = d, cd
            end
            local now = ab + cd
            -- (the straight lines first: a way round is never shorter)
            local better = sqrt((a.x - c.x) ^ 2 + (a.y - c.y) ^ 2)
            better = better < now and better + sqrt((b.x - d.x) ^ 2 + (b.y - d.y) ^ 2) < now and rough(a, c) + rough(b, d)
            if better and net and net.directed then        -- what's between is ridden the other way
              for k = i + 1, j - 1 do better = better + rough(t[k + 1], t[k]) - rough(t[k], t[k + 1]) end
            end
            if better and better < now then
              local lo, hi = i + 1, j
              while lo < hi do t[lo], t[hi] = t[hi], t[lo]; lo, hi = lo + 1, hi - 1 end
              changed, ab = true, nil
            end
          end
        end
      end
      if n >= 4 then
        for i = 1, n do                          -- one stop to a better place
          breathe()
          local p, a, b = t[i], t[(i - 2) % n + 1], t[i % n + 1]
          local gain = rough(a, p) + rough(p, b) - rough(a, b)
          local after, best
          for j = 1, n do
            local k = j % n + 1
            if j ~= i and k ~= i then
              local limit = math.min(gain - 0.01, best or math.huge)
              local u, w = t[j], t[k]
              local uw = last[u] == w and size[u]
              if not uw then
                uw = rough(u, w)
                last[u], size[u] = w, uw
              end
              if sqrt((u.x - p.x) ^ 2 + (u.y - p.y) ^ 2) + sqrt((w.x - p.x) ^ 2 + (w.y - p.y) ^ 2) - uw < limit then
                local cost = rough(u, p) + rough(p, w) - uw
                if cost < limit then best, after = cost, t[j] end
              end
            end
          end
          if after then
            table.remove(t, i)
            for j = 1, #t do
              if t[j] == after then table.insert(t, j + 1, p); break end
            end
            changed = true
          end
        end
      end
    end
  end

  local function sees(t, spotsHere, within)
    for _, p in ipairs(spotsHere) do
      local ok = false
      for i = 1, #t do
        if inSight(p, t[i], t[i % #t + 1], within) then ok = true; break end
      end
      if not ok then return false end
    end
    return true
  end

  -- drop the stop that saves the most while every spot stays in sight, again and again until none can go. What each stretch
  -- sees is kept from one drop to the next: checking it all again took 80% of a route's time (1.78.0)
  local function dropStops(t, spotsHere, within)
    local seen, count = {}, {}                   -- seen[i] = the spots (numbers) in sight from stop i to the next
    local function look(a, b)
      local out = {}
      for k, p in ipairs(spotsHere) do if inSight(p, a, b, within) then out[#out + 1] = k end end
      return out
    end
    for i = 1, #t do
      breathe()
      seen[i] = look(t[i], t[i % #t + 1])
      for _, k in ipairs(seen[i]) do count[k] = (count[k] or 0) + 1 end
    end
    local function fits(h, i, a, b)              -- does a straight to b still see what only those two stretches do?
      for _, k in ipairs(seen[h]) do count[k] = count[k] - 1 end
      for _, k in ipairs(seen[i]) do count[k] = count[k] - 1 end
      local ok = true
      for _, list in ipairs({ seen[h], seen[i] }) do
        for _, k in ipairs(list) do
          if count[k] < 1 and not inSight(spotsHere[k], a, b, within) then ok = false; break end
        end
        if not ok then break end
      end
      for _, k in ipairs(seen[h]) do count[k] = count[k] + 1 end
      for _, k in ipairs(seen[i]) do count[k] = count[k] + 1 end
      return ok
    end
    local can = {}                               -- [stop] = what dropping it saves, false = it can't go; nil = not worked out
    while #t > 2 do                              -- two stops: out and back over the same ground
      local n, best, at = #t, nil, nil
      for i = 1, n do
        local p = t[i]
        if can[p] == nil then
          breathe()
          local h = (i - 2) % n + 1
          local a, b = t[h], t[i % n + 1]
          can[p] = fits(h, i, a, b) and dist(a, p) + dist(p, b) - dist(a, b) or false
        end
        if can[p] and (not best or can[p] > best) then best, at = can[p], i end
      end
      if not at then return end
      local h = (at - 2) % n + 1
      local a, b = t[h], t[at % n + 1]
      local new, again = look(a, b), {}
      for _, k in ipairs(seen[h]) do count[k] = count[k] - 1; again[k] = true end
      for _, k in ipairs(seen[at]) do count[k] = count[k] - 1; again[k] = true end
      for _, k in ipairs(new) do count[k] = count[k] + 1; again[k] = true end
      seen[h] = new
      can[t[at]] = nil
      table.remove(t, at); table.remove(seen, at)
      -- the two stops beside it, and those whose stretches share a spot with what changed
      n = #t
      can[a], can[b] = nil, nil
      for i = 1, n do
        if can[t[i]] ~= nil then
          for _, list in ipairs({ seen[(i - 2) % n + 1], seen[i] }) do
            for _, k in ipairs(list) do if again[k] then can[t[i]] = nil; break end end
            if can[t[i]] == nil then break end
          end
        end
      end
    end
  end

  -- a tour made shorter: stops dropped and the rest put in a better order while every spot stays in sight
  local function shorten(t, spotsHere, within)
    for _ = 1, 3 do
      dropStops(t, spotsHere, within)
      local tidy = {}
      for i, p in ipairs(t) do tidy[i] = p end
      improve(tidy)
      if loopLength(tidy) < loopLength(t) - 1 and sees(tidy, spotsHere, within) then t = tidy else break end
    end
    return t
  end

  -- few places from which every spot is in sight, anywhere on the map: the best place of a grid first, then the best for
  -- what's left (owner's report, 1.74.0: stops only at the veins themselves made loops hug the edges of a zone)
  local function lookouts(spotsHere, stand, within, shift)
    local STEP = 60
    local spotsAt, keys = {}, {}
    for k, p in ipairs(spotsHere) do
      breathe()
      for x = math.ceil((p.x - within - shift) / STEP), math.floor((p.x + within - shift) / STEP) do
        for y = math.ceil((p.y - within - shift) / STEP), math.floor((p.y + within - shift) / STEP) do
          local q = { x = x * STEP + shift, y = y * STEP + shift }
          local key = x * 10000 + y
          local sight = net and net.views[p]
          if flat(p, q) <= within - 1 and (not sight or q.x >= 0 and q.y >= 0 and sight[cellAt(q.x, q.y)])
            and (not (net and net.risk) or net.risky[p] or q.x >= 0 and q.y >= 0 and net.safe[cellAt(q.x, q.y)]) and (spotsAt[key] or q.x >= 0 and q.y >= 0
            and (not net or q.x < COLS * net.cw and q.y < net.rows * net.ch and net.land[cellAt(q.x, q.y)])) then
            if not spotsAt[key] then spotsAt[key] = { at = q }; keys[#keys + 1] = key end
            table.insert(spotsAt[key], k)
          end
        end
      end
    end
    local out, seen, left = {}, {}, #spotsHere
    while left > 0 do
      breathe()
      local most, pick
      for _, key in ipairs(keys) do
        local n = 0
        for _, k in ipairs(spotsAt[key]) do if not seen[k] then n = n + 1 end end
        if n > (most or 0) then most, pick = n, key end
      end
      if not pick then break end
      out[#out + 1] = spotsAt[pick].at
      for _, k in ipairs(spotsAt[pick]) do if not seen[k] then seen[k] = true; left = left - 1 end end
    end
    for k, q in ipairs(stand) do if not seen[k] then out[#out + 1] = q end end
    return out
  end

  -- the loop as a line with all its corners: ways round paint included
  local function outline(t)
    local full = {}
    for i = 1, #t do
      local way = net and leg(t[i], t[i % #t + 1]) or { t[i] }
      for k = 1, math.max(1, #way - 1) do full[#full + 1] = way[k] end
    end
    return full
  end

  local function price(a, b)
    if net then return straight(a, b) or 1e6 + flat(a, b) end
    return flat(a, b)
  end
  local function stretch(a, b) return a.link and flat(a, b) or price(a, b) end
  local function total(t)
    local sum = 0
    for i = 1, #t do sum = sum + stretch(t[i], t[i % #t + 1]) end
    return sum
  end

  -- the same line with corners along its long stretches too
  local function split(t, each)
    local v = {}
    for i = 1, #t do
      local a, b = t[i], t[i % #t + 1]
      local parts = a.link and 1 or math.max(1, math.ceil(flat(a, b) / each))
      for k = 0, parts - 1 do
        v[#v + 1] = { x = a.x + (b.x - a.x) * k / parts, y = a.y + (b.y - a.y) * k / parts, link = a.link }
      end
    end
    return v
  end

  -- pull the line in: its corners move wherever that makes it cheaper while every spot stays in sight. It may lie on itself.
  local function tighten(t, spotsHere, within)
    within = within + 0.01                       -- so none that was just in sight counts as unseen
    for _ = 1, 4 do
      local was = total(t)
      local v = split(t, 150)                    -- corners to move
      local function held(i) return v[i].link or v[(i - 2) % #v + 1].link end      -- the ends of a drawn way stay
      local seen, count = {}, {}
      local function look(i, by)
        if by < 0 then
          for k in pairs(seen[i]) do count[k] = count[k] - 1 end
          return
        end
        local s, a, b = {}, v[i], v[i % #v + 1]
        seen[i] = s
        if a.link == "travel" then return end
        local views = net and net.views
        local ax, ay, vx, vy, far = a.x, a.y, b.x - a.x, b.y - a.y, within * within
        local l = vx * vx + vy * vy
        for k = 1, #spotsHere do                 -- off(), written out: this runs the most
          local p = spotsHere[k]
          local x, y = p.x - ax, p.y - ay
          local t = l == 0 and 0 or (x * vx + y * vy) / l
          if t > 1 then t = 1 elseif t < 0 then t = 0 end
          x, y = x - t * vx, y - t * vy
          if x * x + y * y <= far and (not views or not views[p] or covers(p, a, b, within)) then s[k] = true; count[k] = (count[k] or 0) + 1 end
        end
      end
      for i = 1, #v do look(i, 1) end
      local function only(h, i)                  -- the spots nothing but these two stretches sees
        local out = {}
        for k in pairs(seen[h]) do if count[k] - 1 - (seen[i][k] and 1 or 0) < 1 then out[#out + 1] = spotsHere[k] end end
        for k in pairs(seen[i]) do if not seen[h][k] and count[k] < 2 then out[#out + 1] = spotsHere[k] end end
        return out
      end
      local turnX, turnY = {}, {}
      for d = 1, 8 do turnX[d], turnY[d] = math.cos(d * math.pi / 4), math.sin(d * math.pi / 4) end
      for _, step in ipairs({ 160, 80, 40, 20, 8 }) do
        for _ = 1, 8 do
          local moved = false
          for i = 1, #v do
            breathe()
            local h, a, b = (i - 2) % #v + 1, v[(i - 2) % #v + 1], v[i % #v + 1]
            local now = price(a, v[i]) + price(v[i], b)
            local must, to
            for d = held(i) and 9 or 0, 8 do
              local x, y
              if d == 0 then x, y = (a.x + b.x) / 2, (a.y + b.y) / 2
              else x, y = v[i].x + step * turnX[d], v[i].y + step * turnY[d] end
              if math.sqrt((a.x - x) ^ 2 + (a.y - y) ^ 2) + math.sqrt((b.x - x) ^ 2 + (b.y - y) ^ 2) < now - 0.5 then
                local q = { x = x, y = y }
                local c = price(a, q) + price(q, b)
                if c < now - 0.5 then
                  must = must or only(h, i)
                  local ok = true
                  for _, p in ipairs(must) do
                    if not covers(p, a, q, within) and not covers(p, q, b, within) then ok = false; break end
                  end
                  if ok then now, to = c, q end
                end
              end
            end
            if to then
              look(h, -1); look(i, -1)
              v[i] = to
              look(h, 1); look(i, 1)
              moved = true
            end
          end
          if not moved then break end
        end
      end
      local i = 1
      while i <= #v and #v > 2 do                -- corners it can do without
        breathe()
        local h, a, b = (i - 2) % #v + 1, v[(i - 2) % #v + 1], v[i % #v + 1]
        local ok = not held(i) and price(a, b) <= price(a, v[i]) + price(v[i], b) + 0.01
        if ok then for _, p in ipairs(only(h, i)) do if not covers(p, a, b, within) then ok = false; break end end end
        if ok then
          look(h, -1); look(i, -1)
          table.remove(v, i); table.remove(seen, i)
          if h > i then h = h - 1 end
          look(h, 1)
        else i = i + 1 end
      end
      if total(v) < was then t = v end
      if total(v) > was - 5 then break end
    end
    return t
  end

  local function sighted(t, spotsHere, within)
    local n = 0
    for _, p in ipairs(spotsHere) do
      for i = 1, #t do if covers(p, t[i], t[i % #t + 1], within + 0.01, t[i].link) then n = n + 1; break end end
    end
    return n
  end

  -- places in yards -> the loop's corners: the shortest of loops through the veins begun at up to 8 places, loops
  -- through few lookouts, and the route there was
  -- (`old`), so leaving spots out never makes it longer
  local STARTS = 8
  local function plan(spotsHere, stand, within, old, quick)      -- quick: from `old` and the lookouts only
    local all = {}
    for i, p in ipairs(stand) do             -- spots within 30 yards of another need no stop of their own
      local near30 = false
      for _, q in ipairs(all) do if flat(p, q) <= 30 and covers(spotsHere[i], q, q, within) then near30 = true; break end end
      if not near30 then all[#all + 1] = p end
    end
    local few = {}
    for s = 0, net and net.roads and -1 or 2 do few[#few + 1] = lookouts(spotsHere, stand, within, s * 20) end
    if net then
      net.targets, net.raw, net.legs = {}, {}, {}
      for _, list in ipairs({ all, old or {}, unpack(few) }) do
        for _, p in ipairs(list) do net.targets[#net.targets + 1] = p end
      end
    end
    local short, shortest
    local function try(t)
      if #t < 2 then return end
      local line = outline(shorten(t, spotsHere, within))
      t = tighten(line, spotsHere, within)
      if net and sighted(t, spotsHere, within) < #spotsHere then t = line end
      local l = total(t)
      if l > 60 and (not shortest or l < shortest) then short, shortest = t, l end
    end
    if old and #old >= 3 and sees(old, spotsHere, within) then try(old) end
    local function tour(places, first)            -- the nearest place next, then a better order
      local left = {}
      for i, p in ipairs(places) do left[i] = p end
      local t = { table.remove(left, first) }
      while #left > 0 do
        breathe()
        local best, at
        for i, p in ipairs(left) do
          if not best or flat(p, t[#t]) < best then
            local d = rough(p, t[#t])
            if not best or d < best then best, at = d, i end
          end
        end
        t[#t + 1] = table.remove(left, at)
      end
      improve(t)
      return t
    end
    local function both(t)                       -- one-way skips: the other way round is another route
      local back = {}
      if net and net.directed then for i = #t, 1, -1 do back[#back + 1] = t[i] end end
      try(t)
      if #back > 0 then improve(back); try(back) end
    end
    for _, places in ipairs(few) do if #places > 1 then both(tour(places, 1)) end end
    local starts = quick and 0 or math.min(STARTS, #all)
    for s = 1, starts do
      -- in a crowded zone these win 2% at best: no new one after 2.5 s of work
      if s > 1 and spent > 2500 then break end
      both(tour(all, math.floor((s - 1) * #all / starts) + 1))
    end
    return short or {}
  end

  -- cut the stretches that cost more yards for each spot only they see than `worth`, the biggest gain first
  local function trim(t, spotsHere, within, worth, only)       -- only[spot]: just these may be left out; nil = any
    within = within + 0.01
    local v = split(t, math.max(150, total(t) / 60))
    while #v > 3 do
      local n, seen, count, gain, at, run = #v, {}, {}, 1, nil, nil
      for i = 1, n do
        breathe()
        seen[i] = {}
        for k, p in ipairs(spotsHere) do
          if covers(p, v[i], v[i % n + 1], within, v[i].link) then table.insert(seen[i], k); count[k] = (count[k] or 0) + 1 end
        end
      end
      for i = 1, n do                            -- from corner i straight to the one after the next m
        local cut, gone, taken = stretch(v[i], v[i % n + 1]), {}, {}
        local function take(j)
          for _, k in ipairs(seen[j]) do
            taken[k] = (taken[k] or 0) + 1
            if taken[k] == count[k] then gone[#gone + 1] = k end
          end
        end
        take(i)
        for m = 1, math.floor(n / 2) do          -- (never most of the loop at once)
          local j = (i + m - 1) % n + 1
          local b = v[j % n + 1]
          cut = cut + stretch(v[j], b)
          take(j)
          if cut - flat(v[i], b) > gain then
            breathe()
            local g = cut - price(v[i], b)
            if g > gain then
              local all = #gone                  -- the middle ones first: the farthest from the new line
              local mid = math.floor(all / 2) + 1
              for x = 0, all - 1 do
                local k = gone[(mid + x - 1) % all + 1]
                if not covers(spotsHere[k], v[i], b, within) then
                  g = only and not only[spotsHere[k]] and -1 or g - worth
                  if g <= gain then break end
                end
              end
              if g > gain then gain, at, run = g, i, m end
            end
          end
        end
      end
      if not at then break end
      local kept, i = {}, (at + run) % n + 1     -- from the corner it comes back in at, round to `at`
      while true do
        kept[#kept + 1] = v[i]
        if i == at then break end
        i = i % n + 1
      end
      kept[#kept] = { x = v[at].x, y = v[at].y }
      v = kept
    end
    return v
  end

  -- the efficient loop (owner's ask, 1.77.0): spots may be left out. A stretch is ridden only when each spot it adds costs
  -- at most DEAR times the yards a spot costs on the loop past all of them; then the best loop for the spots that are left.
  -- (At 1 the loop shrinks to a circle round one cluster, whose veins are still gone when you're back.)
  local DEAR = 1.5
  -- With danger painted this runs without Efficiency too (owner's ask, 1.81.0), and then only spots in or behind danger
  -- may go (`only`). What a spot is worth is counted in yards without the danger, or a dangerous loop would excuse itself.
  local function efficient(t, spotsHere, stand, within, only, old)
    local ride = 0
    for i = 1, #t do
      local a, b = t[i], t[i % #t + 1]
      ride = ride + (net and net.risk and not a.link and straight(a, b, net.calm) or stretch(a, b))
    end
    local worth = DEAR * ride / math.max(1, sighted(t, spotsHere, within))
    local function value(v) return worth * sighted(v, spotsHere, within) - total(v) end
    local best, most = t, value(t)
    for _ = 1, 3 do
      local cut = trim(best, spotsHere, within, worth, only)
      local v = {}                               -- round what's painted
      for i, p in ipairs(cut) do
        local q = cut[i % #cut + 1]
        v[#v + 1] = p
        if net and not p.link then
          local way = leg(p, q)
          for k = 2, #way - 1 do v[#v + 1] = way[k] end
        end
      end
      cut = v
      local some, places, from, all = {}, {}, {}, true
      for k, p in ipairs(spotsHere) do
        local before = #some
        for i = 1, #cut do
          if covers(p, cut[i], cut[i % #cut + 1], within + 0.01, cut[i].link) then some[#some + 1] = p; places[#places + 1] = stand[k]; break end
        end
        if only and not only[p] and #some == before then        -- lost going round something: back in
          some[#some + 1] = p; places[#places + 1] = stand[k]; all = false
        end
      end
      if #some < 3 or only and #some == #spotsHere then break end      -- (nothing to leave out: the loop stands)
      for i, p in ipairs(cut) do from[i] = { x = p.x, y = p.y } end
      local again = plan(some, places, within, from, true)
      local before = most
      for _, new in ipairs({ again, all and cut or nil }) do
        if #new >= 2 and value(new) > most + 1 then best, most = new, value(new) end
      end
      if most == before then break end
    end
    -- the route there was, made shorter for the spots it passes, unless the new one is worth clearly more, over 3% (1.83.0)
    if old and #old >= 3 and not only then
      if net then net.targets, net.raw, net.legs = old, {}, {} end
      local line, some, places = outline(old), {}, {}
      for k, p in ipairs(spotsHere) do
        for i = 1, #line do
          if covers(p, line[i], line[i % #line + 1], within + 0.01, line[i].link) then some[#some + 1] = p; places[#places + 1] = stand[k]; break end
        end
      end
      if #some >= 3 then
        local kept = plan(some, places, within, old, true)
        if #kept >= 2 and value(kept) > most - 0.03 * math.abs(most) then best = kept end
      end
    end
    return best
  end

  local lines = {}                               -- [map] = the loop's stops as places, for drawing
  local function stops(map)
    local r = routes()[map]
    if not r or not r.pts then return nil end
    if lines[map] and lines[map].from == r.pts then return lines[map] end
    local out = { from = r.pts }
    for x, y in r.pts:gmatch("([%d%.]+):([%d%.]+)") do
      local p = { map = map, x = tonumber(x), y = tonumber(y) }
      p.land, p.north, p.west = world(map, p.x, p.y)
      out[#out + 1] = p
    end
    lines[map] = out
    return out
  end

  local working, again                           -- the zone being worked out; one asked for meanwhile
  local rp = { rows = {}, offset = 0, dots = {}, strokes = {}, tiles = {}, types = {}, runs = {} }      -- the window's Routes page
  local worker = CreateFrame("Frame")
  worker:Hide()
  local buildRoute
  function buildRoute(map)
    if working then again = map; return end
    local list, sig = active(map)
    local before = routes()[map]
    if #list < 3 then
      routes()[map] = nil
      if ns.RefreshRoutesPage then ns.RefreshRoutesPage() end
      return
    end
    local w, h = C_Map.GetMapWorldSize(map)
    if not w or not h or w <= 0 or h <= 0 then ns.say("the game gives no size for this map, so no route."); return end
    local places = {}
    for i, s in ipairs(list) do places[i] = { x = s.x * w, y = s.y * h } end
    working, spent = map, 0
    local eff = opts().routeEfficient or false
    local co = coroutine.create(function()
      local was = before and stops(map)
      local old = was and {}
      for i, p in ipairs(was or {}) do old[i] = { x = p.x * w, y = p.y * h } end
      net = nil
      local a = area(map)
      local ways = links(map)
      if a and a.n.block + a.n.road + a.n.danger + #ways > 0 then
        net = makeNet(a, w, h, ways)
        layWays(w, h)
      end
      local seen, stand = standing(places, WITHIN)
      for _, p in ipairs(net and old or {}) do   -- the route there was may cross what's painted now
        if not (net.land and net.land[cellAt(p.x, p.y)]) then old = nil; break end
      end
      local t = plan(seen, stand, WITHIN, old)
      if #t < 2 then return nil end
      if eff then t = efficient(t, seen, stand, WITHIN, nil, old)
      elseif net and net.risk and next(net.risky) then t = efficient(t, seen, stand, WITHIN, net.risky) end
      local danger = 0                           -- yards of it through danger
      for i = 1, net and net.risk and #t or 0 do
        local p, q = t[i], t[i % #t + 1]
        danger = danger + (not p.link and straight(p, q, net.risk) or 0)
      end
      local oneWay = false
      for _, p in ipairs(t) do if p.link == "oneway" then oneWay = true end end
      local past = sighted(t, seen, WITHIN)
      if #t == 2 then t = { t[1], { x = (t[1].x + t[2].x) / 2, y = (t[1].y + t[2].y) / 2 }, t[2] } end   -- out and back
      local len = 0
      for i = 1, #t do len = len + flat(t[i], t[i % #t + 1]) end
      -- keep going the same way round
      if was and #was >= 3 and not oneWay and around(was) * around(t) < 0 then
        local back = {}
        for i = #t, 1, -1 do back[#back + 1] = t[i] end
        t = back
      end
      local pts = {}
      for i, p in ipairs(t) do pts[i] = string.format("%.5f:%.5f", p.x / w, p.y / h) end
      return table.concat(pts, ";"), len, #places - #seen, oneWay, past, danger, #seen - past
    end)
    worker:SetScript("OnUpdate", function(self)
      began = debugprofilestop()
      share = rp.frame and rp.frame:IsVisible() and 16 or 8      -- quicker while you're waiting for it on the page
      local ok, pts, len, left, oneWay, past, danger, skipped = coroutine.resume(co)
      if ok and coroutine.status(co) ~= "dead" then return end
      self:Hide()
      working, net = nil, nil
      if ok and pts then
        local on = true
        if before then on = before.on end
        routes()[map] = { on = on, pts = pts, len = math.floor(len + 0.5), spots = #list, within = WITHIN, sig = sig, v = PLANNER,
          left = left > 0 and left or nil,
          oneWay = oneWay or nil, eff = eff or nil, past = past,
          danger = danger > 0 and math.floor(danger + 0.5) or nil, skipped = not eff and skipped > 0 and skipped or nil }
      elseif ok then
        ns.say(area(map) and area(map).n.block + #links(map) > 0 and "no loop fits: the spots are too close together, or cut off by what you painted."
          or "the spots there are too close together for a loop.")
      else
        ns.say("the route couldn't be worked out: " .. tostring(pts))
      end
      if again then
        local nextMap = again
        again = nil
        buildRoute(nextMap)
        return
      end
      if ns.RefreshRoutesPage then ns.RefreshRoutesPage() end
    end)
    worker:Show()
    if ns.RefreshRoutesPage then ns.RefreshRoutesPage() end
  end

  -- the part of a line inside the minimap
  local function clip(x1, y1, x2, y2, round, half, tall)
    local dx, dy = x2 - x1, y2 - y1
    local lo, hi = 0, 1
    if round then
      local a, b, c = dx * dx + dy * dy, 2 * (x1 * dx + y1 * dy), x1 * x1 + y1 * y1 - half * half
      local d = b * b - 4 * a * c
      if a == 0 or d <= 0 then return nil end
      d = math.sqrt(d)
      lo, hi = math.max(0, (-b - d) / (2 * a)), math.min(1, (-b + d) / (2 * a))
    else
      for _, e in ipairs({ { -dx, x1 + half }, { dx, half - x1 }, { -dy, y1 + tall }, { dy, tall - y1 } }) do
        if e[1] == 0 then
          if e[2] < 0 then return nil end
        elseif e[1] < 0 then lo = math.max(lo, e[2] / e[1])
        else hi = math.min(hi, e[2] / e[1]) end
      end
    end
    if lo >= hi then return nil end
    return x1 + lo * dx, y1 + lo * dy, x1 + hi * dx, y1 + hi * dy
  end

  local strokes, used = {}, 0
  local function stroke(x1, y1, x2, y2, thick, alpha)
    used = used + 1
    local l = strokes[used]
    if not l then
      l = canvas:CreateLine(nil, "BORDER")
      strokes[used] = l
    end
    l:SetThickness(thick)
    l:SetColorTexture(ROUTE[1], ROUTE[2], ROUTE[3], alpha)
    l:SetStartPoint("CENTER", canvas, x1, y1)
    l:SetEndPoint("CENTER", canvas, x2, y2)
    l:Show()
  end

  -- an arrowhead at a place, pointing along (ux, uy)
  local function arrow(x, y, ux, uy, size, alpha)
    stroke(x, y, x - (ux + uy * 0.8) * size, y - (uy - ux * 0.8) * size, 2, alpha)
    stroke(x, y, x - (ux - uy * 0.8) * size, y - (uy + ux * 0.8) * size, 2, alpha)
  end

  local function drawRoutes()
    used = 0
    local view = C_Minimap and C_Minimap.GetViewRadius and C_Minimap.GetViewRadius()
    local any = false
    for _, r in pairs(routes()) do if r.on then any = true; break end end
    if any and view and view > 0 and Minimap:IsVisible() and ns.MyProfessions()[186] and locate() then
      local half = Minimap:GetWidth() / 2
      local scale = half / view
      local tall = half - math.max(0, (select(3, Minimap:GetHitRectInsets())) or 0)
      local round = (GetMinimapShape and GetMinimapShape() or "ROUND") ~= "SQUARE"
      local cs, sn = 1, 0
      if GetCVar("rotateMinimap") == "1" then
        local facing = GetPlayerFacing()
        if not facing or secret(facing) then cs = nil else cs, sn = math.cos(facing), math.sin(facing) end
      end
      for map, r in pairs(routes()) do
        local t = cs and r.on and stops(map)
        if t and #t >= 3 then
          local px, best, bx, by = {}, nil, nil, nil
          for i, p in ipairs(t) do
            local e, n = offset(p)
            if not e then px = nil; break end      -- on another continent
            px[i] = { (e * cs + n * sn) * scale, (n * cs - e * sn) * scale }
          end
          if px then
            local every = view / 2.5 * scale       -- arrows, at fixed places along the loop
            local walked = 0
            for i = 1, #px do
              local a, b = px[i], px[i % #px + 1]
              local dx, dy = b[1] - a[1], b[2] - a[2]
              local len = math.sqrt(dx * dx + dy * dy)
              local x1, y1, x2, y2 = clip(a[1], a[2], b[1], b[2], round, half, tall)
              if x1 then stroke(x1, y1, x2, y2, 2, 0.8) end
              if len > 0 then
                local ux, uy = dx / len, dy / len
                if x1 then
                  local at = every - walked % every
                  while at < len do
                    local ax, ay = a[1] + ux * at, a[2] + uy * at
                    if (round and ax * ax + ay * ay < (half - 11) ^ 2)
                      or (not round and math.abs(ax) < half - 11 and math.abs(ay) < tall - 11) then
                      arrow(ax, ay, ux, uy, 6, 1)
                    end
                    at = at + every
                  end
                end
                -- the nearest place on the loop to you
                local k = math.max(0, math.min(1, -(a[1] * dx + a[2] * dy) / (len * len)))
                local cx, cy = a[1] + k * dx, a[2] + k * dy
                local d = cx * cx + cy * cy
                if not best or d < best then best, bx, by = d, cx, cy end
              end
              walked = walked + len
            end
            -- none of it on the minimap: an arrow by your character points to the nearest part
            local far = best and math.sqrt(best) or 0
            local gone = round and far > half or (not round and (math.abs(bx or 0) > half or math.abs(by or 0) > tall))
            if map == me.map and best and gone then
              local ux, uy = bx / far, by / far
              stroke(ux * 22, uy * 22, ux * 50, uy * 50, 2, 1)
              arrow(ux * 50, uy * 50, ux, uy, 8, 1)
            end
          end
        end
      end
    end
    for i = used + 1, #strokes do strokes[i]:Hide() end
  end

  local function guardRoutes()
    local ok, err = pcall(drawRoutes)
    if not ok then
      for _, l in ipairs(strokes) do l:Hide() end
      if ns.debug then ns.say("routes: " .. tostring(err)) end
    end
  end

  -- the window's Routes page: the zones on the left, the chosen one's loop over its map on the right
  local LISTED, PV = 17, 560
  local MODES = { false, "block", "danger", "road", "oneway", "travel" }                 -- what the mouse does on the page's map
  local WAYS = { oneway = { 1, 0.72, 0.15 }, travel = { 0.25, 0.95, 0.85 } }   -- the drawn ways' colours

  local function zones()
    local seen, out = {}, {}
    local function add(map)
      if not map or seen[map] then return end
      seen[map] = true
      local list = zoneSpots(map)
      if #list == 0 then return end
      local info = C_Map.GetMapInfo(map)
      out[#out + 1] = { map = map, name = info and info.name or ("Map " .. map), n = #list, use = #(active(map)) }
    end
    for _, s in ipairs(mySpots()) do add(s.map) end
    for map in pairs(ONLY_FOREVER) do add(map) end
    local o = ForgeLedgerOres
    for map in pairs(type(o) == "table" and o.source == "ForeverDB" and o.zones or {}) do add(map) end
    table.sort(out, function(a, b) if a.n ~= b.n then return a.n > b.n end; return a.name < b.name end)
    return out
  end

  local function toggleRoute(map)
    local r = routes()[map]
    if r and r.pts then r.on = not r.on; ns.RefreshRoutesPage() else buildRoute(map) end
  end

  -- after leaving spots out or taking them back: the chosen zone's route follows at once (other zones offer Rebuild)
  local function changed()
    guard(gather)
    if rp.sel and routes()[rp.sel] then buildRoute(rp.sel) end
    ns.RefreshRoutesPage()
  end

  local function hiddenZones()                   -- [map] = true: hidden by hand, for all characters (owner's ask, 1.76.0)
    ForgeLedgerAccount = ForgeLedgerAccount or {}
    ForgeLedgerAccount.oreHidden = ForgeLedgerAccount.oreHidden or {}
    return ForgeLedgerAccount.oreHidden
  end

  function ns.BuildRoutesPage(body, from, to)
    local U = ns.UI
    local C, text = U.C, U.text
    local p = U.panel(body)
    p:SetPoint("TOPLEFT", from, "TOPLEFT"); p:SetPoint("BOTTOMRIGHT", to, "BOTTOMRIGHT")
    p:SetFrameLevel(to:GetFrameLevel() + 20)
    p:Hide()
    rp.frame = p
    local title = U.section(p, "Ore routes", "Pick zones: each gets a loop on the minimap that keeps every recorded spot in sight")
    title:SetPoint("TOPLEFT", 14, -12); title:SetPoint("RIGHT", -14, 0)
    -- zones whose every spot is ignored, out of the list (owner's ask, 1.76.0)
    rp.hide = U.flatButton(p, "", 150, 22, function()
      opts().routeHideEmpty = not opts().routeHideEmpty or nil
      if opts().routeHideEmpty and rp.sel and #(active(rp.sel)) == 0 then rp.sel = nil end
      rp.offset = 0
      ns.RefreshRoutesPage()
    end)
    rp.hide:SetPoint("TOPRIGHT", -14, -10)
    rp.hidden = U.flatButton(p, "", 150, 22, function() rp.showHidden = not rp.showHidden; rp.offset = 0; ns.RefreshRoutesPage() end)
    rp.hidden:SetPoint("RIGHT", rp.hide, "LEFT", -8, 0)
    for i = 1, LISTED do
      local b = CreateFrame("Button", nil, p)
      b:SetSize(370, 28); b:SetPoint("TOPLEFT", 14, -48 - (i - 1) * 29)
      b.bg = U.tex(b, C.stripe); b.bg:SetAllPoints()
      b.name = text(b, "GameFontHighlight", C.text, 12); b.name:SetPoint("LEFT", 10, 0); b.name:SetWidth(170)
      b.n = text(b, "GameFontHighlightSmall", C.muted); b.n:SetPoint("LEFT", 182, 0); b.n:SetWidth(66)
      b.on = U.flatButton(b, "", 74, 22, function(self) rp.sel = self.map; toggleRoute(self.map) end)
      b.on:SetPoint("RIGHT", -47, 0)
      b.off = U.flatButton(b, "", 42, 22, function(self)
        local h = hiddenZones()
        h[self.map] = not h[self.map] or nil
        if h[self.map] then
          if routes()[self.map] then routes()[self.map].on = false end      -- off the minimap too
          if rp.sel == self.map then rp.sel = nil end
        elseif not next(h) then rp.showHidden = nil end
        ns.RefreshRoutesPage()
      end)
      b.off:SetPoint("RIGHT", -3, 0)
      b:SetScript("OnClick", function(self) rp.sel = self.map; ns.RefreshRoutesPage() end)
      rp.rows[i] = b
    end
    p:EnableMouseWheel(true)
    p:SetScript("OnMouseWheel", function(_, d) rp.offset = math.max(0, rp.offset - d * 3); ns.RefreshRoutesPage() end)
    rp.none = text(p, "GameFontHighlight", C.muted, 12)
    rp.none:SetPoint("TOPLEFT", 24, -56); rp.none:SetText("No ore spots recorded yet: mine a few veins first.")

    rp.head = text(p, "GameFontHighlight", C.title, 13); rp.head:SetPoint("TOPLEFT", 400, -50)
    rp.info = text(p, "GameFontHighlightSmall", C.muted); rp.info:SetPoint("TOPLEFT", 400, -70); rp.info:SetWidth(PV)
    rp.back = U.panel(p); rp.back:SetPoint("TOPLEFT", 400, -92); rp.back:SetSize(PV, PV * 2 / 3)
    rp.back:SetClipsChildren(true)
    rp.art = CreateFrame("Frame", nil, rp.back); rp.art:SetAllPoints()
    rp.over = CreateFrame("Frame", nil, rp.back); rp.over:SetAllPoints()
    rp.over:SetFrameLevel(rp.art:GetFrameLevel() + 2)
    rp.rebuild = U.flatButton(p, "Rebuild", 148, 24, function() if rp.sel then buildRoute(rp.sel) end end)
    rp.rebuild:SetPoint("TOPLEFT", rp.back, "BOTTOMLEFT", 0, -10)
    rp.turn = U.flatButton(p, "Other way round", 118, 24, function()
      local r = rp.sel and routes()[rp.sel]
      if not (r and r.pts) then return end
      local back = {}
      for q in r.pts:gmatch("[^;]+") do table.insert(back, 1, q) end
      r.pts = table.concat(back, ";")
      ns.RefreshRoutesPage()
    end)
    rp.turn:SetPoint("LEFT", rp.rebuild, "RIGHT", 6, 0)
    rp.back2 = U.flatButton(p, "", 170, 24, function()
      if not rp.sel then return end
      for _, s in ipairs(zoneSpots(rp.sel)) do skip(s, false) end
      changed()
    end)
    rp.back2:SetPoint("TOPRIGHT", rp.back, "BOTTOMRIGHT", 0, -10)
    -- what the brush does
    rp.modes = {}
    local right = 0
    for i, m in ipairs({ { "Travel", 56 }, { "One-way", 64 }, { "Preferred", 72 }, { "Danger", 58 }, { "Unpathable", 82 }, { "Ignore", 56 } }) do
      local at = #MODES + 1 - i
      local b = U.flatButton(p, m[1], m[2], 20, function() rp.areaMode = MODES[at]; ns.RefreshRoutesPage() end)
      b:SetPoint("BOTTOMRIGHT", rp.back, "TOPRIGHT", -right, 26)
      right = right + m[2] + 5
      rp.modes[at] = b
    end
    -- spots may be left out for a quicker round (owner's ask, 1.77.0)
    rp.eff = U.flatButton(p, "Efficiency", 96, 24, function()
      opts().routeEfficient = not opts().routeEfficient or nil
      if rp.sel and routes()[rp.sel] then buildRoute(rp.sel) end       -- other zones offer Rebuild
      ns.RefreshRoutesPage()
    end)
    rp.eff:SetPoint("LEFT", rp.turn, "RIGHT", 6, 0)
    rp.wipe = U.flatButton(p, "", 170, 24, function()
      local a = rp.sel and area(rp.sel)
      if not a then return end
      if not rp.wipeAsked then rp.wipeAsked = true; ns.RefreshRoutesPage(); return end
      if not rp.areaMode then return end
      if WAYS[rp.areaMode] then
        local kept = {}
        for _, l in ipairs(links(rp.sel)) do if l.kind ~= rp.areaMode then kept[#kept + 1] = l end end
        saveLinks(rp.sel, kept)
      else
        a[rp.areaMode], a.n[rp.areaMode], a.sum[rp.areaMode] = {}, 0, 0
        saveArea(rp.sel)
      end
      changed()
    end)
    rp.wipe:SetPoint("TOPRIGHT", rp.back, "BOTTOMRIGHT", 0, -10)
    rp.wipe:SetScript("OnLeave", function(self)
      self:SetBackdropBorderColor(U.hex(C.border))
      if rp.wipeAsked then rp.wipeAsked = nil; ns.RefreshRoutesPage() end
    end)
    rp.foot = text(p, "GameFontHighlightSmall", C.dim)
    rp.foot:SetPoint("BOTTOMLEFT", 14, 10); rp.foot:SetPoint("BOTTOMRIGHT", -14, 10)
    rp.foot:SetWordWrap(true); rp.foot:SetHeight(28); rp.foot:SetJustifyV("BOTTOM")
  end

  local function look(t)                         -- a spot on the page's map: its ore's colour, small and grey when ignored
    local _, _, o = lead(t.spot)
    local out = ignored(t.spot)
    t:SetSize(out and 5 or 7, out and 5 or 7)
    if out then t:SetColorTexture(0.45, 0.45, 0.48, 0.8)
    else t:SetColorTexture(o and o[3] or 1, o and o[4] or 1, o and o[5] or 1, 1) end
  end

  -- painting (owner's ask, 1.70.0: clusters were too tight to click spot by spot). Hold the left button and drag to
  -- ignore everything the brush passes over, the right button to use it again; a click without dragging switches the
  -- nearest spot; the wheel sizes the brush.
  local BRUSH_MIN, BRUSH_MAX = 5, 60
  local function cursor()                        -- where the mouse is on the map, from its top left corner
    local s = rp.over:GetEffectiveScale()
    local x, y = GetCursorPosition()
    return x / s - rp.over:GetLeft(), rp.over:GetTop() - y / s
  end

  local function nearestDot(x, y)
    local best, at
    for _, t in ipairs(rp.dots) do
      if t:IsShown() then
        local d = (t.px - x) ^ 2 + (t.py - y) ^ 2
        if d <= 100 and (not best or d < best) then best, at = d, t end
      end
    end
    return at
  end

  local function mark(t, out)
    if not lead(t.spot) then return false end                      -- its types' buttons bring it back
    if skipped(t.spot) == out then return false end
    skip(t.spot, out)
    look(t)
    return true
  end

  local function drawAreas()                     -- what's painted, a strip per stretch: red, purple or blue
    local a, n = rp.map and area(rp.map), 0
    for kind in pairs(a and SAVED or {}) do
      local cw, ch = rp.wide / COLS, rp.high / a.rows
      eachRun(a, kind, function(row, from, to)
        n = n + 1
        local t = rp.runs[n]
        if not t then
          t = rp.over:CreateTexture(nil, "BACKGROUND")
          rp.runs[n] = t
        end
        if kind == "road" then t:SetColorTexture(0.20, 0.60, 1, 0.42)
        elseif kind == "danger" then t:SetColorTexture(0.60, 0.25, 0.95, 0.45) else t:SetColorTexture(0.85, 0.16, 0.13, 0.45) end
        t:ClearAllPoints(); t:SetPoint("TOPLEFT", rp.over, "TOPLEFT", from * cw, -row * ch)
        t:SetSize((to - from + 1) * cw, ch)
        t:Show()
      end)
    end
    for i = n + 1, #rp.runs do rp.runs[i]:Hide() end
  end

  -- paint (or clear) the cells the brush passed over between two places on the map
  local function paintArea(p, q, on, kind)
    local a = rp.map and area(rp.map)
    if not a then return false end
    local r, any = opts().routeBrush or 12, false
    local cw, ch = rp.wide / COLS, rp.high / a.rows
    r = math.max(r, 0.71 * math.max(cw, ch))      -- zoomed in, at least the cell under the mouse
    for row = math.max(0, math.floor((math.min(p.y, q.y) - r) / ch)), math.min(a.rows - 1, math.floor((math.max(p.y, q.y) + r) / ch)) do
      for c = math.max(0, math.floor((math.min(p.x, q.x) - r) / cw)), math.min(COLS - 1, math.floor((math.max(p.x, q.x) + r) / cw)) do
        if off({ x = (c + 0.5) * cw, y = (row + 0.5) * ch }, p, q) <= r and setCell(a, kind, row * COLS + c, on) then any = true end
      end
    end
    if any then drawAreas() end
    return any
  end

  -- the ways you drew, with an arrowhead where they can be left; `more` = the one being drawn, in pixels
  local function drawWays(more)
    rp.ways = rp.ways or {}
    local n = 0
    local function line(c, x1, y1, x2, y2)
      n = n + 1
      local l = rp.ways[n]
      if not l then
        l = rp.over:CreateLine(nil, "OVERLAY"); l:SetThickness(3)
        rp.ways[n] = l
      end
      l:SetColorTexture(c[1], c[2], c[3], 1)
      l:SetStartPoint("TOPLEFT", rp.over, x1, -y1); l:SetEndPoint("TOPLEFT", rp.over, x2, -y2)
      l:Show()
    end
    local function way(kind, x1, y1, x2, y2)
      local c, len = WAYS[kind], math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)
      if len < 1 then return end
      line(c, x1, y1, x2, y2)
      local ux, uy = (x2 - x1) / len, (y2 - y1) / len
      local function head(x, y, d)
        line(c, x, y, x - (ux + uy * 0.8) * 7 * d, y - (uy - ux * 0.8) * 7 * d)
        line(c, x, y, x - (ux - uy * 0.8) * 7 * d, y - (uy + ux * 0.8) * 7 * d)
      end
      head(x2, y2, 1)
      if kind == "travel" then head(x1, y1, -1) end
    end
    for _, l in ipairs(rp.map and links(rp.map) or {}) do
      way(l.kind, l.x1 * rp.wide, l.y1 * rp.high, l.x2 * rp.wide, l.y2 * rp.high)
    end
    if more then way(more.way, more.x0, more.y0, more.x, more.y) end
    for i = n + 1, #rp.ways do rp.ways[i]:Hide() end
  end

  local function endWay(s)                       -- a drawn way is let go of; the right button takes the nearest of its kind off
    local list, out = links(s.map), {}
    for i, l in ipairs(list) do out[i] = l end
    if s.button == "LeftButton" then
      if (s.x - s.x0) ^ 2 + (s.y - s.y0) ^ 2 < 36 then drawWays(); return end
      local function at(v, size) return math.max(0, math.min(1, v / size)) end
      out[#out + 1] = { kind = s.way, x1 = at(s.x0, rp.wide), y1 = at(s.y0, rp.high), x2 = at(s.x, rp.wide), y2 = at(s.y, rp.high) }
    else
      local least, k
      for i, l in ipairs(list) do
        local d = off({ x = s.x, y = s.y }, { x = l.x1 * rp.wide, y = l.y1 * rp.high }, { x = l.x2 * rp.wide, y = l.y2 * rp.high })
        if l.kind == s.way and d <= 10 and (not least or d < least) then least, k = d, i end
      end
      if not k then return end
      table.remove(out, k)
    end
    saveLinks(s.map, out)
    changed()
  end

  local function drawBrush(x, y, erase)
    local r = opts().routeBrush or 12
    for i = 1, 24 do
      local l = rp.brush[i]
      if not l then
        l = rp.paint:CreateLine(nil, "OVERLAY"); l:SetThickness(1.5)
        rp.brush[i] = l
      end
      if x then
        local a, b = (i - 1) / 12 * math.pi, i / 12 * math.pi
        if erase then l:SetColorTexture(0.30, 0.85, 0.39, 0.95) elseif rp.areaMode == "road" then l:SetColorTexture(0.35, 0.7, 1, 0.95)
        elseif rp.areaMode == "danger" then l:SetColorTexture(0.72, 0.42, 1, 0.95)
        elseif rp.areaMode then l:SetColorTexture(1, 0.35, 0.3, 0.95) else l:SetColorTexture(1, 1, 1, 0.8) end
        l:SetStartPoint("TOPLEFT", rp.over, x + r * math.cos(a), -y + r * math.sin(a))
        l:SetEndPoint("TOPLEFT", rp.over, x + r * math.cos(b), -y + r * math.sin(b))
      end
      l:SetShown(x ~= nil)
    end
  end

  local function dotTip(t)
    if rp.tip == t then return end
    rp.tip = t
    if not t then GameTooltip:Hide(); return end
    local q = t.spot
    GameTooltip:SetOwner(rp.paint, "ANCHOR_CURSOR")
    local name, _, ore = lead(q)
    if not name then ore = q.ore end
    GameTooltip:SetText(name or q.name, ore and ore[3] or 1, ore and ore[4] or 1, ore and ore[5] or 1)
    local also = others(q, name or q.name)
    if also then GameTooltip:AddLine("Can also be: " .. also, 0.7, 0.7, 0.7, true) end
    GameTooltip:AddLine(string.format("%.1f, %.1f", q.x * 100, q.y * 100), 0.7, 0.7, 0.7)
    if not rp.areaMode then GameTooltip:AddLine(not name and "Ignored with its type (see the buttons below the map)"
      or ignored(q) and "Ignored. Click to use it again" or "Click to ignore this spot", 1, 1, 1) end
    GameTooltip:Show()
  end

  -- zoom (owner's ask, 1.73.0): the map up to ZOOM times as large behind the same window, moved by ox, oy pixels
  local ZOOM = 8
  local preview
  local function moveMap(ox, oy)
    rp.ox = math.max(PV - rp.wide, math.min(0, ox))
    rp.oy = math.max(rp.base - rp.high, math.min(0, oy))
    for _, f in ipairs({ rp.art, rp.over }) do
      f:ClearAllPoints()
      f:SetPoint("TOPLEFT", rp.back, "TOPLEFT", rp.ox, -rp.oy)
      f:SetSize(rp.wide, rp.high)
    end
  end

  local function zoom(d)                         -- the place under the mouse stays there
    local z = math.max(1, math.min(ZOOM, (rp.z or 1) * (d > 0 and 1.25 or 0.8)))
    if z < 1.05 then z = 1 end
    if z == rp.z or not rp.map or rp.stroke or rp.drag then return end
    local x, y = cursor()
    local k = z / rp.z
    rp.z, rp.ox, rp.oy = z, x + rp.ox - x * k, y + rp.oy - y * k
    preview(rp.map)
  end

  local function endPaint()
    local s = rp.stroke
    if not s then return end
    rp.stroke = nil
    if s.way then endWay(s); return end
    if s.area then
      if s.any then saveArea(s.area) end
    elseif not s.moved then
      local t = nearestDot(s.x, s.y)
      if t then s.any = mark(t, s.button == "LeftButton" and not skipped(t.spot)) end
    end
    rp.tip = nil
    if s.any then changed() end
  end

  local function paintTick()
    if rp.drag then
      if IsMouseButtonDown("MiddleButton") then
        local x, y = cursor()
        moveMap(rp.ox + x - rp.drag.x, rp.oy + y - rp.drag.y)
        drawBrush(nil)
        dotTip(nil)
        return
      end
      rp.drag = nil
    end
    local s = rp.stroke
    if s and not IsMouseButtonDown(s.button) then endPaint(); s = nil end
    if not s and not rp.paint:IsMouseOver() then drawBrush(nil); return end
    local x, y = cursor()
    if WAYS[rp.areaMode or ""] or s and s.way then       -- no brush: a line from where the button went down
      drawBrush(nil)
      if s and s.way then
        s.x, s.y = x, y
        if s.button == "LeftButton" then drawWays(s) end
        dotTip(nil)
      else dotTip(nearestDot(x, y)) end
      return
    end
    if s and s.area then
      if s.area == rp.map and paintArea({ x = s.x, y = s.y }, { x = x, y = y }, s.button == "LeftButton", s.kind) then s.any = true end
      s.x, s.y = x, y
      dotTip(nil)
    elseif s then
      if not s.moved and (x - s.x) ^ 2 + (y - s.y) ^ 2 > 9 then s.moved = true end
      if s.moved then
        local r = opts().routeBrush or 12
        local a, b = { x = s.x, y = s.y }, { x = x, y = y }
        for _, t in ipairs(rp.dots) do             -- along the way since the last frame, so quick strokes miss nothing
          if t:IsShown() and off({ x = t.px, y = t.py }, a, b) <= r and mark(t, s.button == "LeftButton") then s.any = true end
        end
        s.x, s.y = x, y
      end
      dotTip(nil)
    else
      dotTip(nearestDot(x, y))
    end
    drawBrush(x, y, s and s.button == "RightButton")
  end

  local function buildPaint()
    rp.brush = {}
    local f = CreateFrame("Frame", nil, rp.back)
    rp.paint = f
    f:SetAllPoints()
    f:SetFrameLevel(rp.over:GetFrameLevel() + 3)
    f:EnableMouse(true)
    f:EnableMouseWheel(true)
    f:SetScript("OnMouseDown", function(_, button)
      if button == "MiddleButton" and not rp.stroke then
        local x, y = cursor()
        rp.drag = { x = x, y = y }
        return
      end
      if rp.stroke or rp.drag or (button ~= "LeftButton" and button ~= "RightButton") then return end
      local x, y = cursor()
      if WAYS[rp.areaMode or ""] then
        if rp.map then rp.stroke = { button = button, way = rp.areaMode, map = rp.map, x0 = x, y0 = y, x = x, y = y } end
        return
      end
      rp.stroke = { button = button, x = x, y = y, area = rp.areaMode and rp.map or nil, kind = rp.areaMode }
      if rp.stroke.area then rp.stroke.any = paintArea(rp.stroke, rp.stroke, button == "LeftButton", rp.areaMode) end
    end)
    f:SetScript("OnMouseUp", function(_, button)
      if rp.stroke and rp.stroke.button == button then
        if rp.stroke.way then rp.stroke.x, rp.stroke.y = cursor() end
        endPaint()
      end
    end)
    f:SetScript("OnMouseWheel", function(_, d)
      if not IsShiftKeyDown() then zoom(d); return end
      opts().routeBrush = math.max(BRUSH_MIN, math.min(BRUSH_MAX, (opts().routeBrush or 12) + d * 3))
    end)
    f:SetScript("OnUpdate", paintTick)
    f:SetScript("OnLeave", function() dotTip(nil) end)
    f:SetScript("OnHide", function()
      rp.drag = nil
      if rp.stroke and rp.stroke.way then rp.stroke = nil end    -- a half-drawn way is dropped
      endPaint()
      dotTip(nil)
    end)
  end

  -- the ground itself behind the loop (owner's ask, 1.72.0): the game's minimap pictures, 533 1/3 yards square, laid out by
  -- the list the app writes (ForgeLedgerTerrain, from MapUtils). false when there's none for the zone
  local TILE = 1600 / 3
  local tileFiles = {}
  local function terrain(map, high)
    local land, north, west = world(map, 0, 0)
    local _, south, east = world(map, 1, 1)
    local list = land and south and type(ForgeLedgerTerrain) == "table" and ForgeLedgerTerrain[land]
    if not list or west <= east or north <= south then return false end
    if not tileFiles[land] then
      local t = {}
      for place, file in list:gmatch("(%d+)=(%d+)") do t[tonumber(place)] = tonumber(file) end
      tileFiles[land] = t
    end
    local sx, sy, n = rp.wide / (west - east), high / (north - south), 0
    for col = math.floor(32 - west / TILE), math.floor(32 - east / TILE) do
      for row = math.floor(32 - north / TILE), math.floor(32 - south / TILE) do
        local file = tileFiles[land][col * 64 + row]
        if file then
          n = n + 1
          local t = rp.tiles[n]
          if not t then t = rp.art:CreateTexture(nil, "ARTWORK"); rp.tiles[n] = t end
          t:SetTexture(file, nil, nil, "TRILINEAR")
          t:SetSize(TILE * sx, TILE * sy)
          t:ClearAllPoints()
          t:SetPoint("TOPLEFT", (west - (32 - col) * TILE) * sx, ((32 - row) * TILE - north) * sy)
          t:SetAlpha(0.9)
          t:Show()
        end
      end
    end
    return n > 0
  end

  function preview(map)
    if not rp.paint then buildPaint() end
    local U = ns.UI
    for _, t in ipairs(rp.tiles) do t:Hide() end
    for _, t in ipairs(rp.dots) do t:Hide() end
    for _, l in ipairs(rp.strokes) do l:Hide() end
    rp.back:SetShown(map ~= nil)
    if not map then return end
    local w, h = C_Map.GetMapWorldSize(map)
    local high = w and h and w > 0 and h > 0 and math.min(374, PV * h / w) or PV * 2 / 3
    rp.back:SetHeight(high)
    if rp.map ~= map or not rp.z then rp.z, rp.ox, rp.oy = 1, 0, 0 end
    rp.map, rp.base = map, high
    high = high * rp.z
    rp.wide, rp.high = PV * rp.z, high
    moveMap(rp.ox, rp.oy)
    drawAreas()
    drawWays(rp.stroke and rp.stroke.way and rp.stroke.map == map and rp.stroke.button == "LeftButton" and rp.stroke or nil)
    local ok, drawn = pcall(terrain, map, high)
    if not (ok and drawn) then pcall(function()  -- else the zone's drawn map, when the game gives it
      local layer = C_Map.GetMapArtLayers(map)[1]
      local files = C_Map.GetMapArtLayerTextures(map, 1)
      local cols = math.ceil(layer.layerWidth / layer.tileWidth)
      local sx, sy = rp.wide / layer.layerWidth, high / layer.layerHeight
      for i, file in ipairs(files) do
        local t = rp.tiles[i]
        if not t then t = rp.art:CreateTexture(nil, "ARTWORK"); rp.tiles[i] = t end
        t:SetTexture(file)
        t:SetSize(layer.tileWidth * sx, layer.tileHeight * sy)
        t:ClearAllPoints()
        t:SetPoint("TOPLEFT", ((i - 1) % cols) * layer.tileWidth * sx, -math.floor((i - 1) / cols) * layer.tileHeight * sy)
        t:SetAlpha(0.55)
        t:Show()
      end
    end) end
    for i, s in ipairs((zoneSpots(map))) do
      local t = rp.dots[i]
      if not t then
        t = U.tex(rp.over, "#ffffff", "OVERLAY")
        rp.dots[i] = t
      end
      t.spot, t.px, t.py = s, s.x * rp.wide, s.y * high
      look(t)
      t:ClearAllPoints(); t:SetPoint("CENTER", rp.over, "TOPLEFT", s.x * rp.wide, -s.y * high)
      t:Show()
    end
    local t = stops(map)
    if not t then return end
    local n = 0
    local function line(x1, y1, x2, y2)
      n = n + 1
      local l = rp.strokes[n]
      if not l then
        l = rp.over:CreateLine(nil, "ARTWORK"); l:SetThickness(2); l:SetColorTexture(ROUTE[1], ROUTE[2], ROUTE[3], 0.95)
        rp.strokes[n] = l
      end
      l:SetStartPoint("TOPLEFT", rp.over, x1, y1); l:SetEndPoint("TOPLEFT", rp.over, x2, y2)
      l:Show()
    end
    for i = 1, #t do
      local a, b = t[i], t[i % #t + 1]
      local x1, y1, x2, y2 = a.x * rp.wide, -a.y * high, b.x * rp.wide, -b.y * high
      line(x1, y1, x2, y2)
      local len = math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)
      if len > 24 then
        local ux, uy, mx, my = (x2 - x1) / len, (y2 - y1) / len, (x1 + x2) / 2, (y1 + y2) / 2
        line(mx, my, mx - (ux + uy * 0.8) * 6, my - (uy - ux * 0.8) * 6)
        line(mx, my, mx - (ux - uy * 0.8) * 6, my - (uy + ux * 0.8) * 6)
      end
    end
  end

  -- a button per kind of vein in the zone
  local function typeButtons(map)
    local U = ns.UI
    local C = U.C
    local count, kinds = {}, {}
    for _, s in ipairs(map and zoneSpots(map) or {}) do
      for _, k in ipairs(s.kinds or { s.name }) do             -- a place counts for every ore it can be
        if not count[k] then
          local _, ore = oreOf(k)
          count[k] = 0
          kinds[#kinds + 1] = { name = k, ore = ore }
        end
        count[k] = count[k] + 1
      end
    end
    table.sort(kinds, function(a, b)
      if count[a.name] ~= count[b.name] then return count[a.name] > count[b.name] end
      return a.name < b.name
    end)
    local x, y = 0, 0
    for i, s in ipairs(kinds) do
      local b = rp.types[i]
      if not b then
        b = U.flatButton(rp.frame, "", 100, 20, function(self)
          ignores().types[self.kind] = not ignores().types[self.kind] or nil
          changed()
        end)
        b.square = U.tex(b, C.gold, "ARTWORK"); b.square:SetSize(8, 8); b.square:SetPoint("LEFT", 7, 0)
        b.label:ClearAllPoints(); b.label:SetPoint("LEFT", 21, 0)
        rp.types[i] = b
      end
      local on = not ignores().types[s.name]
      b.kind, b.on = s.name, on
      b.label:SetText(s.name .. " (" .. count[s.name] .. ")" .. (on and "" or " ignored"))
      U.paint(b.label, on and C.text or C.dim)
      local o = s.ore
      if on then b.square:SetColorTexture(o and o[3] or 1, o and o[4] or 1, o and o[5] or 1, 1)
      else b.square:SetColorTexture(0.35, 0.35, 0.38, 1) end
      b:SetBackdropColor(U.hex(on and C.sel or C.panel2))
      b:SetBackdropBorderColor(U.hex(on and C.gold or C.border))
      local w = b.label:GetStringWidth() + 30
      if x > 0 and x + w > PV then x, y = 0, y + 23 end
      b:SetWidth(w)
      b:ClearAllPoints(); b:SetPoint("TOPLEFT", rp.back, "BOTTOMLEFT", x, -40 - y)
      b:Show()
      x = x + w + 5
    end
    for i = #kinds + 1, #rp.types do rp.types[i]:Hide() end
  end

  local function older(r, map)                   -- would today's planner do better? (3 and 4 differ only with paint or drawn ways)
    if (r.v or 0) < 2 or r.v == PLANNER then return r.v ~= PLANNER end
    local a = area(map)
    return a and a.n.block > 0 or #links(map) > 0
  end

  function ns.RefreshRoutesPage()
    if not (rp.frame and rp.frame:IsVisible()) then return end
    local U = ns.UI
    local C = U.C
    local list, empty, byHand = {}, 0, 0
    local hide = opts().routeHideEmpty or false
    for _, z in ipairs(zones()) do
      local r = routes()[z.map]
      z.hidden = hiddenZones()[z.map] or false
      if z.hidden then byHand = byHand + 1 elseif z.use == 0 then empty = empty + 1 end
      -- the zone you're working on stays, and one whose route is on the minimap
      local keep
      if z.hidden then keep = rp.showHidden else keep = not hide or z.use > 0 or z.map == rp.sel or (r and r.on) end
      if keep then list[#list + 1] = z end
    end
    rp.hide:SetShown(empty > 0)
    rp.hide.on = hide
    rp.hide.label:SetText(hide and "Show empty zones (" .. empty .. ")" or "Hide empty zones (" .. empty .. ")")
    U.paint(rp.hide.label, hide and C.gold or C.text)
    rp.hide:SetBackdropColor(U.hex(hide and C.sel or C.panel2))
    rp.hide:SetBackdropBorderColor(U.hex(hide and C.gold or C.border))
    rp.hidden:SetShown(byHand > 0)
    rp.hidden.on = rp.showHidden or false
    rp.hidden.label:SetText(rp.showHidden and "Put hidden away (" .. byHand .. ")" or "Show hidden (" .. byHand .. ")")
    U.paint(rp.hidden.label, rp.showHidden and C.gold or C.text)
    rp.hidden:SetBackdropColor(U.hex(rp.showHidden and C.sel or C.panel2))
    rp.hidden:SetBackdropBorderColor(U.hex(rp.showHidden and C.gold or C.border))
    rp.none:SetText(empty + byHand > 0 and "Every zone is hidden: the buttons at the top right bring them back." or "No ore spots recorded yet: mine a few veins first.")
    rp.offset = math.max(0, math.min(rp.offset, #list - LISTED))
    rp.none:SetShown(#list == 0)
    local here = C_Map.GetBestMapForUnit("player")
    local sel
    for _, z in ipairs(list) do if z.map == rp.sel then sel = z end end
    if not sel then                              -- the zone you're in, else the one with the most spots
      for _, z in ipairs(list) do if z.map == here then sel = z end end
      sel = sel or list[1]
      rp.sel = sel and sel.map
    end
    for i, b in ipairs(rp.rows) do
      local z = list[i + rp.offset]
      b:SetShown(z ~= nil)
      if z then
        local r = routes()[z.map]
        b.map, b.on.map, b.off.map = z.map, z.map, z.map
        b.off.label:SetText(z.hidden and "Unhide" or "Hide")
        U.paint(b.off.label, z.hidden and C.gold or C.muted)
        b.name:SetAlpha(z.hidden and 0.5 or 1)
        b.bg:SetColorTexture(U.hex(z == sel and C.sel or i % 2 == 0 and C.stripe or C.panel2))
        b.name:SetText(z.name .. (z.map == here and "  |cff8b8b93(here)|r" or ""))
        b.n:SetText(z.use < z.n and z.use .. " of " .. z.n or z.n .. (z.n == 1 and " spot" or " spots"))
        local on = r and r.pts and r.on or false
        b.on:SetShown(not z.hidden and (z.use >= 3 or on))
        b.on.on = on
        b.on.label:SetText(working == z.map and "Working..." or on and "On minimap" or "Show")
        U.paint(b.on.label, on and C.gold or C.text)
        b.on:SetBackdropColor(U.hex(on and C.sel or C.panel2))
        b.on:SetBackdropBorderColor(U.hex(on and C.gold or C.border))
      end
    end
    local r = sel and routes()[sel.map]
    local has = r and r.pts
    rp.head:SetText(sel and sel.name or "")
    if not sel then rp.info:SetText("")
    elseif sel.use < 3 then rp.info:SetText("A loop needs at least 3 spots" .. (sel.use < sel.n and " that aren't ignored." or "."))
    elseif has then
      -- 14 yards a second: a 100% mount
      rp.info:SetText(string.format("%s yards, about %d min on a 100%% mount without stops. Within %d yards of %s.",
        ns.num(r.len or 0), math.max(1, math.floor((r.len or 0) / 14 / 60 + 0.5)), r.within or 0,
        (r.eff or r.skipped) and (r.past or 0) .. " of " .. (r.spots or 0) .. " spots" .. (r.skipped and " (" .. r.skipped .. " not worth the danger)" or "")
          or r.left and "all but " .. r.left .. " spot" .. (r.left == 1 and "" or "s") .. " you can't ride to" or "every spot")
        .. (r.danger and " " .. ns.num(r.danger) .. " yards through danger." or ""))
    else rp.info:SetText("No route yet: press Show.") end
    local efficiently = opts().routeEfficient or false
    local other = has and (r.eff or false) ~= efficiently
    local stale = has and (other or r.within ~= WITHIN or older(r, sel.map) or r.sig ~= select(2, active(sel.map)))
    local new = has and r.sig and sel.use - (r.spots or 0) or 0
    rp.rebuild:SetShown(has and true or false); rp.turn:SetShown(has and not r.oneWay or false)
    rp.rebuild.label:SetText(not stale and "Rebuild" or other and (efficiently and "Rebuild (efficient)" or "Rebuild (every spot)") or r.within ~= WITHIN and "Rebuild at " .. WITHIN .. " yards"
      or new > 0 and "Rebuild (+" .. new .. (new == 1 and " spot)" or " spots)") or older(r, sel.map) and ((r.v or 0) >= 2 and "Rebuild (better)" or "Rebuild (shorter)") or "Rebuild (changed)")
    U.paint(rp.rebuild.label, stale and C.gold or C.text)
    rp.eff.on = efficiently
    rp.eff:SetShown(sel ~= nil and sel.use >= 3)
    U.paint(rp.eff.label, efficiently and C.gold or C.text)
    rp.eff:SetBackdropColor(U.hex(efficiently and C.sel or C.panel2))
    rp.eff:SetBackdropBorderColor(U.hex(efficiently and C.gold or C.border))
    local out = 0
    for _, s in ipairs(sel and zoneSpots(sel.map) or {}) do if skipped(s) then out = out + 1 end end
    local painted = sel and area(sel.map)
    for i, b in ipairs(rp.modes) do
      local on = (rp.areaMode or false) == MODES[i]
      b.on = on
      U.paint(b.label, on and C.gold or C.text)
      b:SetBackdropColor(U.hex(on and C.sel or C.panel2))
      b:SetBackdropBorderColor(U.hex(on and C.gold or C.border))
      b:SetShown(sel ~= nil)
    end
    local any = rp.areaMode and painted and (painted.n[rp.areaMode] or 0) > 0 or false
    for _, l in ipairs(sel and links(sel.map) or {}) do if l.kind == rp.areaMode then any = true end end
    if not any then rp.wipeAsked = nil end
    rp.wipe:SetShown(any)
    rp.wipe.label:SetText(rp.wipeAsked and "Click again to clear" or rp.areaMode == "road" and "Clear preferred route"
      or rp.areaMode == "danger" and "Clear danger"
      or rp.areaMode == "oneway" and "Clear one-way skips" or rp.areaMode == "travel" and "Clear travel lines"
      or "Clear unpathable")
    rp.foot:SetText("Spots: your own and Data from ForeverDB.net, Forever only. Mouse wheel zooms, middle-drag moves the map, Shift + wheel sizes the brush. " .. (
      rp.areaMode == "block" and "Left-drag to paint where you can't ride: routes go round it. It goes over any other paint, and none goes over it. Right-drag erases. "
        .. "Veins behind it only count from where it's " .. RIDE .. " yards or less to ride to them."
      or rp.areaMode == "danger" and "Left-drag to paint where the enemies are trouble: a yard there counts as " .. DANGER .. ", so the route "
        .. "goes round when it can, and skips the veins in there unless there are enough of them. Right-drag erases danger only."
      or rp.areaMode == "road" and "Left-drag to paint where the route should go: it keeps to it wherever that brings "
        .. "it within " .. WITHIN .. " yards of the spots. Right-drag erases preferred only."
      or rp.areaMode == "oneway" and "Left-drag from where you go in to where you come out: the route may cross there that way only, "
        .. "also over unpathable ground. Paint the ledge itself Unpathable. Right-click a line to remove it."
      or rp.areaMode == "travel" and "Left-drag from one spot to another: the route may go straight between them, both ways, "
        .. "also over unpathable ground. Veins seen on the way don't count. Right-click a line to remove it."
      or "Left-drag over spots to ignore them, right-drag to use them again; or click one. "
        .. "Vein type buttons count for every zone. Needs Mining."))
    rp.back2:SetShown(out > 0 and not rp.areaMode)
    rp.back2.label:SetText("Use " .. out .. " ignored spot" .. (out == 1 and "" or "s") .. " again")
    typeButtons(sel and sel.map)
    preview(sel and sel.map)
  end

  function ns.ShowRoutesPage(on)
    if not rp.frame then return end
    rp.frame:SetShown(on)
    if on then ns.RefreshRoutesPage() end
  end

  function ns.RefreshOre()
    if not canvas then return end
    guard(gather)
    guard(draw)
  end

  local function mined(name)
    local map, x, y = where()
    if not map then return end
    keep(map, x, y, name, 1, time(), true)
    spots = nil
    ns.RefreshOre()
  end

  local oreEvents = CreateFrame("Frame")
  for _, e in ipairs({ "PLAYER_LOGIN", "UNIT_SPELLCAST_SENT", "UNIT_SPELLCAST_SUCCEEDED" }) do oreEvents:RegisterEvent(e) end
  oreEvents:SetScript("OnEvent", function(_, event, unit, a, b, c)
    if event == "PLAYER_LOGIN" then
      pcall(copyForeverGather)
      canvas = CreateFrame("Frame", nil, Minimap)
      canvas:SetAllPoints(Minimap)
      canvas:EnableMouse(false)
      canvas:SetScript("OnUpdate", function(_, elapsed)
        slow, fast = slow + elapsed, fast + elapsed
        if slow >= 1 then slow = 0; guard(gather); guardRing(readTracking) end
        if fast >= 0.04 then fast = 0; guard(draw); guardRing(drawRing); guardRoutes() end
      end)
      return
    end
    if secret(unit) or unit ~= "player" then return end
    if event == "UNIT_SPELLCAST_SENT" then       -- unit, target's name, cast, spell
      casting = nil
      if not secret(a) and not secret(c) and MINING[c] and type(a) == "string" and a ~= "" then casting = a end
    elseif casting and not secret(b) and MINING[b] then              -- unit, cast, spell
      local name = casting
      casting = nil
      pcall(mined, name)
    end
  end)
end

-- ---------------------------------------------------------------- vein recorder
-- (owner's ask, 1.86.0) Do veins share spawn groups, one up at a time? The owner swaps layers, and every layer has veins of
-- its own, so only veins mined on the same layer can be compared. Every vein mined goes to ForgeLedgerDB.veins as
-- "first swing:last swing:map:x:y:stay:object:spawn:name"; the app keeps them (fl/veins.py). A layer can't be named: since
-- 20 Nov 2026 the game scrambles the numbers in every creature's and object's id, each one differently (1.86.0 read the
-- layer there). It does announce every move to another layer (SHARD_TRANSFER), so a "stay" is the time since the last
-- move, zone change or loading screen: one stay = one layer for certain, two stays = unknown. /forgeledger veins.
do
  local MINING = { [2575] = true, [2576] = true, [3564] = true, [10248] = true }
  local KEEP = 3000
  local target, cast                           -- the vein being mined; { name, at, map, x, y } once a swing is done
  local open                                   -- the last vein's row, so later swings only move its last time
  local AGAIN, SAME = 60, 0.004                -- a swing this soon and this near (part of the map) is the same vein
  local told

  local function plain(v)
    if v == nil or (issecretvalue and issecretvalue(v)) or (canaccessvalue and not canaccessvalue(v)) then return nil end
    return v
  end

  local function rows()
    local d = ns.db()
    if type(d.veins) ~= "table" then d.veins = {} end
    return d.veins
  end

  local function place()
    local map = plain(C_Map.GetBestMapForUnit("player"))
    local pos = map and C_Map.GetPlayerMapPosition(map, "player")
    if not pos then return nil end
    local x, y = pos:GetXY()
    x, y = plain(x), plain(y)
    if x and y then return map, x, y end
  end

  -- the id of the vein in the loot window: that of any slot's source that is an object
  local function lootedVein()
    for slot = 1, plain(GetNumLootItems()) or 0 do
      local src = { GetLootSourceInfo(slot) }
      for i = 1, #src, 2 do
        local guid = plain(src[i])
        if type(guid) == "string" and guid:match("^GameObject%-") then return guid end
      end
    end
  end

  -- the stay is kept over a /reload, which doesn't change the layer
  local function newStay()
    ns.opts().veinStay = math.max(time(), (ns.opts().veinStay or 0) + 1)
  end

  local function record(guid)
    local c, now = cast, time()
    local object, spawn = "", ""
    if guid then
      local _, _, _, _, _, id, uid = strsplit("-", guid)
      object, spawn = id or "", uid or ""
    end
    if not ns.opts().veinStay then newStay() end
    local stay, list, r = ns.opts().veinStay, rows(), open
    if r and list[r.i] == r.row and r.stay == stay and r.map == c.map and r.name == c.name and now - r.last < AGAIN
      and math.abs(r.x - c.x) < SAME and math.abs(r.y - c.y) < SAME then
      r.last = now
    else
      r = { i = #list + 1, first = now, last = now, map = c.map, x = c.x, y = c.y, stay = stay, name = c.name,
        object = object, spawn = spawn }
      open = r
    end
    r.row = string.format("%d:%d:%d:%.5f:%.5f:%d:%s:%s:%s", r.first, r.last, r.map, r.x, r.y, stay, r.object, r.spawn, r.name)
    list[r.i] = r.row
    if #list > KEEP then table.remove(list, 1); open = nil end
    if not told then
      told = true
      ns.say("vein recorder on. /forgeledger veins shows the count.")
    end
  end

  local function onLoot(opened)
    if not cast or GetTime() - cast.at > 5 then cast = nil; return end
    local guid = lootedVein()
    if not guid and not opened then return end   -- LOOT_OPENED follows LOOT_READY and may know more
    record(guid)
    cast = nil
  end

  -- /forgeledger veins
  function ns.VeinReport()
    local all, now, last = 0, 0, nil
    local stay = tostring(ns.opts().veinStay or "")
    for _, row in ipairs(rows()) do
      all = all + 1
      local at, on, name = row:match("^%d+:(%d+):[^:]*:[^:]*:[^:]*:([^:]*):[^:]*:[^:]*:(.*)$")
      if on == stay then now = now + 1 end
      if at then last = name .. " " .. date("%H:%M", tonumber(at)) end
    end
    local since = tonumber(stay) and ("On this layer since " .. date("%H:%M", tonumber(stay)) .. ".") or ""
    ns.say((all == 0 and "no veins recorded since the app last collected them. "
      or string.format("%d vein%s recorded since the app last collected them, %d on this layer. Last: %s. ",
        all, all == 1 and "" or "s", now, last or "?")) .. since)
  end

  local ev = CreateFrame("Frame")
  for _, e in ipairs({ "UNIT_SPELLCAST_SENT", "UNIT_SPELLCAST_SUCCEEDED", "LOOT_READY", "LOOT_OPENED",
    "SHARD_TRANSFER", "ZONE_CHANGED_NEW_AREA", "PLAYER_ENTERING_WORLD" }) do
    pcall(ev.RegisterEvent, ev, e)
  end
  ev:SetScript("OnEvent", function(_, event, unit, a, b, c)
    if event == "LOOT_READY" or event == "LOOT_OPENED" then
      if cast then pcall(onLoot, event == "LOOT_OPENED") end
      return
    elseif event == "SHARD_TRANSFER" or event == "ZONE_CHANGED_NEW_AREA" then
      return newStay()
    elseif event == "PLAYER_ENTERING_WORLD" then      -- first login, after a /reload
      if a ~= true then newStay() end
      return
    end
    if plain(unit) ~= "player" then return end
    if event == "UNIT_SPELLCAST_SENT" then       -- unit, target's name, cast, spell
      a, c = plain(a), plain(c)
      target = c and MINING[c] and type(a) == "string" and a ~= "" and a or nil
      cast = nil
    else                                         -- unit, cast, spell
      b = plain(b)
      if target and b and MINING[b] then
        local ok, map, x, y = pcall(place)
        cast = ok and map and { name = (target:gsub(":", "")), at = GetTime(), map = map, x = x, y = y } or nil
      end
      target = nil
    end
  end)
end
