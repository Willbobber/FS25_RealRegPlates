-- TRP vehicle side.
--  * Vehicles with plate nodes but no Drivable specialisation (trailers / implements) start CLEAN:
--    base-game plate data is ignored and the plate nodes stay hidden.
--  * Such a vehicle shows a plate only if the player fitted one (saved + streamed). A fitted plate has a
--    SIZE (long / square) and only shows on plate nodes of that size, and can only be fitted where one exists.
--  * A drivable keeps its own plate in the cab (taken once = spareTaken) plus any number of plates the player
--    stores in it (trp.stored, max MAX_STORED). All of it saves and syncs.
TrpPlates = {}

local MOD_NAME = g_currentModName
local LOG = "[TRP]"
-- logs when the mod's debug switch is on (TrpDebug.ON, top of lua/TrpEvents.lua)
local function dbg(...) if TrpDebug ~= nil and TrpDebug.ON then Logging.info(...) end end

TrpPlates.ACTION_FIT    = 1   -- fit the plate in hand on a trailer
TrpPlates.ACTION_REMOVE = 2   -- take the fitted plate off a trailer
TrpPlates.ACTION_TAKE   = 3   -- take a plate out of a drivable (own plate or a stored one), index in the event
TrpPlates.ACTION_STORE  = 4   -- put the plate in hand into a drivable

TrpPlates.MAX_STORED = 20
TrpPlates.vehicles = {}   -- [vehicle] = true, vehicles that have plate nodes

local LONG   = LicensePlateManager.PLATE_TYPE.ELONGATED
local SQUARE = LicensePlateManager.PLATE_TYPE.SQUARISH

function TrpPlates.isTrailer(vehicle)
    return vehicle.spec_drivable == nil
end

function TrpPlates.copyData(d)
    if d == nil then return nil end
    local c = { variation = d.variation, colorIndex = d.colorIndex, placementIndex = d.placementIndex,
                plateType = d.plateType or LONG, characters = {} }
    for i, ch in ipairs(d.characters) do c.characters[i] = ch end
    return c
end

function TrpPlates.regText(d)
    if d == nil or d.characters == nil then return "" end
    return (table.concat(d.characters, ""):gsub("_", ""))
end

-- identity of a plate for stale-pick checks: reg characters + size
function TrpPlates.plateKey(d)
    if d == nil or d.characters == nil then return "" end
    return table.concat(d.characters, "") .. ":" .. tostring(d.plateType or LONG)
end

local function sameReg(a, b)
    return a ~= nil and b ~= nil and a.characters ~= nil and b.characters ~= nil
       and (a.plateType or LONG) == (b.plateType or LONG)
       and table.concat(a.characters, "") == table.concat(b.characters, "")
end

-- plate node of the wanted size: explicit BACK first, then ANY. Returns node, nil if none.
function TrpPlates.getPlateNode(vehicle, plateType)
    local spec = vehicle.spec_licensePlates
    for _, wanted in ipairs({ LicensePlateManager.PLATE_POSITION.BACK, LicensePlateManager.PLATE_POSITION.ANY }) do
        for i = 1, #spec.licensePlates do
            local lp = spec.licensePlates[i]
            if lp.position == wanted and lp.preferedType == plateType then
                return lp.node
            end
        end
    end
    return nil
end

-- size of the vehicle's own rear plate
function TrpPlates.getPrimaryType(vehicle)
    local spec = vehicle.spec_licensePlates
    for _, wanted in ipairs({ LicensePlateManager.PLATE_POSITION.BACK, LicensePlateManager.PLATE_POSITION.ANY }) do
        for i = 1, #spec.licensePlates do
            if spec.licensePlates[i].position == wanted then
                return spec.licensePlates[i].preferedType
            end
        end
    end
    return LONG
end

-- node a drivable's plates are stored / taken at: the modder's trpPlaceNode, else the exit point
function TrpPlates.getSpareNode(vehicle)
    local spec = vehicle.spec_licensePlates
    if spec ~= nil and spec.trpPlaceNode ~= nil then return spec.trpPlaceNode end
    local e = vehicle.spec_enterable
    return e ~= nil and e.exitPoint or nil
end

