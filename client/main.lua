-- vanta-houses client: front doors, the interior (built by vanta-interior), the points inside, keys, the doorbell
-- and the police ram. It only shows things and asks the server; every decision is made in server/main.lua.

IsInside = false      -- read by client/decorate.lua
ClosestHouse = nil
CurrentHouse = nil
HasHouseKey = false
Interior = nil        -- { house, objects, origin, data } while inside

local Houses = {}            -- the public house list from the server
local isOwned, isOwner = false, false
local doorZones, pointZones = {}, {}
local OwnedBlips, UnownedBlips = {}, {}
local CurrentDoorBell = 0
local busy = false
local menuActions = {}
local FrontCam = false
ActiveZone = nil                -- the [E] zone the player stands in (no target)
local ViewCam, ContractHouse = nil, nil

local function interior() return exports[Config.InteriorResource] end

local function v3(t) return vector3(t.x + 0.0, t.y + 0.0, t.z + 0.0) end
local function door(name) local h = Houses[name] return h and v3(h.coords.enter) end
local function exitPoint()
    if not Interior then return nil end
    local e = Interior.offsets.exit
    return Interior.origin + vector3(e.x, e.y, e.z)
end

local function openDoorAnim()
    if Util.LoadAnimDict('anim@heists@keycard@') then
        TaskPlayAnim(PlayerPedId(), 'anim@heists@keycard@', 'exit', 5.0, 1.0, -1, 16, 0, false, false, false)
        Wait(400)
        ClearPedTasks(PlayerPedId())
    end
end

-- ── NUI list menu ──────────────────────────────────────────────────────────

local function openMenu(title, items)
    menuActions = {}
    local list = {}
    for i, item in ipairs(items) do
        menuActions[i] = item.action
        list[i] = { label = item.label, sub = item.sub }
    end
    SetNuiFocus(true, true)
    Util.Ui('menu', { show = true, title = title, items = list })
end

function CloseMenuFull()
    SetNuiFocus(false, false)
    Util.Ui('menu', { show = false })
end

RegisterNUICallback('menuSelect', function(data, cb)
    cb('ok')
    local action = menuActions[tonumber(data.index) or 0]
    CloseMenuFull()
    if action then CreateThread(action) end
end)
RegisterNUICallback('menuClose', function(_, cb) CloseMenuFull() cb('ok') end)

-- ── Closest house and what the player may do there ─────────────────────────

local function refreshAccess()
    if not ClosestHouse then HasHouseKey, isOwned, isOwner = false, false, false return end
    local key, owned, owner = Core.Functions.TriggerCallback('qb-houses:server:ProximityKO', ClosestHouse)
    HasHouseKey, isOwned, isOwner = key == true, owned == true, owner == true
    if Houses[ClosestHouse] and next(Houses[ClosestHouse].garage or {}) then
        TriggerEvent('qb-garages:client:setHouseGarage', ClosestHouse, HasHouseKey)
    end
end

local function SetClosestHouse()
    if IsInside then return end
    local pos = GetEntityCoords(PlayerPedId())
    local best, bestDist
    for name in pairs(Houses) do
        local d = #(pos - door(name))
        if d < 30.0 and (not bestDist or d < bestDist) then best, bestDist = name, d end
    end
    if best ~= ClosestHouse then
        ClosestHouse = best
        refreshAccess()
    end
end

-- ── Entering and leaving ───────────────────────────────────────────────────

local function clearPoints()
    for _, z in pairs(pointZones) do
        if z.target then exports['vanta-target']:RemoveZone(z.target) end
        if z.zone then Zones.Remove(z.zone) end
    end
    pointZones = {}
    exports['vanta-core']:HideText()
end

local addPoints -- defined below

