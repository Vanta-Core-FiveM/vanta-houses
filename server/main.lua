-- vanta-houses server. It owns every house: who owns it, who has keys, whether the door is unlocked or rammed,
-- who is inside, and where the stash / wardrobe / logout points and furniture are. Clients only ask, and each
-- request is checked here against the server's own house list and the player's real position:
--   * entering: owner or key holder (or an unlocked / rammed door, or an invite from inside) at the front door
--   * stash, wardrobe, logout, decorating: inside the house (by position) with keys, at the point
--   * buying: at the door, price from the server; keys: only the owner, only to someone next to them
-- The qb-houses event, callback and export names other resources use are kept and go through the same checks.

Core = exports['vanta-core']:GetCoreObject()

local H = {}
VantaHouses = H -- for the tests

local Houses = {}   -- [name] = { name, label, coords = { enter, cam }, price, tier, garage, owned }
local Owners = {}   -- [name] = { citizenid, license, keyholders = { cid... }, decorations = { ... }, stash, outfit, logout }
local Unlocked = {} -- [name] = true: the owner or a key holder unlocked the front door
local Rammed = {}   -- [name] = true: police broke the door open
local Inside = {}   -- [src] = house name, set only by a successful enter
local Rings = {}    -- [name] = { [src] = seconds }: who rang the bell and when
local Invites = {}  -- [src] = { house, at }: let in by someone inside
local Spawned = {}  -- [src] = { at, used }: a character just loaded and may spawn straight into their house
local Pending = {}  -- [src] = { house, startedAt, duration }: a stormram in progress
local Creating = {} -- [src] = { price, tier, at }: /createhouse waiting for the street name from the client
local Buying = {}   -- [name] = true while a purchase is being written
local lastAt = {}   -- [src] = { [kind] = ms } rate limits

local function now() return GetGameTimer() end
local function seconds() return os.time() end

local function notify(src, key, kind, subs)
    Core.Functions.Notify(src, Lang:t(key, subs), kind or 'primary')
end

local function rate(src, kind, ms)
    lastAt[src] = lastAt[src] or {}
    local last = lastAt[src][kind]
    if last and now() - last < ms then return false end
    lastAt[src][kind] = now()
    return true
end

local function inventory() return exports[Core.Config.Integrations.Inventory or 'vanta-inventory'] end

local function decode(s)
    if type(s) ~= 'string' or s == '' then return nil end
    local ok, v = pcall(json.decode, s)
    return ok and v or nil
end

local function num(v)
    v = tonumber(v)
    if not v or v ~= v or v == math.huge or v == -math.huge then return nil end
    return v
end

local function vec(t)
    if type(t) ~= 'table' and type(t) ~= 'vector3' and type(t) ~= 'vector4' then return nil end
    local x, y, z = num(t.x), num(t.y), num(t.z)
    if not (x and y and z) then return nil end
    return vector3(x, y, z)
end

local function coordsOf(src)
    local ped = GetPlayerPed(src)
    if not ped or ped == 0 then return nil end
    return GetEntityCoords(ped)
end

local function dist(a, b) return #(vector3(a.x, a.y, a.z) - vector3(b.x, b.y, b.z)) end

-- ── Houses and access ──────────────────────────────────────────────────────

function H.Door(name)
    local h = Houses[name]
    return h and vec(h.coords.enter)
end

--- Where the house's shell is spawned (under the front door).
function H.Origin(name)
    local door = H.Door(name)
    return door and vector3(door.x, door.y, door.z - Config.MinZOffset)
end

--- Is this position inside the house's shell?
function H.PointInside(name, p)
    local o = H.Origin(name)
    if not o or not p then return false end
    local dx, dy = p.x - o.x, p.y - o.y
    if math.sqrt(dx * dx + dy * dy) > Config.Inside.radius then return false end
    return p.z >= o.z - Config.Inside.below and p.z <= o.z + Config.Inside.above
end

--- Inside this house: entered through the server and standing in the shell right now.
function H.InHouse(src, name)
    return Inside[src] == name and H.PointInside(name, coordsOf(src))
end

function H.AtDoor(src, name, maxDist)
    local door, here = H.Door(name), coordsOf(src)
    return door ~= nil and here ~= nil and dist(door, here) <= (maxDist or Config.DoorDistance)
end

--- qb-houses's export: the owner (license and citizen id) or a key holder (citizen id).
function H.HasKey(identifier, cid, name)
    local o = Owners[name]
    if not o or not cid then return false end
    if o.citizenid == cid and (identifier == nil or o.license == nil or o.license == identifier) then return true end
    for _, holder in ipairs(o.keyholders) do
        if holder == cid then return true end
    end
    return false
end

local function access(Player, name)
    return Player ~= nil and H.HasKey(Player.PlayerData.license, Player.PlayerData.citizenid, name)
end

local function isOwner(Player, name)
    local o = Owners[name]
    return Player ~= nil and o ~= nil and o.citizenid == Player.PlayerData.citizenid
end

local function isJob(Player, job, needDuty)
    local j = Player and Player.PlayerData.job or {}
    if j.name ~= job and j.type ~= job then return false end
    return not needDuty or j.onduty == true
end

local function isRealEstate(Player) return isJob(Player, Config.RealEstateJob, false) end

--- The house whose front door is closest to the player, within maxDist.
function H.NearestHouse(src, maxDist)
    local here = coordsOf(src)
    if not here then return nil end
    local best, bestDist
    for name in pairs(Houses) do
        local d = dist(H.Door(name), here)
        if d <= maxDist and (not bestDist or d < bestDist) then best, bestDist = name, d end
    end
    return best
end

