#!/usr/bin/env bash
# Walk every tile in somebody else's mod set and check what the connector does on it.
#
#   test/integration/survey.sh                 # hidden Xvfb display, software GL
#   AUPC_SURVEY_MODS=/path/to/mods survey.sh   # where to take the mod zips from
#   AUPC_DISPLAY=:0 test/integration/survey.sh # your desktop, to watch
#
# The mod set is listed in mods.txt next to this script, one name per line, and is
# taken from the save attached to a bug report. Any name with no zip in the mod
# directory is skipped and named in the output, so a survey always says what it ran
# with. Space Age is deliberately absent: Pyanodons refuses to load beside it.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
here="$root/test/integration"
env_dir="$here/env-survey"
mods="$env_dir/mods"
write_data="$env_dir/write-data"
factorio="${AUPC_FACTORIO:-/home/sparr/Games/Steam/steamapps/common/Factorio/bin/x64/factorio}"
source_mods="${AUPC_SURVEY_MODS:-$HOME/.factorio/mods}"
results="$write_data/script-output/aupc-survey.lua"
sentinel="AUPC-SURVEY-COMPLETE"
deadline="${AUPC_TIMEOUT:-900}"
display_number="${AUPC_XVFB_DISPLAY:-122}"

[[ -x "$factorio" ]] || { echo "no factorio binary at $factorio" >&2; exit 2; }
[[ -d "$source_mods" ]] || { echo "no mod directory at $source_mods" >&2; exit 2; }

rm -rf "$mods"
mkdir -p "$mods" "$write_data"

# The mod under test is mirrored as a directory of symlinks rather than one symlink to
# the repo root: the environment lives inside the repo, so linking the whole tree would
# make the mods directory contain itself.
mkdir -p "$mods/automatic-underground-pipe-connectors"
for entry in info.json control.lua lib changelog.txt thumbnail.png; do
    [[ -e "$root/$entry" ]] &&
        ln -sfn "$root/$entry" "$mods/automatic-underground-pipe-connectors/$entry"
done
ln -sfn "$here/aupc-survey" "$mods/aupc-survey"

enabled=("base" "automatic-underground-pipe-connectors" "aupc-survey")
missing=()
while read -r name; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    zip="$(ls "$source_mods/${name}_"*.zip 2>/dev/null | sort -V | tail -1 || true)"
    if [[ -z "$zip" ]]; then
        # elevated-rails and the other bundled mods live in the data directory
        if [[ -d "$(dirname "$(dirname "$factorio")")/../data/$name" ]]; then
            enabled+=("$name")
        else
            missing+=("$name")
        fi
        continue
    fi
    ln -sfn "$zip" "$mods/$(basename "$zip")"
    enabled+=("$name")
done < "$here/mods.txt"

# Bundled mods default to enabled when the list does not mention them, and Pyanodons
# refuses to load beside Space Age, so the two the reporter does not have are named
# here as disabled rather than left out.
{
    echo '{ "mods": ['
    for name in "${enabled[@]}"; do
        printf '  { "name": "%s", "enabled": true },\n' "$name"
    done
    printf '  { "name": "quality", "enabled": false },\n'
    printf '  { "name": "space-age", "enabled": false }\n'
    echo '] }'
} > "$mods/mod-list.json"

echo "==> ${#enabled[@]} mods enabled from $source_mods"
[[ ${#missing[@]} -gt 0 ]] && echo "==> not available, so not in this survey: ${missing[*]}"

cat > "$env_dir/config.ini" <<INI
[path]
read-data=__PATH__executable__/../../data
write-data=$write_data
[sound]
master-volume=0
INI

rm -f "$results"
[[ -f "$env_dir/run.out" ]] && mv -f "$env_dir/run.out" "$env_dir/run.previous.out"
: > "$env_dir/run.out"

# SteamAppId stops the binary relaunching itself through Steam, which detaches it from
# our display and pops a confirmation dialog on the desktop.
args=(
    --config "$env_dir/config.ini"
    --mod-directory "$mods"
    --load-scenario aupc-survey/survey
)

if [[ -n "${AUPC_DISPLAY:-}" ]]; then
    echo "==> launching on display $AUPC_DISPLAY (hardware GL)"
    env DISPLAY="$AUPC_DISPLAY" SDL_AUDIODRIVER=dummy SteamAppId=427520 \
        "$factorio" "${args[@]}" >> "$env_dir/run.out" 2>&1 &
else
    echo "==> launching on private display :$display_number (software GL)"
    xvfb-run -n "$display_number" -s "-screen 0 1280x800x24" \
        env LIBGL_ALWAYS_SOFTWARE=1 SDL_AUDIODRIVER=dummy SteamAppId=427520 \
        "$factorio" "${args[@]}" >> "$env_dir/run.out" 2>&1 &
fi
launcher=$!

# Kill only the game this run started: it must be named factorio, carry our config
# path, and descend from our launcher, so a session the user is playing can never match.
descends_from_launcher() {
    local pid="$1" guard=0
    while [[ -n "$pid" && "$pid" != "1" && "$pid" != "0" ]]; do
        [[ "$pid" == "$launcher" ]] && return 0
        (( ++guard > 64 )) && return 1
        pid="$(awk '{print $4}' "/proc/$pid/stat" 2>/dev/null || true)"
    done
    return 1
}

stop_game() {
    for pid in $(pgrep -f -- "--config $env_dir/config.ini" 2>/dev/null || true); do
        [[ "$(cat "/proc/$pid/comm" 2>/dev/null || true)" == "factorio" ]] || continue
        descends_from_launcher "$pid" || continue
        [[ "$pid" == "$$" ]] && continue
        kill -TERM "$pid" 2>/dev/null || true
    done
    for pid in $(pgrep -x zenity 2>/dev/null || true); do
        tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | grep -q -- "$env_dir" || continue
        kill -TERM "$pid" 2>/dev/null || true
    done
}
trap stop_game EXIT INT TERM

if timeout "$deadline" grep -q -m1 -E "$sentinel|Error .*control\\.lua|Failed to load mods" \
    < <(tail -n +1 -F "$env_dir/run.out"); then
    :
fi

stop_game
wait "$launcher" 2>/dev/null || true

if [[ ! -f "$results" ]]; then
    echo "==> no survey was written; the tail of the log:" >&2
    tail -n 25 "$env_dir/run.out" >&2
    exit 1
fi

exec lua5.2 "$here/survey-report.lua" "$results"
