# vanta-houses

Player housing for [Vanta Core](https://github.com/Vanta-Core-FiveM/vanta-core). Forked from qb-houses.

- **Buying:** real estate agents add houses where they stand (`/createhouse [price] [tier]`) and set a garage
  (`/addgarage`). Players view a house at its front door and buy it from the Vanta UI contract. The price and fees
  come from the server, the money from the bank, and a commission goes to the real estate job account
  (vanta-banking).
- **Interiors:** each tier is a [vanta-interior](https://github.com/Vanta-Core-FiveM/vanta-interior) shell spawned
  under the front door. Tiers 1-16 come free with vanta-interior; the others need K4MB1's shell packs.
- **Keys:** the owner hands keys to the person next to them and takes them back from the key holder list. Owners
  and key holders lock and unlock the front door; while it's unlocked anyone can walk in.
- **Doorbell:** ring at the door (or `/ring`); someone inside with keys can let you in. A front door camera shows
  who is outside.
- **Inside:** a stash (vanta-inventory, size by tier), a wardrobe (vanta-clothing outfits) and a logout point.
  Key holders move them to where they stand from the radial menu.
- **Decorating:** `/decorate` opens the furniture shop (about 900 objects in `config.lua`). Place, move, rotate and
  remove furniture; the server keeps it inside the house and charges the config price.
- **Police:** a `police_stormram` breaks a locked door open (timed and rolled on the server); police lock it again
  afterwards.
- **Character select:** players who logged out inside come back inside, and can pick their house as a spawn
  (vanta-multicharacter / vanta-spawn).
- Target (vanta-target) is used when installed, `[E]` prompts otherwise. No qb-menu, PolyZone, qb-minigames,
  jQuery or CDNs.

## Requirements

- [vanta-core](https://github.com/Vanta-Core-FiveM/vanta-core) and [oxmysql](https://github.com/overextended/oxmysql)
- [vanta-interior](https://github.com/Vanta-Core-FiveM/vanta-interior)
- [vanta-inventory](https://github.com/Vanta-Core-FiveM/vanta-inventory) for stashes and the stormram
- Optional: vanta-target, vanta-banking (commission), vanta-clothing (wardrobe), vanta-weathersync, vanta-garages
  (house garages), vanta-weed (house plants), vanta-radialmenu

## Installation

Put this folder in your `resources` directory and add, after `vanta-core` and `vanta-interior`:

```cfg
ensure vanta-houses
```

It also answers to the `qb-houses` name. The tables (`houselocations`, `player_houses`) are created on start with
qb-houses's names and columns, so an existing qb-houses database keeps working. Settings are in `config.lua`.

### For other resources

Server exports:

```lua
exports['vanta-houses']:hasKey(license, citizenid, house)   -- qb-houses's export, same signature
exports['vanta-houses']:GetInsideHouse(source)              -- the house the server knows the player is in, or nil
exports['vanta-houses']:HasAccess(source, house)            -- owner or key holder
exports['vanta-houses']:IsOwner(source, house)
exports['vanta-houses']:getKeyHolderData()
```

Client events other resources send, unchanged: `qb-houses:client:LastLocationHouse(house)`,
`qb-houses:client:enterOwnedHouse(house)`, and the radial menu's `giveHouseKey`, `removeHouseKey`,
`toggleDoorlock`, `decorate`, `setLocation` and `ResetHouse`. While a player is inside, this resource fires
`qb-weathersync:client:DisableSync` / `EnableSync` and `qb-weed:client:getHousePlants` / `leaveHouse`, and the
`qb-garages:client:*` house garage events.

## Security

The server knows every house, who owns it, who has keys, whether the door is open and who is inside. A client can
only ask:

- **Entering:** at the front door (server distance to the server's door), with keys, through an unlocked or rammed
  door, or with an invite from someone inside. Real estate can only show houses that are for sale. Spawning
  straight inside works once, right after loading a character, and only with keys.
- **Inside:** the stash, wardrobe and logout point need keys, the server's record that you entered, your position
  inside the shell and next to the point. The stash name is the house the server has you in.
- **Buying:** at the door, price and fees from the server, paid from the bank.
- **Keys:** only the owner, only to a player next to them, at the house.
- **Furniture:** only models in `Config.Furniture`, at the config price, inside the house, by key holders.
- **Ram:** police on duty with the item, at the door; the server times it and rolls the chance.
- **Real estate:** the job is checked; the house position and garage are where the server sees the agent, and only
  the street name comes from the client (cleaned).

### Changes from qb-houses

Security holes:

1. **Anyone could lock or unlock any house** from anywhere (`qb-houses:server:lockHouse`), so any house could be
   opened for anyone. Now key holders only, at the door or inside.
2. **Anyone could open any house's stash** from anywhere by sending its name (`openStash`). Now only key holders
   inside that house, at the stash.
3. **Anyone could give away any house:** `qb-phone:server:TransferCid` handed a house to any citizen id for any
   caller. Now only the owner.
4. **Anyone could replace any house's furniture** with any objects anywhere (`savedecorations`), and furniture was
   charged at a price the client sent (`buyFurniture`). Now place / move / remove one object at a time, from the
   config list and price, inside the house, by key holders. The old event and callback do nothing.
5. **Anyone could move any house's stash, wardrobe or logout point** to any coordinates (`setLocation`). Now key
   holders inside the house, at their own position.
6. **Anyone could mark themselves as inside any house** (`SetInsideMeta`) and be spawned in it on their next login.
   Now the server sets it on enter and leave.
7. **Entering was decided by the client:** the client checked the keys and the lock. Now the server checks them
   and the distance to the door.
8. **Anyone could teleport another player into a house** (`OpenDoor`), or make the doorbell ring on every client
   (`RingDoor` went to all players). Now only someone inside with keys can let in a player who rang and is at the
   door, and the bell rings only inside.
9. **Anyone could set a house as rammed or being rammed** (`SetHouseRammed`, `SetRamState`); the ram itself was
   a client skill bar. Now the server times the ram, rolls the chance and keeps the state; the old events do nothing.
10. **Anyone could add houses** with any price, tier and position (`addNewHouse`) or set any house's garage
    (`addGarage`), and broadcast blips (`createBlip`). Now real estate only, through the command; the price and
    tier come from the command, positions from the server.
11. **Anyone could log out anywhere** (`LogoutLocation`). Now only at a house's logout point, with keys.
12. **Information leaks:** any client could read any house's key holders, owner, furniture and point positions,
    and search anyone's houses (`MeosGetPlayerHouses`). Now owners / people inside only, and the search is police
    only.
13. Buying could be raced (two buyers at once); the server now locks the house while it's sold.

Other fixes:

- Entering a house turned the weather sync **on** (the `DisableSync` call was commented out); it's now off inside
  and back on when leaving.
- Tier 16 called `CreateFurniMotelStandard`, which qb-interior didn't have (vanta-interior has it again).
- A shell that isn't installed no longer leaves the player on a black screen.
- The garage column defaulted to `{"x":0,"y":0,...}`, which garages read as a garage at the map origin; empty
  garages are now `NULL` (and old zero garages are ignored).
- New house numbers were found with a `LIKE` search on the street (wrong for 10+ houses); they are counted exactly.
- Replaced qb-menu, PolyZone, qb-minigames, jQuery, Bootstrap and the CDN scripts with the Vanta UI page and
  built-in zones.

## Testing

```sh
lua tools/test_server.lua
node --check html/app.js
```

Runs the server code against fake natives, a fake Vanta Core and a fake database (109 checks: every hole above,
entering, locking, the stash / wardrobe / logout points, spawning inside, keys, the doorbell, furniture, buying and
commission, phone and MDT callbacks, the stormram, real estate commands, exports, and syntax of every client and
locale file).

## Credits

Based on qb-houses by Kakarot and the QBCore Framework team; their history is kept in this repository's git log.

## License

GPL-3.0, like qb-houses (see LICENSE).