-- ---------------------------------------------------------------------------
-- optional modder nodes in the vehicle XML (inside <licensePlates>):
--   <trpPlaceNode  node="mappingId"  />                      where the player stands to store / take plates
--   <trpDisplay    node="mappingId"  size="LONG|SQUARE"/>    a spot that shows a plate (e.g. behind the windscreen)
-- either "node" (an existing i3d mapping) or a new node made from  linkNode + translation + rotation (degrees)
-- ---------------------------------------------------------------------------
local function readVec(xmlFile, key)
    local a, b, c = xmlFile:getValue(key)
    if type(a) == "table" then a, b, c = a[1], a[2], a[3] end
    return a or 0, b or 0, c or 0
end

local function loadNode(vehicle, xmlFile, key, name)
    local node = xmlFile:getValue(key .. "#node", nil, vehicle.components, vehicle.i3dMappings)
    if node ~= nil then return node end
    local parent = xmlFile:getValue(key .. "#linkNode", nil, vehicle.components, vehicle.i3dMappings)
    if parent == nil then return nil end
    node = createTransformGroup(name)
    link(parent, node)
    setTranslation(node, readVec(xmlFile, key .. "#translation"))
    setRotation(node, readVec(xmlFile, key .. "#rotation"))
    return node
end

-- a display spot shows the FIRST plate (in take order) of its size that the vehicle holds
function TrpPlates.refreshDisplays(vehicle)
    local spec = vehicle.spec_licensePlates
    if not vehicle.isClient then return end   -- nothing to render on a dedicated server
    if spec == nil or spec.trpDisplays == nil or #spec.trpDisplays == 0 or spec.trp == nil then return end
    local list = TrpPlates.getTakeList(vehicle)
    for _, disp in ipairs(spec.trpDisplays) do
        local d = nil
        for _, item in ipairs(list) do
            if (item.data.plateType or LONG) == disp.plateType then d = item.data break end
        end
        if d ~= nil then
            if disp.plate == nil then
                disp.plate = g_licensePlateManager:getLicensePlate(disp.plateType, true)
                if disp.plate ~= nil then
                    link(disp.node, disp.plate.node)
                    setTranslation(disp.plate.node, 0, 0, 0)
                    setRotation(disp.plate.node, 0, 0, 0)
                end
            end
            if disp.plate ~= nil then
                disp.plate:updateData(d.variation, LicensePlateManager.PLATE_POSITION.BACK, table.concat(d.characters, ""), true)
                disp.plate:setColorIndex(d.colorIndex)
                setVisibility(disp.plate.node, true)
            end
        elseif disp.plate ~= nil then
            setVisibility(disp.plate.node, false)
        end
    end
end

-- the vehicle's own plate as plate data (with size), or nil
function TrpPlates.getOwnPlate(vehicle)
    local d = vehicle:getLicensePlatesData()
    if d == nil or d.characters == nil then return nil end
    local c = TrpPlates.copyData(d)
    c.plateType = TrpPlates.getPrimaryType(vehicle)
    return c
end

