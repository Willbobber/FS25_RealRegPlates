-- Real Reg Plates - workshop plate stand.
-- The stand is a placeable (type toolShed) with 11 of the game's own HandToolHolders: 6 TRPPLATE_LONG + 5 TRPPLATE_SQUARE.
-- The game's holders keep the plates (save + multiplayer sync are the game's own). What this file changes:
--  * the game's per-holder "take / store" prompts are switched off for OUR stand (no triggers, no click boxes),
--  * the mod's one key (TrpInteract) works at the stand: a plate in hand goes into the first FREE holder of its size,
--    empty hands pick a plate out of a list.
-- No per-frame work: stands register once when placed, the key poll in TrpInteract runs 4 times a second.
TrpStand = {}

local STAND_XML = Utils.getFilename("placeables/workshopPlateStand/workshopPlateStand.xml", g_currentModDirectory)
local LONG   = LicensePlateManager.PLATE_TYPE.ELONGATED
local HOLDER_TYPE = { [LONG] = "TRPPLATE_LONG", [LicensePlateManager.PLATE_TYPE.SQUARISH] = "TRPPLATE_SQUARE" }

TrpStand.stands = {}   -- [placeable] = true

local function isStand(placeable)
    return placeable ~= nil and placeable.configFileName == STAND_XML
end

PlaceableSystem.addPlaceable = Utils.appendedFunction(PlaceableSystem.addPlaceable, function(_, placeable)
    if isStand(placeable) then
        TrpStand.stands[placeable] = true
        -- debug switch on: where the game really put it, to compare with the placer's CONFIRM line
        if TrpDebug ~= nil and TrpDebug.ON and placeable.rootNode ~= nil and entityExists(placeable.rootNode) then
            local x, y, z = getWorldTranslation(placeable.rootNode)
            local _, ry, _ = getWorldRotation(placeable.rootNode)
            Logging.info("[RRP] STAND now in the world at x %.3f y %.3f z %.3f, turn %.1f deg, %.2f m above the terrain",
                x, y, z, math.deg(ry), y - getTerrainHeightAtWorldPos(g_terrainNode, x, 0, z))
        end
    end
end)

PlaceableSystem.removePlaceable = Utils.appendedFunction(PlaceableSystem.removePlaceable, function(_, placeable)
    TrpStand.stands[placeable] = nil
    TrpStand.polys[placeable] = nil
end)

---------------------------------------------------------------------------------------------------
-- "may a stand go here?" - refused when it would cut into a stand that is already placed.
-- Same check as the racks of Object Storage Extra, plus HEIGHT: stands on a wall, one above the other, are fine.
-- The check runs for the ghost while placing and again on the SERVER inside the game's own purchase event.

-- stand-local GIANTS metres, measured from workshopPLlateStand.blend (2026-11-17): { x0, z0, x1, z1 }, +Z = the front
TrpStand.BODY = { -0.500, -0.275, 0.500, 0.250 }
TrpStand.HEIGHT = 1.03             -- bottom to top of the stand
TrpStand.polys = {}                -- [placeable] = { poly, x, y, z }, worked out once when first needed

local TOUCH_TOLERANCE = 0.001      -- must cut in by more than this to count as overlapping
local NEAR = 6                     -- only stands within this distance are compared

local function worldPoly(node)
    local r = TrpStand.BODY
    local poly = {}
    for i, c in ipairs({ { r[1], r[2] }, { r[3], r[2] }, { r[3], r[4] }, { r[1], r[4] } }) do
        local x, _, z = localToWorld(node, c[1], 0, c[2])
        poly[i] = { x, z }
    end
    local x, y, z = getWorldTranslation(node)
    return { poly = poly, x = x, y = y, z = z }
end

local function project(poly, nx, nz)
    local min, max = math.huge, -math.huge
    for _, p in ipairs(poly) do
        local d = p[1] * nx + p[2] * nz
        if d < min then min = d end
        if d > max then max = d end
    end
    return min, max
end

-- separating axis test for two rectangles; touching = no overlap
local function polysOverlap(a, b)
    for pass = 1, 2 do
        local p = pass == 1 and a or b
        local n = #p
        for i = 1, n do
            local j = i % n + 1
            local ex, ez = p[j][1] - p[i][1], p[j][2] - p[i][2]
            local len = math.sqrt(ex * ex + ez * ez)
            if len > 0.000001 then
                local nx, nz = -ez / len, ex / len
                local aMin, aMax = project(a, nx, nz)
                local bMin, bMax = project(b, nx, nz)
                if math.min(aMax, bMax) - math.max(aMin, bMin) <= TOUCH_TOLERANCE then return false end
            end
        end
    end
    return true