local function enterWith(data)
    if not data then return false end
    if GetResourceState(Config.InteriorResource) ~= 'started' then Util.Notify(Lang:t('error.no_interior'), 'error') return false end
    local enter = data.enter
    local origin = vector3(enter.x, enter.y, enter.z - data.offset)
    local shell = interior()[data.shell](interior(), { x = origin.x, y = origin.y, z = origin.z })
    if not shell then
        TriggerServerEvent('vanta-houses:server:Leave')
        Util.Notify(Lang:t('error.no_interior'), 'error')
        return false
    end
    Interior = { house = data.house, objects = shell[1], offsets = shell[2], origin = origin, data = data }
    CurrentHouse, ClosestHouse, IsInside = data.house, data.house, true
    HasHouseKey, isOwner = data.hasKey, data.isOwner
    TriggerEvent('qb-weathersync:client:DisableSync')
    TriggerEvent('qb-weed:client:getHousePlants', data.house)
    Decor.Render(data.decorations)
    addPoints()
    return true
end

local function enter(name, mode)
    if busy or IsInside or not name then return end
    busy = true
    if not mode then openDoorAnim() end
    local data, reason, doorCoords = Core.Functions.TriggerCallback('vanta-houses:server:Enter', name, mode)
    if data then
        TriggerServerEvent('InteractSound_SV:PlayOnSource', 'houses_door_open', 0.25)
        enterWith(data)
    else
        if doorCoords then -- couldn't spawn inside: stand at the front door instead
            SetEntityCoords(PlayerPedId(), doorCoords.x, doorCoords.y, doorCoords.z, false, false, false, false)
            SetEntityHeading(PlayerPedId(), doorCoords.h or 0.0)
            DoScreenFadeIn(250)
        end
        if reason and reason ~= 'wait' then Util.Notify(Lang:t('error.' .. reason), 'error') end
    end
    busy = false
end

local function despawn(cb)
    Decor.Clear()
    clearPoints()
    if Interior and GetResourceState(Config.InteriorResource) == 'started' then
        interior():DespawnInterior(Interior.objects, cb)
    elseif cb then cb() end
end

local function leave()
    if not IsInside or FrontCam or busy then return end
    busy = true
    local name = CurrentHouse
    openDoorAnim()
    DoScreenFadeOut(250)
    Wait(300)
    despawn(function()
        local d = Houses[name] and Houses[name].coords.enter or Interior.data.enter
        SetEntityCoords(PlayerPedId(), d.x, d.y, d.z, false, false, false, false)
        SetEntityHeading(PlayerPedId(), d.h or 0.0)
        TriggerServerEvent('vanta-houses:server:Leave')
        TriggerEvent('qb-weathersync:client:EnableSync')
        TriggerEvent('qb-weed:client:leaveHouse')
        Interior, CurrentHouse, IsInside = nil, nil, false
        Wait(250)
        DoScreenFadeIn(250)
        busy = false
    end)
end

-- ── Menus ──────────────────────────────────────────────────────────────────