-- every plate that can be taken out of a drivable, in order: own plate first (if still in the cab), then stored
function TrpPlates.getTakeList(vehicle)
    local t = vehicle.spec_licensePlates.trp
    local list = {}
    if not t.spareTaken then
        local own = TrpPlates.getOwnPlate(vehicle)
        if own ~= nil then list[#list + 1] = { data = own, own = true } end
    end
    for i, d in ipairs(t.stored) do
        list[#list + 1] = { data = d, storedIndex = i }
    end
    return list
end

-- Our own backing (i3d/backingPlates.i3d) replaces the map's frame on the base-game plate sets AS / PL / US and the
-- Kinlaig (UK) set. A map from the mods folder (Witcombe also calls its file licensePlatesUK.xml) keeps its own plates.
local BACKING_FILE = Utils.getFilename("i3d/backingPlates.i3d", g_currentModDirectory)
local BACKING_FORWARD = 0.005   -- metres the backing is moved out along the plate's depth axis (+z of the plate node)
local backingSet = nil   -- false = this map uses its own frame, otherwise "AS" / "PL" / "US" / "UK"

local function getBackingSet()
    if backingSet == nil then
        backingSet = false
        local file = g_licensePlateManager ~= nil and g_licensePlateManager.xmlFilename or nil
        if file ~= nil and file ~= "" and not string.startsWith(file, g_modsDirectory) then
            local set = string.match(file, "licensePlates(%u%u)%.xml$")
            if set == "AS" or set == "PL" or set == "US" or set == "UK" then
                backingSet = set
            end
        end
    end
    return backingSet
end

-- link our backing shape under the plate node (once per slot) and return it, or nil if this map keeps its frame
local function getBacking(vehicle, lp)
    if lp.trpBacking ~= nil then return lp.trpBacking or nil end
    lp.trpBacking = false
    local set = getBackingSet()
    if not set or not vehicle.isClient then return nil end
    -- i3d layout: <SET>_Plates / rectangle | square / rectangleFrame | squareFrame (same order as the map's own plate)
    local kind = lp.preferedType == LONG and "rectangle" or "square"
    local root = g_i3DManager:loadSharedI3DFile(BACKING_FILE, false, false)
    if root == nil or root == 0 then return nil end
    local shape = nil
    for g = 0, getNumOfChildren(root) - 1 do
        local setGroup = getChildAt(root, g)
        if getName(setGroup) == set .. "_Plates" then
            for k = 0, getNumOfChildren(setGroup) - 1 do
                local child = getChildAt(setGroup, k)
                if getName(child) == kind .. "Frame" then
                    shape = child   -- slim layout: <SET>_Plates / rectangleFrame | squareFrame
                elseif getName(child) == kind then
                    for c = 0, getNumOfChildren(child) - 1 do   -- full layout: <SET>_Plates / rectangle | square / ...Frame
                        if getName(getChildAt(child, c)) == kind .. "Frame" then shape = getChildAt(child, c) end
                    end
                end
            end
        end
    end
    if shape ~= nil then
        link(lp.data.node, shape)   -- keeps the translation / rotation set in the i3d
        -- some vehicle i3ds sit the plate node too far back into the body: bring our backing forward a little
        local tx, ty, tz = getTranslation(shape)
        setTranslation(shape, tx, ty, tz + BACKING_FORWARD)
        lp.trpBacking = shape
    end
    delete(root)
    return lp.trpBacking or nil
end

-- show / hide the parts of a plate (letters, decals, plate face + badge). The frame child is never touched,
-- so a trailer with no plate fitted keeps its frame (whether the frame shows at all is the game's own #frame setting).
-- With a backing, the game's frame is hidden and our backing stays visible instead.
local function setPlateParts(plate, visible, backing)
    local node = plate.node
    local frameNode = nil
    if plate.frame ~= nil and plate.frame.node ~= nil then
        frameNode = I3DUtil.indexToObject(node, plate.frame.node)
    end
    if backing ~= nil then
        -- our slab is solid and would cover the plate face, so it only shows on an EMPTY holder;
        -- with a plate fitted the map's own frame and face show as normal
        if frameNode ~= nil then setVisibility(frameNode, visible) end
        setVisibility(backing, not visible)
    end
    if frameNode == nil then
        setVisibility(node, visible or backing ~= nil)   -- plate without a frame: hide / show the whole thing
        if backing ~= nil then
            for i = 0, getNumOfChildren(node) - 1 do
                local child = getChildAt(node, i)
                if child ~= backing then setVisibility(child, visible) end
            end
        end
        return
    end
    setVisibility(node, true)
    for i = 0, getNumOfChildren(node) - 1 do
        local child = getChildAt(node, i)
        if child ~= frameNode and child ~= backing then
            if visible then
                setVisibility(child, true)   -- updateData has already set the plate faces for this plate
            elseif getName(child) == "plateTypes" then
                -- empty holder: keep the dark base panel (rectanglePlateBlack / squarePlateBlack) beside the frame,
                -- hide the yellow / white faces and the badge
                setVisibility(child, true)
                for j = 0, getNumOfChildren(child) - 1 do
                    local face = getChildAt(child, j)
                    setVisibility(face, string.find(getName(face), "PlateBlack", 1, true) ~= nil)
                end
            else
                setVisibility(child, false)
            end
        end
    end
end

-- visual only, never touches spec.licensePlateData
function TrpPlates.refresh(vehicle)
    local spec = vehicle.spec_licensePlates
    if spec == nil or spec.licensePlates == nil then return end
    if not TrpPlates.isTrailer(vehicle) then
        TrpPlates.refreshDisplays(vehicle)   -- drivables only show plates on the modder's display spots
        return
    end
    local data = spec.trp ~= nil and spec.trp.data or nil
    local str = (data ~= nil and data.characters ~= nil) and table.concat(data.characters, "") or nil
    for i = 1, #spec.licensePlates do
        local lp = spec.licensePlates[i]
        local backing = getBacking(vehicle, lp)
        local allow = str ~= nil and lp.preferedType == data.plateType
        if allow then
            if data.placementIndex == LicensePlateManager.PLACEMENT_OPTION.NONE then
                allow = false
            elseif data.placementIndex == LicensePlateManager.PLACEMENT_OPTION.BACK_ONLY
               and lp.position == LicensePlateManager.PLATE_POSITION.FRONT then
                allow = false
            end
        end
        if allow then
            lp.data:updateData(data.variation, lp.position, str, true)
            lp.data:setColorIndex(data.colorIndex)
            setPlateParts(lp.data, true, backing)
        else
            setPlateParts(lp.data, false, backing)   -- plate parts hidden, the frame (or our backing) stays
        end
        -- the slot's objectChanges (holder, mount screws, plate light ...) stay ON whether or not a plate is fitted:
        -- the holder belongs to the vehicle. (Some, like the Bunning trailers, point the change at the plate node
        -- itself, so switching it off hid the holder and everything under that node.)
        ObjectChangeUtil.setObjectChanges(lp.changeObjects, true, vehicle, vehicle.setMovingToolDirty)
    end
end

-- plate data + size on a stream (the game's own writer has no size)
function TrpPlates.writeData(streamId, connection, data)
    LicensePlateManager.writeLicensePlateData(streamId, connection, data)
    streamWriteUIntN(streamId, (data ~= nil and data.plateType) or LONG, 1)
end

function TrpPlates.readData(streamId, connection)
    local d = LicensePlateManager.readLicensePlateData(streamId, connection)
    local t = streamReadUIntN(streamId, 1)
    if d.characters == nil then return nil end
    d.plateType = t
    return d
end

-- the whole TRP state of one vehicle (fitted plate, own-plate flag, stored plates)
function TrpPlates.writeState(streamId, connection, t)
    streamWriteBool(streamId, t ~= nil and t.spareTaken or false)
    TrpPlates.writeData(streamId, connection, t ~= nil and t.data or nil)
    local n = t ~= nil and #t.stored or 0
    streamWriteUIntN(streamId, n, 5)
    for i = 1, n do TrpPlates.writeData(streamId, connection, t.stored[i]) end
end

function TrpPlates.readState(streamId, connection)
    local t = { spareTaken = streamReadBool(streamId), data = TrpPlates.readData(streamId, connection), stored = {} }
    local n = streamReadUIntN(streamId, 5)
    for _ = 1, n do
        local d = TrpPlates.readData(streamId, connection)
        if d ~= nil then t.stored[#t.stored + 1] = d end
    end
    return t
end

-- ---------------------------------------------------------------------------
-- hooks into the base LicensePlates specialisation
-- ---------------------------------------------------------------------------
LicensePlates.initSpecialization = Utils.appendedFunction(LicensePlates.initSpecialization, function()
    local vs = Vehicle.xmlSchema
    vs:setXMLSpecializationType("LicensePlates")
    for _, base in ipairs({ "vehicle.licensePlates.trpPlaceNode", "vehicle.licensePlates.trpDisplay(?)" }) do
        vs:register(XMLValueType.NODE_INDEX,  base .. "#node",        "TRP: existing node")
        vs:register(XMLValueType.NODE_INDEX,  base .. "#linkNode",    "TRP: parent for a new node")
        vs:register(XMLValueType.VECTOR_TRANS, base .. "#translation", "TRP: translation of the new node", "0 0 0")
        vs:register(XMLValueType.VECTOR_ROT,   base .. "#rotation",    "TRP: rotation of the new node (degrees)", "0 0 0")
    end
    vs:register(XMLValueType.STRING, "vehicle.licensePlates.trpDisplay(?)#size", "TRP: LONG or SQUARE plate shown here", "LONG")
    vs:setXMLSpecializationType()
    local s = Vehicle.xmlSchemaSavegame
    local function reg(base)
        s:register(XMLValueType.INT,    base .. "#variation",      "TRP plate variation")
        s:register(XMLValueType.INT,    base .. "#colorIndex",     "TRP plate colour")
        s:register(XMLValueType.INT,    base .. "#placementIndex", "TRP plate placement")
        s:register(XMLValueType.INT,    base .. "#plateType",      "TRP plate size (0 square, 1 long)", 1)
        s:register(XMLValueType.STRING, base .. "#characters",     "TRP plate characters")
    end
    -- saves written by the first TRP test (before 2026-11-12 12:30) kept the fitted plate in flat attributes
    s:register(XMLValueType.INT,    "vehicles.vehicle(?).licensePlates#trpVariation",      "legacy TRP fitted plate variation")
    s:register(XMLValueType.INT,    "vehicles.vehicle(?).licensePlates#trpColorIndex",     "legacy TRP fitted plate colour")
    s:register(XMLValueType.INT,    "vehicles.vehicle(?).licensePlates#trpPlacementIndex", "legacy TRP fitted plate placement")
    s:register(XMLValueType.STRING, "vehicles.vehicle(?).licensePlates#trpCharacters",     "legacy TRP fitted plate characters")
    reg("vehicles.vehicle(?).licensePlates.trpFitted")
    reg("vehicles.vehicle(?).licensePlates.trpStored(?)")
    s:register(XMLValueType.BOOL, "vehicles.vehicle(?).licensePlates#trpSpareTaken", "TRP own plate already taken out of the vehicle", false)
end)

local function loadPlate(xmlFile, key)
    local chars = xmlFile:getValue(key .. "#characters")
    if chars == nil then return nil end
    local tbl = {}
    for i = 1, #chars do tbl[i] = chars:sub(i, i) end
    return {
        variation      = xmlFile:getValue(key .. "#variation", 1),
        colorIndex     = xmlFile:getValue(key .. "#colorIndex", g_licensePlateManager.defaultColorIndex),
        placementIndex = xmlFile:getValue(key .. "#placementIndex", g_licensePlateManager:getDefaultPlacementIndex()),
        plateType      = xmlFile:getValue(key .. "#plateType", LONG),
        characters     = tbl }
end

local function savePlate(xmlFile, key, d)
    xmlFile:setValue(key .. "#variation", d.variation)
    xmlFile:setValue(key .. "#colorIndex", d.colorIndex)
    xmlFile:setValue(key .. "#placementIndex", d.placementIndex)
    xmlFile:setValue(key .. "#plateType", d.plateType or LONG)
    xmlFile:setValue(key .. "#characters", table.concat(d.characters, ""))
end

-- modder nodes (the xml is only reliably open during onLoad)
LicensePlates.onLoad = Utils.appendedFunction(LicensePlates.onLoad, function(self, savegame)
    local spec = self.spec_licensePlates
    if spec == nil or self.xmlFile == nil then return end
    spec.trpPlaceNode = nil
    spec.trpDisplays = {}
    if not g_licensePlateManager:getAreLicensePlatesAvailable() then return end
    spec.trpPlaceNode = loadNode(self, self.xmlFile, "vehicle.licensePlates.trpPlaceNode", "trpPlaceNode")
    for _, key in self.xmlFile:iterator("vehicle.licensePlates.trpDisplay") do
        local node = loadNode(self, self.xmlFile, key, "trpDisplay")
        if node ~= nil then
            local size = string.upper(self.xmlFile:getValue(key .. "#size", "LONG"))
            spec.trpDisplays[#spec.trpDisplays + 1] = { node = node, plateType = size == "SQUARE" and SQUARE or LONG }
        end
    end
    if spec.trpPlaceNode ~= nil or #spec.trpDisplays > 0 then
        dbg("%s %s: place node=%s, %d display spot(s)", LOG,
            tostring(self.configFileName and Utils.getFilenameInfo(self.configFileName, true)),
            tostring(spec.trpPlaceNode ~= nil), #spec.trpDisplays)
    end
end)

LicensePlates.onPostLoad = Utils.appendedFunction(LicensePlates.onPostLoad, function(self, savegame)
    local spec = self.spec_licensePlates
    if spec == nil or not self:getHasLicensePlates() then return end
    spec.trp = { data = nil, spareTaken = false, stored = {} }
    if savegame ~= nil then
        local k = savegame.key .. ".licensePlates"
        spec.trp.data = loadPlate(savegame.xmlFile, k .. ".trpFitted")
        if spec.trp.data == nil then
            -- legacy flat attributes (fitted plate from the first test build), always a long plate
            local chars = savegame.xmlFile:getValue(k .. "#trpCharacters")
            if chars ~= nil then
                local tbl = {}
                for i = 1, #chars do tbl[i] = chars:sub(i, i) end
                spec.trp.data = {
                    variation      = savegame.xmlFile:getValue(k .. "#trpVariation", 1),
                    colorIndex     = savegame.xmlFile:getValue(k .. "#trpColorIndex", g_licensePlateManager.defaultColorIndex),
                    placementIndex = savegame.xmlFile:getValue(k .. "#trpPlacementIndex", g_licensePlateManager:getDefaultPlacementIndex()),
                    plateType      = LONG,
                    characters     = tbl }
                dbg("%s loaded legacy fitted plate '%s'", LOG, chars)
            end
        end
        spec.trp.spareTaken = savegame.xmlFile:getValue(k .. "#trpSpareTaken", false)
        for _, sk in savegame.xmlFile:iterator(k .. ".trpStored") do
            local d = loadPlate(savegame.xmlFile, sk)
            if d ~= nil and #spec.trp.stored < TrpPlates.MAX_STORED then
                spec.trp.stored[#spec.trp.stored + 1] = d
            end
        end
    end
    TrpPlates.vehicles[self] = true
    dbg("%s vehicle %s | trailer=%s drivable=%s exitPoint=%s fitted='%s' ownTaken=%s stored=%d", LOG,
        tostring(self.configFileName and Utils.getFilenameInfo(self.configFileName, true)),
        tostring(TrpPlates.isTrailer(self)), tostring(self.spec_drivable ~= nil),
        tostring(self.spec_enterable ~= nil and self.spec_enterable.exitPoint ~= nil),
        TrpPlates.regText(spec.trp.data), tostring(spec.trp.spareTaken), #spec.trp.stored)
    TrpPlates.refresh(self)
end)

LicensePlates.onDelete = Utils.appendedFunction(LicensePlates.onDelete, function(self)
    TrpPlates.vehicles[self] = nil
end)

-- base code (shop, config change, stream) calls setLicensePlatesData on trailers: put our state back after it
LicensePlates.setLicensePlatesData = Utils.appendedFunction(LicensePlates.setLicensePlatesData, function(self, d)
    TrpPlates.refresh(self)
end)

LicensePlates.saveToXMLFile = Utils.appendedFunction(LicensePlates.saveToXMLFile, function(self, xmlFile, key, usedModNames)
    local spec = self.spec_licensePlates
    if spec == nil or spec.trp == nil then return end
    if spec.trp.data ~= nil then savePlate(xmlFile, key .. ".trpFitted", spec.trp.data) end
    if spec.trp.spareTaken then xmlFile:setValue(key .. "#trpSpareTaken", true) end
    for i, d in ipairs(spec.trp.stored) do
        savePlate(xmlFile, string.format("%s.trpStored(%d)", key, i - 1), d)
    end
end)

-- late joiners
LicensePlates.onWriteStream = Utils.appendedFunction(LicensePlates.onWriteStream, function(self, streamId, connection)
    TrpPlates.writeState(streamId, connection, self.spec_licensePlates.trp)
end)

LicensePlates.onReadStream = Utils.appendedFunction(LicensePlates.onReadStream, function(self, streamId, connection)
    self.spec_licensePlates.trp = TrpPlates.readState(streamId, connection)
    if self:getHasLicensePlates() then
        TrpPlates.vehicles[self] = true
    end
    TrpPlates.refresh(self)
end)

-- ---------------------------------------------------------------------------
-- server side actions
-- ---------------------------------------------------------------------------
local PLATE_XML = {
    [LONG]   = string.lower(Utils.getFilename("xml/trpPlate.xml", g_currentModDirectory)),
    [SQUARE] = string.lower(Utils.getFilename("xml/trpPlateSquare.xml", g_currentModDirectory)),
}
TrpPlates.PLATE_XML = PLATE_XML

function TrpPlates.spawnPlateTool(player, data)
    local xml = PLATE_XML[data.plateType or LONG]
    local storeItem = g_storeManager:getItemByXMLFilename(xml)
    if storeItem == nil then
        Logging.warning("%s plate store item not found (%s)", LOG, tostring(xml))
        return
    end
    local ld = HandToolLoadingData.new()
    ld:setStoreItem(storeItem)
    ld:setOwnerFarmId(player.farmId)
    ld:setHolder(player)
    ld.trpPlateData = TrpPlates.copyData(data)   -- read by the hand tool in onPostLoad, before it is streamed
    ld:load(nil, nil, nil)
end

-- push the vehicle's whole TRP state to every client (server only)
function TrpPlates.sync(vehicle)
    TrpPlates.refresh(vehicle)
    if g_server ~= nil then
        g_server:broadcastEvent(TrpVehiclePlateEvent.new(vehicle, vehicle.spec_licensePlates.trp), false)
    end
end

local function dist2D(player, node)
    local px, _, pz = getWorldTranslation(player.rootNode)
    local nx, _, nz = getWorldTranslation(node)
    return MathUtil.vector2Length(px - nx, pz - nz)
end

local function heldTool(player, tool)
    if tool == nil or tool.getTrpPlateData == nil or tool:getCarryingPlayer() ~= player then return nil end
    return tool:getTrpPlateData()
end

function TrpPlates.serverExecute(player, action, vehicle, tool, index, expect)
    if player == nil or vehicle == nil or vehicle.spec_licensePlates == nil then return end
    local spec = vehicle.spec_licensePlates
    local t = spec.trp
    if t == nil or not vehicle:getHasLicensePlates() then return end
    if not g_currentMission.accessHandler:canFarmAccess(player.farmId, vehicle) then return end

    if action == TrpPlates.ACTION_FIT then
        if not TrpPlates.isTrailer(vehicle) then return end
        local d = heldTool(player, tool)
        if d == nil then return end
        local node = TrpPlates.getPlateNode(vehicle, d.plateType)
        if node == nil or dist2D(player, node) > 5 then return end   -- no node of that size here
        local old = t.data
        t.data = TrpPlates.copyData(d)
        TrpPlates.sync(vehicle)
        tool:delete()
        if old ~= nil then TrpPlates.spawnPlateTool(player, old) end   -- swap: old plate comes back to the player
        dbg("%s FIT '%s' (replaced '%s')", LOG, TrpPlates.regText(d), TrpPlates.regText(old))

    elseif action == TrpPlates.ACTION_REMOVE then
        if not TrpPlates.isTrailer(vehicle) or t.data == nil then return end
        local node = TrpPlates.getPlateNode(vehicle, t.data.plateType)
        if node == nil or dist2D(player, node) > 5 then return end
        local old = t.data
        t.data = nil
        TrpPlates.sync(vehicle)
        TrpPlates.spawnPlateTool(player, old)
        dbg("%s REMOVE '%s'", LOG, TrpPlates.regText(old))

    elseif action == TrpPlates.ACTION_TAKE then
        if TrpPlates.isTrailer(vehicle) then return end
        local node = TrpPlates.getSpareNode(vehicle)
        if node == nil or dist2D(player, node) > 5 then return end
        local item = TrpPlates.getTakeList(vehicle)[index or 1]
        if item == nil then return end
        -- the list may have changed since this player picked (another player took / stored a plate): reject a stale pick
        if expect ~= nil and expect ~= "" and expect ~= TrpPlates.plateKey(item.data) then return end
        if item.own then
            t.spareTaken = true
        else
            table.remove(t.stored, item.storedIndex)
        end
        TrpPlates.sync(vehicle)
        TrpPlates.spawnPlateTool(player, item.data)
        dbg("%s TAKE '%s' (%s)", LOG, TrpPlates.regText(item.data), item.own and "own" or "stored")

    elseif action == TrpPlates.ACTION_STORE then
        if TrpPlates.isTrailer(vehicle) then return end
        local node = TrpPlates.getSpareNode(vehicle)
        if node == nil or dist2D(player, node) > 5 then return end
        local d = heldTool(player, tool)
        if d == nil then return end
        if t.spareTaken and sameReg(d, TrpPlates.getOwnPlate(vehicle)) then
            t.spareTaken = false                    -- the vehicle's own plate goes back to its own slot
        elseif #t.stored < TrpPlates.MAX_STORED then
            t.stored[#t.stored + 1] = TrpPlates.copyData(d)
        else
            return
        end
        TrpPlates.sync(vehicle)
        tool:delete()
        dbg("%s STORE '%s' (now %d stored)", LOG, TrpPlates.regText(d), #t.stored)
    end
end

-- client entry point (single player / host runs it directly, clients ask the server)
function TrpPlates.requestAction(action, vehicle, tool, index, expect)
    if g_server ~= nil then
        TrpPlates.serverExecute(g_localPlayer, action, vehicle, tool, index, expect)
    else
        g_client:getServerConnection():sendEvent(TrpActionEvent.new(action, vehicle, tool, index, expect))
    end
end
