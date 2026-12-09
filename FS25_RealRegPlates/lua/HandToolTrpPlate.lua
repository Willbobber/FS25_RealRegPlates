-- Real Reg Plates - registration plate hand tool specialisation.
-- Plate data is the game's own licence plate data (variation / characters / colorIndex / placementIndex)
-- so any map's plates (base game or Witcombe UK) just work. The visible plate is cloned from
-- g_licensePlateManager at load and linked to the hand tool's graphics node.
HandToolTrpPlate = {}

local MOD_NAME = g_currentModName
local SPEC_KEY = "spec_" .. MOD_NAME .. ".trpPlateTool"
local XML_KEY  = MOD_NAME .. ".trpPlateTool"
local LOG      = "[TRP]"
-- logs every load / hold / stream event when the mod's debug switch is on (TrpDebug.ON, top of lua/TrpEvents.lua)
local function dbg(...) if TrpDebug ~= nil and TrpDebug.ON then Logging.info(...) end end

function HandToolTrpPlate.registerXMLPaths(xmlSchema)
    xmlSchema:setXMLSpecializationType("TrpPlateTool")
    xmlSchema:register(XMLValueType.STRING, "handTool.trpPlate#size", "Plate size: LONG or SQUARE", "LONG")
    xmlSchema:setXMLSpecializationType()
end

function HandToolTrpPlate.registerSavegameXMLPaths(schema, baseKey)
    local p = baseKey .. "." .. XML_KEY
    schema:register(XMLValueType.INT,    p .. "#variation",      "Plate variation")
    schema:register(XMLValueType.INT,    p .. "#colorIndex",     "Plate colour index")
    schema:register(XMLValueType.INT,    p .. "#placementIndex", "Plate placement index")
    schema:register(XMLValueType.STRING, p .. "#characters",     "Plate characters")
end

function HandToolTrpPlate.prerequisitesPresent(specializations) return true end

function HandToolTrpPlate.registerFunctions(handToolType)
    SpecializationUtil.registerFunction(handToolType, "getTrpPlateData", HandToolTrpPlate.getTrpPlateData)
    SpecializationUtil.registerFunction(handToolType, "getTrpRegString", HandToolTrpPlate.getTrpRegString)
    SpecializationUtil.registerFunction(handToolType, "buildTrpPlateVisual", HandToolTrpPlate.buildTrpPlateVisual)
end

function HandToolTrpPlate.registerOverwrittenFunctions(handToolType)
    SpecializationUtil.registerOverwrittenFunction(handToolType, "getName", HandToolTrpPlate.getName)
end

function HandToolTrpPlate.registerEventListeners(handToolType)
    for _, e in ipairs({ "onLoad", "onPostLoad", "onDelete", "onWriteStream", "onReadStream",
                         "onHandToolHolderChanged", "onHeldStart", "onHeldEnd" }) do
        SpecializationUtil.registerEventListener(handToolType, e, HandToolTrpPlate)
    end
end

function HandToolTrpPlate:onLoad(xmlFile)
    local spec = self[SPEC_KEY]
    spec.plateData = nil
    spec.plateVisual = nil
    -- the size is fixed by which shop item / xml this tool was made from (so it never needs streaming)
    local size = string.upper(xmlFile:getValue("handTool.trpPlate#size", "LONG"))
    spec.plateType = size == "SQUARE" and LicensePlateManager.PLATE_TYPE.SQUARISH or LicensePlateManager.PLATE_TYPE.ELONGATED
end

-- make sure indices from a save/stream are valid on the CURRENT map
local function sanitise(data, plateType)
    local m = g_licensePlateManager
    if data == nil or data.characters == nil then return nil end
    if #data.characters > 12 then return nil end   -- never trust a client-sent design
    local numVariations = 1
    for _, p in ipairs(m.licensePlates) do
        if p.type == plateType then numVariations = #p.variations break end
    end
    if data.variation ~= nil and data.variation > numVariations then data.variation = numVariations end
    if data.placementIndex ~= nil and LicensePlateManager.PLACEMENT_OPTION_TEXT[data.placementIndex] == nil then data.placementIndex = nil end
    local colors = m:getAvailableColors()
    if data.colorIndex == nil or colors == nil or colors[data.colorIndex] == nil then
        data.colorIndex = m.defaultColorIndex
    end
    if data.variation == nil or data.variation < 1 then data.variation = 1 end
    data.placementIndex = data.placementIndex or m:getDefaultPlacementIndex()
    return data
end

