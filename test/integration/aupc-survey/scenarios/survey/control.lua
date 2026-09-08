--- Every tile in the loaded mod set, one at a time: paint a patch with it, drop an
--- underground either side of a gap, and check what the mod did with the ground.
---
--- The point is the mod set it runs in rather than the fixtures it runs: the Pyanodons
--- report is about ground no vanilla install has, and Pyanodons refuses to load
--- alongside Space Age, so this cannot live in the aupc-tests scenario next door.
--- Nothing here may touch Aquilo, quality, or the aupc-tests prototypes.
---
--- Each tile is surveyed twice. Once as the map generator would have it, and once with
--- a cover tile on record for that ground -- which is the shape the report arrived in,
--- since the engine remembers per force and per tile the last cover a player used and
--- hands it back through get_default_cover_tile.
local tiles = require("__automatic-underground-pipe-connectors__.lib.tiles")

local RESULTS_FILE = "aupc-survey.lua"
local SENTINEL = "AUPC-SURVEY-COMPLETE"
local UNDERGROUND = "pipe-to-ground"
local PIPE = "pipe"
local PATCH = 12
local COLUMNS = 24
--- how many tiles to get through in one tick
local BATCH = 4

local report = { rows = {}, failures = {}, paved = {} }
local world = {}
local candidates
local index = 0
local finished = false

