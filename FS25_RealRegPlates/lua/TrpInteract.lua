-- TRP on-foot interaction (local player only).
-- No per-frame work: the vehicle scan runs at most 4 times a second and bails out early when the
-- player is in a vehicle / not in the on-foot input context. One input action (RRP_INTERACT).
TrpInteract = {}

local MOD_NAME = g_currentModName
local LONG   = LicensePlateManager.PLATE_TYPE.ELONGATED
local SQUARE = LicensePlateManager.PLATE_TYPE.SQUARISH
local POLL_MS = 250
local DIST_TRAILER = 1.5   -- standing at the trailer's plate node
local DIST_SPARE   = 2.0   -- standing at a drivable's exit point
local DIST_STAND   = 1.6   -- standing at the workshop plate stand (its root is the middle of the stand)

TrpInteract.eventId = nil
TrpInteract.timer = 0
TrpInteract.cand = nil          -- { action, vehicle, text }
TrpInteract.lastText = nil
TrpInteract.lastActive = false

local function txt(key)
    return g_i18n:getText(key, MOD_NAME)
end

---------------------------------------------------------------------------------------------------
-- lines "[RRP] KEY ..." in log.txt when the mod's debug switch is on (TrpDebug.ON, top of lua/TrpEvents.lua),
-- written only when something changes.
local lastLog = {}
local function dbg(key, fmt, ...)
    if not (TrpDebug ~= nil and TrpDebug.ON) then return end
    local msg = string.format(fmt, ...)
    if key ~= nil then
        if lastLog[key] == msg then return end
        lastLog[key] = msg
    end
    Logging.info("%s", "[RRP] KEY " .. msg)
end

-- "1 of 1 key(s) live": the game switches a key OFF without a word when another live on-foot action uses the same key
local function keyState()
    local action = g_inputBinding.nameActions[InputAction.RRP_INTERACT]
    if action == nil then return 0, 0 end
    return action:getNumActiveBindings(true), #action:getBindings()
end

