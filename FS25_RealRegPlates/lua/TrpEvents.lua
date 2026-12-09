-- TRP network events.
--  TrpActionEvent       client -> server : fit / remove / take / store request
--  TrpVehiclePlateEvent server -> clients: the whole TRP state of one vehicle (fitted plate, own-plate flag, stored plates)

---------------------------------------------------------------------------------------------------
-- DEBUG SWITCH for the whole mod (this file loads first). true = write the mod's working lines to log.txt:
--   [RRP] KEY ...    the plate key: registered, prompt on / off and why, every press
--   [RRP] PLACE ...  the stand placer: what is aimed at, the wall lined up with, the spot confirmed, the game's answer
--   [RRP] STAND ...  where a stand really ended up in the world
--   [TRP] ...        fit / remove / take / store, vehicle loads, plate hand tool load / hold / stream
-- false = silent (real warnings are always written). Leave on false for a release.
TrpDebug = { ON = false }

TrpActionEvent = {}
local TrpActionEvent_mt = Class(TrpActionEvent, Event)
InitEventClass(TrpActionEvent, "TrpActionEvent")

function TrpActionEvent.emptyNew()
    return Event.new(TrpActionEvent_mt)
end

function TrpActionEvent.new(action, vehicle, tool, index, expect)
    local self = TrpActionEvent.emptyNew()
    self.action, self.vehicle, self.tool, self.index, self.expect = action, vehicle, tool, index or 1, expect or ""
    return self
end

function TrpActionEvent:writeStream(streamId, connection)
    streamWriteUIntN(streamId, self.action, 3)
    streamWriteUIntN(streamId, self.index, 5)
    streamWriteString(streamId, self.expect)
    NetworkUtil.writeNodeObject(streamId, self.vehicle)
    if streamWriteBool(streamId, self.tool ~= nil) then
        NetworkUtil.writeNodeObject(streamId, self.tool)
    end
end

function TrpActionEvent:readStream(streamId, connection)
    self.action = streamReadUIntN(streamId, 3)
    self.index = streamReadUIntN(streamId, 5)
    self.expect = streamReadString(streamId)
    self.vehicle = NetworkUtil.readNodeObject(streamId)
    if streamReadBool(streamId) then
        self.tool = NetworkUtil.readNodeObject(streamId)
    end
    self:run(connection)
end

function TrpActionEvent:run(connection)
    if connection:getIsServer() then return end   -- only the server acts on requests
    local player = g_currentMission.playerSystem:getPlayerByConnection(connection)
    TrpPlates.serverExecute(player, self.action, self.vehicle, self.tool, self.index, self.expect)
end

-- ---------------------------------------------------------------------------

TrpVehiclePlateEvent = {}
local TrpVehiclePlateEvent_mt = Class(TrpVehiclePlateEvent, Event)
InitEventClass(TrpVehiclePlateEvent, "TrpVehiclePlateEvent")

function TrpVehiclePlateEvent.emptyNew()
    return Event.new(TrpVehiclePlateEvent_mt)
end

function TrpVehiclePlateEvent.new(vehicle, state)
    local self = TrpVehiclePlateEvent.emptyNew()
    self.vehicle, self.state = vehicle, state
    return self
end

function TrpVehiclePlateEvent:writeStream(streamId, connection)
    NetworkUtil.writeNodeObject(streamId, self.vehicle)
    TrpPlates.writeState(streamId, connection, self.state)
end

function TrpVehiclePlateEvent:readStream(streamId, connection)
    self.vehicle = NetworkUtil.readNodeObject(streamId)
    self.state = TrpPlates.readState(streamId, connection)
    self:run(connection)
end

function TrpVehiclePlateEvent:run(connection)
    -- clients must never be able to push vehicle plate state at the server: only accept it FROM the server
    if not connection:getIsServer() then return end
    local v = self.vehicle
    if v == nil or v.spec_licensePlates == nil then return end
    v.spec_licensePlates.trp = self.state
    TrpPlates.refresh(v)
end