local function playersInside(name)
    local list = {}
    for src, house in pairs(Inside) do
        if house == name then list[#list + 1] = src end
    end
    return list
end

-- What every client may know about the houses (qb-houses's setHouseConfig shape).
local function publicHouses()
    local list = {}
    for name, h in pairs(Houses) do
        list[name] = {
            coords = h.coords,
            owned = h.owned,
            price = h.price,
            locked = not (Unlocked[name] or Rammed[name]),
            adress = h.label,
            tier = h.tier,
            garage = h.garage or {},
            IsRammed = Rammed[name] == true,
            decorations = {},
        }
    end
    return list
end

local function broadcastHouses(target)
    TriggerClientEvent('qb-houses:client:setHouseConfig', target or -1, publicHouses())
end

local function sendLockState(name)
    TriggerClientEvent('qb-houses:client:lockHouse', -1, not (Unlocked[name] or Rammed[name]), name)
    TriggerClientEvent('qb-houses:client:SetHouseRammed', -1, Rammed[name] == true, name)
end

-- ── Furniture ──────────────────────────────────────────────────────────────

local FurnitureByModel = {}
for category, data in pairs(Config.Furniture) do
    for index, item in ipairs(data.items) do
        FurnitureByModel[item.object] = { category = category, index = index, price = item.price, label = item.label }
    end
end

--- Decorations as a list, keeping only allowed models with real numbers (old saves may hold anything).
local function cleanDecorations(raw)
    local list = {}
    for _, d in pairs(type(raw) == 'table' and raw or {}) do
        if type(d) == 'table' and FurnitureByModel[d.hashname] and num(d.x) and num(d.y) and num(d.z) then
            list[#list + 1] = {
                hashname = d.hashname,
                x = num(d.x), y = num(d.y), z = num(d.z),
                rotx = num(d.rotx) or 0.0, roty = num(d.roty) or 0.0, rotz = num(d.rotz) or 0.0,
                objectId = math.tointeger(num(d.objectId)) or (#list + 1),
            }
        end
    end
    -- object ids must be unique for editing
    local seen, nextId = {}, 0
    for _, d in ipairs(list) do nextId = math.max(nextId, d.objectId) end
    for _, d in ipairs(list) do
        if seen[d.objectId] then nextId = nextId + 1 d.objectId = nextId end
        seen[d.objectId] = true
    end
    return list
end

local function saveDecorations(name)
    MySQL.update('UPDATE player_houses SET decorations = ? WHERE house = ?', { json.encode(Owners[name].decorations), name })
    for _, src in ipairs(playersInside(name)) do
        TriggerClientEvent('vanta-houses:client:SetDecorations', src, name, Owners[name].decorations)
    end
end

local function rotation(r)
    if type(r) ~= 'table' and type(r) ~= 'vector3' then return 0.0, 0.0, 0.0 end
    local function clamp(v) v = num(v) or 0.0 return math.max(-360.0, math.min(360.0, v)) end
    return clamp(r.x), clamp(r.y), clamp(r.z)
end

--- Decorating: inside the house, with keys.
local function decoratingHouse(src)
    local name = Inside[src]
    local Player = Core.Functions.GetPlayer(src)
    if not name or not Owners[name] or not access(Player, name) or not H.InHouse(src, name) then return nil end
    return name, Player
end

function H.PlaceFurniture(src, category, index, pos, rot)
    local name, Player = decoratingHouse(src)
    if not name then return false, 'not_in_house' end
    local cat = type(category) == 'string' and Config.Furniture[category]
    local item = cat and cat.items[math.tointeger(num(index) or 0) or 0]
    if not item then return false, 'invalid_object' end
    local p = vec(pos)
    if not p or not H.PointInside(name, p) then return false, 'out_range' end
    local o = Owners[name]
    if #o.decorations >= Config.MaxDecorations then return false, 'too_many_objects' end
    if not Player.Functions.RemoveMoney('bank', item.price, 'house-furniture') then return false, 'not_enough_money' end
    local nextId = 0
    for _, d in ipairs(o.decorations) do nextId = math.max(nextId, d.objectId) end
    local rx, ry, rz = rotation(rot)
    o.decorations[#o.decorations + 1] = { hashname = item.object, x = p.x, y = p.y, z = p.z, rotx = rx, roty = ry, rotz = rz, objectId = nextId + 1 }
    saveDecorations(name)
    return true
end

local function findDecoration(name, objectId)
    objectId = math.tointeger(num(objectId) or 0)
    for i, d in ipairs(Owners[name].decorations) do
        if d.objectId == objectId then return i, d end
    end
end

function H.MoveFurniture(src, objectId, pos, rot)
    local name = decoratingHouse(src)
    if not name then return false, 'not_in_house' end
    local _, d = findDecoration(name, objectId)
    local p = vec(pos)
    if not d then return false, 'invalid_object' end
    if not p or not H.PointInside(name, p) then return false, 'out_range' end
    d.x, d.y, d.z = p.x, p.y, p.z
    d.rotx, d.roty, d.rotz = rotation(rot)
    saveDecorations(name)
    return true
end

function H.RemoveFurniture(src, objectId)
    local name = decoratingHouse(src)
    if not name then return false, 'not_in_house' end
    local i = findDecoration(name, objectId)
    if not i then return false, 'invalid_object' end
    table.remove(Owners[name].decorations, i)
    saveDecorations(name)
    return true
end

-- ── Loading ────────────────────────────────────────────────────────────────

local function addHouseRow(v)
    local coords = decode(v.coords)
    if not coords or not vec(coords.enter) then return end
    local garage = decode(v.garage)
    Houses[v.name] = {
        name = v.name,
        label = v.label or v.name,
        coords = coords,
        price = math.tointeger(num(v.price) or 0) or 0,
        tier = math.tointeger(num(v.tier) or 1) or 1,
        garage = (garage and num(garage.x) and (num(garage.x) ~= 0 or num(garage.y) ~= 0)) and garage or nil,
        owned = tonumber(v.owned) == 1,
    }
end

local function addOwnerRow(v)
    local holders = decode(v.keyholders)
    local list = {}
    for _, cid in pairs(type(holders) == 'table' and holders or {}) do
        if type(cid) == 'string' then list[#list + 1] = cid end
    end
    Owners[v.house] = {
        citizenid = v.citizenid,
        license = v.identifier,
        keyholders = list,
        decorations = cleanDecorations(decode(v.decorations)),
        stash = vec(decode(v.stash)),
        outfit = vec(decode(v.outfit)),
        logout = vec(decode(v.logout)),
    }
    if Houses[v.house] then Houses[v.house].owned = true end
end

function H.Load()
    for _, v in ipairs(MySQL.query.await('SELECT * FROM houselocations') or {}) do addHouseRow(v) end
    for _, v in ipairs(MySQL.query.await('SELECT * FROM player_houses') or {}) do addOwnerRow(v) end
    local garages = {}
    for name, h in pairs(Houses) do
        if h.garage then garages[name] = { label = h.label, takeVehicle = h.garage } end
    end
    TriggerClientEvent('qb-garages:client:houseGarageConfig', -1, garages)
    broadcastHouses()
end

CreateThread(function()
    local ok, err = exports['vanta-core']:ExecuteSqlFile(GetCurrentResourceName(), 'vanta-houses.sql')
    if not ok then print(('^1vanta-houses: database setup failed: %s^0'):format(tostring(err))) return end
    H.Load()
end)

-- ── Inside metadata (where a character respawns after logging out) ─────────

local function setInsideMeta(Player, house)
    local meta = Player.PlayerData.metadata['inside'] or {}
    meta.apartment = meta.apartment or {}
    meta.house = house
    if house then
        meta.apartment.apartmentType = nil
        meta.apartment.apartmentId = nil
    end
    Player.Functions.SetMetaData('inside', meta)
end

-- ── Entering and leaving ───────────────────────────────────────────────────

--- What a client needs to build the interior it was let into.
local function interiorData(name, Player)
    local h, o = Houses[name], Owners[name]
    local tier = Config.Tiers[h.tier] or Config.Tiers[1]
    return {
        house = name,
        label = h.label,
        shell = tier.shell,
        enter = h.coords.enter,
        offset = Config.MinZOffset,
        decorations = o and o.decorations or {},
        points = { stash = o and o.stash, outfit = o and o.outfit, logout = o and o.logout },
        hasKey = access(Player, name),
        isOwner = isOwner(Player, name),
        owned = h.owned,
    }
end

--- mode: nil (the front door), 'invite' (someone inside opened the door), 'spawn' (picked the house at
--- character select) or 'last' (logged out inside it).
function H.Enter(src, name, mode)
    local Player = Core.Functions.GetPlayer(src)
    local h = type(name) == 'string' and Houses[name]
    if not Player or not h then return nil, 'no_house' end
    if (Player.PlayerData.metadata.injail or 0) > 0 then return nil, 'no_house' end
    local hasAccess = access(Player, name)
    local allowed = false

    if mode == 'spawn' or mode == 'last' then
        -- Only once, right after the character loaded, and only into a house you have keys to.
        local s = Spawned[src]
        local fresh = s and not s.used and seconds() - s.at <= Config.SpawnWindow
        local meta = Player.PlayerData.metadata.inside or {}
        if fresh and hasAccess and (mode == 'spawn' or meta.house == name) then
            allowed = true
            s.used = true
        end
    elseif mode == 'invite' then
        local inv = Invites[src]
        Invites[src] = nil
        allowed = inv ~= nil and inv.house == name and seconds() - inv.at <= Config.RingAnswerTime
            and H.AtDoor(src, name, Config.DoorDistance * 2)
    else
        if not H.AtDoor(src, name) then return nil, 'no_door' end
        if not h.owned then
            allowed = isRealEstate(Player) -- showing a house for sale
        else
            allowed = hasAccess or Unlocked[name] == true or Rammed[name] == true
        end
    end
    if not allowed then return nil, 'locked' end

    Inside[src] = name
    setInsideMeta(Player, name)
    return interiorData(name, Player)
end

function H.Leave(src)
    local name = Inside[src]
    Inside[src] = nil
    local Player = Core.Functions.GetPlayer(src)
    if Player and (Player.PlayerData.metadata.inside or {}).house then setInsideMeta(Player, nil) end
    return name
end

Core.Functions.CreateCallback('vanta-houses:server:Enter', function(source, cb, name, mode)
    local src = source
    if not rate(src, 'enter', 1000) then return cb(nil, 'wait') end
    if mode ~= nil and mode ~= 'invite' and mode ~= 'spawn' and mode ~= 'last' then mode = nil end
    local data, reason = H.Enter(src, name, mode)
    if not data and (mode == 'spawn' or mode == 'last') and Houses[name] then
        -- couldn't spawn inside: put them at the front door instead
        return cb(nil, reason, Houses[name].coords.enter)
    end
    cb(data, reason)
end)

RegisterNetEvent('vanta-houses:server:Leave', function()
    local name = H.Leave(source)
    if name then TriggerClientEvent('qb-houses:client:LeftHouse', source, name) end
end)

-- qb-houses let the client write this, so anyone could mark themselves as inside any house and be spawned
-- in it on their next login. Now the server sets it on enter and leave; the client may only clear it while
-- the server doesn't have them inside a house (character select and spawn do this).
RegisterNetEvent('qb-houses:server:SetInsideMeta', function(_, bool)
    local src = source
    if bool or Inside[src] then return end
    local Player = Core.Functions.GetPlayer(src)
    if Player and (Player.PlayerData.metadata.inside or {}).house then setInsideMeta(Player, nil) end
end)

-- ── Stash, wardrobe, logout ────────────────────────────────────────────────

--- Inside the house with keys, at the point (kind = 'stash' | 'outfit' | 'logout').
function H.AtPoint(src, kind)
    local name = Inside[src]
    local Player = Core.Functions.GetPlayer(src)
    if not name or not access(Player, name) or not H.InHouse(src, name) then return nil end
    local point = Owners[name] and Owners[name][kind]
    local here = coordsOf(src)
    if not point or not here or dist(point, here) > Config.PointDistance then return nil end
    return name, Player
end

function H.OpenStash(src, requested)
    local name = H.AtPoint(src, 'stash')
    if not name or (requested ~= nil and requested ~= name) then return false end
    local h = Houses[name]
    local size = Config.StashWeights[h.tier] or Config.StashDefault
    inventory():OpenInventory(src, name, { maxweight = size.maxweight, slots = size.slots, label = h.label })
    return true
end

RegisterNetEvent('qb-houses:server:openStash', function(house)
    H.OpenStash(source, house)
end)

Core.Functions.CreateCallback('vanta-houses:server:UsePoint', function(source, cb, kind)
    cb(kind == 'outfit' and H.AtPoint(source, 'outfit') ~= nil)
end)

function H.Logout(src)
    local name = H.AtPoint(src, 'logout')
    if not name then return false end
    -- the inside metadata stays set, so the character comes back in this house
    TriggerClientEvent('vanta-houses:client:LoggingOut', src)
    Inside[src] = nil
    SetTimeout(1000, function()
        if not Core.Functions.GetPlayer(src) then return end
        Core.Player.Logout(src)
        TriggerClientEvent('vanta-multicharacter:client:chooseChar', src)
    end)
    return true
end

RegisterNetEvent('qb-houses:server:LogoutLocation', function()
    H.Logout(source)
end)

--- Moves the stash (1), wardrobe (2) or logout (3) point to where the player stands. The position is the
--- server's, not one the client sends.
function H.SetLocation(src, kind)
    local name = Inside[src]
    local Player = Core.Functions.GetPlayer(src)
    local column = ({ 'stash', 'outfit', 'logout' })[kind]
    if not column or not name or not Owners[name] or not access(Player, name) or not H.InHouse(src, name) then return false end
    local p = coordsOf(src)
    local point = { x = p.x, y = p.y, z = p.z }
    Owners[name][column] = vector3(p.x, p.y, p.z)
    MySQL.update(('UPDATE player_houses SET %s = ? WHERE house = ?'):format(column), { json.encode(point), name })
    for _, sid in ipairs(playersInside(name)) do
        TriggerClientEvent('qb-houses:client:refreshLocations', sid, name, json.encode(point), kind)
    end
    return true
end

RegisterNetEvent('qb-houses:server:setLocation', function(_, _, kind)
    local src = source
    if not rate(src, 'location', 1000) then return end
    if H.SetLocation(src, math.tointeger(num(kind) or 0)) then
        notify(src, 'success.location_set', 'success')
    else
        notify(src, 'error.not_in_house', 'error')
    end
end)

-- ── Decorating ─────────────────────────────────────────────────────────────

Core.Functions.CreateCallback('vanta-houses:server:CanDecorate', function(source, cb)
    cb(decoratingHouse(source) ~= nil)
end)

Core.Functions.CreateCallback('vanta-houses:server:PlaceFurniture', function(source, cb, category, index, pos, rot)
    if not rate(source, 'furniture', 500) then return cb(false, 'wait') end
    local ok, reason = H.PlaceFurniture(source, category, index, pos, rot)
    if not ok then notify(source, 'error.' .. reason, 'error') end
    cb(ok, reason)
end)

Core.Functions.CreateCallback('vanta-houses:server:MoveFurniture', function(source, cb, objectId, pos, rot)
    if not rate(source, 'furniture', 500) then return cb(false, 'wait') end
    local ok, reason = H.MoveFurniture(source, objectId, pos, rot)
    if not ok then notify(source, 'error.' .. reason, 'error') end
    cb(ok, reason)
end)

Core.Functions.CreateCallback('vanta-houses:server:RemoveFurniture', function(source, cb, objectId)
    if not rate(source, 'furniture', 500) then return cb(false, 'wait') end
    cb(H.RemoveFurniture(source, objectId))
end)

-- qb-houses saved whatever list of objects a client sent, for any house, and charged a price the client chose.
RegisterNetEvent('qb-houses:server:savedecorations', function() end)
Core.Functions.CreateCallback('qb-houses:server:buyFurniture', function(_, cb) cb(false) end)

-- ── Buying ─────────────────────────────────────────────────────────────────

function H.Total(price)
    local f = Config.Fees
    return math.ceil(price * (1 + (f.broker + f.bank + f.taxes) / 100))
end

function H.View(src, name)
    local h = Houses[name]
    local Player = Core.Functions.GetPlayer(src)
    if not h or not Player or h.owned or not H.AtDoor(src, name) then return false end
    local p, f = h.price, Config.Fees
    TriggerClientEvent('qb-houses:client:viewHouse', src, p, p * f.broker / 100, p * f.bank / 100, p * f.taxes / 100,
        Player.PlayerData.charinfo.firstname, Player.PlayerData.charinfo.lastname, name, H.Total(p))
    return true
end

RegisterNetEvent('qb-houses:server:viewHouse', function(name)
    H.View(source, name)
end)

function H.Buy(src, name)
    local h = type(name) == 'string' and Houses[name]
    local Player = Core.Functions.GetPlayer(src)
    if not h or not Player then return false end
    if h.owned or Buying[name] then notify(src, 'error.already_owned', 'error') return false end
    if not H.AtDoor(src, name) then notify(src, 'error.no_door', 'error') return false end
    Buying[name] = true
    -- the database is the last word (another server process or an old qb-houses row)
    local taken = MySQL.scalar.await('SELECT 1 FROM player_houses WHERE house = ? LIMIT 1', { name })
    if taken or h.owned then
        Buying[name] = nil
        notify(src, 'error.already_owned', 'error')
        return false
    end
    local total = H.Total(h.price)
    if not Player.Functions.RemoveMoney('bank', total, 'bought-house') then
        Buying[name] = nil
        notify(src, 'error.not_enough_money', 'error')
        return false
    end
    local cid, license = Player.PlayerData.citizenid, Player.PlayerData.license
    h.owned = true
    Owners[name] = { citizenid = cid, license = license, keyholders = { cid }, decorations = {} }
    Buying[name] = nil
    MySQL.insert('INSERT INTO player_houses (house, identifier, citizenid, keyholders) VALUES (?, ?, ?, ?)', { name, license, cid, json.encode({ cid }) })
    MySQL.update('UPDATE houselocations SET owned = ? WHERE name = ?', { 1, name })
    if GetResourceState('vanta-banking') == 'started' then
        local c = Config.Commission
        local cut = math.floor(total * math.random(c.min, c.max) / 100)
        if cut > 0 then exports['vanta-banking']:AddMoney(Config.RealEstateJob, cut, 'House sale: ' .. h.label) end
    end
    TriggerEvent(Core.Config.Integrations.LogEvent, 'house', Lang:t('log.house_purchased'), 'green',
        Lang:t('log.house_purchased_by', { house = h.label, price = total, firstname = Player.PlayerData.charinfo.firstname, lastname = Player.PlayerData.charinfo.lastname }))
    notify(src, 'success.house_purchased', 'success')
    broadcastHouses()
    TriggerClientEvent('qb-houses:client:SetClosestHouse', src)
    TriggerClientEvent('qb-houses:client:setupHouseBlips', src)
    if Config.UnownedBlips then TriggerClientEvent('qb-houses:client:refreshBlips', -1) end
    return true
end

RegisterNetEvent('qb-houses:server:buyHouse', function(name)
    local src = source
    if not rate(src, 'buy', 2000) then return end
    H.Buy(src, name)
end)

-- ── Keys ───────────────────────────────────────────────────────────────────

function H.GiveKey(src, target, name)
    local Player = Core.Functions.GetPlayer(src)
    target = math.tointeger(num(target) or 0)
    local Target = target and target ~= src and Core.Functions.GetPlayer(target)
    if not Player or not Target or type(name) ~= 'string' or not Owners[name] then return false end
    if not isOwner(Player, name) then notify(src, 'error.not_owner', 'error') return false end
    -- at the house (front door or inside), next to the person getting the key
    if not (H.AtDoor(src, name, Config.KeyDistance) or H.InHouse(src, name)) then notify(src, 'error.no_door', 'error') return false end
    local a, b = coordsOf(src), coordsOf(target)
    if not a or not b or dist(a, b) > Config.GiveKeyDistance then notify(src, 'error.no_one_near', 'error') return false end
    local o = Owners[name]
    local cid = Target.PlayerData.citizenid
    for _, holder in ipairs(o.keyholders) do
        if holder == cid then notify(src, 'error.already_keys', 'error') return false end
    end
    if #o.keyholders >= Config.MaxKeyHolders then notify(src, 'error.too_many_keys', 'error') return false end
    o.keyholders[#o.keyholders + 1] = cid
    MySQL.update('UPDATE player_houses SET keyholders = ? WHERE house = ?', { json.encode(o.keyholders), name })
    notify(target, 'success.recieved_key', 'success', { value = Houses[name].label })
    notify(src, 'success.gave_key', 'success')
    TriggerClientEvent('qb-houses:client:refreshHouse', target)
    TriggerClientEvent('qb-garages:client:setHouseGarage', target, name, true)
    return true
end

RegisterNetEvent('qb-houses:server:giveHouseKey', function(target, name)
    if not rate(source, 'key', 1000) then return end
    H.GiveKey(source, target, name)
end)

-- older qb-houses name with the arguments the other way round
RegisterNetEvent('qb-houses:server:giveKey', function(name, target)
    if not rate(source, 'key', 1000) then return end
    H.GiveKey(source, target, name)
end)

function H.RemoveKey(src, name, citizenData)
    local Player = Core.Functions.GetPlayer(src)
    if not Player or type(name) ~= 'string' or not Owners[name] then return false end
    if not isOwner(Player, name) then notify(src, 'error.not_owner', 'error') return false end
    local cid = type(citizenData) == 'table' and citizenData.citizenid
    local o = Owners[name]
    if type(cid) ~= 'string' or cid == o.citizenid then return false end
    local kept = {}
    for _, holder in ipairs(o.keyholders) do
        if holder ~= cid then kept[#kept + 1] = holder end
    end
    if #kept == #o.keyholders then return false end
    o.keyholders = kept
    MySQL.update('UPDATE player_houses SET keyholders = ? WHERE house = ?', { json.encode(kept), name })
    notify(src, 'error.remove_key_from', 'error', { firstname = tostring(citizenData.firstname or ''), lastname = tostring(citizenData.lastname or '') })
    local Holder = Core.Functions.GetPlayerByCitizenId(cid)
    if Holder then TriggerClientEvent('qb-houses:client:refreshHouse', Holder.PlayerData.source) end
    return true
end

RegisterNetEvent('qb-houses:server:removeHouseKey', function(name, citizenData)
    H.RemoveKey(source, name, citizenData)
end)

-- ── Front door: lock, doorbell, letting people in ──────────────────────────

--- Key holders lock or unlock the front door, at the door or from inside.
function H.SetLocked(src, name, locked)
    local Player = Core.Functions.GetPlayer(src)
    if type(name) ~= 'string' or not Owners[name] then return false end
    if not access(Player, name) then notify(src, 'error.no_keys', 'error') return false end
    if not (H.AtDoor(src, name) or H.InHouse(src, name)) then notify(src, 'error.no_door', 'error') return false end
    if locked == nil then locked = Unlocked[name] == true or Rammed[name] == true end
    Unlocked[name] = (not locked) or nil
    if locked then Rammed[name] = nil end
    sendLockState(name)
    notify(src, locked and 'error.locked' or 'success.unlocked', locked and 'error' or 'success')
    return true
end

RegisterNetEvent('vanta-houses:server:ToggleLock', function(name)
    if not rate(source, 'lock', 1000) then return end
    H.SetLocked(source, name, nil)
end)

-- qb-houses: anyone could lock or unlock any house from anywhere.
RegisterNetEvent('qb-houses:server:lockHouse', function(bool, name)
    if not rate(source, 'lock', 1000) then return end
    H.SetLocked(source, name, bool == true)
end)

function H.Ring(src, name)
    if type(name) ~= 'string' or not Houses[name] or not Houses[name].owned then return false end
    if not H.AtDoor(src, name) then notify(src, 'error.no_door', 'error') return false end
    if not rate(src, 'ring', Config.RingCooldown * 1000) then return false end
    Rings[name] = Rings[name] or {}
    Rings[name][src] = seconds()
    for _, sid in ipairs(playersInside(name)) do
        TriggerClientEvent('qb-houses:client:RingDoor', sid, src, name)
    end
    return true
end

RegisterNetEvent('qb-houses:server:RingDoor', function(name)
    H.Ring(source, name)
end)

--- Someone inside (with keys) lets a player in who rang the bell and is still at the door.
function H.OpenDoor(src, target, name)
    local Player = Core.Functions.GetPlayer(src)
    target = math.tointeger(num(target) or 0)
    if not target or type(name) ~= 'string' or not access(Player, name) or not H.InHouse(src, name) then return false end
    local rang = Rings[name] and Rings[name][target]
    if not rang or seconds() - rang > Config.RingAnswerTime then notify(src, 'error.nobody_at_door', 'error') return false end
    if not H.AtDoor(target, name, Config.DoorDistance * 2) then notify(src, 'error.nobody_at_door', 'error') return false end
    Rings[name][target] = nil
    Invites[target] = { house = name, at = seconds() }
    TriggerClientEvent('qb-houses:client:SpawnInApartment', target, name)
    return true
end

RegisterNetEvent('qb-houses:server:OpenDoor', function(target, name)
    H.OpenDoor(source, target, name)
end)

-- ── Police stormram (timed on the server) ──────────────────────────────────

local function isPolice(Player) return isJob(Player, Config.Ram.job, true) end

function H.RamStart(src)
    local Player = Core.Functions.GetPlayer(src)
    if not isPolice(Player) then notify(src, 'error.emergency_services', 'error') return nil end
    if not inventory():HasItem(src, Config.Ram.item, 1) then return nil end
    local name = H.NearestHouse(src, Config.DoorDistance)
    if not name or not Houses[name].owned then notify(src, 'error.no_house', 'error') return nil end
    if Unlocked[name] or Rammed[name] then notify(src, 'error.already_open', 'error') return nil end
    if Core.Functions.GetDutyCount(Config.Ram.job) < Config.Ram.minPolice then notify(src, 'error.no_police', 'error') return nil end
    for other, p in pairs(Pending) do
        if p.house == name and other ~= src then notify(src, 'error.inprogress_invasion', 'error') return nil end
    end
    if not rate(src, 'ram', Config.Ram.cooldown * 1000) then return nil end
    Pending[src] = { house = name, startedAt = now(), duration = Config.Ram.time }
    TriggerClientEvent('vanta-houses:client:RamStart', src, name, Config.Ram.time)
    return name
end

function H.RamFinish(src, completed)
    local p = Pending[src]
    Pending[src] = nil
    if not p or completed ~= true then return false end
    if now() - p.startedAt < p.duration - 250 then return false end -- finished too early
    if not isPolice(Core.Functions.GetPlayer(src)) or not H.AtDoor(src, p.house) then return false end
    if math.random() > Config.Ram.chance then notify(src, 'error.failed_invasion', 'error') return false end
    Rammed[p.house] = true
    sendLockState(p.house)
    notify(src, 'success.home_invasion', 'success')
    return true
end

Core.Functions.CreateUseableItem(Config.Ram.item, function(source)
    H.RamStart(source)
end)

RegisterNetEvent('vanta-houses:server:RamFinish', function(completed)
    H.RamFinish(source, completed)
end)

--- Police close a door they rammed.
function H.PoliceLock(src)
    if not isPolice(Core.Functions.GetPlayer(src)) then return false end
    local name = H.NearestHouse(src, Config.DoorDistance)
    if not name or not Rammed[name] then notify(src, 'error.no_invasion', 'error') return false end
    Rammed[name], Unlocked[name] = nil, nil
    sendLockState(name)
    notify(src, 'success.lock_invasion', 'success')
    return true
end

RegisterNetEvent('vanta-houses:server:PoliceLock', function()
    if not rate(source, 'lock', 1000) then return end
    H.PoliceLock(source)
end)

-- qb-houses let any client set these for any house.
RegisterNetEvent('qb-houses:server:SetRamState', function() end)
RegisterNetEvent('qb-houses:server:SetHouseRammed', function() end)

-- ── Real estate: adding houses and garages ─────────────────────────────────

local function streetName(street)
    if type(street) ~= 'string' then return nil end
    street = street:gsub('[^%w%s%.%-]', ''):gsub('%s+', ' '):gsub('^%s+', ''):gsub('%s+$', '')
    street = street:sub(1, 40)
    return street ~= '' and street or nil
end

local function nextNumber(street)
    local base, highest = street:lower(), 0
    for name in pairs(Houses) do
        local n = name:sub(1, #base) == base and name:sub(#base + 1):match('^(%d+)$')
        if n then highest = math.max(highest, tonumber(n)) end
    end
    return highest + 1
end

Core.Commands.Add('createhouse', Lang:t('info.create_house'), { { name = 'price', help = Lang:t('info.price_of_house') }, { name = 'tier', help = Lang:t('info.tier_number') } }, true, function(source, args)
    local src = source
    local Player = Core.Functions.GetPlayer(src)
    if not isRealEstate(Player) then return notify(src, 'error.realestate_only', 'error') end
    local price, tier = math.tointeger(num(args[1]) or 0), math.tointeger(num(args[2]) or 0)
    if not price or price < Config.Prices.min or price > Config.Prices.max then
        return notify(src, 'error.invalid_price', 'error', { min = Config.Prices.min, max = Config.Prices.max })
    end
    if not tier or not Config.Tiers[tier] then return notify(src, 'error.invalid_tier', 'error') end
    Creating[src] = { price = price, tier = tier, at = seconds() }
    TriggerClientEvent('qb-houses:client:createHouses', src, price, tier) -- the client answers with the street name
end, 'user')

--- The client only supplies the street name (the server can't look those up). Price and tier come from the
--- command, the position from the server.
function H.AddHouse(src, street)
    local pending = Creating[src]
    Creating[src] = nil
    local Player = Core.Functions.GetPlayer(src)
    if not pending or seconds() - pending.at > 30 or not isRealEstate(Player) then return nil end
    street = streetName(street) or 'House'
    local ped = GetPlayerPed(src)
    local pos = coordsOf(src)
    if not pos then return nil end
    for name in pairs(Houses) do
        if dist(H.Door(name), pos) < 3.0 then notify(src, 'error.house_here', 'error') return nil end
    end
    local number = nextNumber(street)
    local name = (street:lower() .. number):sub(1, 50)
    local label = street .. ' ' .. number
    local heading = GetEntityHeading(ped)
    local coords = {
        enter = { x = pos.x, y = pos.y, z = pos.z, h = heading },
        cam = { x = pos.x, y = pos.y, z = pos.z, h = heading, yaw = -10.0 },
    }
    Houses[name] = { name = name, label = label, coords = coords, price = pending.price, tier = pending.tier, owned = false }
    MySQL.insert('INSERT INTO houselocations (name, label, coords, owned, price, tier) VALUES (?, ?, ?, ?, ?, ?)',
        { name, label, json.encode(coords), 0, pending.price, pending.tier })
    broadcastHouses()
    if Config.UnownedBlips then TriggerClientEvent('qb-houses:client:createBlip', -1, coords.enter) end
    notify(src, 'info.added_house', 'success', { value = label })
    TriggerEvent(Core.Config.Integrations.LogEvent, 'house', Lang:t('log.house_created'), 'green',
        Lang:t('log.house_address', { label = label, price = pending.price, tier = pending.tier, agent = GetPlayerName(src) }))
    return name
end

RegisterNetEvent('qb-houses:server:addNewHouse', function(street)
    H.AddHouse(source, street)
end)

-- qb-houses broadcast a blip at the caller's position to everyone; the server now sends it after adding a house.
RegisterNetEvent('qb-houses:server:createBlip', function() end)

--- Real estate sets a house's garage where they stand, near that house's front door.
function H.AddGarage(src)
    local Player = Core.Functions.GetPlayer(src)
    if not isRealEstate(Player) then notify(src, 'error.realestate_only', 'error') return nil end
    local name = H.NearestHouse(src, Config.GarageDistance)
    if not name then notify(src, 'error.no_house', 'error') return nil end
    local pos = coordsOf(src)
    local garage = { x = pos.x, y = pos.y, z = pos.z, w = GetEntityHeading(GetPlayerPed(src)) }
    Houses[name].garage = garage
    MySQL.update('UPDATE houselocations SET garage = ? WHERE name = ?', { json.encode(garage), name })
    local info = { label = Houses[name].label, takeVehicle = garage }
    TriggerClientEvent('qb-garages:client:addHouseGarage', -1, name, info)
    broadcastHouses()
    notify(src, 'info.added_garage', 'success', { value = info.label })
    return name
end

Core.Commands.Add('addgarage', Lang:t('info.add_garage'), {}, false, function(source)
    H.AddGarage(source)
end, 'user')

-- qb-houses took the house and the garage position from the client.
RegisterNetEvent('qb-houses:server:addGarage', function()
    if not rate(source, 'garage', 2000) then return end
    H.AddGarage(source)
end)

Core.Commands.Add('decorate', Lang:t('info.decorate_interior'), {}, false, function(source)
    TriggerClientEvent('qb-houses:client:decorate', source)
end, 'user')

Core.Commands.Add('ring', Lang:t('info.ring_doorbell'), {}, false, function(source)
    local name = H.NearestHouse(source, Config.DoorDistance)
    if name then H.Ring(source, name) else notify(source, 'error.no_house', 'error') end
end, 'user')

-- ── House list ─────────────────────────────────────────────────────────────

RegisterNetEvent('qb-houses:server:setHouses', function()
    local src = source
    if not rate(src, 'houses', 2000) then return end
    broadcastHouses(src)
end)

-- ── Callbacks (qb-houses names; each answers only about the caller) ────────

Core.Functions.CreateCallback('qb-houses:server:ProximityKO', function(source, cb, name)
    local Player = Core.Functions.GetPlayer(source)
    local h = type(name) == 'string' and Houses[name]
    if not Player or not h then return cb(false, false) end
    cb(access(Player, name) or (not h.owned and isRealEstate(Player)), h.owned, isOwner(Player, name))
end)

Core.Functions.CreateCallback('qb-houses:server:hasKey', function(source, cb, name)
    cb(access(Core.Functions.GetPlayer(source), name))
end)

Core.Functions.CreateCallback('qb-houses:server:isOwned', function(_, cb, name)
    cb(type(name) == 'string' and Houses[name] ~= nil and Houses[name].owned)
end)

-- Your own citizen id when you own it (the qb client compared the two), never someone else's.
Core.Functions.CreateCallback('qb-houses:server:getHouseOwner', function(source, cb, name)
    local Player = Core.Functions.GetPlayer(source)
    cb(isOwner(Player, name) and Player.PlayerData.citizenid or nil)
end)

-- Owners only (qb-houses told anyone who held keys to any house).
Core.Functions.CreateCallback('qb-houses:server:getHouseKeyHolders', function(source, cb, name)
    local Player = Core.Functions.GetPlayer(source)
    if not isOwner(Player, name) then return cb(nil) end
    local list = {}
    for _, cid in ipairs(Owners[name].keyholders) do
        if cid ~= Player.PlayerData.citizenid then
            local row = MySQL.single.await('SELECT charinfo FROM players WHERE citizenid = ? LIMIT 1', { cid })
            local info = row and decode(row.charinfo) or {}
            list[#list + 1] = { firstname = info.firstname or '?', lastname = info.lastname or '', citizenid = cid }
        end
    end
    cb(list)
end)

-- Only for the house you're in (qb-houses handed out any house's furniture and point positions).
Core.Functions.CreateCallback('qb-houses:server:getHouseDecorations', function(source, cb, name)
    if Inside[source] ~= name or not Owners[name] then return cb(nil) end
    cb(Owners[name].decorations)
end)

Core.Functions.CreateCallback('qb-houses:server:getHouseLocations', function(source, cb, name)
    local o = Owners[name]
    if Inside[source] ~= name or not o then return cb(nil) end
    local function enc(p) return p and json.encode({ x = p.x, y = p.y, z = p.z }) or nil end
    cb({ stash = enc(o.stash), outfit = enc(o.outfit), logout = enc(o.logout) })
end)

local function ownedBy(cid)
    local list = {}
    for name, o in pairs(Owners) do
        if o.citizenid == cid then list[#list + 1] = name end
    end
    return list
end

Core.Functions.CreateCallback('qb-houses:server:getOwnedHouses', function(source, cb)
    local Player = Core.Functions.GetPlayer(source)
    cb(Player and ownedBy(Player.PlayerData.citizenid) or {})
end)

Core.Functions.CreateCallback('qb-houses:server:getSavedOutfits', function(source, cb)
    local Player = Core.Functions.GetPlayer(source)
    if not Player then return cb(nil) end
    local result = MySQL.query.await('SELECT * FROM player_outfits WHERE citizenid = ?', { Player.PlayerData.citizenid })
    cb(result and result[1] and result or nil)
end)

-- ── Phone / MDT callbacks ──────────────────────────────────────────────────

Core.Functions.CreateCallback('qb-phone:server:GetPlayerHouses', function(source, cb)
    local Player = Core.Functions.GetPlayer(source)
    if not Player then return cb({}) end
    local list = {}
    for _, name in ipairs(ownedBy(Player.PlayerData.citizenid)) do
        local h = Houses[name]
        if h then
            local holders = {}
            for _, cid in ipairs(Owners[name].keyholders) do
                local row = MySQL.single.await('SELECT citizenid, name, charinfo FROM players WHERE citizenid = ? LIMIT 1', { cid })
                if row then
                    local info = decode(row.charinfo) or {}
                    holders[#holders + 1] = { charinfo = { firstname = info.firstname, lastname = info.lastname }, citizenid = row.citizenid, name = row.name }
                end
            end
            list[#list + 1] = { name = name, keyholders = holders, owner = Player.PlayerData.citizenid, price = h.price, label = h.label, tier = h.tier, garage = h.garage or {} }
        end
    end
    cb(list)
end)

Core.Functions.CreateCallback('qb-phone:server:GetHouseKeys', function(source, cb)
    local Player = Core.Functions.GetPlayer(source)
    if not Player then return cb({}) end
    local cid, list = Player.PlayerData.citizenid, {}
    local public = publicHouses()
    for name, o in pairs(Owners) do
        if H.HasKey(nil, cid, name) and public[name] then list[#list + 1] = { HouseData = public[name] } end
    end
    cb(list)
end)

-- qb-houses let any client hand any house to anyone. Now only the owner can, to a character that exists.
Core.Functions.CreateCallback('qb-phone:server:TransferCid', function(source, cb, newCid, house)
    local Player = Core.Functions.GetPlayer(source)
    local name = type(house) == 'table' and house.name or house
    if type(newCid) ~= 'string' or type(name) ~= 'string' or not isOwner(Player, name) then return cb(false) end
    if newCid == Player.PlayerData.citizenid then return cb(false) end
    local row = MySQL.single.await('SELECT citizenid, license FROM players WHERE citizenid = ? LIMIT 1', { newCid })
    if not row then return cb(false) end
    local o = Owners[name]
    o.citizenid, o.license, o.keyholders = row.citizenid, row.license, { row.citizenid }
    MySQL.update('UPDATE player_houses SET citizenid = ?, keyholders = ?, identifier = ? WHERE house = ?',
        { row.citizenid, json.encode(o.keyholders), row.license, name })
    cb(true)
end)

-- Police (on duty) only: qb-houses let any client search anyone's houses.
Core.Functions.CreateCallback('qb-phone:server:MeosGetPlayerHouses', function(source, cb, input)
    local Player = Core.Functions.GetPlayer(source)
    if not isJob(Player, 'police', true) or type(input) ~= 'string' or #input < 2 or #input > 50 then return cb(nil) end
    local search = input:gsub('[%%_\\]', '')
    local person = MySQL.single.await('SELECT citizenid, charinfo FROM players WHERE citizenid = ? OR charinfo LIKE ? LIMIT 1', { search, '%' .. search .. '%' })
    if not person then return cb(nil) end
    local list = {}
    for _, name in ipairs(ownedBy(person.citizenid)) do
        local h = Houses[name]
        if h then
            list[#list + 1] = {
                name = name, keyholders = Owners[name].keyholders, owner = person.citizenid, price = h.price, label = h.label,
                tier = h.tier, garage = h.garage or {}, charinfo = decode(person.charinfo),
                coords = { x = h.coords.enter.x, y = h.coords.enter.y, z = h.coords.enter.z },
            }
        end
    end
    cb(list)
end)

-- ── Player lifecycle ───────────────────────────────────────────────────────

AddEventHandler('Vanta:Server:PlayerLoaded', function(Player)
    local src = Player and Player.PlayerData and Player.PlayerData.source
    if not src then return end
    Spawned[src] = { at = seconds(), used = false }
    Inside[src] = nil
end)

local function forget(src)
    Inside[src], Invites[src], Spawned[src], Pending[src], Creating[src], lastAt[src] = nil, nil, nil, nil, nil, nil
    for _, rings in pairs(Rings) do rings[src] = nil end
end

AddEventHandler('Vanta:Server:OnPlayerUnload', function(src) forget(src) end)
AddEventHandler('playerDropped', function() forget(source) end)

-- ── Exports ────────────────────────────────────────────────────────────────

exports('hasKey', H.HasKey)
exports('getKeyHolderData', function()
    local copy = {}
    for name, o in pairs(Owners) do copy[name] = { table.unpack(o.keyholders) } end
    return copy
end)
--- The house a player is in, as the server knows it (nil when not inside one).
exports('GetInsideHouse', function(src)
    local name = Inside[tonumber(src)]
    return name and H.InHouse(tonumber(src), name) and name or nil
end)
exports('HasAccess', function(src, name) return access(Core.Functions.GetPlayer(src), name) end)
exports('IsOwner', function(src, name) return isOwner(Core.Functions.GetPlayer(src), name) end)

H.Houses, H.Owners, H.Inside, H.Unlocked, H.Rammed, H.Invites, H.Spawned, H.Pending, H.Rings = Houses, Owners, Inside, Unlocked, Rammed, Invites, Spawned, Pending, Rings
