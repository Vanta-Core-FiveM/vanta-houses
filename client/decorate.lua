-- Furniture: shows the house's objects and lets owners / key holders place, move and remove them.
-- The client only previews; buying, positions (inside the house) and the model list are checked on the server.

Decor = {}

local spawned = {}       -- [objectId] = entity
local list = {}          -- the server's decoration list for the current house
local allowed = {}       -- model -> { category, index, price, label }
for category, data in pairs(Config.Furniture) do
    for index, item in ipairs(data.items) do allowed[item.object] = { category = category, index = index, price = item.price, label = item.label } end
end

local decorating = false
local placing = nil      -- { entity, new = { category, index } | nil, objectId = n | nil }
local cursor = false

function Decor.Clear()
    for id, ent in pairs(spawned) do
        if DoesEntityExist(ent) then DeleteObject(ent) end
        spawned[id] = nil
    end
end

function Decor.Render(decorations)
    Decor.Clear()
    list = decorations or {}
    for _, d in ipairs(list) do
        if allowed[d.hashname] then
            local model = Util.LoadModel(d.hashname)
            if model then
                local obj = CreateObject(model, d.x, d.y, d.z, false, false, false)
                SetEntityCoordsNoOffset(obj, d.x, d.y, d.z, false, false, false)
                SetEntityRotation(obj, d.rotx or 0.0, d.roty or 0.0, d.rotz or 0.0, 2, true)
                FreezeEntityPosition(obj, true)
                SetModelAsNoLongerNeeded(model)
                spawned[d.objectId] = obj
            end
        end
    end
    if decorating then Decor.SendPlaced() end
end

