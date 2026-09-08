#!/usr/bin/env lua5.2
--- Print the survey test/integration/survey.sh wrote.
local path = ...
local file = assert(io.open(path, "rb"))
local dumped = file:read("*a")
file:close()

local ok, report = pcall(function() return load(dumped)() end)
if not ok or type(report) ~= "table" then
    io.stderr:write("could not read the survey at " .. path .. "\n")
    os.exit(2)
end

if report.error then
    io.stderr:write("the survey did not run: " .. report.error .. "\n")
    os.exit(1)
end

print(("%d tiles surveyed, standing on %s, paving with %s"):format(
    report.tile_count or 0, report.footing or "?", report.paving or "?"))
print("pipe collision mask: " .. (report.pipe_mask or "?"))
print(("%d mods: %s"):format(#(report.mods or {}), table.concat(report.mods or {}, ", ")))
print("")

if #report.rows > 0 then
    print("ground the mod had anything to say about:")
    for _, row in ipairs(report.rows) do print("  " .. row) end
    print("")
end

print(("%d tiles were paved:"):format(#report.paved))
for _, line in ipairs(report.paved) do print("  " .. line) end
print("")

if #report.failures == 0 then
    print("no failures")
    os.exit(0)
end

print(("%d failures:"):format(#report.failures))
for _, line in ipairs(report.failures) do print("  " .. line) end
os.exit(1)
