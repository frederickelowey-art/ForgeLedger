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
        if e and e * e + n * n < reach then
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
        if fast >= 0.04 then fast = 0; guard(draw); guardRing(drawRing) end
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