-- names of the live actions that share our key (same test the game does in InputBinding:checkEventCollision)
local function keyColliders()
    local names = {}
    pcall(function()
        local ib = g_inputBinding
        local me = ib.nameActions[InputAction.RRP_INTERACT]
        for other, events in pairs(ib.actionEvents) do
            if other ~= me and table.hasSetIntersection(me.categories, other.categories) then
                local live = false
                for _, e in pairs(events) do if e.isActive then live = true break end end
                if live then
                    for _, a in pairs(me:getBindings()) do
                        for _, b in pairs(other:getActiveBindings()) do
                            if a:hasEventCollision(b) then names[#names + 1] = tostring(other.name) end
                        end
                    end
                end
            end
        end
    end)
    return #names > 0 and table.concat(names, ", ") or "none found"
end

-- no prompt: what the key sees at the nearest vehicle that has plate positions (within 8 m)
local function describeNearest()
    local player = g_localPlayer
    if player == nil or TrpPlates == nil then return "no player" end
    local px, _, pz = getWorldTranslation(player.rootNode)
    local best, bestDist = nil, 8
    for vehicle in pairs(TrpPlates.vehicles) do
        local node = (not TrpPlates.isTrailer(vehicle) and TrpPlates.getSpareNode(vehicle)) or vehicle.rootNode
        if node ~= nil and entityExists(node) then
            local nx, _, nz = getWorldTranslation(node)
            local d = MathUtil.vector2Length(px - nx, pz - nz)
            if d < bestDist then best, bestDist = vehicle, d end
        end
    end
    if best == nil then return "no vehicle with plate positions within 8 m", nil end
    local spec = best.spec_licensePlates
    local t = spec.trp
    local name = tostring(best.configFileName and Utils.getFilenameInfo(best.configFileName, true))
    local access = g_currentMission.accessHandler:canFarmAccess(player.farmId, best)
    local held = g_localPlayer.currentHandTool
    local facts
    if TrpPlates.isTrailer(best) then
        facts = string.format("%s = TRAILER (no drivable part), fitted '%s', long node %s, square node %s",
            name, t ~= nil and TrpPlates.regText(t.data) or "?",
            tostring(TrpPlates.getPlateNode(best, LONG) ~= nil), tostring(TrpPlates.getPlateNode(best, SQUARE) ~= nil))
    else
        local e = best.spec_enterable
        local own = TrpPlates.getOwnPlate(best)
        facts = string.format("%s = VEHICLE, exit point %s, modder place node %s, own plate '%s', own plate already taken %s, stored %d",
            name, tostring(e ~= nil and e.exitPoint ~= nil), tostring(spec.trpPlaceNode ~= nil),
            own ~= nil and TrpPlates.regText(own) or "NONE", tostring(t ~= nil and t.spareTaken),
            t ~= nil and #t.stored or -1)
    end
    facts = facts .. string.format(", plate data %s, farm access %s (player farm %s, owner %s), in hand %s",
        tostring(t ~= nil), tostring(access), tostring(player.farmId), tostring(best.ownerFarmId),
        held ~= nil and (held.getTrpPlateData ~= nil and "a plate" or "another tool") or "nothing")
    local limit = TrpPlates.isTrailer(best) and DIST_TRAILER or DIST_SPARE
    return facts .. (bestDist <= limit and ", IN reach" or ", OUT of reach"), bestDist
end

local function heldPlateTool()
    local t = g_localPlayer ~= nil and g_localPlayer.currentHandTool or nil
    if t ~= nil and t.getTrpPlateData ~= nil and t:getTrpPlateData() ~= nil then
        return t
    end
    return nil
end

-- best thing the local player can do right now, or nil
function TrpInteract.findCandidate()
    local player = g_localPlayer
    if player == nil or player:getCurrentVehicle() ~= nil then return nil end
    local px, _, pz = getWorldTranslation(player.rootNode)
    local access = g_currentMission.accessHandler
    local held = heldPlateTool()
    local best, bestDist = nil, math.huge

    for vehicle in pairs(TrpPlates.vehicles) do
        local t = vehicle.spec_licensePlates ~= nil and vehicle.spec_licensePlates.trp or nil
        if t ~= nil and access:canFarmAccess(player.farmId, vehicle) then
            if TrpPlates.isTrailer(vehicle) then
                -- the plate node used depends on the SIZE of the plate in hand, or of the plate fitted (to remove)
                local ptype = nil
                if held ~= nil then ptype = held:getTrpPlateData().plateType
                elseif t.data ~= nil then ptype = t.data.plateType end
                local node = ptype ~= nil and TrpPlates.getPlateNode(vehicle, ptype) or nil
                if node ~= nil then
                    local nx, _, nz = getWorldTranslation(node)
                    local d = MathUtil.vector2Length(px - nx, pz - nz)
                    if d <= DIST_TRAILER and d < bestDist then
                        if held ~= nil then
                            local new = TrpPlates.regText(held:getTrpPlateData())
                            local text
                            if t.data ~= nil then
                                text = string.format(txt("trp_replace"), TrpPlates.regText(t.data), new)
                            else
                                text = string.format(txt("trp_fit"), new)
                            end
                            best, bestDist = { action = TrpPlates.ACTION_FIT, vehicle = vehicle, tool = held, text = text }, d
                        elseif t.data ~= nil then
                            best, bestDist = { action = TrpPlates.ACTION_REMOVE, vehicle = vehicle,
                                               text = string.format(txt("trp_remove"), TrpPlates.regText(t.data)) }, d
                        end
                    end
                elseif held ~= nil then
                    -- no node of the plate's size: if the OTHER size fits here, tell the player which one is needed
                    local other = held:getTrpPlateData().plateType == LONG and SQUARE or LONG
                    local node2 = TrpPlates.getPlateNode(vehicle, other)
                    if node2 ~= nil then
                        local nx, _, nz = getWorldTranslation(node2)
                        local d = MathUtil.vector2Length(px - nx, pz - nz)
                        if d <= DIST_TRAILER and d < bestDist then
                            local msg = txt(other == SQUARE and "trp_needSquare" or "trp_needLong")
                            best, bestDist = { warn = msg, text = msg }, d
                        end
                    end
                end
            else
                -- drivable, at the exit point: plate in hand = store it; hands empty = take one out
                local node = TrpPlates.getSpareNode(vehicle)
                if node ~= nil then
                    local nx, _, nz = getWorldTranslation(node)
                    local d = MathUtil.vector2Length(px - nx, pz - nz)
                    if d <= DIST_SPARE and d < bestDist then
                        if held ~= nil then
                            if #t.stored < TrpPlates.MAX_STORED then
                                best, bestDist = { action = TrpPlates.ACTION_STORE, vehicle = vehicle, tool = held,
                                    text = string.format(txt("trp_store"), TrpPlates.regText(held:getTrpPlateData())) }, d
                            end
                        else
                            local list = TrpPlates.getTakeList(vehicle)
                            if #list == 1 then
                                best, bestDist = { action = TrpPlates.ACTION_TAKE, vehicle = vehicle, index = 1, expect = TrpPlates.plateKey(list[1].data),
                                    text = string.format(txt("trp_take"), TrpPlates.regText(list[1].data)) }, d
                            elseif #list > 1 then
                                best, bestDist = { action = TrpPlates.ACTION_TAKE, vehicle = vehicle, list = list,
                                    text = string.format(txt("trp_takeMany"), #list) }, d
                            end
                        end
                    end
                end
            end
        end
    end
    -- the workshop plate stand: one stop for the whole stand, not one per slot
    if TrpStand ~= nil then
        for stand in pairs(TrpStand.stands) do
            if access:canFarmAccess(player.farmId, stand) and stand.rootNode ~= nil then
                local sx, _, sz = getWorldTranslation(stand.rootNode)
                local d = MathUtil.vector2Length(px - sx, pz - sz)
                if d <= DIST_STAND and d < bestDist then
                    if held ~= nil then
                        local holder = TrpStand.findFreeHolder(stand, held)
                        if holder ~= nil then
                            best, bestDist = { stand = stand, put = held, holder = holder,
                                text = string.format(txt("trp_standPut"), TrpPlates.regText(held:getTrpPlateData())) }, d
                        else
                            local msg = txt("trp_standFull")
                            best, bestDist = { warn = msg, text = msg }, d
                        end
                    elseif g_localPlayer:getHeldHandTool() == nil then
                        local stored = TrpStand.getStored(stand)
                        if #stored > 0 then
                            best, bestDist = { stand = stand, list = stored,
                                text = string.format(txt("trp_standTake"), #stored) }, d
                        end
                    end
                end
            end
        end
    end
    return best
end

function TrpInteract.onInteract()
    local c = TrpInteract.findCandidate()   -- re-check at the moment of the press
    dbg(nil, "PRESSED: %s", c ~= nil and ("'" .. tostring(c.text) .. "'" .. (c.action ~= nil and (" action " .. tostring(c.action)) or "")) or "nothing to do here")
    if c == nil then return end
    if c.warn ~= nil then
        -- wrong plate size for this vehicle: on-screen popup, nothing is sent to the server
        g_currentMission:showBlinkingWarning(c.warn, 3000)
        return
    end
    if c.stand ~= nil then
        -- workshop plate stand: put the plate in hand into the first free slot, or pick one out of the list
        if c.put ~= nil then
            TrpStand.put(c.put, c.holder)
        elseif #c.list == 1 or OptionDialog.INSTANCE == nil then
            TrpStand.take(c.list[1])
        else
            local options = {}
            for i, item in ipairs(c.list) do
                options[i] = TrpPlates.regText(item.data) .. (item.data.plateType == LicensePlateManager.PLATE_TYPE.SQUARISH and "  [" .. txt("trp_sizeSquare") .. "]" or "")
            end
            local list = c.list
            OptionDialog.show(function(index)
                if index ~= nil and index >= 1 and list[index] ~= nil then
                    TrpStand.take(list[index])
                end
            end, txt("trp_standPickText"), txt("trp_standPickTitle"), options, 1)
        end
    elseif c.list ~= nil and OptionDialog.INSTANCE ~= nil then
        -- several plates in the cab: let the player pick which one
        local options = {}
        for i, item in ipairs(c.list) do
            options[i] = TrpPlates.regText(item.data) .. (item.data.plateType == LicensePlateManager.PLATE_TYPE.SQUARISH and "  [" .. txt("trp_sizeSquare") .. "]" or "")
        end
        local vehicle = c.vehicle
        OptionDialog.show(function(index)
            if index ~= nil and index >= 1 then
                TrpPlates.requestAction(TrpPlates.ACTION_TAKE, vehicle, nil, index, TrpPlates.plateKey(c.list[index].data))
            end
        end, txt("trp_pickText"), txt("trp_pickTitle"), options, 1)
    else
        TrpPlates.requestAction(c.action, c.vehicle, c.tool, c.index, c.expect)
    end
    TrpInteract.cand = nil
    TrpInteract.timer = POLL_MS   -- refresh the prompt next tick
end

PlayerInputComponent.registerActionEvents = Utils.prependedFunction(PlayerInputComponent.registerActionEvents, function(self)
    if not self.player.isOwner then return end
    g_inputBinding:beginActionEventsModification(PlayerInputComponent.INPUT_CONTEXT_NAME)
    local ok, eventId = g_inputBinding:registerActionEvent(InputAction.RRP_INTERACT, TrpInteract,
        TrpInteract.onInteract, false, true, false, false, nil, false)
    local live, total = keyState()
    dbg(nil, "register RRP_INTERACT -> ok %s, id '%s', %d key(s) bound", tostring(ok), tostring(eventId), total)
    if eventId == nil or eventId == "" then
        -- refused by the game (an event of this action is already there): keep the one we have, never store ""
        g_inputBinding:endActionEventsModification()
        return
    end
    g_inputBinding:setActionEventTextVisibility(eventId, true)
    -- an event starts on GS_PRIO_VERY_LOW and the F1 box only has room for the top few, so the prompt was cut off the
    -- list. It is only live when there is something to do with a plate right here: top of the list.
    g_inputBinding:setActionEventTextPriority(eventId, GS_PRIO_VERY_HIGH)
    g_inputBinding:setActionEventActive(eventId, false)
    TrpInteract.eventId = eventId
    TrpInteract.cand, TrpInteract.lastText, TrpInteract.lastActive = nil, nil, false
    g_inputBinding:endActionEventsModification()
end)

PlayerInputComponent.unregisterActionEvents = Utils.appendedFunction(PlayerInputComponent.unregisterActionEvents, function(self)
    if not self.player.isOwner then return end
    g_inputBinding:beginActionEventsModification(PlayerInputComponent.INPUT_CONTEXT_NAME)
    g_inputBinding:removeActionEventsByTarget(TrpInteract)
    g_inputBinding:endActionEventsModification()
    TrpInteract.eventId = nil
    TrpInteract.cand, TrpInteract.lastText, TrpInteract.lastActive = nil, nil, false
end)

PlayerInputComponent.update = Utils.appendedFunction(PlayerInputComponent.update, function(self, dt)
    if not self.player.isOwner or TrpInteract.eventId == nil then return end
    TrpInteract.timer = TrpInteract.timer + dt
    if TrpInteract.timer < POLL_MS then return end
    TrpInteract.timer = 0
    if g_inputBinding:getContextName() ~= PlayerInputComponent.INPUT_CONTEXT_NAME then return end

    local c = TrpInteract.findCandidate()
    TrpInteract.cand = c
    if c ~= nil then
        if c.text ~= TrpInteract.lastText then
            g_inputBinding:setActionEventText(TrpInteract.eventId, c.text)
            TrpInteract.lastText = c.text
        end
        if not TrpInteract.lastActive then
            g_inputBinding:setActionEventActive(TrpInteract.eventId, true)
            TrpInteract.lastActive = true
        end
        -- The game switches our key off, silently, when another live on-foot action uses the same key
        -- (InputBinding:setEventActive -> checkEventCollision). The prompt is only up when there is something to do
        -- with a plate, so the key is put back; the log names the other action.
        local live, total = keyState()
        if total > 0 and live == 0 then
            dbg("collide", "prompt '%s': key was switched OFF by the game, same key as: %s - switched back on", tostring(c.text), keyColliders())
            g_inputBinding.nameActions[InputAction.RRP_INTERACT]:resetActiveBindings()
            g_inputBinding:refreshEventCollections()
            live = keyState()
        end
        dbg("state", "prompt ON: '%s' (%d of %d key(s) live)", tostring(c.text), live, total)
    else
        if TrpInteract.lastActive then
            g_inputBinding:setActionEventActive(TrpInteract.eventId, false)
            TrpInteract.lastActive, TrpInteract.lastText = false, nil
        end
        if TrpDebug ~= nil and TrpDebug.ON then
            local facts, dist = describeNearest()
            if lastLog.state ~= "off: " .. facts then
                lastLog.state = "off: " .. facts
                Logging.info("%s", string.format("[RRP] KEY prompt off: %s%s", facts, dist ~= nil and string.format(" (%.1f m)", dist) or ""))
            end
        end
    end
end)