end

--- May a stand go at this pose? @return true, or false when it cuts into a placed stand
function TrpStand.checkPose(x, y, z, rotY)
    if TrpStand.probe == nil or not entityExists(TrpStand.probe) then
        TrpStand.probe = createTransformGroup("trpStandProbe")
        link(getRootNode(), TrpStand.probe)
    end
    setTranslation(TrpStand.probe, x, y, z)
    setRotation(TrpStand.probe, 0, rotY or 0, 0)
    local mine = worldPoly(TrpStand.probe)
    for stand in pairs(TrpStand.stands) do
        local other = TrpStand.polys[stand]
        if other == nil and stand.rootNode ~= nil and entityExists(stand.rootNode) then
            other = worldPoly(stand.rootNode)
            TrpStand.polys[stand] = other
        end
        if other ~= nil and math.abs(other.y - y) < TrpStand.HEIGHT - TOUCH_TOLERANCE
            and MathUtil.vector2Length(other.x - x, other.z - z) < NEAR
            and polysOverlap(mine.poly, other.poly) then
            return false
        end
    end
    return true
end

local function normName(filename)
    return filename ~= nil and string.lower(filename):gsub("\\", "/") or ""
end

-- server side: the game's own purchase event gets the same check before it buys
BuyPlaceableEvent.run = Utils.overwrittenFunction(BuyPlaceableEvent.run, function(self, superFunc, connection)
    if not connection:getIsServer() then
        local data = self.placeableBuyData
        if data ~= nil and data.storeItem ~= nil and data.position ~= nil and data.rotation ~= nil
            and normName(data.storeItem.xmlFilename) == normName(STAND_XML)
            and not TrpStand.checkPose(data.position[1], data.position[2], data.position[3], data.rotation[2]) then
            connection:sendEvent(BuyPlaceableEvent.newServerToClient(BuyPlaceableEvent.STATE_NO_SPACE, data))
            return
        end
    end
    return superFunc(self, connection)
end)

-- runs just before the game registers a holder's activatable: for our stand it can never activate, so the game's own
-- prompts stay off and our key is the only way in (the holders still hold, save and sync the plates)
HandToolSystem.addHandToolHolder = Utils.appendedFunction(HandToolSystem.addHandToolHolder, function(_, holder)
    if holder ~= nil and isStand(holder.parent) and holder.activatable ~= nil then
        holder.activatable.getIsActivatable = function() return false end
    end
end)

-- the stand's holders in a fixed order (rectanglePlate01.. squarePlate01..)
local function getHolders(stand)
    local list = {}
    local spec = stand.spec_handToolHolders
    if spec ~= nil and spec.handToolHolders ~= nil then
        for _, holder in ipairs(spec.handToolHolders) do
            list[#list + 1] = holder
        end
        table.sort(list, function(a, b)
            return (a.holderNode ~= nil and getName(a.holderNode) or "") < (b.holderNode ~= nil and getName(b.holderNode) or "")
        end)
    end
    return list
end

-- first free holder of the right size that the game says can take this tool, or nil
function TrpStand.findFreeHolder(stand, tool)
    local data = tool:getTrpPlateData()
    local wanted = data ~= nil and HOLDER_TYPE[data.plateType] or nil
    if wanted == nil then return nil end
    for _, holder in ipairs(getHolders(stand)) do
        if holder.holderType == wanted and holder:getHandTool() == nil and holder:getCanPickupHandTool(tool) then
            return holder
        end
    end
    return nil
end

-- every plate on the stand: { holder = , tool = , data = }
function TrpStand.getStored(stand)
    local list = {}
    for _, holder in ipairs(getHolders(stand)) do
        local tool = holder:getHandTool()
        if tool ~= nil and tool.getTrpPlateData ~= nil and tool:getTrpPlateData() ~= nil then
            list[#list + 1] = { holder = holder, tool = tool, data = tool:getTrpPlateData() }
        end
    end
    return list
end

-- same calls the game's own holder prompt makes (HandToolHolderActivatable:run); the game syncs them
function TrpStand.put(tool, holder)
    if tool ~= nil and holder ~= nil and holder:getHandTool() == nil then
        tool:setHolder(holder)
    end
end

function TrpStand.take(item)
    local player = g_localPlayer
    if player == nil or player:getHeldHandTool() ~= nil then return end
    if item.holder:getHandTool() ~= item.tool then return end   -- someone else took it meanwhile
    item.tool:setHolder(player)
    player:setCurrentHandTool(item.tool)
end