function HandToolTrpPlate:onPostLoad(savegame)
    local spec = self[SPEC_KEY]
    if not g_licensePlateManager:getAreLicensePlatesAvailable() then
        Logging.warning("%s this map has no licence plates - plate tool stays blank", LOG)
        return
    end
    if savegame ~= nil then
        local k = savegame.key .. "." .. XML_KEY
        local chars = savegame.xmlFile:getValue(k .. "#characters")
        if chars ~= nil then
            local tbl = {}
            for i = 1, #chars do tbl[i] = chars:sub(i, i) end
            spec.plateData = sanitise({
                variation      = savegame.xmlFile:getValue(k .. "#variation", 1),
                colorIndex     = savegame.xmlFile:getValue(k .. "#colorIndex"),
                placementIndex = savegame.xmlFile:getValue(k .. "#placementIndex"),
                characters     = tbl }, spec.plateType)
        end
    end
    -- plate handed over by the mod (taken from a vehicle / removed from a trailer): server only, before the first stream
    local ld = self.handToolLoadingData
    if spec.plateData == nil and ld ~= nil and ld.trpPlateData ~= nil then
        spec.plateData = sanitise(ld.trpPlateData, spec.plateType)
    end
    if spec.plateData == nil and self.isServer then
        -- random plate of THIS tool's size
        local base = g_licensePlateManager:getRandomLicensePlateData()
        for _, p in ipairs(g_licensePlateManager.licensePlates) do
            if p.type == spec.plateType then
                base.characters = p:getRandomCharacters(1)
                break
            end
        end
        spec.plateData = sanitise(base, spec.plateType)
    end
    if spec.plateData ~= nil then spec.plateData.plateType = spec.plateType end
    dbg("%s onPostLoad server=%s reg='%s' variation=%s colour=%s fromSave=%s", LOG,
        tostring(self.isServer), self:getTrpRegString(),
        tostring(spec.plateData and spec.plateData.variation), tostring(spec.plateData and spec.plateData.colorIndex),
        tostring(savegame ~= nil))
    self:buildTrpPlateVisual()
end

function HandToolTrpPlate:buildTrpPlateVisual()
    local spec = self[SPEC_KEY]
    local data = spec.plateData
    if spec.plateVisual ~= nil or data == nil or not self.isClient or self.graphicalNode == nil then return end
    local plate = g_licensePlateManager:getLicensePlate(spec.plateType, true)
    if plate == nil then return end
    -- UK plates colour by position (rear = yellow, front = white); ANY gave a blank/white background on Witcombe
    plate:updateData(data.variation, LicensePlateManager.PLATE_POSITION.BACK, table.concat(data.characters, ""), true)
    plate:setColorIndex(data.colorIndex)
    link(self.graphicalNode, plate.node)
    setTranslation(plate.node, 0, 0, 0)
    setRotation(plate.node, 0, math.pi, 0)   -- v1 showed black = back face towards the camera
    setVisibility(plate.node, true)
    spec.plateVisual = plate
    dbg("%s visual built for '%s'", LOG, self:getTrpRegString())
end

function HandToolTrpPlate:onDelete()
    local spec = self[SPEC_KEY]
    if spec.plateVisual ~= nil then
        spec.plateVisual:delete()
        spec.plateVisual = nil
    end
end

function HandToolTrpPlate:saveToXMLFile(xmlFile, key, usedModNames)
    local d = self[SPEC_KEY].plateData
    if d ~= nil then
        xmlFile:setValue(key .. "#variation", d.variation)
        xmlFile:setValue(key .. "#colorIndex", d.colorIndex)
        xmlFile:setValue(key .. "#placementIndex", d.placementIndex)
        xmlFile:setValue(key .. "#characters", table.concat(d.characters, ""))
        dbg("%s save reg='%s'", LOG, self:getTrpRegString())
    end
end

function HandToolTrpPlate:onWriteStream(streamId, connection)
    if not connection:getIsServer() then
        LicensePlateManager.writeLicensePlateData(streamId, connection, self[SPEC_KEY].plateData)
    end
end

function HandToolTrpPlate:onReadStream(streamId, connection)
    if connection:getIsServer() then
        local spec = self[SPEC_KEY]
        spec.plateData = sanitise(LicensePlateManager.readLicensePlateData(streamId, connection), spec.plateType)
        if spec.plateData ~= nil then spec.plateData.plateType = spec.plateType end
        dbg("%s onReadStream (client) reg='%s'", LOG, self:getTrpRegString())
        self:buildTrpPlateVisual()
    end
end

function HandToolTrpPlate:onHandToolHolderChanged(holder, lastHolder)
    dbg("%s holder changed reg='%s' holder=%s", LOG, self:getTrpRegString(), tostring(holder))
end
function HandToolTrpPlate:onHeldStart() dbg("%s HELD START reg='%s'", LOG, self:getTrpRegString()) end
function HandToolTrpPlate:onHeldEnd()   dbg("%s HELD END reg='%s'", LOG, self:getTrpRegString()) end

function HandToolTrpPlate:getTrpPlateData() return self[SPEC_KEY].plateData end

function HandToolTrpPlate:getTrpRegString()
    local d = self[SPEC_KEY].plateData
    return (d ~= nil and d.characters ~= nil) and (table.concat(d.characters, ""):gsub("_", "")) or ""
end

function HandToolTrpPlate:getName(superFunc)
    local reg = self:getTrpRegString()
    local base = superFunc(self)
    if reg ~= "" and base ~= nil then
        return string.format("%s [%s]", base, reg)
    end
    return base
end