local function entranceMenu()
    local name = ClosestHouse
    local h = name and Houses[name]
    if not h then return end
    refreshAccess()
    local job = Core.Functions.GetPlayerData().job or {}
    local items = {}
    if not h.owned then
        items[#items + 1] = { label = Lang:t('menu.view_house'), action = function() TriggerServerEvent('qb-houses:server:viewHouse', name) end }
        if HasHouseKey then items[#items + 1] = { label = Lang:t('menu.enter_house'), action = function() enter(name) end } end
    elseif HasHouseKey then
        items[#items + 1] = { label = Lang:t('menu.enter_house'), action = function() enter(name) end }
        items[#items + 1] = { label = Lang:t('menu.toggle_lock'), sub = h.locked and 'Locked' or 'Unlocked', action = function() TriggerServerEvent('vanta-houses:server:ToggleLock', name) end }
        if isOwner then
            items[#items + 1] = { label = Lang:t('menu.give_house_key'), action = function() TriggerEvent('qb-houses:client:giveHouseKey') end }
            items[#items + 1] = { label = Lang:t('menu.key_holders'), action = function() TriggerEvent('qb-houses:client:removeHouseKey') end }
        end
    else
        items[#items + 1] = { label = Lang:t('menu.ring_door'), action = function() TriggerServerEvent('qb-houses:server:RingDoor', name) end }
        if not h.locked then
            items[#items + 1] = { label = Lang:t('menu.enter_unlocked_house'), action = function() enter(name) end }
        end
    end
    if h.IsRammed and (job.name == Config.Ram.job or job.type == Config.Ram.job) then
        items[#items + 1] = { label = Lang:t('menu.lock_door_police'), action = function() TriggerServerEvent('vanta-houses:server:PoliceLock') end }
    end
    openMenu(h.adress or Lang:t('menu.house_options'), items)
end

local FrontDoorCam -- defined below

local function exitMenu()
    if not IsInside then return end
    local items = { { label = Lang:t('menu.exit_property'), action = leave } }
    if HasHouseKey then
        items[#items + 1] = { label = Lang:t('menu.front_camera'), action = function() FrontDoorCam() end }
        items[#items + 1] = { label = Lang:t('menu.open_door'), action = function() TriggerEvent('qb-houses:client:AnswerDoorbell') end }
        items[#items + 1] = { label = Lang:t('menu.toggle_lock'), action = function() TriggerServerEvent('vanta-houses:server:ToggleLock', CurrentHouse) end }
    end
    openMenu(Interior and Interior.data.label or Lang:t('menu.house_options'), items)
end

-- ── Zones: front doors and the points inside ───────────────────────────────

local function addZone(key, coords, label, onUse, store)
    if Config.UseTarget then
        local name = 'vanta-houses:' .. key
        exports['vanta-target']:AddBoxZone(name, coords, 1.5, 1.5, { name = name, heading = 0.0, minZ = coords.z - 1.5, maxZ = coords.z + 1.5 },
            { options = { { icon = 'fas fa-house', label = label, action = function() CreateThread(onUse) end } }, distance = 2.0 })
        store[key] = { target = name }
    else
        local prompt = '[E] ' .. label
        local zone = Zones.AddBox(coords, 1.5, 1.5, { minZ = coords.z - 1.5, maxZ = coords.z + 1.5, data = { use = onUse } },
            function(z) exports['vanta-core']:DrawText(prompt, 'left') ActiveZone = z end,
            function(z) if ActiveZone == z then ActiveZone = nil end exports['vanta-core']:HideText() end)
        store[key] = { zone = zone }
    end
end

local function refreshDoors()
    for key, z in pairs(doorZones) do
        if z.target then exports['vanta-target']:RemoveZone(z.target) end
        if z.zone then Zones.Remove(z.zone) end
        doorZones[key] = nil
    end
    for name in pairs(Houses) do
        addZone('door_' .. name, door(name), Lang:t('menu.house_options'), function()
            ClosestHouse = name
            entranceMenu()
        end, doorZones)
    end
end

local function pointCoords(kind)
    local p = Interior and Interior.data.points[kind]
    return p and v3(p)
end

local function openStash()
    TriggerServerEvent('InteractSound_SV:PlayOnSource', 'StashOpen', 0.4)
    TriggerServerEvent('qb-houses:server:openStash', CurrentHouse)
end

local function openOutfits()
    if not Core.Functions.TriggerCallback('vanta-houses:server:UsePoint', 'outfit') then return end
    TriggerServerEvent('InteractSound_SV:PlayOnSource', 'Clothes1', 0.4)
    TriggerEvent(GetResourceState('vanta-clothing') == 'started' and 'vanta-clothing:client:openOutfitMenu' or 'qb-clothing:client:openOutfitMenu')
end

local function logout() TriggerServerEvent('qb-houses:server:LogoutLocation') end

function addPoints()
    clearPoints()
    if not Interior then return end
    addZone('exit', exitPoint(), Lang:t('menu.exit_door'), exitMenu, pointZones)
    if not HasHouseKey then return end
    local stash, outfit, out = pointCoords('stash'), pointCoords('outfit'), pointCoords('logout')
    if stash then addZone('stash', stash, Lang:t('menu.open_stash'), openStash, pointZones) end
    if outfit then addZone('outfit', outfit, Lang:t('menu.change_outfit'), openOutfits, pointZones) end
    if out then addZone('logout', out, Lang:t('menu.change_character'), logout, pointZones) end
end

-- ── Front door camera ──────────────────────────────────────────────────────

function FrontDoorCam()
    local name = CurrentHouse
    local d = Houses[name] and Houses[name].coords.enter
    if not d or FrontCam then return end
    DoScreenFadeOut(150)
    Wait(500)
    local cam = CreateCamWithParams('DEFAULT_SCRIPTED_CAMERA', d.x, d.y, d.z + 0.5, 0.0, 0.0, (d.h or 0.0) - 180.0, 80.0, false, 0)
    SetCamActive(cam, true)
    RenderScriptCams(true, true, 500, true, true)
    TriggerEvent('qb-weathersync:client:EnableSync') -- the street outside has the real weather
    FrontCam = true
    FreezeEntityPosition(PlayerPedId(), true)
    Wait(500)
    DoScreenFadeIn(150)
    Util.Ui('frontcam', { show = true, label = Houses[name].adress })
    CreateThread(function()
        while FrontCam do
            SetTimecycleModifier('scanline_cam_cheap')
            SetTimecycleModifierStrength(1.0)
            local rot = GetCamRot(cam, 2)
            if IsControlPressed(0, 32) and rot.x <= 0.0 then SetCamRot(cam, rot.x + 0.7, 0.0, rot.z, 2) end
            if IsControlPressed(0, 33) and rot.x >= -50.0 then SetCamRot(cam, rot.x - 0.7, 0.0, rot.z, 2) end
            if IsControlPressed(0, 34) then SetCamRot(cam, rot.x, 0.0, rot.z + 0.7, 2) end
            if IsControlPressed(0, 35) then SetCamRot(cam, rot.x, 0.0, rot.z - 0.7, 2) end
            if IsControlJustPressed(1, 194) then -- Backspace
                DoScreenFadeOut(150)
                Util.Ui('frontcam', { show = false })
                Wait(500)
                RenderScriptCams(false, true, 500, true, true)
                SetCamActive(cam, false)
                DestroyCam(cam, true)
                ClearTimecycleModifier()
                FreezeEntityPosition(PlayerPedId(), false)
                TriggerEvent('qb-weathersync:client:DisableSync')
                FrontCam = false
                Wait(500)
                DoScreenFadeIn(150)
            end
            Wait(0)
        end
    end)
end

-- ── Blips ──────────────────────────────────────────────────────────────────

local function blip(coords, text, list)
    local b = AddBlipForCoord(coords.x, coords.y, coords.z)
    SetBlipSprite(b, 40)
    SetBlipDisplay(b, 4)
    SetBlipScale(b, 0.65)
    SetBlipAsShortRange(b, true)
    SetBlipColour(b, 3)
    BeginTextCommandSetBlipName('STRING')
    AddTextComponentSubstringPlayerName(text)
    EndTextCommandSetBlipName(b)
    list[#list + 1] = b
end

local function setupOwnedBlips()
    for _, b in ipairs(OwnedBlips) do RemoveBlip(b) end
    OwnedBlips = {}
    for _, name in ipairs(Core.Functions.TriggerCallback('qb-houses:server:getOwnedHouses') or {}) do
        local h = Houses[name]
        if h then blip(h.coords.enter, h.adress, OwnedBlips) end
    end
end

local function setupUnownedBlips()
    for _, b in ipairs(UnownedBlips) do RemoveBlip(b) end
    UnownedBlips = {}
    if not Config.UnownedBlips then return end
    for _, h in pairs(Houses) do
        if not h.owned then blip(h.coords.enter, Lang:t('info.house_for_sale'), UnownedBlips) end
    end
end

-- ── Events from the server ─────────────────────────────────────────────────

RegisterNetEvent('qb-houses:client:setHouseConfig', function(list)
    if type(list) ~= 'table' then return end
    Houses = list
    Config.Houses = list -- other qb scripts read Config.Houses from this resource
    refreshDoors()
    setupUnownedBlips()
end)

RegisterNetEvent('qb-houses:client:lockHouse', function(locked, name)
    if Houses[name] then Houses[name].locked = locked end
end)

RegisterNetEvent('qb-houses:client:SetHouseRammed', function(rammed, name)
    if Houses[name] then Houses[name].IsRammed = rammed end
end)

RegisterNetEvent('qb-houses:client:refreshHouse', function() ClosestHouse = nil SetClosestHouse() end)
RegisterNetEvent('qb-houses:client:SetClosestHouse', function() ClosestHouse = nil SetClosestHouse() end)
RegisterNetEvent('qb-houses:client:setupHouseBlips', function() CreateThread(setupOwnedBlips) end)
RegisterNetEvent('qb-houses:client:setupHouseBlips2', setupUnownedBlips)
RegisterNetEvent('qb-houses:client:refreshBlips', setupUnownedBlips)
RegisterNetEvent('qb-houses:client:createBlip', function(coords)
    if Config.UnownedBlips and coords then blip(coords, Lang:t('info.house_for_sale'), UnownedBlips) end
end)

RegisterNetEvent('vanta-houses:client:SetDecorations', function(name, list)
    if IsInside and CurrentHouse == name then
        Interior.data.decorations = list
        Decor.Render(list)
    end
end)

RegisterNetEvent('qb-houses:client:refreshLocations', function(name, location, kind)
    if not IsInside or CurrentHouse ~= name then return end
    local key = ({ 'stash', 'outfit', 'logout' })[kind]
    local ok, p = pcall(json.decode, location)
    if key and ok and p then
        Interior.data.points[key] = p
        addPoints()
    end
end)

RegisterNetEvent('qb-houses:client:RingDoor', function(player, name)
    if IsInside and CurrentHouse == name then
        CurrentDoorBell = player
        TriggerServerEvent('InteractSound_SV:PlayOnSource', 'doorbell', 0.1)
        Util.Notify(Lang:t('info.door_ringing'))
    end
end)

RegisterNetEvent('qb-houses:client:AnswerDoorbell', function()
    if not IsInside or CurrentDoorBell == 0 then return Util.Notify(Lang:t('error.nobody_at_door')) end
    TriggerServerEvent('qb-houses:server:OpenDoor', CurrentDoorBell, CurrentHouse)
    CurrentDoorBell = 0
end)

-- someone inside let us in
RegisterNetEvent('qb-houses:client:SpawnInApartment', function(name) CreateThread(function() enter(name, 'invite') end) end)

-- character select (last location) and spawn selection (vanta-multicharacter / vanta-spawn)
RegisterNetEvent('qb-houses:client:LastLocationHouse', function(name) CreateThread(function() enter(name, 'last') end) end)
RegisterNetEvent('qb-houses:client:enterOwnedHouse', function(name) CreateThread(function() enter(name, 'spawn') end) end)

RegisterNetEvent('qb-houses:client:viewHouse', function(price, broker, bank, taxes, firstname, lastname, name, total)
    local h = Houses[name or ClosestHouse]
    if not h then return end
    local cam = h.coords.cam or h.coords.enter
    ViewCam = CreateCamWithParams('DEFAULT_SCRIPTED_CAMERA', cam.x, cam.y, cam.z, cam.yaw or -10.0, 0.0, cam.h or 0.0, 80.0, false, 0)
    SetCamActive(ViewCam, true)
    RenderScriptCams(true, true, 500, true, true)
    ContractHouse = name or ClosestHouse
    SetNuiFocus(true, true)
    Util.Ui('contract', {
        show = true, firstname = firstname, lastname = lastname, street = h.adress,
        houseprice = price, brokerfee = broker, bankfee = bank, taxes = taxes,
        totalprice = total or (price + broker + bank + taxes),
    })
end)

local function closeContract()
    SetNuiFocus(false, false)
    Util.Ui('contract', { show = false })
    if ViewCam then
        RenderScriptCams(false, true, 500, true, true)
        DestroyCam(ViewCam, true)
        ViewCam = nil
    end
end

RegisterNUICallback('buy', function(_, cb)
    cb('ok')
    closeContract()
    if ContractHouse then TriggerServerEvent('qb-houses:server:buyHouse', ContractHouse) end
end)
RegisterNUICallback('exit', function(_, cb) closeContract() cb('ok') end)

RegisterNetEvent('qb-houses:client:sellHouse', function()
    if ClosestHouse then TriggerServerEvent('qb-houses:server:viewHouse', ClosestHouse) end
end)

-- ── Radial menu / command events (qb-houses names) ─────────────────────────

RegisterNetEvent('qb-houses:client:EnterHouse', function() enter(ClosestHouse) end)
RegisterNetEvent('qb-houses:client:ExitOwnedHouse', function() leave() end)
RegisterNetEvent('qb-houses:client:FrontDoorCam', function() if IsInside then FrontDoorCam() end end)
RegisterNetEvent('qb-houses:client:RequestRing', function()
    if ClosestHouse then TriggerServerEvent('qb-houses:server:RingDoor', ClosestHouse) end
end)
RegisterNetEvent('qb-houses:client:toggleDoorlock', function()
    local name = IsInside and CurrentHouse or ClosestHouse
    if name then TriggerServerEvent('vanta-houses:server:ToggleLock', name) else Util.Notify(Lang:t('error.no_door'), 'error') end
end)

RegisterNetEvent('qb-houses:client:giveHouseKey', function()
    local name = IsInside and CurrentHouse or ClosestHouse
    local _, serverId = Util.ClosestPlayer(Config.GiveKeyDistance)
    if not name then return Util.Notify(Lang:t('error.no_house'), 'error') end
    if not serverId then return Util.Notify(Lang:t('error.no_one_near'), 'error') end
    TriggerServerEvent('qb-houses:server:giveHouseKey', serverId, name)
end)

RegisterNetEvent('qb-houses:client:removeHouseKey', function()
    local name = IsInside and CurrentHouse or ClosestHouse
    if not name then return Util.Notify(Lang:t('error.no_door'), 'error') end
    local holders = Core.Functions.TriggerCallback('qb-houses:server:getHouseKeyHolders', name)
    if not holders then return Util.Notify(Lang:t('error.not_owner'), 'error') end
    if #holders == 0 then return Util.Notify(Lang:t('error.no_key_holders'), 'error') end
    local items = {}
    for _, h in ipairs(holders) do
        items[#items + 1] = {
            label = h.firstname .. ' ' .. h.lastname, sub = Lang:t('menu.remove_key'),
            action = function() TriggerServerEvent('qb-houses:server:removeHouseKey', name, h) end,
        }
    end
    openMenu(Lang:t('menu.key_holders'), items)
end)

RegisterNetEvent('qb-houses:client:setLocation', function(cData)
    if not IsInside then return Util.Notify(Lang:t('error.not_in_house'), 'error') end
    local kind = ({ setstash = 1, setoutift = 2, setoutfit = 2, setlogout = 3 })[type(cData) == 'table' and cData.id or '']
    if kind then TriggerServerEvent('qb-houses:server:setLocation', nil, CurrentHouse, kind) end
end)

RegisterNetEvent('qb-houses:client:ResetHouse', function() TriggerServerEvent('vanta-houses:server:PoliceLock') end)

-- /createhouse: the server asks for the street name (only the client can look it up)
RegisterNetEvent('qb-houses:client:createHouses', function()
    local pos = GetEntityCoords(PlayerPedId())
    local s1 = GetStreetNameAtCoord(pos.x, pos.y, pos.z)
    TriggerServerEvent('qb-houses:server:addNewHouse', (GetStreetNameFromHashKey(s1):gsub('%-', ' ')))
end)
RegisterNetEvent('qb-houses:client:addGarage', function() TriggerServerEvent('qb-houses:server:addGarage') end)

-- ── Police stormram (the server times it and rolls the chance) ─────────────

RegisterNetEvent('vanta-houses:client:RamStart', function(_, duration)
    Util.Progress({
        name = 'house_ram', label = Lang:t('info.ramming'), duration = duration, disableMovement = true,
        anim = { dict = 'missheistfbi3b_ig7', clip = 'lift_fibagent_loop', flags = 1 },
    }, function() TriggerServerEvent('vanta-houses:server:RamFinish', true) end,
       function() TriggerServerEvent('vanta-houses:server:RamFinish', false) end)
end)
RegisterNetEvent('qb-houses:client:HomeInvasion', function() end) -- the item now starts it on the server

-- ── Logging out at the logout point ────────────────────────────────────────

RegisterNetEvent('vanta-houses:client:LoggingOut', function()
    DoScreenFadeOut(250)
    despawn(function()
        TriggerEvent('qb-weathersync:client:EnableSync')
        Interior, CurrentHouse, IsInside = nil, nil, false
    end)
end)

-- ── Player lifecycle and loops ─────────────────────────────────────────────

local function loaded()
    TriggerServerEvent('qb-houses:server:setHouses')
    CreateThread(setupOwnedBlips)
end

RegisterNetEvent('Vanta:Client:OnPlayerLoaded', loaded)

RegisterNetEvent('Vanta:Client:OnPlayerUnload', function()
    if IsInside then despawn() end
    Interior, CurrentHouse, ClosestHouse, IsInside, HasHouseKey = nil, nil, nil, false, false
    for _, b in ipairs(OwnedBlips) do RemoveBlip(b) end
    OwnedBlips = {}
end)

AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    if IsInside and Interior then
        Decor.Clear()
        local d = Interior.data.enter
        SetEntityCoords(PlayerPedId(), d.x, d.y, d.z, false, false, false, false)
        TriggerEvent('qb-weathersync:client:EnableSync')
    end
    clearPoints()
end)

CreateThread(function()
    if Config.UseTarget then
        while GetResourceState('vanta-target') ~= 'started' do Wait(100) end
    end
    while not LocalPlayer.state.isLoggedIn do Wait(500) end
    loaded()
    while true do
        if not IsInside then SetClosestHouse() end
        Wait(1000)
    end
end)

-- [E] prompts when vanta-target isn't used
if not Config.UseTarget then
    CreateThread(function()
        while true do
            local sleep = 500
            if ActiveZone then
                sleep = 0
                if IsControlJustPressed(0, 38) then
                    exports['vanta-core']:HideText()
                    CreateThread(ActiveZone.data.use)
                    Wait(500)
                end
            end
            Wait(sleep)
        end
    end)
end

exports('isNearHouses', function()
    return ClosestHouse ~= nil and HasHouseKey and #(GetEntityCoords(PlayerPedId()) - door(ClosestHouse)) <= 1.5
end)

RegisterCommand('getoffset', function()
    if not IsInside then return end
    local d = GetEntityCoords(PlayerPedId()) - Interior.origin
    print(('X: %.3f Y: %.3f Z: %.3f'):format(d.x, d.y, d.z))
end, false)
