--- Every tile in the game, one at a time: paint a patch with it, drop an underground
--- either side of a gap, and write down what the mod did. Not a pass/fail fixture so
--- much as a survey -- it exists to answer "which ground does this mod pave, and with
--- what", for whatever set of mods happens to be loaded.
---
--- Deliberately standalone: it builds its own ground on nauvis rather than borrowing
--- test.ft.world, because the mod set worth surveying is Pyanodons, and Pyanodons
--- refuses to load alongside Space Age. Nothing here may touch Aquilo, quality, or the
--- aupc-tests prototypes.
---
--- Tagged and blacklisted, because it is not a test: it always fails, since failing is
--- how a fixture gets its report printed, and its few hundred builds fill the player's
--- hundred-deep undo stack and take the undo fixtures down with it. Run it on its own:
---
---   test/ft/run.sh --tag-whitelist survey
local tiles = require("lib.tiles")

local PIPE = "pipe"
local UNDERGROUND = "pipe-to-ground"
local SOUTH, NORTH = defines.direction.south, defines.direction.north

local PATCH = 12
local COLUMNS = 24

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

describe("every tile in the game", function()
    tags("survey")

    test("survey", function()
        local surface = game.surfaces["nauvis"]
        -- A save created headlessly has nobody in it, and only the build half of the
        -- survey needs a player. The prototype half -- which ground blocks a pipe, and
        -- what the mod would pave it with -- is the half that answers the bug report,
        -- so it runs either way.
        local player = game.players[1]
        if player then
            if player.controller_type ~= defines.controllers.god then
                player.set_controller{ type = defines.controllers.god }
            end
            player.teleport({ 0, 0 }, surface)
        end

        local candidates = tiles_worth_trying()
        local rows = math.ceil(#candidates / COLUMNS)
        local span = math.max(COLUMNS, rows) * PATCH
        surface.request_to_generate_chunks({ x = span / 2, y = span / 2 },
                                           math.ceil(span / 32) + 1)
        surface.force_generate_chunk_requests()

        -- ground the undergrounds either side can stand on, whatever mod set is loaded
        local footing
        for _, candidate in ipairs(candidates) do
            if not tiles.tile_blocks_entity(candidate.prototype, prototypes.entity[PIPE])
                and tiles.tile_item_name(candidate.name) then
                footing = candidate.name
                break
            end
        end
        assert(footing, "no buildable tile to stand the survey on")

        local pipe_prototype = prototypes.entity[PIPE]
        local report, paved, blocking = {}, {}, {}

        for index, entry in ipairs(candidates) do
            local left = (index % COLUMNS) * PATCH
            local top = math.floor(index / COLUMNS) * PATCH
            local gap = { x = left + 6.5, y = top + 5.5 }
            local area = { { left, top }, { left + PATCH, top + PATCH } }

            for _, entity in pairs(surface.find_entities(area)) do
                if entity.valid and entity.type ~= "character" then entity.destroy() end
            end
            surface.destroy_decoratives{ area = area }

            -- Only the gap gets the tile under survey. Paving the whole patch would put
            -- the undergrounds themselves on ground a pipe cannot sit on, and then
            -- nothing gets built and the covering path is never reached -- which is not
            -- the situation the bug report describes.
            local painting = {}
            for x = left, left + PATCH - 1 do
                for y = top, top + PATCH - 1 do
                    painting[#painting + 1] = { name = footing, position = { x, y } }
                end
            end
            painting[#painting + 1] = {
                name = entry.name, position = { math.floor(gap.x), math.floor(gap.y) } }
            local painted = pcall(surface.set_tiles, painting, true, false, false, false)

            if painted and surface.get_tile(gap.x, gap.y).name == entry.name then
              local laid, pipe, ghost = {}, nil, nil
              if player then
                player.teleport({ x = left + 1.5, y = top + 1.5 }, surface)
                local inventory = player.get_main_inventory()
                inventory.clear()
                inventory.insert{ name = PIPE, count = 10 }
                inventory.insert{ name = UNDERGROUND, count = 10 }

                local function build(position, direction)
                    local stack = inventory.find_item_stack(UNDERGROUND)
                    if stack then player.cursor_stack.swap_stack(stack) end
                    pcall(player.build_from_cursor,
                          { position = position, direction = direction })
                    if player.cursor_stack.valid_for_read then
                        inventory.insert(player.cursor_stack)
                    end
                    player.cursor_stack.clear()
                end
                build({ x = left + 6.5, y = top + 4.5 }, SOUTH)
                build({ x = left + 6.5, y = top + 6.5 }, NORTH)

                for _, tile_ghost in pairs(surface.find_entities_filtered{
                    name = "tile-ghost", position = gap
                }) do
                    laid[#laid + 1] = tile_ghost.ghost_prototype.name
                end
                table.sort(laid)
                pipe = surface.find_entities_filtered{ name = PIPE, position = gap }[1]
                ghost = surface.find_entities_filtered{
                    name = "entity-ghost", position = gap }[1]
              end

                local blocks = tiles.tile_blocks_entity(entry.prototype, pipe_prototype)
                local cover = tiles.cover_tile_for(
                    surface, game.forces["player"], entry.prototype)

                if blocks or #laid > 0 or cover then
                    report[#report + 1] = ("%-32s blocks=%-5s cover=%-22s built=%-14s laid=%s")
                        :format(entry.name, tostring(blocks), cover and cover.name or "-",
                                not player and "n/a" or pipe and "pipe"
                                    or (ghost and ("ghost/" .. ghost.ghost_name) or "nothing"),
                                #laid > 0 and table.concat(laid, "+") or "-")
                end
                if #laid > 0 then paved[#paved + 1] = entry.name .. " -> " .. table.concat(laid, "+") end
                if blocks then blocking[#blocking + 1] = entry.name end
            end
        end

        local summary = ("\n%d tiles surveyed on %s. pipe collision mask: %s\n%s\n\n" ..
                         "%d tiles block a pipe: %s\n\n%d tiles were paved:\n  %s")
            :format(#candidates, footing, layers_of(pipe_prototype.collision_mask),
                    table.concat(report, "\n"),
                    #blocking, table.concat(blocking, ", "),
                    #paved, table.concat(paved, "\n  "))
        -- the survey is the point, so fail in order to print it
        assert.is_true(false, summary)
    end)
end)