--- Tiles a mod or the map generator can actually put under your feet. Painting the map
--- with out-of-map or empty space would delete the ground the survey is standing on.
--- Hidden ones are kept: hidden is about the tile-paving menu, not about whether a
--- player can end up standing on it, and Pyanodons hides most of what it adds.
local function tiles_worth_trying()
    local found = {}
    for name, prototype in pairs(prototypes.tile) do
        local layers = prototype.collision_mask.layers
        if not layers.empty_space and name ~= "out-of-map" then
            found[#found + 1] = { name = name, prototype = prototype }
        end
    end
    table.sort(found, function(a, b) return a.name < b.name end)
    return found
end

---@param mask CollisionMask
local function layers_of(mask)
    local names = {}
    for layer in pairs(mask.layers) do names[#names + 1] = layer end
    table.sort(names)
    return table.concat(names, ",")
end

--- The tile a player in this mod set would most likely have on record as their paving
--- material. Pyanodons hands out asphalt long before concrete, and asphalt is the one
--- the report arrived with.
local function paving_tile()
    for _, name in ipairs{ "py-asphalt", "concrete", "stone-path", "refined-concrete" } do
        local prototype = prototypes.tile[name]
        if prototype and tiles.tile_can_be_ghosted(prototype) then return prototype end
    end
    for _, entry in ipairs(candidates) do
        if not entry.prototype.collision_mask.layers.meltable
            and tiles.tile_can_be_ghosted(entry.prototype)
        then
            return entry.prototype
        end
    end
end

local function prepare(player)
    local surface = game.surfaces["nauvis"]
    candidates = tiles_worth_trying()

    local rows = math.ceil(#candidates / COLUMNS)
    local span = math.max(COLUMNS, rows) * PATCH
    surface.request_to_generate_chunks({ x = span / 2, y = span / 2 },
                                       math.ceil(span / 32) + 1)
    surface.force_generate_chunk_requests()

    -- ground the undergrounds either side can stand on, whatever mod set is loaded
    local footing
    for _, candidate in ipairs(candidates) do
        if not tiles.tile_blocks_entity(candidate.prototype, prototypes.entity[PIPE])
            and tiles.tile_item_name(candidate.name)
        then
            footing = candidate.name
            break
        end
    end
    if not footing then error("no buildable tile to stand the survey on") end

    player.set_controller{ type = defines.controllers.god }
    player.teleport({ 0, 0 }, surface)

    world.surface = surface
    world.player = player
    world.force = player.force
    world.footing = footing
    world.paving = paving_tile()
    world.pipe_prototype = prototypes.entity[PIPE]

    report.mods = {}
    for name, version in pairs(script.active_mods) do
        report.mods[#report.mods + 1] = name .. " " .. version
    end
    table.sort(report.mods)
    report.tile_count = #candidates
    report.footing = footing
    report.paving = world.paving and world.paving.name or "none"
    report.pipe_mask = layers_of(world.pipe_prototype.collision_mask)
    log(("AUPC-SURVEY %d tiles, footing %s, paving %s"):format(
        #candidates, footing, report.paving))
end

--- Lay the patch out and drop the two undergrounds. Returns what ended up in the gap.
---@param entry table the tile under survey
---@param slot integer which patch of the grid to work in
local function run_gap(entry, slot)
    local surface = world.surface
    local left = (slot % COLUMNS) * PATCH
    local top = math.floor(slot / COLUMNS) * PATCH
    local gap = { x = left + 6.5, y = top + 5.5 }
    local area = { { left, top }, { left + PATCH, top + PATCH } }

    for _, entity in pairs(surface.find_entities(area)) do
        if entity.valid and entity.type ~= "character" then entity.destroy() end
    end
    surface.destroy_decoratives{ area = area }

    -- Only the gap gets the tile under survey. Paving the whole patch would put the
    -- undergrounds themselves on ground a pipe cannot sit on, and then nothing gets
    -- built and the covering path is never reached -- which is not the situation the
    -- bug report describes.
    local painting = {}
    for x = left, left + PATCH - 1 do
        for y = top, top + PATCH - 1 do
            painting[#painting + 1] = { name = world.footing, position = { x, y } }
        end
    end
    painting[#painting + 1] = {
        name = entry.name, position = { math.floor(gap.x), math.floor(gap.y) } }
    if not pcall(surface.set_tiles, painting, true, false, false, false) then return nil end
    if surface.get_tile(gap.x, gap.y).name ~= entry.name then return nil end

    local player = world.player
    player.teleport({ x = left + 1.5, y = top + 1.5 }, surface)
    local inventory = player.get_main_inventory()
    inventory.clear()
    inventory.insert{ name = PIPE, count = 10 }
    inventory.insert{ name = UNDERGROUND, count = 10 }

    local function build(position, direction)
        local stack = inventory.find_item_stack(UNDERGROUND)
        if stack then player.cursor_stack.swap_stack(stack) end
        local ok, err = pcall(player.build_from_cursor,
                              { position = position, direction = direction })
        if player.cursor_stack.valid_for_read then inventory.insert(player.cursor_stack) end
        player.cursor_stack.clear()
        return ok, err
    end

    local ok, err = build({ x = left + 6.5, y = top + 4.5 }, defines.direction.south)
    local ok2, err2 = build({ x = left + 6.5, y = top + 6.5 }, defines.direction.north)

    local laid = {}
    for _, tile_ghost in pairs(surface.find_entities_filtered{
        name = "tile-ghost", position = gap
    }) do
        laid[#laid + 1] = tile_ghost.ghost_prototype.name
    end
    table.sort(laid)

    local ghost = surface.find_entities_filtered{ name = "entity-ghost", position = gap }[1]
    return {
        laid = laid,
        pipe = surface.find_entities_filtered{ name = PIPE, position = gap }[1] ~= nil,
        ghost = ghost and ghost.ghost_name or nil,
        pipes_left = inventory.get_item_count(PIPE),
        crash = (not ok and tostring(err)) or (not ok2 and tostring(err2)) or nil,
        tile_after = surface.get_tile(gap.x, gap.y).name,
    }
end

--- What the mod is allowed to do with this ground, whatever the mod set.
---@param entry table
---@param outcome table
---@param note string which pass this is
local function judge(entry, outcome, note)
    local function fail(why)
        report.failures[#report.failures + 1] =
            ("%s [%s]: %s"):format(entry.name, note, why)
    end

    if outcome.crash then
        fail("the mod raised: " .. outcome.crash)
        return
    end

    local blocks = tiles.tile_blocks_entity(entry.prototype, world.pipe_prototype)
    if not blocks then
        -- ordinary buildable ground: the pipe fits, so nothing may be laid under it
        if #outcome.laid > 0 then
            fail("paved buildable ground with " .. table.concat(outcome.laid, "+"))
        end
        if outcome.tile_after ~= entry.name then
            fail("changed buildable ground to " .. outcome.tile_after)
        end
        if not outcome.pipe then
            fail("no real pipe on buildable ground, got " ..
                 (outcome.ghost and ("ghost/" .. outcome.ghost) or "nothing"))
        end
        return
    end

    -- ground the pipe cannot sit on: either a legal cover and a ghost waiting on it,
    -- or nothing at all. What is never allowed is a cover the game would refuse, which
    -- leaves a connector nobody can ever finish.
    if outcome.pipe then
        fail("a real pipe on ground it cannot sit on")
    end
    for _, laid_name in ipairs(outcome.laid) do
        local cover = prototypes.tile[laid_name]
        if not tiles.tile_can_be_ghosted(cover) then
            fail("laid " .. laid_name .. ", which cannot be a tile ghost at all")
        elseif not tiles.tile_can_cover(cover, entry.prototype) then
            fail("laid " .. laid_name .. ", which the game will not let anyone build here")
        end
    end
    if #outcome.laid > 0 and not outcome.ghost then
        fail("laid " .. table.concat(outcome.laid, "+") .. " with no connector waiting on it")
    end
    if outcome.pipes_left ~= 10 then
        fail("spent a pipe on a connector that was not placed")
    end
end

---@param entry table
---@param slot integer
---@param note string
local function survey_one(entry, slot, note)
    local outcome = run_gap(entry, slot)
    if not outcome then return end
    judge(entry, outcome, note)

    local blocks = tiles.tile_blocks_entity(entry.prototype, world.pipe_prototype)
    local cover = tiles.cover_tile_for(world.surface, world.force, entry.prototype)
    if blocks or #outcome.laid > 0 or cover then
        report.rows[#report.rows + 1] =
            ("%-34s %-9s blocks=%-5s cover=%-22s built=%-14s laid=%s"):format(
                entry.name, note, tostring(blocks), cover and cover.name or "-",
                outcome.pipe and "pipe"
                    or (outcome.ghost and ("ghost/" .. outcome.ghost) or "nothing"),
                #outcome.laid > 0 and table.concat(outcome.laid, "+") or "-")
    end
    if #outcome.laid > 0 then
        report.paved[#report.paved + 1] =
            entry.name .. " [" .. note .. "] -> " .. table.concat(outcome.laid, "+")
    end
end

local function finish()
    helpers.write_file(RESULTS_FILE, serpent.dump(report))
    log(("AUPC-SURVEY %d tiles, %d failures"):format(#report.rows, #report.failures))
    log(SENTINEL)
end

script.on_event(defines.events.on_tick, function()
    if finished then return end
    if game.tick_paused then game.tick_paused = false end
    local player = game.players[1]
    if not player then return end
    if game.tick < 30 then return end

    if not world.surface then
        local ok, err = pcall(prepare, player)
        if not ok then
            report.error = "prepare failed: " .. tostring(err)
            finished = true
            finish()
        end
        return
    end

    for _ = 1, BATCH do
        index = index + 1
        if index > #candidates * 2 then
            finished = true
            finish()
            return
        end

        -- first pass over every tile as it comes, second pass with a cover on record
        local first_pass = index <= #candidates
        local entry = candidates[first_pass and index or (index - #candidates)]
        local note = first_pass and "as found" or "cover set"
        local slot = index % (COLUMNS * COLUMNS)

        local restore
        if not first_pass and world.paving then
            restore = pcall(world.surface.set_default_cover_tile,
                            world.force, entry.prototype, world.paving)
        end
        local ok, err = pcall(survey_one, entry, slot, note)
        if restore then
            pcall(world.surface.set_default_cover_tile, world.force, entry.prototype, nil)
        end
        if not ok then
            report.failures[#report.failures + 1] =
                ("%s [%s]: the survey itself failed: %s"):format(entry.name, note, tostring(err))
        end
    end
end)