function Decor.SendPlaced()
    local placed = {}
    for _, d in ipairs(list) do
        local info = allowed[d.hashname]
        placed[#placed + 1] = { id = d.objectId, label = info and info.label or d.hashname }
    end
    Util.Ui('decorPlaced', { items = placed })
end

local function setCursor(on)
    cursor = on
    SetNuiFocus(on, on)
end

local function aim(ignore)
    local rot, from = GetGameplayCamRot(2), GetGameplayCamCoord()
    local rx, rz = math.rad(rot.x), math.rad(rot.z)
    local dir = vector3(-math.sin(rz) * math.abs(math.cos(rx)), math.cos(rz) * math.abs(math.cos(rx)), math.sin(rx))
    local to = from + dir * 15.0
    local ray = StartShapeTestRay(from.x, from.y, from.z, to.x, to.y, to.z, 17, ignore or PlayerPedId(), 0)
    local _, hit, pos = GetShapeTestResult(ray)
    return hit == 1 and pos or (GetEntityCoords(PlayerPedId()) + GetEntityForwardVector(PlayerPedId()) * 1.5)
end

local function stopPlacing(keep)
    if not placing then return end
    if placing.new and DoesEntityExist(placing.entity) then DeleteObject(placing.entity) end
    if placing.objectId and not keep then Decor.Render(list) end -- put a moved object back
    placing = nil
    exports['vanta-core']:HideText()
end

local function close()
    stopPlacing(false)
    decorating = false
    setCursor(false)
    Util.Ui('decor', { show = false })
    LocalPlayer.state:set('inv_busy', false, true)
end

local function open()
    if decorating then return end
    if not IsInside then return Util.Notify(Lang:t('error.not_in_house'), 'error') end
    if not Core.Functions.TriggerCallback('vanta-houses:server:CanDecorate') then return Util.Notify(Lang:t('error.no_keys'), 'error') end
    decorating = true
    LocalPlayer.state:set('inv_busy', true, true)
    local categories = {}
    for key, data in pairs(Config.Furniture) do
        local items = {}
        for i, item in ipairs(data.items) do items[i] = { label = item.label, price = item.price } end
        categories[#categories + 1] = { key = key, label = data.label, items = items }
    end
    table.sort(categories, function(a, b) return a.label < b.label end)
    Util.Ui('decor', { show = true, categories = categories })
    Decor.SendPlaced()
    setCursor(true)
end

RegisterNetEvent('qb-houses:client:decorate', function() CreateThread(open) end)

local function startPlacing(entity, new, objectId)
    placing = { entity = entity, new = new, objectId = objectId }
    FreezeEntityPosition(entity, true)
    SetEntityCollision(entity, false, false)
    setCursor(false)
    exports['vanta-core']:DrawText(Lang:t('info.placing'), 'left')
end

RegisterNUICallback('decorPick', function(data, cb)
    cb('ok')
    local cat = Config.Furniture[data.category]
    local item = cat and cat.items[tonumber(data.index) or 0]
    if not item or not decorating then return end
    stopPlacing(false)
    local model = Util.LoadModel(item.object)
    if not model then return end
    local pos = aim()
    local obj = CreateObject(model, pos.x, pos.y, pos.z, false, false, false)
    SetModelAsNoLongerNeeded(model)
    startPlacing(obj, { category = data.category, index = tonumber(data.index), label = item.label, price = item.price })
end)

RegisterNUICallback('decorEdit', function(data, cb)
    cb('ok')
    local id = tonumber(data.id)
    local ent = id and spawned[id]
    if not ent or not decorating then return end
    stopPlacing(false)
    startPlacing(ent, nil, id)
end)

RegisterNUICallback('decorRemove', function(data, cb)
    cb('ok')
    local id = tonumber(data.id)
    if id then Core.Functions.TriggerCallback('vanta-houses:server:RemoveFurniture', id) end
end)

RegisterNUICallback('decorConfirm', function(data, cb)
    cb('ok')
    if not placing or not placing.new then return end
    if data.yes then
        local ent = placing.entity
        local p, r = GetEntityCoords(ent), GetEntityRotation(ent, 2)
        local ok = Core.Functions.TriggerCallback('vanta-houses:server:PlaceFurniture', placing.new.category, placing.new.index,
            { x = p.x, y = p.y, z = p.z }, { x = r.x, y = r.y, z = r.z })
        if ok then Util.Notify(Lang:t('success.placed'), 'success') end
    end
    stopPlacing(false)
    setCursor(true)
end)

RegisterNUICallback('decorClose', function(_, cb) cb('ok') close() end)

local function save()
    local ent = placing.entity
    if placing.new then
        setCursor(true)
        Util.Ui('decorBuy', { label = placing.new.label, price = placing.new.price })
        return
    end
    local p, r = GetEntityCoords(ent), GetEntityRotation(ent, 2)
    local ok = Core.Functions.TriggerCallback('vanta-houses:server:MoveFurniture', placing.objectId, { x = p.x, y = p.y, z = p.z }, { x = r.x, y = r.y, z = r.z })
    placing.objectId = nil -- the server's broadcast redraws it
    stopPlacing(true)
    if not ok then Decor.Render(list) end -- refused: put it back
    setCursor(true)
end

CreateThread(function()
    while true do
        if not decorating then
            Wait(500)
        else
            Wait(0)
            if not IsInside then close() end
            if IsControlJustReleased(0, 166) then setCursor(not cursor) end -- F5
            if placing and not cursor and DoesEntityExist(placing.entity) then
                local ent = placing.entity
                SetEntityDrawOutline(ent, true)
                local step, turn = 0.02, 1.5
                local rotating = IsControlPressed(0, 21) -- Shift
                for _, c in ipairs({ 27, 173, 174, 175, 10, 11 }) do DisableControlAction(0, c, true) end
                local function held(c) return IsDisabledControlPressed(0, c) end
                if rotating then
                    local r = GetEntityRotation(ent, 2)
                    local rx, ry, rz = r.x, r.y, r.z
                    if held(27) then rx = rx + turn end
                    if held(173) then rx = rx - turn end
                    if held(174) then rz = rz + turn end
                    if held(175) then rz = rz - turn end
                    if held(10) then ry = ry + turn end
                    if held(11) then ry = ry - turn end
                    SetEntityRotation(ent, rx, ry, rz, 2, true)
                else
                    local dx, dy, dz = 0.0, 0.0, 0.0
                    if held(27) then dy = dy + step end
                    if held(173) then dy = dy - step end
                    if held(174) then dx = dx - step end
                    if held(175) then dx = dx + step end
                    if held(10) then dz = dz + step end
                    if held(11) then dz = dz - step end
                    if dx ~= 0.0 or dy ~= 0.0 or dz ~= 0.0 then
                        local p = GetOffsetFromEntityInWorldCoords(ent, dx, dy, dz)
                        SetEntityCoordsNoOffset(ent, p.x, p.y, p.z, false, false, false)
                    end
                end
                if IsControlPressed(0, 19) then -- Alt: put it where you're looking
                    local p = aim(ent)
                    SetEntityCoordsNoOffset(ent, p.x, p.y, p.z, false, false, false)
                end
                if IsControlJustReleased(0, 191) then save() end            -- Enter
                if IsControlJustReleased(0, 194) then stopPlacing(false) setCursor(true) end -- Backspace
            end
        end
    end
end)
