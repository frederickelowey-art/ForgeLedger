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
