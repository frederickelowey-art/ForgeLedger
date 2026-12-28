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
-- map). ForeverGather's optional data package (ForeverGather_Data) is only read, never copied. They are places a vein has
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

  local function oreOf(name)
    local low = name:lower()
    for _, o in ipairs(ORES) do
      if low:find(o[1], 1, true) then return o[2], o end
    end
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

  local shared = {}                            -- [map id] = the data package's ore spots there
  local function packageSpots(map)
    local p = ForeverGatherCommunityData
    if type(p) ~= "table" or p.schema ~= 1 or type(p.zones) ~= "table" then return nil end
    if not shared[map] then
      local out = {}
      for _, n in ipairs(p.zones[map] or p.zones[tostring(map)] or {}) do
        if type(n) == "table" and n.kind == "ore" and type(n.x) == "number" and type(n.y) == "number"
          and type(n.name) == "string" then
          out[#out + 1] = spot(map, n.x, n.y, 0, 0, n.name)
        end
      end
      shared[map] = out
    end
    return shared[map]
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
  local function keyOf(s)
    s.key = s.key or string.format("%d:%.5f:%.5f", s.map, s.x, s.y)
    return s.key
  end
  local function ignored(s)
    local g = ignores()
    return g.types[s.name] or g.spots[keyOf(s)] or false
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
      GameTooltip:SetText(s.name, s.ore and s.ore[3] or 1, s.ore and s.ore[4] or 1, s.ore and s.ore[5] or 1)
      if s.times > 0 then
        local ago = s.last > 0 and time() - s.last
        -- no count: ForeverGather's counts every swing
        GameTooltip:AddLine(ago and "Last mined " .. (ago < 3600 and math.max(1, math.floor(ago / 60)) .. " min ago"
          or ago < 172800 and math.floor(ago / 3600) .. " h ago" or math.floor(ago / 86400) .. " days ago")
          or "Mined before", 1, 1, 1)
      else
        GameTooltip:AddLine("From ForeverGather's data package", 1, 1, 1)
      end
      local value = s.item and ns.ItemValue and ns.ItemValue(s.item) or 0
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
    if f.spot == s then return end
    f.spot = s
    local o = s.ore
    for _, t in ipairs(f.edge) do
      if o then t:SetColorTexture(o[3], o[4], o[5], 0.9) else t:SetColorTexture(1, 1, 1, 0.9) end
    end
  end

  -- the spots the minimap could show in the next moments
  local function gather()
    wipe(near)
    if opts().ore == false or not ns.MyProfessions()[186] or not locate() then return end
    local view = C_Minimap and C_Minimap.GetViewRadius and C_Minimap.GetViewRadius()
    if not view or view <= 0 then return end
    local reach = (view * 1.5 + 40) ^ 2        -- a square map's corners are 1.41 x as far
    local function look(list, extra)
      for _, s in ipairs(list or {}) do
        local e, n = offset(s)
        if e and e * e + n * n < reach and not ignored(s) then
          local known = false
          if extra then                        -- the package's copy of one of your own
            for _, o in ipairs(near) do
              local oe, on = offset(o)
              if oe and o.item == s.item and (oe - e) ^ 2 + (on - n) ^ 2 < 225 then known = true; break end
            end
          end
          if not known and #near < MAX then near[#near + 1] = s end
        end
      end
    end
    look(mySpots())
    look(packageSpots(me.map), true)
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
  -- from afar, so the loop only has to come within WITHIN yards (the owner's figure, 1.68.0). First a short tour of all the spots (nearest next, then 2-opt
  -- and moving single stops), then stops are dropped, the biggest saving first, as long as every spot stays within
  -- sight of the line. Straight lines: the game gives addons no terrain. Kept in ForgeLedgerAccount.oreRoutes[map] =
  -- { on, pts = "x:y;x:y...", len, spots, within, sig }; a route only changes when you rebuild it.
  local WITHIN, ROUTE = 180, { 1, 0.42, 0.80 }

  local function routes()
    ForgeLedgerAccount = ForgeLedgerAccount or {}
    ForgeLedgerAccount.oreRoutes = ForgeLedgerAccount.oreRoutes or {}
    return ForgeLedgerAccount.oreRoutes
  end

  local function zoneSpots(map)
    local out = {}
    for _, s in ipairs(mySpots()) do if s.map == map then out[#out + 1] = s end end
    for _, s in ipairs(packageSpots(map) or {}) do out[#out + 1] = s end
    return out
  end

  -- areas you painted as unpathable (owner's ask, 1.72.0): the map as a grid COLS wide, the painted cells kept in
  -- ForgeLedgerAccount.oreBlocked[map] = "row:from-to;row:from-to..."
  local COLS = 128
  local areas = {}                               -- [map] = { rows, cells = { [row * COLS + column] = true }, n, sum }
  local function area(map)
    if areas[map] then return areas[map] end
    local w, h = C_Map.GetMapWorldSize(map)
    if not w or not h or w <= 0 or h <= 0 then return nil end
    local a = { rows = math.max(1, math.floor(COLS * h / w + 0.5)), cells = {}, n = 0, sum = 0 }
    local saved = ForgeLedgerAccount and ForgeLedgerAccount.oreBlocked and ForgeLedgerAccount.oreBlocked[map]
    for row, from, to in (saved or ""):gmatch("(%d+):(%d+)%-(%d+)") do
      for c = tonumber(from), math.min(COLS - 1, tonumber(to)) do
        local i = tonumber(row) * COLS + c
        if tonumber(row) < a.rows and not a.cells[i] then a.cells[i] = true; a.n = a.n + 1; a.sum = a.sum + i * i end
      end
    end
    areas[map] = a
    return a
  end

  local function setCell(a, i, on)
    if (a.cells[i] or false) == on then return false end
    a.cells[i] = on or nil
    a.n, a.sum = a.n + (on and 1 or -1), a.sum + (on and 1 or -1) * i * i
    return true
  end

  local function eachRun(a, fn)                  -- fn(row, first column, last column) for every painted stretch
    if a.n == 0 then return end
    for row = 0, a.rows - 1 do
      local from
      for c = 0, COLS do
        local on = c < COLS and a.cells[row * COLS + c]
        if on and not from then from = c elseif not on and from then fn(row, from, c - 1); from = nil end
      end
    end
  end

  local function saveArea(map)
    local a, out = area(map), {}
    if not a then return end
    eachRun(a, function(row, from, to) out[#out + 1] = row .. ":" .. from .. "-" .. to end)
    ForgeLedgerAccount = ForgeLedgerAccount or {}
    ForgeLedgerAccount.oreBlocked = ForgeLedgerAccount.oreBlocked or {}
    ForgeLedgerAccount.oreBlocked[map] = #out > 0 and table.concat(out, ";") or nil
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
    local a = area(map)
    return out, string.format("%d:%.2f", #out, sum) .. (a and a.n > 0 and string.format(":%d:%.0f", a.n, a.sum) or "")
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
  local began = 0
  local function breathe()
    if debugprofilestop() - began > 8 then coroutine.yield() end
  end

  -- ways round the painted areas, while a route is worked out: net = { cells, rows, cw, ch (a cell in yards), legs, fields };
  -- nil when the zone has none, and then every way is the straight line
  local net
  local function cellOf(p)
    return math.max(0, math.min(net.rows - 1, math.floor(p.y / net.ch))) * COLS
      + math.max(0, math.min(COLS - 1, math.floor(p.x / net.cw)))
  end
  local function middle(i) return { x = (i % COLS + 0.5) * net.cw, y = (math.floor(i / COLS) + 0.5) * net.ch } end

  local function clear(a, b)                     -- nothing painted on the straight line
    local dx, dy = b.x - a.x, b.y - a.y
    local n = math.max(1, math.ceil(math.max(math.abs(dx) / net.cw, math.abs(dy) / net.ch) * 4))
    for i = 0, n do
      if net.cells[cellOf({ x = a.x + dx * i / n, y = a.y + dy * i / n })] then return false end
    end
    return true
  end

  -- the shortest ways over the grid from a cell to every other: [cell + 1] = the cell before it, false = can't be reached
  local STEPS = { { 1, 0, 5 }, { -1, 0, 5 }, { 0, 1, 5 }, { 0, -1, 5 }, { 1, 1, 7 }, { 1, -1, 7 }, { -1, 1, 7 }, { -1, -1, 7 } }
  local function field(start)
    if net.fields[start] then return net.fields[start] end
    local cells, rows = net.cells, net.rows
    local from, best = {}, {}
    for i = 1, rows * COLS do from[i] = false; best[i] = math.huge end
    from[start + 1], best[start + 1] = start, 0
    local lists, d, last = { [0] = { start } }, 0, 0
    while d <= last do
      local list = lists[d]
      if list then
        breathe()
        lists[d] = nil
        for _, i in ipairs(list) do
          if best[i + 1] == d then
            local c = i % COLS
            local row = (i - c) / COLS
            for _, s in ipairs(STEPS) do
              local x, y = c + s[1], row + s[2]
              if x >= 0 and x < COLS and y >= 0 and y < rows then
                local j, nd = y * COLS + x, d + s[3]
                -- not diagonally past a painted corner
                if nd < best[j + 1] and not cells[j]
                  and (s[3] == 5 or not (cells[row * COLS + x] or cells[y * COLS + c])) then
                  best[j + 1], from[j + 1] = nd, i
                  lists[nd] = lists[nd] or {}
                  table.insert(lists[nd], j)
                  if nd > last then last = nd end
                end
              end
            end
          end
        end
      end
      d = d + 1
    end
    net.fields[start] = from
    return from
  end

  -- the way from one stop to the next: its corners, and its length
  local function leg(a, b)
    local known = net.legs[a] and net.legs[a][b]
    if known then return known end
    breathe()
    local way = { a, b, len = flat(a, b) }
    if a ~= b and not clear(a, b) then
      local from, first, i = field(cellOf(a)), cellOf(a), cellOf(b)
      if from[i + 1] == false then
        way.len = 1e6 + way.len
      else
        local path = { b }
        while true do
          path[#path + 1] = middle(i)
          if i == first then break end
          i = from[i + 1]
        end
        path[#path + 1] = a
        way = { len = 0 }
        local k = #path                          -- pulled tight, from a
        way[1] = a
        while k > 1 do
          local j = k - 1
          while j > 1 and clear(path[k], path[j - 1]) do j = j - 1 end
          way[#way + 1] = path[j]
          way.len = way.len + flat(path[k], path[j])
          k = j
        end
      end
    end
    local back = { len = way.len }
    for i = #way, 1, -1 do back[#back + 1] = way[i] end
    net.legs[a], net.legs[b] = net.legs[a] or {}, net.legs[b] or {}
    net.legs[a][b], net.legs[b][a] = way, back
    return way
  end

  local function dist(a, b) return net and leg(a, b).len or flat(a, b) end

  -- how far a place is from the way between two stops
  local function away(p, a, b)
    if not net then return off(p, a, b) end
    local way, best = leg(a, b), math.huge
    for i = 1, #way - 1 do best = math.min(best, off(p, way[i], way[i + 1])) end
    return best
  end

  -- where to stand for every place: itself, or the nearest unpainted ground within sight of it when it's painted over or cut
  -- off. -> the places that can be seen, a stop for each
  local function standing(places, within)
    if not net then return places, places end
    local function nearest(p, ground)
      breathe()
      local best, at
      for i = 0, net.rows * COLS - 1 do
        if not net.cells[i] and (not ground or ground[i + 1]) then
          local d = ((i % COLS + 0.5) * net.cw - p.x) ^ 2 + ((math.floor(i / COLS) + 0.5) * net.ch - p.y) ^ 2
          if not best or d < best then best, at = d, i end
        end
      end
      return at and best <= within * within and at or nil
    end
    -- painting can cut the zone in parts: the one with the most places counts
    local parts, main = {}, nil
    for _, p in ipairs(places) do
      local i = cellOf(p)
      if net.cells[i] then i = nearest(p) end
      local mine
      for _, part in ipairs(parts) do if i and part.ground[i + 1] then mine = part end end
      if i and not mine then mine = { ground = field(i), n = 0 }; parts[#parts + 1] = mine end
      if mine then
        mine.n = mine.n + 1
        if not main or mine.n > main.n then main = mine end
      end
    end
    local seen, stand = {}, {}
    for _, p in ipairs(main and places or {}) do
      local q = p
      if not main.ground[cellOf(p) + 1] then
        local i = nearest(p, main.ground)
        q = i and middle(i)
      end
      if q then seen[#seen + 1] = p; stand[#stand + 1] = q end
    end
    net.ground = main and main.ground
    return seen, stand
  end

  local function loopLength(t)
    local sum = 0
    for i = 1, #t do sum = sum + dist(t[i], t[i % #t + 1]) end
    return sum
  end

  local function improve(t)
    local n = #t
    local changed, rounds = true, 0
    while changed and rounds < 40 do
      changed, rounds = false, rounds + 1
      for i = 1, n - 2 do                        -- 2-opt: uncross two lines
        breathe()
        for j = i + 2, n do
          if not (i == 1 and j == n) then
            local a, b, c, d = t[i], t[i + 1], t[j], t[j % n + 1]
            local now = dist(a, b) + dist(c, d) - 0.01
            -- (the straight lines first: a way round is never shorter)
            if flat(a, c) + flat(b, d) < now and dist(a, c) + dist(b, d) < now then
              local lo, hi = i + 1, j
              while lo < hi do t[lo], t[hi] = t[hi], t[lo]; lo, hi = lo + 1, hi - 1 end
              changed = true
            end
          end
        end
      end
      if n >= 4 then
        for i = 1, n do                          -- one stop to a better place
          breathe()
          local p, a, b = t[i], t[(i - 2) % n + 1], t[i % n + 1]
          local gain = dist(a, p) + dist(p, b) - dist(a, b)
          local after, best
          for j = 1, n do
            local k = j % n + 1
            if j ~= i and k ~= i then
              local limit = math.min(gain - 0.01, best or math.huge)
              if flat(t[j], p) + flat(p, t[k]) - dist(t[j], t[k]) < limit then
                local cost = dist(t[j], p) + dist(p, t[k]) - dist(t[j], t[k])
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
        if away(p, t[i], t[i % #t + 1]) <= within then ok = true; break end
      end
      if not ok then return false end
    end
    return true
  end

  -- drop the stop that saves the most while every spot stays in sight; false when none can go
  local function dropOne(t, spotsHere, within)
    local n = #t
    if n <= 3 then return false end
    local seen, count = {}, {}
    for i = 1, n do
      breathe()
      seen[i] = {}
      for k, p in ipairs(spotsHere) do
        if away(p, t[i], t[i % n + 1]) <= within then seen[i][k] = true; count[k] = (count[k] or 0) + 1 end
      end
    end
    local best, at
    for i = 1, n do
      breathe()
      local h = (i - 2) % n + 1
      local a, b = t[h], t[i % n + 1]
      local save = dist(a, t[i]) + dist(t[i], b)
      if not best or save - flat(a, b) > best then save = save - dist(a, b) else save = nil end
      if save and (not best or save > best) then
        local ok = true
        for k, p in ipairs(spotsHere) do
          local left = (count[k] or 0) - (seen[h][k] and 1 or 0) - (seen[i][k] and 1 or 0)
          if left < 1 and away(p, a, b) > within then ok = false; break end
        end
        if ok then best, at = save, i end
      end
    end
    if not at then return false end
    table.remove(t, at)
    return true
  end

  -- a tour made shorter: stops dropped and the rest put in a better order while every spot stays in sight
  local function shorten(t, spotsHere, within)
    for _ = 1, 3 do
      while dropOne(t, spotsHere, within) do end
      local tidy = {}
      for i, p in ipairs(t) do tidy[i] = p end
      improve(tidy)
      if loopLength(tidy) < loopLength(t) - 1 and sees(tidy, spotsHere, within) then t = tidy else break end
    end
    return t
  end

  -- places in yards -> the loop's stops: the shortest of loops begun at up to 8 places, and of the route there was
  -- (`old`), so leaving spots out never makes it longer
  local STARTS = 8
  local function plan(spotsHere, stand, within, old)
    local all = {}
    for _, p in ipairs(stand) do             -- spots within 30 yards of another need no stop of their own
      local near30 = false
      for _, q in ipairs(all) do if flat(p, q) <= 30 then near30 = true; break end end
      if not near30 then all[#all + 1] = p end
    end
    local short, shortest
    local function try(t)
      t = shorten(t, spotsHere, within)
      local l = loopLength(t)
      if #t >= 3 and (not shortest or l < shortest) then short, shortest = t, l end
    end
    if old and #old >= 3 and sees(old, spotsHere, within) then try(old) end
    local starts = math.min(STARTS, #all)
    for s = 1, starts do
      local left = {}
      for i, p in ipairs(all) do left[i] = p end
      local t = { table.remove(left, math.floor((s - 1) * #all / starts) + 1) }
      while #left > 0 do
        breathe()
        local best, at
        for i, p in ipairs(left) do
          if not best or flat(p, t[#t]) < best then
            local d = dist(p, t[#t])
            if not best or d < best then best, at = d, i end
          end
        end
        t[#t + 1] = table.remove(left, at)
      end
      improve(t)
      try(t)
    end
    return short or all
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
    working = map
    local co = coroutine.create(function()
      local was = before and stops(map)
      local old = was and {}
      for i, p in ipairs(was or {}) do old[i] = { x = p.x * w, y = p.y * h } end
      net = nil
      local a = area(map)
      if a and a.n > 0 then
        local cells = {}                         -- a copy: you may go on painting meanwhile
        for i in pairs(a.cells) do cells[i] = true end
        net = { cells = cells, rows = a.rows, cw = w / COLS, ch = h / a.rows, legs = {}, fields = {} }
      end
      local seen, stand = standing(places, WITHIN)
      for _, p in ipairs(net and old or {}) do   -- the route there was may cross what's painted now
        if not (net.ground and net.ground[cellOf(p) + 1]) then old = nil; break end
      end
      local t = plan(seen, stand, WITHIN, old)
      if #t < 3 then return nil end
      if net then                                -- the corners of the ways round become part of the loop
        local full = {}
        for i = 1, #t do
          local way = leg(t[i], t[i % #t + 1])
          for k = 1, #way - 1 do full[#full + 1] = way[k] end
        end
        t = full
      end
      local len = 0
      for i = 1, #t do len = len + flat(t[i], t[i % #t + 1]) end
      -- keep going the same way round
      if was and #was >= 3 and around(was) * around(t) < 0 then
        local back = {}
        for i = #t, 1, -1 do back[#back + 1] = t[i] end
        t = back
      end
      local pts = {}
      for i, p in ipairs(t) do pts[i] = string.format("%.5f:%.5f", p.x / w, p.y / h) end
      return table.concat(pts, ";"), len, #places - #seen, net ~= nil
    end)
    worker:SetScript("OnUpdate", function(self)
      began = debugprofilestop()
      local ok, pts, len, left, round = coroutine.resume(co)
      if ok and coroutine.status(co) ~= "dead" then return end
      self:Hide()
      working, net = nil, nil
      if ok and pts then
        local on = true
        if before then on = before.on end
        routes()[map] = { on = on, pts = pts, len = math.floor(len + 0.5), spots = #list, within = WITHIN, sig = sig,
          left = left > 0 and left or nil, round = round or nil }
      elseif ok then
        ns.say(area(map) and area(map).n > 0 and "no loop fits: the spots are too close together, or cut off by the areas you painted."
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
  local rp = { rows = {}, offset = 0, dots = {}, strokes = {}, tiles = {}, types = {}, runs = {} }
  local LISTED, PV = 17, 560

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
    local p = ForeverGatherCommunityData
    if type(p) == "table" and type(p.zones) == "table" then for map in pairs(p.zones) do add(tonumber(map)) end end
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
    for i = 1, LISTED do
      local b = CreateFrame("Button", nil, p)
      b:SetSize(370, 28); b:SetPoint("TOPLEFT", 14, -48 - (i - 1) * 29)
      b.bg = U.tex(b, C.stripe); b.bg:SetAllPoints()
      b.name = text(b, "GameFontHighlight", C.text, 12); b.name:SetPoint("LEFT", 10, 0); b.name:SetWidth(170)
      b.n = text(b, "GameFontHighlightSmall", C.muted); b.n:SetPoint("LEFT", 186, 0); b.n:SetWidth(76)
      b.on = U.flatButton(b, "", 92, 22, function(self) rp.sel = self.map; toggleRoute(self.map) end)
      b.on:SetPoint("RIGHT", -4, 0)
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
    rp.rebuild = U.flatButton(p, "Rebuild", 150, 24, function() if rp.sel then buildRoute(rp.sel) end end)
    rp.rebuild:SetPoint("TOPLEFT", rp.back, "BOTTOMLEFT", 0, -10)
    rp.turn = U.flatButton(p, "Other way round", 130, 24, function()
      local r = rp.sel and routes()[rp.sel]
      if not (r and r.pts) then return end
      local back = {}
      for q in r.pts:gmatch("[^;]+") do table.insert(back, 1, q) end
      r.pts = table.concat(back, ";")
      ns.RefreshRoutesPage()
    end)
    rp.turn:SetPoint("LEFT", rp.rebuild, "RIGHT", 8, 0)
    rp.back2 = U.flatButton(p, "", 170, 24, function()
      if not rp.sel then return end
      for _, s in ipairs(zoneSpots(rp.sel)) do ignores().spots[keyOf(s)] = nil end
      changed()
    end)
    rp.back2:SetPoint("TOPRIGHT", rp.back, "BOTTOMRIGHT", 0, -10)
    -- what the brush does
    rp.modes = {}
    for i, m in ipairs({ { "Ignore spots", 104 }, { "Unpathable areas", 128 } }) do
      local b = U.flatButton(p, m[1], m[2], 20, function() rp.areaMode = i == 2; ns.RefreshRoutesPage() end)
      b:SetPoint("BOTTOMRIGHT", rp.back, "TOPRIGHT", i == 1 and -134 or 0, 26)
      rp.modes[i] = b
    end
    rp.wipe = U.flatButton(p, "", 170, 24, function()
      local a = rp.sel and area(rp.sel)
      if not a then return end
      if not rp.wipeAsked then rp.wipeAsked = true; ns.RefreshRoutesPage(); return end
      for i in pairs(a.cells) do a.cells[i] = nil end
      a.n, a.sum = 0, 0
      saveArea(rp.sel)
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
    local o, out = t.spot.ore, ignored(t.spot)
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
    if ignores().types[t.spot.name] then return false end          -- its type's button brings it back
    local k = keyOf(t.spot)
    if (ignores().spots[k] or false) == out then return false end
    ignores().spots[k] = out or nil
    look(t)
    return true
  end

  local function drawAreas()                     -- what's painted, a red strip per stretch
    local a, n = rp.map and area(rp.map), 0
    if a then
      local cw, ch = PV / COLS, rp.high / a.rows
      eachRun(a, function(row, from, to)
        n = n + 1
        local t = rp.runs[n]
        if not t then
          t = rp.over:CreateTexture(nil, "BACKGROUND")
          t:SetColorTexture(0.85, 0.16, 0.13, 0.45)
          rp.runs[n] = t
        end
        t:ClearAllPoints(); t:SetPoint("TOPLEFT", rp.over, "TOPLEFT", from * cw, -row * ch)
        t:SetSize((to - from + 1) * cw, ch)
        t:Show()
      end)
    end
    for i = n + 1, #rp.runs do rp.runs[i]:Hide() end
  end

  -- paint (or clear) the cells the brush passed over between two places on the map
  local function paintArea(p, q, on)
    local a = rp.map and area(rp.map)
    if not a then return false end
    local r, any = opts().routeBrush or 12, false
    local cw, ch = PV / COLS, rp.high / a.rows
    for row = math.max(0, math.floor((math.min(p.y, q.y) - r) / ch)), math.min(a.rows - 1, math.floor((math.max(p.y, q.y) + r) / ch)) do
      for c = math.max(0, math.floor((math.min(p.x, q.x) - r) / cw)), math.min(COLS - 1, math.floor((math.max(p.x, q.x) + r) / cw)) do
        if off({ x = (c + 0.5) * cw, y = (row + 0.5) * ch }, p, q) <= r and setCell(a, row * COLS + c, on) then any = true end
      end
    end
    if any then drawAreas() end
    return any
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
        if erase then l:SetColorTexture(0.30, 0.85, 0.39, 0.95) elseif rp.areaMode then l:SetColorTexture(1, 0.35, 0.3, 0.95) else l:SetColorTexture(1, 1, 1, 0.8) end
        l:SetStartPoint("TOPLEFT", rp.paint, x + r * math.cos(a), -y + r * math.sin(a))
        l:SetEndPoint("TOPLEFT", rp.paint, x + r * math.cos(b), -y + r * math.sin(b))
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
    GameTooltip:SetText(q.name, q.ore and q.ore[3] or 1, q.ore and q.ore[4] or 1, q.ore and q.ore[5] or 1)
    GameTooltip:AddLine(string.format("%.1f, %.1f", q.x * 100, q.y * 100), 0.7, 0.7, 0.7)
    if not rp.areaMode then GameTooltip:AddLine(ignores().types[q.name] and "Ignored with its type (see the buttons below the map)"
      or ignored(q) and "Ignored. Click to use it again" or "Click to ignore this spot", 1, 1, 1) end
    GameTooltip:Show()
  end

  local function endPaint()
    local s = rp.stroke
    if not s then return end
    rp.stroke = nil
    if s.area then
      if s.any then saveArea(s.area) end
    elseif not s.moved then
      local t = nearestDot(s.x, s.y)
      if t then s.any = mark(t, s.button == "LeftButton" and not (ignores().spots[keyOf(t.spot)] or false)) end
    end
    rp.tip = nil
    if s.any then changed() end
  end

  local function paintTick()
    local s = rp.stroke
    if s and not IsMouseButtonDown(s.button) then endPaint(); s = nil end
    if not s and not rp.paint:IsMouseOver() then drawBrush(nil); return end
    local x, y = cursor()
    if s and s.area then
      if s.area == rp.map and paintArea({ x = s.x, y = s.y }, { x = x, y = y }, s.button == "LeftButton") then s.any = true end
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
    local f = CreateFrame("Frame", nil, rp.over)
    rp.paint = f
    f:SetAllPoints()
    f:SetFrameLevel(rp.over:GetFrameLevel() + 3)
    f:EnableMouse(true)
    f:EnableMouseWheel(true)
    f:SetScript("OnMouseDown", function(_, button)
      if rp.stroke or (button ~= "LeftButton" and button ~= "RightButton") then return end
      local x, y = cursor()
      rp.stroke = { button = button, x = x, y = y, area = rp.areaMode and rp.map or nil }
      if rp.stroke.area then rp.stroke.any = paintArea(rp.stroke, rp.stroke, button == "LeftButton") end
    end)
    f:SetScript("OnMouseUp", function(_, button)
      if rp.stroke and rp.stroke.button == button then endPaint() end
    end)
    f:SetScript("OnMouseWheel", function(_, d)
      opts().routeBrush = math.max(BRUSH_MIN, math.min(BRUSH_MAX, (opts().routeBrush or 12) + d * 3))
    end)
    f:SetScript("OnUpdate", paintTick)
    f:SetScript("OnLeave", function() dotTip(nil) end)
    f:SetScript("OnHide", function() endPaint(); dotTip(nil) end)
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
    local sx, sy, n = PV / (west - east), high / (north - south), 0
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

  local function preview(map)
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
    rp.map, rp.high = map, high
    drawAreas()
    local ok, drawn = pcall(terrain, map, high)
    if not (ok and drawn) then pcall(function()  -- else the zone's drawn map, when the game gives it
      local layer = C_Map.GetMapArtLayers(map)[1]
      local files = C_Map.GetMapArtLayerTextures(map, 1)
      local cols = math.ceil(layer.layerWidth / layer.tileWidth)
      local sx, sy = PV / layer.layerWidth, high / layer.layerHeight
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
      t.spot, t.px, t.py = s, s.x * PV, s.y * high
      look(t)
      t:ClearAllPoints(); t:SetPoint("CENTER", rp.over, "TOPLEFT", s.x * PV, -s.y * high)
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
      local x1, y1, x2, y2 = a.x * PV, -a.y * high, b.x * PV, -b.y * high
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
      if not count[s.name] then count[s.name] = 0; kinds[#kinds + 1] = s end
      count[s.name] = count[s.name] + 1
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

  function ns.RefreshRoutesPage()
    if not (rp.frame and rp.frame:IsVisible()) then return end
    local U = ns.UI
    local C = U.C
    local list = zones()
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
        b.map, b.on.map = z.map, z.map
        b.bg:SetColorTexture(U.hex(z == sel and C.sel or i % 2 == 0 and C.stripe or C.panel2))
        b.name:SetText(z.name .. (z.map == here and "  |cff8b8b93(here)|r" or ""))
        b.n:SetText(z.use < z.n and z.use .. " of " .. z.n or z.n .. (z.n == 1 and " spot" or " spots"))
        local on = r and r.pts and r.on or false
        b.on:SetShown(z.use >= 3 or on)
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
      rp.info:SetText(string.format("%s yards round, about %d min on a 100%% mount without stops. Passes within %d yards of %s.",
        ns.num(r.len or 0), math.max(1, math.floor((r.len or 0) / 14 / 60 + 0.5)), r.within or 0,
        r.left and "all but " .. r.left .. " cut-off spot" .. (r.left == 1 and "" or "s") or "every spot"))
    else rp.info:SetText("No route yet: press Show.") end
    local stale = has and (r.within ~= WITHIN or r.sig ~= select(2, active(sel.map)))
    local new = has and r.sig and sel.use - (r.spots or 0) or 0
    rp.rebuild:SetShown(has and true or false); rp.turn:SetShown(has and true or false)
    rp.rebuild.label:SetText(not stale and "Rebuild" or r.within ~= WITHIN and "Rebuild at " .. WITHIN .. " yards"
      or new > 0 and "Rebuild (+" .. new .. (new == 1 and " spot)" or " spots)") or "Rebuild (changed)")
    U.paint(rp.rebuild.label, stale and C.gold or C.text)
    local out = 0
    for _, s in ipairs(sel and zoneSpots(sel.map) or {}) do if ignores().spots[keyOf(s)] then out = out + 1 end end
    local painted = sel and area(sel.map)
    for i, b in ipairs(rp.modes) do
      local on = (i == 2) == (rp.areaMode or false)
      b.on = on
      U.paint(b.label, on and C.gold or C.text)
      b:SetBackdropColor(U.hex(on and C.sel or C.panel2))
      b:SetBackdropBorderColor(U.hex(on and C.gold or C.border))
      b:SetShown(sel ~= nil)
    end
    if not (rp.areaMode and painted and painted.n > 0) then rp.wipeAsked = nil end
    rp.wipe:SetShown(rp.areaMode and painted and painted.n > 0 or false)
    rp.wipe.label:SetText(rp.wipeAsked and "Click again to clear" or "Clear painted areas")
    rp.foot:SetText(rp.areaMode and "Left-drag to paint where you can't ride (cliffs, lava): routes go round it. Right-drag erases, "
        .. "mouse wheel for the brush size. Veins inside still count if the route can pass within " .. WITHIN .. " yards; ignore those you can't reach."
      or "Left-drag over spots to ignore them, right-drag to use them again, mouse wheel for the brush size; or click one. "
        .. "Vein type buttons count for every zone. Lines are straight except round unpathable areas. Needs Mining.")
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
