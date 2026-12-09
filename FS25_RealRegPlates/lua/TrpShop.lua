-- TRP shop: buying a plate opens the game's own licence plate dialog (variation / text / colour / placement)
-- for the chosen size, and the design travels in the buy request so the server creates exactly that plate.
-- Two shop items = the two sizes (long / square), one price.
TrpShop = {}

local LONG   = LicensePlateManager.PLATE_TYPE.ELONGATED
local SQUARE = LicensePlateManager.PLATE_TYPE.SQUARISH
local LOG = "[TRP]"

function TrpShop.getPlateType(storeItem)
    if storeItem == nil or storeItem.xmlFilename == nil then return nil end
    local f = string.lower(storeItem.xmlFilename)
    for plateType, xml in pairs(TrpPlates.PLATE_XML) do
        if xml == f then return plateType end
    end
    return nil
end

local function startData(plateType)
    local d = g_licensePlateManager:getRandomLicensePlateData()
    for _, p in ipairs(g_licensePlateManager.licensePlates) do
        if p.type == plateType then
            d.characters = p:getRandomCharacters(1)
            break
        end
    end
    d.hasFrontPlate = true
    return d
end

-- ---------------------------------------------------------------------------
-- the base dialog always previews the ELONGATED plate. Same code, but the size comes from trpPlateType.
-- (only differs from the original when the dialog was opened by TrpShop)
-- ---------------------------------------------------------------------------
LicensePlateDialog.updateLicensePlate = Utils.overwrittenFunction(LicensePlateDialog.updateLicensePlate, function(self, superFunc)
    if self.trpPlateType == nil then
        return superFunc(self)
    end
    if self.licensePlaceLinkNode ~= nil then
        local licensePlate = g_licensePlateManager:getLicensePlate(self.trpPlateType)
        if licensePlate ~= nil then
            link(self.licensePlaceLinkNode, licensePlate.node)
            setTranslation(licensePlate.node, 0, 0, 0)
            setRotation(licensePlate.node, 0, 0, 0)
            self.licensePlate = licensePlate
            if self.currentCharacters == nil then
                self.currentCharacters = self.licensePlate:getRandomCharacters(self.currentVariation)
            end
            local cameraNode = I3DUtil.indexToObject(self.sceneRender.scene, self.sceneRender.cameraPath)
            if cameraNode ~= nil then
                local fovY = getFovY(cameraNode)
                local distanceWidth = (self.licensePlate.width / 2 + 0.005) / math.tan(fovY / 2) / (self.sceneRender.size[1] / self.sceneRender.size[2] * g_screenAspectRatio)
                local distanceHeight = (self.licensePlate.height / 2 + 0.005) / math.tan(fovY / 2)
                setTranslation(cameraNode, 0, 0, math.max(distanceWidth, distanceHeight))
            end
            self:updateLicensePlateGraphics()
            self:updateVariations()
        end
    end
end)

-- buying a plate: the long / square choice was already made, so the "placement" row (none / both / back only)
-- has no meaning and is hidden. A vehicle's own dialog (trpPlateType == nil) is left alone.
LicensePlateDialog.onOpen = Utils.appendedFunction(LicensePlateDialog.onOpen, function(self)
    if self.placementOption ~= nil and self.placementOption.parent ~= nil then
        self.placementOption.parent:setVisible(self.trpPlateType == nil)
    end
end)

-- ---------------------------------------------------------------------------
-- shop: intercept buying a plate
-- ---------------------------------------------------------------------------
-- ONE shop page for both sizes. Buy -> choose size -> plate designer -> confirm. Each dialog's callback only
-- records the answer; the next dialog is opened on the next shop update (never from inside a dialog's own callback).
TrpShop.pending = nil   -- { step = "design"|"buy", controller, superFunc, price, isFree, plateType, data }

ShopController.buyHandTool = Utils.overwrittenFunction(ShopController.buyHandTool, function(self, superFunc, storeItem, price, isFree)
    if TrpShop.getPlateType(storeItem) == nil or LicensePlateDialog.INSTANCE == nil
       or OptionDialog.INSTANCE == nil or not g_licensePlateManager:getAreLicensePlatesAvailable() then
        return superFunc(self, storeItem, price, isFree)
    end
    OptionDialog.show(function(index)
        if index == 1 or index == 2 then
            TrpShop.pending = { step = "design", controller = self, superFunc = superFunc, price = price, isFree = isFree,
                                plateType = index == 1 and LONG or SQUARE }
        end
    end, g_i18n:getText("trp_chooseSizeText", g_currentModName), g_i18n:getText("trp_chooseSizeTitle", g_currentModName),
       { g_i18n:getText("trp_sizeLong", g_currentModName), g_i18n:getText("trp_sizeSquare", g_currentModName) }, 1)
end)

ShopController.update = Utils.appendedFunction(ShopController.update, function(self, dt)
    local p = TrpShop.pending
    if p == nil or p.controller ~= self then return end
    TrpShop.pending = nil
    if p.step == "design" then
        LicensePlateDialog.INSTANCE.trpPlateType = p.plateType
        LicensePlateDialog.show(startData(p.plateType), function(target, data)
            LicensePlateDialog.INSTANCE.trpPlateType = nil
            if data ~= nil then
                data.plateType = p.plateType
                data.placementIndex = LicensePlateManager.PLACEMENT_OPTION.BOTH   -- shows on every plate node of that size
                p.data, p.step = data, "buy"
                TrpShop.pending = p
            end
        end, self)
    elseif p.step == "buy" then
        -- the tool is created from the store item of the chosen size (the square one is hidden from the shop list)
        local item = g_storeManager:getItemByXMLFilename(TrpPlates.PLATE_XML[p.plateType])
        if item ~= nil then
            p.superFunc(self, item, p.price, p.isFree)       -- original: builds the buy data + yes/no confirm
            if self.handToolBuyData ~= nil then
                self.handToolBuyData.trpPlateData = p.data
            end
        end
    end
end)

-- ---------------------------------------------------------------------------
-- the design travels with the buy request (client -> server)
-- ---------------------------------------------------------------------------
BuyHandToolData.writeStream = Utils.appendedFunction(BuyHandToolData.writeStream, function(self, streamId, connection)
    local d = self.trpPlateData
    if streamWriteBool(streamId, d ~= nil) then
        LicensePlateManager.writeLicensePlateData(streamId, connection, d)
        streamWriteUIntN(streamId, d.plateType or LONG, 1)
    end
end)

BuyHandToolData.readStream = Utils.appendedFunction(BuyHandToolData.readStream, function(self, streamId, connection)
    self.trpPlateData = nil
    if streamReadBool(streamId) then
        local d = LicensePlateManager.readLicensePlateData(streamId, connection)
        d.plateType = streamReadUIntN(streamId, 1)
        if d.characters ~= nil then self.trpPlateData = d end
    end
end)

-- same as the original buy(), plus the plate design handed to the new hand tool
function BuyHandToolData:buy(callback, callbackTarget, callbackArguments)
    local data = HandToolLoadingData.new()
    data:setStoreItem(self.storeItem)
    data:setOwnerFarmId(self.ownerFarmId)
    data:setHolder(self.holder)
    data.trpPlateData = self.trpPlateData      -- nil for every non-plate hand tool
    data:load(self.onBought, self, { callback = callback, callbackTarget = callbackTarget, callbackArguments = callbackArguments })
end
