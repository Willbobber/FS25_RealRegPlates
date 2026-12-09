-- Real Reg Plates - put the plate stand down from the PLAYER's view (indoors, against a wall).
-- The construction screen cannot go inside a roofed building (its camera is above the roof), so the ray starts at the
-- player's own camera. The purchase itself is the game's own BuyPlaceableEvent: the SERVER charges and validates and
-- it syncs in multiplayer. Only the cursor is replaced.
-- Placement structure: the same as the racks of Object Storage Extra (OSE_Placer.lua), without snapping (2026-11-17).
--
-- ON FOOT there is ONE key:   LShift+U   start placing
-- WHILE PLACING only these keys work (plus walking and looking around):
--   Enter / left mouse button   place here (one stand, then placing closes)
--   LAlt (tap)                  placing MODE:  WALL  ->  FREE  ->  WALL + FLOOR  (starts on WALL)
--   Q / E                       wall modes: quarter turns;  free mode: turn (hold)
--   LShift+R                    remove the nearest stand (must be empty of plates; the game's own sell)
--   LShift+C, Esc or LShift+U   stop placing
--
-- MODES:
--   1 WALL + FLOOR  lines up with the wall AND always stands on the floor (looking at a wall = the floor below it)
--   2 WALL          lines up with the wall, at the height you look at  (the default)
--   3 FREE          goes exactly where you look, free turning, walls ignored
-- In the wall modes the stand lines up with the wall you look at (else the nearest one) and, when close enough, sits
-- against it. No part of the stand goes through a wall, and it cannot be put into a stand that is already there.
--
-- KEYS: placing has its OWN input context. Every other key of the game and of other mods lives in the on-foot
-- context, which is switched off while placing, so nothing else can fire. Walking and looking are registered again in
-- the placing context, pointing at the player's own handlers. Leaving placing switches the on-foot context back on.
-- Per-frame work only while placing; nothing otherwise.
TrpStandPlacer = {}

local STAND_XML = Utils.getFilename("placeables/workshopPlateStand/workshopPlateStand.xml", g_currentModDirectory)
local STAND_I3D = Utils.getFilename("placeables/workshopPlateStand/workshopPlateStand.i3d", g_currentModDirectory)
local MOD_NAME = g_currentModName   -- only set while the mod's files load, so keep it

local CONTEXT = "RRP_PLACING"
local PLAYER_CONTEXT = PlayerInputComponent.INPUT_CONTEXT_NAME

local REACH = 6                -- metres in front of the camera
local WALL_NORMAL_MAX_Y = 0.5  -- |normal.y| below this = a wall; normal.y above this = a floor
local WALL_GAP = 0.005         -- the stand stays this far off the wall
local WALL_PULL = 1.0          -- a stand this close to "against the wall" is pulled against it
local WALL_RANGE = 3.0         -- how far around the stand a wall is looked for
local WALL_KEEP = 0.3          -- the wall lined up with is kept until another wall is this much closer
local WALL_SIDE_MARGIN = 0.25  -- a wall's hit point may be this far past the stand's end and still stop it
local WALL_RAYS = 16           -- horizontal rays for that search
local WALL_RAY_HEIGHT = 0.4    -- above the stand's bottom
local FLOOR_DROP_OFFSET = 0.45 -- looking at a wall: the floor is searched this far in front of it
local FLOOR_DROP_RANGE = 6
local TURN_RAD_PER_SEC = math.rad(90)
local HELD_MS = 100            -- a turn key counts as held for this long after its last callback
local DIST_REMOVE = 2.5

TrpStandPlacer.active = nil       -- nil, or the placing state (see start)
TrpStandPlacer.startEventId = nil -- the one on-foot key
TrpStandPlacer.pendingBuy = false -- true between our confirm and the server's answer
TrpStandPlacer.mode = 2           -- remembered between placings; 2 = WALL

local function txt(key) return g_i18n:getText(key, MOD_NAME) end

-- lines "[RRP] PLACE ..." in log.txt when the mod's debug switch is on (TrpDebug.ON, top of lua/TrpEvents.lua).
-- With a key, a line is only written when it changes.
local lastLog = {}
local function plog(key, fmt, ...)
    if not (TrpDebug ~= nil and TrpDebug.ON) then return end
    local msg = string.format(fmt, ...)
    if key ~= nil then
        if lastLog[key] == msg then return end
        lastLog[key] = msg
    end
    Logging.info("%s", "[RRP] PLACE " .. msg)
end
local MODE_NAME = { "WALL + FLOOR", "WALL", "FREE" }
local function nodeName(id)
    if id == nil or id == 0 or not entityExists(id) then return "?" end
    local name = getName(id)
    local parent = getParent(id)
    if parent ~= nil and parent ~= 0 and parent ~= getRootNode() then name = getName(parent) .. "/" .. name end
    return name
end

local function findStoreItem()
    if g_storeManager == nil then return nil end
    local item = g_storeManager:getItemByXMLFilename(STAND_XML)
    if item ~= nil then return item end
    for _, it in pairs(g_storeManager:getItems() or {}) do
        local name = it.xmlFilename
        if name ~= nil and name:lower():sub(-#"workshopplatestand.xml") == "workshopplatestand.xml" then return it end
    end
    return nil
end

local function makeNonPhysical(node)
    pcall(setRigidBodyType, node, RigidBodyType.NONE)
    for i = 0, getNumOfChildren(node) - 1 do
        makeNonPhysical(getChildAt(node, i))
    end
end

local function loadGhost()
    local root = g_i3DManager:loadSharedI3DFile(STAND_I3D, false, false)
    if root == nil or root == 0 then return nil end
    -- the i3d root holds the stand's top node; take it out so it can be moved on its own
    local node = getChildAt(root, 0)
    unlink(node)
    delete(root)
    makeNonPhysical(node)   -- a ghost must never be hit by the rays that position it
    link(getRootNode(), node)
    setVisibility(node, false)
    return node
end

---------------------------------------------------------------------------------------------------
-- rays (the game's own RaycastUtil gives no surface normal, so the engine call is used directly)
local hit = {}
function TrpStandPlacer.rayCallback(_, hitId, x, y, z, distance, nx, ny, nz)
    hit.id, hit.x, hit.y, hit.z, hit.nx, hit.ny, hit.nz = hitId, x, y, z, nx, ny, nz
end

local function cast(x, y, z, dx, dy, dz, range, mask)
    hit.id = nil
    raycastClosest(x, y, z, dx, dy, dz, range, "rayCallback", TrpStandPlacer, mask)
    return hit.id ~= nil and hit.x ~= nil
end

-- every wall around a point: list of { nx, nz (pointing from the wall towards the point), x, y, z (a point on it) }.
-- Rays that hit the same wall are merged (same direction, same plane).
local function scanWalls(px, py, pz)
    local walls = {}
    for i = 0, WALL_RAYS - 1 do
        local a = i * (2 * math.pi / WALL_RAYS)
        if cast(px, py + WALL_RAY_HEIGHT, pz, math.sin(a), 0, math.cos(a), WALL_RANGE, TrpStandPlacer.wallMask)
            and hit.nx ~= nil and math.abs(hit.ny) < WALL_NORMAL_MAX_Y then
            local nx, nz = hit.nx, hit.nz
            local len = math.sqrt(nx * nx + nz * nz)
            if len > 0.001 then
                nx, nz = nx / len, nz / len
                local perp = (px - hit.x) * nx + (pz - hit.z) * nz
                if perp < 0 then nx, nz, perp = -nx, -nz, -perp end
                local rayDist = MathUtil.vector2Length(hit.x - px, hit.z - pz)
                local known = false
                for _, w in ipairs(walls) do
                    if w.nx * nx + w.nz * nz > 0.99 and math.abs(((px - w.x) * w.nx + (pz - w.z) * w.nz) - perp) < 0.05 then
                        known = true
                        -- keep the hit closest to the point: that is where the wall really is beside the stand
                        if rayDist < w.rayDist then w.x, w.y, w.z, w.rayDist = hit.x, hit.y, hit.z, rayDist end
                        break
                    end
                end
                if not known then
                    walls[#walls + 1] = { nx = nx, nz = nz, x = hit.x, y = hit.y, z = hit.z, rayDist = rayDist }
                end
            end
        end
    end
    return walls
end

-- how far the stand reaches from its origin in world direction (dx, dz), when turned by rotY
local function reach(rotY, dx, dz)
    local r = TrpStand.BODY
    local c, s = math.cos(rotY), math.sin(rotY)
    local best = -math.huge
    for _, corner in ipairs({ { r[1], r[2] }, { r[3], r[2] }, { r[3], r[4] }, { r[1], r[4] } }) do
        local wx = corner[1] * c + corner[2] * s
        local wz = -corner[1] * s + corner[2] * c
        local d = wx * dx + wz * dz
        if d > best then best = d end
    end
    return best
end

local function distToWall(wall, x, z)
    return (x - wall.x) * wall.nx + (z - wall.z) * wall.nz
end

---------------------------------------------------------------------------------------------------
-- the placing input context

local function bind(action, callback, text, always)
    if action == nil then return end
    local ok, id = g_inputBinding:registerActionEvent(action, TrpStandPlacer, callback, false, not always, always == true, true, nil, true)
    plog(nil, "key %s -> ok %s, id '%s'", tostring(action), tostring(ok), tostring(id))
    if ok and id ~= nil and id ~= "" then
        g_inputBinding:setActionEventText(id, text)
        g_inputBinding:setActionEventTextVisibility(id, true)
        pcall(function() g_inputBinding:setActionEventTextPriority(id, GS_PRIO_VERY_HIGH) end)
    end
end

-- one of the player's own walking / looking keys, registered again in the placing context
local function keep(inputComponent, action, callback, always)
    if action == nil or callback == nil then return end
    local _, id = g_inputBinding:registerActionEvent(action, inputComponent, callback, false, not always, always, true, nil, true)
    if id ~= nil and id ~= "" then g_inputBinding:setActionEventTextVisibility(id, false) end
end

local function enterContext(player)
    g_inputBinding:setContext(CONTEXT, true, false)
    local ic = player.inputComponent
    if ic ~= nil then
        keep(ic, InputAction.AXIS_MOVE_SIDE_PLAYER, ic.onInputMoveSide, true)
        keep(ic, InputAction.AXIS_MOVE_FORWARD_PLAYER, ic.onInputMoveForward, true)
        keep(ic, InputAction.AXIS_LOOK_LEFTRIGHT_PLAYER, ic.onInputLookLeftRight, true)
        keep(ic, InputAction.AXIS_LOOK_UPDOWN_PLAYER, ic.onInputLookUpDown, true)
        keep(ic, InputAction.AXIS_RUN, ic.onInputRun, true)
        keep(ic, InputAction.CROUCH, ic.onInputCrouch, true)
        keep(ic, InputAction.JUMP, ic.onInputJump, false)
    end
    bind(InputAction.RRP_PLACE_CONFIRM, TrpStandPlacer.confirm, txt("trp_placeConfirm"))
    bind(InputAction.RRP_PLACE_MODE, TrpStandPlacer.nextMode, txt("trp_placeMode"))
    bind(InputAction.RRP_PLACE_ROTATE_LEFT, TrpStandPlacer.turnLeft, txt("trp_placeTurnLeft"), true)
    bind(InputAction.RRP_PLACE_ROTATE_RIGHT, TrpStandPlacer.turnRight, txt("trp_placeTurnRight"), true)
    bind(InputAction.RRP_REMOVE_STAND, TrpStandPlacer.removeNearest, txt("trp_removeStart"))
    bind(InputAction.RRP_PLACE_CANCEL, TrpStandPlacer.requestStop, txt("trp_placeCancel"))
    -- the start key and Esc also stop placing; not listed twice in the help box
    for _, action in ipairs({ InputAction.RRP_PLACE_STAND, InputAction.MENU }) do
        local _, id = g_inputBinding:registerActionEvent(action, TrpStandPlacer, TrpStandPlacer.requestStop, false, true, false, true, nil, true)
        if id ~= nil and id ~= "" then g_inputBinding:setActionEventTextVisibility(id, false) end
    end
end

-- back to the on-foot keys; also copes with a menu sitting on top of the placing context
local function leaveContext()
    local ib = g_inputBinding
    if ib == nil or ib.contexts == nil or ib.contexts[CONTEXT] == nil then return end
    if ib:getContextName() == CONTEXT then
        ib:revertContext(true)
    else
        ib:replaceContextInStack(CONTEXT, PLAYER_CONTEXT)
        local playerContext = ib.contexts[PLAYER_CONTEXT]
        if playerContext ~= nil and playerContext.previousContextName == PLAYER_CONTEXT then
            playerContext.previousContextName = InputBinding.ROOT_CONTEXT_NAME
        end
        ib:deleteContext(CONTEXT)
    end
end

---------------------------------------------------------------------------------------------------

function TrpStandPlacer.start()
    if TrpStandPlacer.active ~= nil then
        TrpStandPlacer.requestStop()
        return
    end
    if g_localPlayer == nil or g_localPlayer:getCurrentVehicle() ~= nil then return end
    local storeItem = findStoreItem()
    if storeItem == nil then
        InfoDialog.show(txt("trp_placeNoItem"))
        return
    end
    TrpStandPlacer.floorMask = TrpStandPlacer.floorMask or (CollisionFlag.TERRAIN + CollisionFlag.TERRAIN_DELTA
        + CollisionFlag.STATIC_OBJECT + CollisionFlag.BUILDING + CollisionFlag.ROAD)
    TrpStandPlacer.wallMask = TrpStandPlacer.wallMask or (CollisionFlag.STATIC_OBJECT + CollisionFlag.BUILDING)
    TrpStandPlacer.active = {
        storeItem = storeItem, ghost = loadGhost(),
        needEnter = true,          -- the key context is switched on the next frame, not inside the key's own callback
        closing = false,
        valid = false, hasPose = false, blocked = false, noWall = false, rotY = 0,
        freeRotY = 0,              -- world yaw used when no wall is steering the stand
        steps = 0,                 -- quarter turns relative to the wall
        turnDir = 0, turnTime = -math.huge, turnWasHeld = false,
    }
    lastLog = {}
    plog(nil, "start: mode %s, ghost %s, store item %s", MODE_NAME[TrpStandPlacer.mode],
        TrpStandPlacer.active.ghost ~= nil and "loaded" or "NOT LOADED", tostring(storeItem.xmlFilename))
    g_currentMission:addUpdateable(TrpStandPlacer)
end

-- stop on the next frame (safe to call from a key callback)
function TrpStandPlacer.requestStop()
    if TrpStandPlacer.active ~= nil then TrpStandPlacer.active.closing = true end
end

function TrpStandPlacer.stop()
    local state = TrpStandPlacer.active
    TrpStandPlacer.active = nil
    if state == nil then return end
    if state.ghost ~= nil then pcall(delete, state.ghost) end
    g_currentMission:removeUpdateable(TrpStandPlacer)
    leaveContext()
    plog(nil, "stop: key context is now '%s'", tostring(g_inputBinding:getContextName()))
end

function TrpStandPlacer:update(dt)
    local state = TrpStandPlacer.active
    if state == nil then return end
    local player = g_localPlayer
    if state.closing or player == nil or player:getCurrentVehicle() ~= nil then
        TrpStandPlacer.stop()
        return
    end
    local context = g_inputBinding:getContextName()
    if state.needEnter then
        if context ~= PLAYER_CONTEXT then
            TrpStandPlacer.stop()
            return
        end
        state.needEnter = false
        enterContext(player)
        return
    end
    if context ~= CONTEXT then
        if context == PLAYER_CONTEXT then
            TrpStandPlacer.stop()   -- the game put the on-foot keys back itself
            return
        end
        -- a menu / dialog is open on top: hide the ghost and wait
        if state.ghost ~= nil then setVisibility(state.ghost, false) end
        state.valid, state.hasPose = false, false
        return
    end
    local cam = player.camera ~= nil and player.camera:getCurrentCameraNode() or nil
    if cam == nil then return end

    -- where the player looks
    local cx, cy, cz = getWorldTranslation(cam)
    local dx, dy, dz = localDirectionToWorld(cam, 0, 0, -1)
    state.valid, state.hasPose, state.blocked, state.noWall = false, false, false, false
    local x, y, z, wall = nil, nil, nil, nil
    local mode = TrpStandPlacer.mode
    local wallLock = mode ~= 3
    if cast(cx, cy, cz, dx, dy, dz, REACH, TrpStandPlacer.floorMask) then
        local nx, ny, nz = hit.nx or 0, hit.ny or 1, hit.nz or 0
        plog("aim", "aim: %s on '%s', normal %.2f %.2f %.2f", ny > WALL_NORMAL_MAX_Y and "FLOOR"
            or (ny > -WALL_NORMAL_MAX_Y and "WALL" or "CEILING (ignored)"), nodeName(hit.id), nx, ny, nz)
        if ny > WALL_NORMAL_MAX_Y then
            x, y, z = hit.x, hit.y, hit.z                                   -- a floor
        elseif ny > -WALL_NORMAL_MAX_Y then                                 -- a wall (below that = a ceiling)
            local len = math.sqrt(nx * nx + nz * nz)
            if len > 0.001 then
                nx, nz = nx / len, nz / len
                local wx, wy, wz = hit.x, hit.y, hit.z
                if mode == 1 then
                    -- WALL + FLOOR: this is the wall to line up with; the stand goes on the floor below the spot
                    if cast(wx + nx * FLOOR_DROP_OFFSET, wy + 0.02, wz + nz * FLOOR_DROP_OFFSET, 0, -1, 0, FLOOR_DROP_RANGE, TrpStandPlacer.floorMask)
                        and (hit.ny or 1) > WALL_NORMAL_MAX_Y then
                        x, y, z = hit.x, hit.y, hit.z
                        wall = { nx = nx, nz = nz, x = wx, y = wy, z = wz }
                    end
                elseif mode == 2 then
                    -- WALL: line up with this wall, at the height looked at
                    x, y, z = wx + nx * FLOOR_DROP_OFFSET, wy, wz + nz * FLOOR_DROP_OFFSET
                    wall = { nx = nx, nz = nz, x = wx, y = wy, z = wz }
                else
                    -- FREE: exactly where the player looks
                    x, y, z = wx, wy, wz
                end
            end
        end
        if x == nil then plog("pose", "no spot: mode %s cannot use what is aimed at", MODE_NAME[mode]) end
    else
        plog("aim", "aim: nothing within %d m", REACH)
    end

    if x ~= nil then
        state.hasPose = true
        local turnHeld = g_time - state.turnTime < HELD_MS
        local turnPressed = turnHeld and not state.turnWasHeld
        state.turnWasHeld = turnHeld

        local rotY
        -- every wall around the spot; the aimed wall (if any) goes first. FREE mode ignores walls altogether
        local walls = wallLock and scanWalls(x, y, z) or {}
        if wall ~= nil then
            for i = #walls, 1, -1 do
                local w = walls[i]
                if w.nx * wall.nx + w.nz * wall.nz > 0.99 and math.abs(distToWall(w, x, z) - distToWall(wall, x, z)) < 0.05 then
                    table.remove(walls, i)
                end
            end
            table.insert(walls, 1, wall)
        end

        -- the wall the stand lines up with: the aimed one, else the nearest; the last one is kept unless another is
        -- clearly closer, so the stand does not flip about between two walls
        local main = nil
        if wallLock then
            main = wall
            if main == nil then
                local nearest, kept = nil, nil
                for _, w in ipairs(walls) do
                    if nearest == nil or distToWall(w, x, z) < distToWall(nearest, x, z) then nearest = w end
                    if state.mainNx ~= nil and w.nx * state.mainNx + w.nz * state.mainNz > 0.98
                        and (kept == nil or distToWall(w, x, z) < distToWall(kept, x, z)) then kept = w end
                end
                main = nearest
                if kept ~= nil and distToWall(kept, x, z) <= distToWall(nearest, x, z) + WALL_KEEP then main = kept end
            end
        end

        if main ~= nil then
            state.mainNx, state.mainNz = main.nx, main.nz
            if turnPressed then
                state.steps = (state.steps + state.turnDir) % 4          -- quarter turns
            end
            rotY = math.atan2(main.nx, main.nz) + state.steps * math.pi * 0.5
            state.freeRotY = rotY
            -- against the wall when close enough
            local target = reach(rotY, -main.nx, -main.nz) + WALL_GAP
            local d = distToWall(main, x, z)
            if d < target + WALL_PULL then
                x, z = x + main.nx * (target - d), z + main.nz * (target - d)
            end
            plog("wall", "wall: lined up with the %s wall (normal %.2f %.2f), quarter turns %d, %s, %d wall(s) seen",
                wall ~= nil and "AIMED" or "nearest", main.nx, main.nz, state.steps,
                d < target + WALL_PULL and "AGAINST it" or string.format("free standing %.1f m off it", d), #walls)
        else
            plog("wall", wallLock and "wall: none near - free turn" or "wall: FREE mode, walls ignored")
            if turnHeld then
                state.freeRotY = (state.freeRotY + state.turnDir * TURN_RAD_PER_SEC * dt * 0.001) % (math.pi * 2)
            end
            rotY = state.freeRotY
            state.noWall = wallLock
        end

        -- no part of the stand goes through ANY wall: ends, front and back are pushed clear.
        -- A wall only counts where it actually is: its hit point must be beside the stand, not somewhere along the room.
        for _ = 1, 2 do
            for _, w in ipairs(walls) do
                local need = reach(rotY, -w.nx, -w.nz) + WALL_GAP
                local d = distToWall(w, x, z)
                if d < need - 0.0005 then
                    local tx, tz = -w.nz, w.nx
                    local lateral = (w.x - x) * tx + (w.z - z) * tz
                    local span = lateral >= 0 and reach(rotY, tx, tz) or reach(rotY, -tx, -tz)
                    if w == main or math.abs(lateral) <= span + WALL_SIDE_MARGIN then
                        x, z = x + w.nx * (need - d), z + w.nz * (need - d)
                    end
                end
            end
        end

        state.x, state.y, state.z, state.rotY = x, y, z, rotY
        state.valid = TrpStand.checkPose(x, y, z, rotY)
        state.blocked = not state.valid
        plog("pose", "spot: %s", state.valid and "ok" or "BLOCKED by another stand")
    end

    if state.ghost ~= nil then
        setVisibility(state.ghost, state.hasPose)
        if state.hasPose then
            setTranslation(state.ghost, state.x, state.y, state.z)
            setRotation(state.ghost, 0, state.rotY, 0)
        end
    end

    -- status lines in the help area
    g_currentMission:addExtraPrintText(txt("trp_hintMode" .. mode))
    if not state.hasPose then
        g_currentMission:addExtraPrintText(txt("trp_placeLook"))
    elseif state.blocked then
        g_currentMission:addExtraPrintText(txt("trp_placeOverlap"))
    elseif state.noWall then
        g_currentMission:addExtraPrintText(txt("trp_hintNoWall"))
    end
end

function TrpStandPlacer.confirm()
    local state = TrpStandPlacer.active
    if state == nil or state.needEnter or state.closing then return end
    if TrpDebug ~= nil and TrpDebug.ON then
        local _, py, _ = getWorldTranslation(g_localPlayer.rootNode)
        if state.hasPose then
            local ty = getTerrainHeightAtWorldPos(g_terrainNode, state.x, 0, state.z)
            plog(nil, "CONFIRM mode %s: x %.3f y %.3f z %.3f, turn %.1f deg, %.2f m above your feet, %.2f m above the terrain, spot %s",
                MODE_NAME[TrpStandPlacer.mode], state.x, state.y, state.z, math.deg(state.rotY), state.y - py, state.y - ty,
                state.valid and "ok" or "BLOCKED")
        else
            plog(nil, "CONFIRM pressed with no spot (nothing usable aimed at)")
        end
    end
    if not state.hasPose then
        g_currentMission:showBlinkingWarning(txt("trp_placeLook"), 2500)
        return
    end
    if not state.valid then
        g_currentMission:showBlinkingWarning(txt("trp_placeOverlap"), 2500)
        return
    end
    -- the game's own purchase path (ConstructionBrushPlaceable): server validates and charges
    local data = BuyPlaceableData.new()
    data:setStoreItem(state.storeItem)
    data:setConfigurations({})
    data:setPosition(state.x, state.y, state.z)
    data:setRotation(0, state.rotY, 0)
    data:setIsFreeOfCharge(false)
    data:setOwnerFarmId(g_localPlayer.farmId)
    data:setModifyTerrain(false)                    -- furniture never touches the floor it stands on
    data:setRealignToTerrainAfterLeveling(false)
    data:updatePrice()
    TrpStandPlacer.pendingBuy = true
    g_client:getServerConnection():sendEvent(BuyPlaceableEvent.new(data))
    TrpStandPlacer.requestStop()                    -- one stand at a time
end

-- the server's answer to a purchase; only speaks up for a stand WE just asked for
function TrpStandPlacer.onBuyResult(_, errorCode)
    if not TrpStandPlacer.pendingBuy then return end
    TrpStandPlacer.pendingBuy = false
    plog(nil, "buy answer from the game: code %s (%s)", tostring(errorCode),
        (errorCode == nil or errorCode == BuyPlaceableEvent.STATE_SUCCESS) and "bought" or "REFUSED")
    if errorCode == nil or errorCode == BuyPlaceableEvent.STATE_SUCCESS then return end
    local key = "trp_placeFailed"
    if errorCode == BuyPlaceableEvent.STATE_NOT_ENOUGH_MONEY then key = "trp_placeNoMoney"
    elseif errorCode == BuyPlaceableEvent.STATE_NO_PERMISSION then key = "trp_placeNoPermission"
    elseif errorCode == BuyPlaceableEvent.STATE_NO_SPACE then key = "trp_placeOverlap" end
    if g_currentMission ~= nil then g_currentMission:showBlinkingWarning(txt(key), 3000) end
end

function TrpStandPlacer.nextMode()
    local state = TrpStandPlacer.active
    if state == nil then return end
    TrpStandPlacer.mode = TrpStandPlacer.mode % 3 + 1     -- 2 WALL -> 3 FREE -> 1 WALL + FLOOR -> 2 ...
    state.steps = 0                                       -- squared up with the wall again
    plog(nil, "mode -> %s", MODE_NAME[TrpStandPlacer.mode])
end

-- take a stand away again: the construction screen's destroy tool has the same roof problem indoors, so this does the
-- game's own sell (SellPlaceableEvent: the server checks the permission and pays the normal sell price).
-- Only offered while placing is on (the key is one of the placing keys).
function TrpStandPlacer.removeNearest()
    local player = g_localPlayer
    if TrpStandPlacer.active == nil or player == nil or player:getCurrentVehicle() ~= nil or TrpStand == nil then return end
    local px, _, pz = getWorldTranslation(player.rootNode)
    local best, bestDist
    for stand in pairs(TrpStand.stands) do
        if stand.rootNode ~= nil and entityExists(stand.rootNode) then
            local sx, _, sz = getWorldTranslation(stand.rootNode)
            local d = MathUtil.vector2Length(px - sx, pz - sz)
            if d <= DIST_REMOVE and (bestDist == nil or d < bestDist) then best, bestDist = stand, d end
        end
    end
    if best == nil or not g_currentMission.accessHandler:canFarmAccess(player.farmId, best) then
        g_currentMission:showBlinkingWarning(txt("trp_removeNone"), 3000)
        return
    end
    if #TrpStand.getStored(best) > 0 then
        g_currentMission:showBlinkingWarning(txt("trp_removeHasPlates"), 4000)   -- plates would be lost with it
        return
    end
    local price = best:getSellPrice()
    YesNoDialog.show(function(yes)
        if yes then
            g_client:getServerConnection():sendEvent(SellPlaceableEvent.new(best))
        end
    end, nil, string.format(txt("trp_removeAsk"), g_i18n:formatMoney(price, 0, true, true)), txt("trp_removeTitle"))
end

local function turn(inputValue, direction)
    local state = TrpStandPlacer.active
    if state == nil or type(inputValue) ~= "number" or inputValue == 0 then return end
    state.turnDir, state.turnTime = direction, g_time
end
function TrpStandPlacer.turnLeft(_, _, inputValue)  turn(inputValue, -1) end
function TrpStandPlacer.turnRight(_, _, inputValue) turn(inputValue, 1) end

---------------------------------------------------------------------------------------------------
-- the ONE on-foot key. Everything else is registered in the placing context (enterContext).

PlayerInputComponent.registerActionEvents = Utils.prependedFunction(PlayerInputComponent.registerActionEvents, function(self)
    if not self.player.isOwner then return end
    g_inputBinding:beginActionEventsModification(PLAYER_CONTEXT)
    local _, eventId = g_inputBinding:registerActionEvent(InputAction.RRP_PLACE_STAND, TrpStandPlacer,
        TrpStandPlacer.start, false, true, false, true, nil, false)
    if eventId ~= nil and eventId ~= "" then
        g_inputBinding:setActionEventText(eventId, txt("trp_placeStart"))
        g_inputBinding:setActionEventTextVisibility(eventId, true)
        -- always-on key: bottom of the F1 list, so it never takes a line from a prompt that matters right now
        pcall(function() g_inputBinding:setActionEventTextPriority(eventId, GS_PRIO_VERY_LOW) end)
        TrpStandPlacer.startEventId = eventId
    end
    g_inputBinding:endActionEventsModification()

    if not TrpStandPlacer.subscribed and g_messageCenter ~= nil then
        g_messageCenter:subscribe(BuyPlaceableEvent, TrpStandPlacer.onBuyResult, TrpStandPlacer)
        TrpStandPlacer.subscribed = true
    end
end)

PlayerInputComponent.unregisterActionEvents = Utils.appendedFunction(PlayerInputComponent.unregisterActionEvents, function(self)
    if not self.player.isOwner then return end
    TrpStandPlacer.stop()
    g_inputBinding:beginActionEventsModification(PLAYER_CONTEXT)
    g_inputBinding:removeActionEventsByTarget(TrpStandPlacer)
    g_inputBinding:endActionEventsModification()
    TrpStandPlacer.startEventId = nil
end)

---------------------------------------------------------------------------------------------------
-- left mouse button = place here, read from the game's raw mouse events (only while the placing keys are the live set)
TrpStandPlacerMouse = {}
function TrpStandPlacerMouse:loadMap() end
function TrpStandPlacerMouse:deleteMap() end
function TrpStandPlacerMouse:update() end
function TrpStandPlacerMouse:draw() end
function TrpStandPlacerMouse:keyEvent() end
function TrpStandPlacerMouse:mouseEvent(posX, posY, isDown, isUp, button)
    if TrpStandPlacer.active == nil or not isDown or button ~= Input.MOUSE_BUTTON_LEFT then return end
    if g_inputBinding:getContextName() ~= CONTEXT then return end
    TrpStandPlacer.confirm()
end
addModEventListener(TrpStandPlacerMouse)
