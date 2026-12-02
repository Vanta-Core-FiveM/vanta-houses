-- Tests for vanta-houses's server, run with stock Lua 5.4 against fake natives, a fake Vanta Core and a fake database.
-- Usage (from the repo root): lua tools/test_server.lua
local failures, passes = 0, 0
local realPrint = print
local function check(name, cond, detail)
    if cond then passes = passes + 1 else
        failures = failures + 1
        realPrint('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or ''))
    end
end
print = function() end

local function readFile(path)
    local f = assert(io.open(path, 'rb'))
    local src = f:read('a'):gsub('`([^`\n]*)`', "joaat('%1')"):gsub('([%w_%.%[%]\'"]+)%s*([%+%-%*/])=%s*', '%1 = %1 %2 ')
    f:close()
    return src
end
local function loadFile(path) assert(load(readFile(path), '@' .. path, 't', _G))() end

-- ── natives ──
local V = {}
V.__index = V
V.__sub = function(a, b) return setmetatable({ x = a.x - b.x, y = a.y - b.y, z = a.z - b.z }, V) end
V.__add = function(a, b) return setmetatable({ x = a.x + b.x, y = a.y + b.y, z = a.z + b.z }, V) end
V.__len = function(v) return math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z) end
function vector3(x, y, z) return setmetatable({ x = x, y = y, z = z }, V) end
function joaat(s) local h = 0 for i = 1, #s do h = (h * 31 + s:lower():byte(i)) % 4294967296 end return h end
local now = 0
function GetGameTimer() return now end
local clock = 1000
os.time = function() return clock end
function CreateThread(fn) fn() end
local timeouts = {}
function SetTimeout(_, fn) timeouts[#timeouts + 1] = fn end
function GetConvar(_, d) return d end
math.random = function(a, b) if a and b then return a end return 0.0 end
local rollFail = false
local realRandom = math.random
math.random = function(a, b) if a and b then return a end return rollFail and 0.99 or 0.1 end

-- tiny json for the fake database
json = {}
local function enc(v)
    local t = type(v)
    if t == 'nil' then return 'null' elseif t == 'boolean' or t == 'number' then return tostring(v)
    elseif t == 'string' then return '"' .. v:gsub('[\\"]', '\\%0') .. '"' end
    local isArr = #v > 0 or next(v) == nil
    local parts = {}
    if isArr then for _, x in ipairs(v) do parts[#parts + 1] = enc(x) end return '[' .. table.concat(parts, ',') .. ']' end
    for k, x in pairs(v) do parts[#parts + 1] = enc(tostring(k)) .. ':' .. enc(x) end
    return '{' .. table.concat(parts, ',') .. '}'
end
json.encode = enc
function json.decode(s)
    local lua = s:gsub('%[', '{'):gsub('%]', '}'):gsub('"([%w_]+)"%s*:', '["%1"]='):gsub('null', 'nil')
    return assert(load('return ' .. lua))()
end

local peds = {}
function GetPlayerPed(src) return peds[tonumber(src)] and tonumber(src) or 0 end
function GetEntityCoords(ped) local p = peds[ped] return vector3(p.x, p.y, p.z) end
function GetEntityHeading() return 90.0 end
function GetCurrentResourceName() return 'vanta-houses' end
function GetPlayerName(src) return 'player' .. src end
local sent = {}
function TriggerClientEvent(name, target, ...) sent[#sent + 1] = { name = name, target = target, args = { ... } } end
local logs = {}
function TriggerEvent(name, ...) logs[#logs + 1] = name end
local net, handlers = {}, {}
function RegisterNetEvent(name, fn) net[name] = fn end
function AddEventHandler(name, fn) handlers[name] = fn end
local started = { ['vanta-banking'] = true, ['vanta-inventory'] = true }
function GetResourceState(name) return started[name] and 'started' or 'missing' end

-- ── fake database ──
local db = {
    houselocations = {
        { name = 'grove1', label = 'Grove 1', coords = json.encode({ enter = { x = 100, y = 0, z = 50, h = 0 }, cam = { x = 100, y = 0, z = 50, h = 0, yaw = -10 } }), owned = 1, price = 100000, tier = 2, garage = '{"y":0,"x":0,"w":0,"z":0}' },
        { name = 'grove2', label = 'Grove 2', coords = json.encode({ enter = { x = 300, y = 0, z = 50, h = 0 } }), owned = 0, price = 200000, tier = 1 },
    },
    player_houses = {
        { house = 'grove1', identifier = 'license:A', citizenid = 'CA', keyholders = json.encode({ 'CA', 'CK' }),
          decorations = json.encode({ { hashname = 'miss_rub_couch_01', x = 101, y = 1, z = 21, rotx = 0, roty = 0, rotz = 0, objectId = 1 },
                                      { hashname = 'prop_weird_gun', x = 101, y = 1, z = 21, objectId = 2 } }),
          stash = json.encode({ x = 105, y = 0, z = 21 }), outfit = json.encode({ x = 95, y = 0, z = 21 }), logout = json.encode({ x = 100, y = 5, z = 21 }) },
    },
}
local updates, inserts = {}, {}
local playersTable = { CN = { citizenid = 'CN', license = 'license:N', charinfo = '{"firstname":"New","lastname":"Owner"}' } }
MySQL = {
    query = { await = function(q) if q:find('houselocations') then return db.houselocations end if q:find('player_houses') then return db.player_houses end return {} end },
    scalar = { await = function(q, p) for _, r in ipairs(db.player_houses) do if r.house == p[1] then return 1 end end return nil end },
    single = { await = function(q, p) return playersTable[p[1]] end },
    insert = function(q, p) inserts[#inserts + 1] = { q = q, p = p } if q:find('player_houses') then db.player_houses[#db.player_houses + 1] = { house = p[1] } end end,
    update = function(q, p) updates[#updates + 1] = { q = q, p = p } end,
}

-- ── fake core, inventory, banking ──
local players, callbacks, commands, items, notes = {}, {}, {}, {}, {}
local opened, logouts, bank = {}, {}, {}
local inv = {
    HasItem = function(_, src, name) return (items[src] or {})[name] == true end,
    OpenInventory = function(_, src, id, data) opened[#opened + 1] = { src = src, id = id, data = data } end,
}
local Core = { Functions = {}, Commands = {}, Player = {}, Config = { Integrations = { Inventory = 'vanta-inventory', LogEvent = 'qb-log:server:CreateLog' } } }
function Core.Functions.GetPlayer(id) return players[tonumber(id)] end
function Core.Functions.GetPlayerByCitizenId(cid) for _, p in pairs(players) do if p.PlayerData.citizenid == cid then return p end end end
function Core.Functions.Notify(id, text, kind) notes[#notes + 1] = { id = id, text = text, kind = kind } end
function Core.Functions.CreateCallback(name, fn) callbacks[name] = fn end
local usable = {}
function Core.Functions.CreateUseableItem(name, fn) usable[name] = fn end
function Core.Functions.GetDutyCount(job) local n = 0 for _, p in pairs(players) do if p.PlayerData.job.name == job and p.PlayerData.job.onduty then n = n + 1 end end return n end
function Core.Commands.Add(name, _, _, _, fn, perm) commands[name] = fn end
function Core.Player.Logout(src) logouts[#logouts + 1] = src end
exports = setmetatable({}, {
    __call = function(_, name, fn) _G['export_' .. name] = fn end,
    __index = function(_, name)
        if name == 'vanta-core' then return { GetCoreObject = function() return Core end, ExecuteSqlFile = function() return true end } end
        if name == 'vanta-inventory' then return inv end
        if name == 'vanta-banking' then return { AddMoney = function(_, acc, amt) bank[#bank + 1] = { acc = acc, amt = amt } end } end
    end,
})

local function join(id, cid, pos, job, money)
    local p = { PlayerData = { source = id, citizenid = cid, license = 'license:' .. cid:sub(2), metadata = { inside = { apartment = {} }, injail = 0 },
        job = job or { name = 'unemployed', onduty = false }, charinfo = { firstname = 'F' .. id, lastname = 'L' .. id }, money = { bank = money or 0 } }, Functions = {} }
    function p.Functions.SetMetaData(k, v) p.PlayerData.metadata[k] = v end
    function p.Functions.RemoveMoney(kind, amount)
        if amount < 0 or p.PlayerData.money[kind] < amount then return false end
        p.PlayerData.money[kind] = p.PlayerData.money[kind] - amount
        return true
    end
    players[id] = p
    peds[id] = { x = pos.x, y = pos.y, z = pos.z }
    items[id] = {}
    return p
end
local function at(id, x, y, z) peds[id] = { x = x, y = y, z = z } end
local function from(src, name, ...) _G.source = src net[name](...) _G.source = nil end
local function call(src, name, ...)
    local r
    callbacks[name](src, function(...) r = table.pack(...) end, ...)
    return table.unpack(r or {}, 1, r and r.n or 0)
end
local function sentTo(name, target) for i = #sent, 1, -1 do if sent[i].name == name and (target == nil or sent[i].target == target) then return sent[i] end end end
local function clearSent() sent = {} end

loadFile('../vanta-core/shared/locale.lua')
loadFile('locales/en.lua')
loadFile('config.lua')
loadFile('server/main.lua')
local H = VantaHouses

check('houses load from the database', H.Houses.grove1 and H.Houses.grove2 and H.Owners.grove1)
check('an old garage of 0,0,0 counts as no garage', H.Houses.grove1.garage == nil)
check('furniture that is not in the config is dropped on load', #H.Owners.grove1.decorations == 1)

local DOOR = { x = 100, y = 0, z = 50 }
local INSIDE = { x = 100, y = -10, z = 21 }
local Owner = join(1, 'CA', DOOR)
local Keyed = join(2, 'CK', DOOR)
local Stranger = join(3, 'CS', DOOR, nil, 1000000)
local Cop = join(4, 'CP', DOOR, { name = 'police', type = 'leo', onduty = true })
local Agent = join(5, 'CR', { x = 300, y = 0, z = 50 }, { name = 'realestate', onduty = true })

-- ── entering ──
at(1, 500, 0, 50)
check('the owner can\'t enter from across the map', H.Enter(1, 'grove1') == nil)
at(1, DOOR.x, DOOR.y, DOOR.z)
check('a stranger at the door of a locked house can\'t enter', H.Enter(3, 'grove1') == nil)
local data = H.Enter(1, 'grove1')
check('the owner at the door enters', data and data.shell == 'CreateTier1House' and data.isOwner)
check('the server marks them inside and saves it for the next login', H.Inside[1] == 'grove1' and Owner.PlayerData.metadata.inside.house == 'grove1')
check('a key holder at the door enters', H.Enter(2, 'grove1') ~= nil)
check('an unknown house is refused', H.Enter(3, 'nope') == nil)

-- ── locking ──
from(3, 'qb-houses:server:lockHouse', false, 'grove1')
check('a stranger can\'t unlock it through the old event (qb let anyone lock or unlock any house)', not H.Unlocked.grove1)
now = now + 5000
at(1, INSIDE.x, INSIDE.y, INSIDE.z)
from(1, 'vanta-houses:server:ToggleLock', 'grove1')
check('the owner unlocks it from inside', H.Unlocked.grove1 == true)
check('and everyone hears the door is open', sentTo('qb-houses:client:lockHouse', -1).args[1] == false)
check('now a stranger at the door can walk in', H.Enter(3, 'grove1') ~= nil)

-- ── stash, wardrobe, logout ──
at(3, 105, 0, 21)
check('a visitor without keys can\'t open the stash', not H.OpenStash(3))
at(2, 300, 0, 50)
check('a key holder outside the house can\'t open it (qb opened any house\'s stash from anywhere)', not H.OpenStash(2))
at(2, 100, -8, 21)
check('nor from the other side of the room', not H.OpenStash(2))
at(2, 105, 0.5, 21)
check('a key holder at the stash opens it', H.OpenStash(2) and opened[#opened].id == 'grove1' and opened[#opened].data.slots == Config.StashDefault.slots)
check('but not another house\'s stash by name', not H.OpenStash(2, 'grove2'))
from(3, 'qb-houses:server:openStash', 'grove1')
check('the stash event goes through the same checks', opened[#opened].src == 2)
at(2, 95, 0, 21)
check('wardrobe: a key holder at the wardrobe point', call(2, 'vanta-houses:server:UsePoint', 'outfit') == true)
at(2, 105, 0, 21)
check('wardrobe: not from the stash', call(2, 'vanta-houses:server:UsePoint', 'outfit') == false)
at(3, 100, 5, 21)
from(3, 'qb-houses:server:LogoutLocation')
check('a visitor can\'t use the logout point', #logouts == 0)
at(9, 0, 0, 0)

-- ── points are placed where the server sees you ──
at(3, 102, 2, 21)
from(3, 'qb-houses:server:setLocation', { x = 999, y = 999, z = 999 }, 'grove1', 1)
check('a visitor can\'t move the stash', H.Owners.grove1.stash.x == 105)
now = now + 5000
at(2, 102, 2, 21)
from(2, 'qb-houses:server:setLocation', { x = 999, y = 999, z = 999 }, 'grove2', 1)
check('a key holder moves it to where the server sees them, not the coords sent', H.Owners.grove1.stash.x == 102 and H.Owners.grove1.stash.y == 2)

-- ── inside metadata ──
from(3, 'qb-houses:server:SetInsideMeta', 'grove2', true)
check('a client can\'t mark itself inside a house (qb let it, to respawn in any house)', Stranger.PlayerData.metadata.inside.house == 'grove1')
from(3, 'qb-houses:server:SetInsideMeta', 0, false)
check('nor clear it while the server has it inside', Stranger.PlayerData.metadata.inside.house == 'grove1')
H.Leave(3)
check('leaving clears it', H.Inside[3] == nil and Stranger.PlayerData.metadata.inside.house == nil)
Stranger.PlayerData.metadata.inside.house = 'grove1'
from(3, 'qb-houses:server:SetInsideMeta', 0, false)
check('outside a house the client may clear it (character select does)', Stranger.PlayerData.metadata.inside.house == nil)

-- ── spawning straight in ──
handlers['Vanta:Server:PlayerLoaded'](Stranger)
Stranger.PlayerData.metadata.inside.house = 'grove1'
check('a stranger can\'t spawn in a house they last stood in without keys', H.Enter(3, 'grove1', 'last') == nil)
local _, _, doorAt = call(3, 'vanta-houses:server:Enter', 'grove1', 'last')
check('and is told where the front door is instead', doorAt and doorAt.x == 100)
handlers['Vanta:Server:PlayerLoaded'](Keyed)
at(2, 0, 0, 0)
check('a key holder picks their house at spawn', H.Enter(2, 'grove1', 'spawn') ~= nil)
H.Leave(2)
check('only once per login', H.Enter(2, 'grove1', 'spawn') == nil)
handlers['Vanta:Server:PlayerLoaded'](Keyed)
clock = clock + Config.SpawnWindow + 1
check('and only right after loading', H.Enter(2, 'grove1', 'spawn') == nil)
handlers['Vanta:Server:PlayerLoaded'](Keyed)
Keyed.PlayerData.metadata.inside.house = nil
check('last location must match where they logged out', H.Enter(2, 'grove1', 'last') == nil)

-- ── keys ──
H.SetLocked(1, 'grove1', true)
at(1, DOOR.x, DOOR.y, DOOR.z)
at(3, DOOR.x + 1, DOOR.y, DOOR.z)
at(2, DOOR.x, DOOR.y + 1, DOOR.z)
from(2, 'qb-houses:server:giveHouseKey', 3, 'grove1')
check('a key holder who isn\'t the owner can\'t hand out keys', not H.HasKey(nil, 'CS', 'grove1'))
at(3, DOOR.x + 30, DOOR.y, DOOR.z)
now = now + 5000
from(1, 'qb-houses:server:giveHouseKey', 3, 'grove1')
check('the owner can\'t give a key to someone far away', not H.HasKey(nil, 'CS', 'grove1'))
at(3, DOOR.x + 1, DOOR.y, DOOR.z)
now = now + 5000
from(1, 'qb-houses:server:giveHouseKey', 3, 'grove1')
check('the owner gives a key to someone next to them', H.HasKey(nil, 'CS', 'grove1'))
from(2, 'qb-houses:server:removeHouseKey', 'grove1', { citizenid = 'CS' })
check('a key holder can\'t take keys away', H.HasKey(nil, 'CS', 'grove1'))
from(1, 'qb-houses:server:removeHouseKey', 'grove1', { citizenid = 'CA' })
check('the owner can\'t remove their own key', H.HasKey('license:A', 'CA', 'grove1'))
from(1, 'qb-houses:server:removeHouseKey', 'grove1', { citizenid = 'CS', firstname = 'x', lastname = 'y' })
check('the owner takes a key back', not H.HasKey(nil, 'CS', 'grove1'))
check('key holder list: owner only (qb told anyone)', call(3, 'qb-houses:server:getHouseKeyHolders', 'grove1') == nil and type(call(1, 'qb-houses:server:getHouseKeyHolders', 'grove1')) == 'table')
check('the owner\'s citizen id is only told to the owner', call(3, 'qb-houses:server:getHouseOwner', 'grove1') == nil and call(1, 'qb-houses:server:getHouseOwner', 'grove1') == 'CA')
check('hasKey export keeps qb\'s signature', export_hasKey('license:A', 'CA', 'grove1') == true and export_hasKey('x', 'CK', 'grove1') == true and export_hasKey('x', 'CZ', 'grove1') == false)

-- ── doorbell ──
clearSent()
H.Enter(1, 'grove1')
at(1, INSIDE.x, INSIDE.y, INSIDE.z)
now = now + 10000
from(3, 'qb-houses:server:RingDoor', 'grove1')
local ring = sentTo('qb-houses:client:RingDoor')
check('the bell rings only for players inside (qb sent it to every player)', ring and ring.target == 1 and sentTo('qb-houses:client:RingDoor', -1) == nil)
from(1, 'qb-houses:server:OpenDoor', 4, 'grove1')
check('you can\'t let in someone who didn\'t ring', H.Invites[4] == nil)
from(9, 'qb-houses:server:OpenDoor', 3, 'grove1')
check('someone not inside can\'t open the door for them', H.Invites[3] == nil)
from(1, 'qb-houses:server:OpenDoor', 3, 'grove1')
check('the owner inside lets the ringer in', H.Invites[3] and sentTo('qb-houses:client:SpawnInApartment', 3))
check('the ringer enters by invite', H.Enter(3, 'grove1', 'invite') ~= nil)
H.Leave(3)
check('an invite works once', H.Enter(3, 'grove1', 'invite') == nil)

-- ── furniture ──
at(1, INSIDE.x, INSIDE.y, INSIDE.z)
Owner.PlayerData.money.bank = 1000
local item = Config.Furniture.sofas.items[1]
check('placing an object not in the config is refused', not H.PlaceFurniture(1, 'sofas', 9999, { x = 101, y = 0, z = 21 }))
check('placing outside the house is refused', not H.PlaceFurniture(1, 'sofas', 1, { x = 101, y = 0, z = 50 }))
check('placing inside works', H.PlaceFurniture(1, 'sofas', 1, { x = 101, y = 0, z = 21 }, { x = 0, y = 0, z = 90 }))
check('the price comes from the config (qb charged what the client sent)', Owner.PlayerData.money.bank == 1000 - item.price)
local placedId = H.Owners.grove1.decorations[#H.Owners.grove1.decorations].objectId
Owner.PlayerData.money.bank = 0
check('no money, no furniture', not H.PlaceFurniture(1, 'sofas', 1, { x = 101, y = 0, z = 21 }))
H.Enter(3, 'grove1', 'x') -- not at the door
H.Inside[3] = 'grove1'
at(3, INSIDE.x, INSIDE.y, INSIDE.z)
check('a visitor without keys can\'t decorate', not H.PlaceFurniture(3, 'sofas', 1, { x = 101, y = 0, z = 21 }) and not H.RemoveFurniture(3, placedId))
check('moving keeps it inside', not H.MoveFurniture(1, placedId, { x = 400, y = 0, z = 21 }) and H.MoveFurniture(1, placedId, { x = 102, y = 0, z = 22 }))
check('removing works', H.RemoveFurniture(1, placedId))
local before = #H.Owners.grove1.decorations
from(3, 'qb-houses:server:savedecorations', 'grove1', { { hashname = 'prop_bomb', x = 0, y = 0, z = 0 } })
check('the old save-everything event does nothing', #H.Owners.grove1.decorations == before)
check('the old buyFurniture callback charges nothing', call(1, 'qb-houses:server:buyFurniture', -5000) == false)
check('decorations only for the house you\'re in', call(4, 'qb-houses:server:getHouseDecorations', 'grove1') == nil)

-- ── logout ──
at(1, 100, 5, 21)
H.Logout(1)
for _, fn in ipairs(timeouts) do fn() end
check('the owner logs out at the logout point', logouts[1] == 1 and sentTo('vanta-multicharacter:client:chooseChar', 1))

-- ── buying ──
at(3, 300, 0, 50)
clearSent()
from(3, 'qb-houses:server:viewHouse', 'grove2')
local view = sentTo('qb-houses:client:viewHouse', 3)
check('the contract shows the server\'s price', view and view.args[1] == 200000 and view.args[8] == H.Total(200000))
at(3, 0, 0, 0)
now = now + 5000
from(3, 'qb-houses:server:buyHouse', 'grove2')
check('buying from far away is refused', not H.Houses.grove2.owned)
at(3, 300, 0, 50)
Stranger.PlayerData.money.bank = 1000
now = now + 5000
from(3, 'qb-houses:server:buyHouse', 'grove2')
check('without the money, no house', not H.Houses.grove2.owned)
Stranger.PlayerData.money.bank = 1000000
now = now + 5000
from(3, 'qb-houses:server:buyHouse', 'grove2')
check('at the door with the money it\'s bought at the server\'s price', H.Houses.grove2.owned and Stranger.PlayerData.money.bank == 1000000 - H.Total(200000) and H.Owners.grove2.citizenid == 'CS')
check('the real estate account gets its commission', bank[1] and bank[1].acc == 'realestate' and bank[1].amt == math.floor(H.Total(200000) * Config.Commission.min / 100))
now = now + 5000
at(5, 300, 0, 50)
Agent.PlayerData.money.bank = 10000000
from(5, 'qb-houses:server:buyHouse', 'grove2')
check('an owned house can\'t be bought again', H.Owners.grove2.citizenid == 'CS')
check('real estate can\'t walk into an owned house', H.Enter(5, 'grove2') == nil)

-- ── phone and MDT ──
check('only the owner can transfer a house (qb let anyone give away any house)', call(4, 'qb-phone:server:TransferCid', 'CN', { name = 'grove2' }) == false)
check('the owner transfers it', call(3, 'qb-phone:server:TransferCid', 'CN', { name = 'grove2' }) == true and H.Owners.grove2.citizenid == 'CN')
check('the house search is police only', call(3, 'qb-phone:server:MeosGetPlayerHouses', 'CN') == nil)

-- ── stormram ──
H.SetLocked(1, 'grove1', true)
at(3, DOOR.x, DOOR.y, DOOR.z)
usable[Config.Ram.item](3)
check('only police on duty can ram', H.Pending[3] == nil)
at(4, DOOR.x, DOOR.y, DOOR.z)
usable[Config.Ram.item](4)
check('police need the ram in their pockets', H.Pending[4] == nil)
items[4][Config.Ram.item] = true
now = now + 60000
usable[Config.Ram.item](4)
check('a cop with a ram at the door starts', H.Pending[4] and H.Pending[4].house == 'grove1')
from(4, 'vanta-houses:server:RamFinish', true)
check('finishing early does nothing', not H.Rammed.grove1)
now = now + 60000
usable[Config.Ram.item](4)
now = now + Config.Ram.time
from(4, 'vanta-houses:server:RamFinish', true)
check('after the time the door is open', H.Rammed.grove1 == true)
from(3, 'qb-houses:server:SetHouseRammed', false, 'grove1')
from(3, 'qb-houses:server:SetRamState', false, 'grove1')
check('the old ram events can\'t change it', H.Rammed.grove1 == true)
at(9, DOOR.x, DOOR.y, DOOR.z) join(9, 'CZ', DOOR)
check('anyone can walk through a rammed door', H.Enter(9, 'grove1') ~= nil)
now = now + 5000
from(4, 'vanta-houses:server:PoliceLock')
check('police lock it again', not H.Rammed.grove1)

-- ── real estate ──
from(3, 'qb-houses:server:addNewHouse', 'Fake St', { enter = { x = 0, y = 0, z = 0 } }, 1, 1)
check('a client can\'t add houses (qb let anyone)', H.Houses['fake st1'] == nil)
commands.createhouse(3, { '5000', '1' })
from(3, 'qb-houses:server:addNewHouse', 'Fake St')
check('nor through the command without the job', H.Houses['fake st1'] == nil)
at(5, 700, 0, 50)
commands.createhouse(5, { '1', '1' })
check('prices outside the limits are refused', not sentTo('qb-houses:client:createHouses', 5))
commands.createhouse(5, { '75000', '2' })
from(5, 'qb-houses:server:addNewHouse', 'Vinewood <b>Blvd</b>', { enter = { x = 0, y = 0, z = 0 } }, 1, 99)
local new = H.Houses['vinewood bblvdb1']
check('real estate adds a house at their own position with the command\'s price', new and new.price == 75000 and new.tier == 2 and new.coords.enter.x == 700)
check('the street name is cleaned', new and new.label == 'Vinewood bBlvdb 1')
from(5, 'qb-houses:server:addNewHouse', 'Again')
check('one street name per command', H.Houses['again1'] == nil)
at(5, 710, 0, 50)
from(5, 'qb-houses:server:addGarage', 'grove1', { x = 1, y = 2, z = 3 })
check('real estate sets the garage at their own position, for the house nearby', new.garage and new.garage.x == 710 and H.Houses.grove1.garage == nil)
from(3, 'qb-houses:server:addGarage', 'grove1', { x = 1, y = 2, z = 3 })
check('nobody else can set garages', H.Houses.grove1.garage == nil)

-- ── exports ──
H.Inside[1] = 'grove1'
at(1, INSIDE.x, INSIDE.y, INSIDE.z)
check('GetInsideHouse knows who is really inside', export_GetInsideHouse(1) == 'grove1')
at(1, 0, 0, 0)
check('and not someone who walked off', export_GetInsideHouse(1) == nil)

-- ── every client file parses; the page scripts are checked with node ──
for _, path in ipairs({ 'client/main.lua', 'client/decorate.lua', 'lib/client.lua', 'lib/zones.lua', 'config.lua', 'fxmanifest.lua' }) do
    local ok, err = load(readFile(path), '@' .. path)
    check('syntax ' .. path, ok ~= nil, err)
end
for _, f in ipairs({ 'ar', 'da', 'de', 'es', 'fa', 'fr', 'it', 'nl', 'pt-br', 'pt', 'rs', 'sk', 'sv', 'tr' }) do
    local ok, err = load(readFile('locales/' .. f .. '.lua'), f)
    check('syntax locales/' .. f, ok ~= nil, err)
end

realPrint(('%d passed, %d failed'):format(passes, failures))
os.exit(failures == 0 and 0 or 1)
