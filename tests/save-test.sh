#!/bin/bash

# Run: bash tests/save-test.sh
# Saves to a throwaway configuration, with stand-ins for Hyprland and hyprctl.

set -euo pipefail

script=$(realpath "$(dirname "$0")/../startup-apps.sh")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export XDG_CONFIG_HOME=$work/config XDG_CONFIG_DIRS=$work/xdg PATH=$work/bin:$PATH ERRORS_IF=$work/config/hypr/autostart.lua
export XDG_CURRENT_DESKTOP=Hyprland
mkdir -p "$work/bin" "$work/config/hypr" "$work/dotfiles" "$work/xdg/autostart"
cat >"$work/bin/hyprctl" <<'H'
#!/bin/bash
[[ $1 == clients ]] && echo '[{"initialClass":"b","focusHistoryID":1},{"initialClass":"a","focusHistoryID":0}]'
exit 0
H
cat >"$work/bin/Hyprland" <<'H'
#!/bin/bash
printf 'ERR some log line\n======== Config parsing result:\n\n'
if grep -q BROKEN "$ERRORS_IF"; then echo "autostart.lua:1: broken"; exit 1; fi
echo "config ok"
H
printf '#!/bin/bash\nshift 2; mv -- "$1" "%s/trash"\n' "$work" >"$work/bin/gio"
chmod +x "$work/bin/"*

fail() { echo "FAIL: $1" >&2; exit 1; }
status() { local code=0; "$@" 2>/dev/null || code=$?; echo "$code"; }

hypr=$work/config/hypr
auto=$work/config/autostart
printf 'require("hypr.autostart")\n-- require("hypr.off")\n' >"$hypr/hyprland.lua"
printf 'one\n\n' >"$work/dotfiles/autostart.lua"
ln -s "$work/dotfiles/autostart.lua" "$hypr/autostart.lua"
touch "$hypr/off.lua"
chmod 600 "$work/dotfiles/autostart.lua"
printf 'S\nTryExec=no-such-program-0\n' >"$work/xdg/autostart/sys app.desktop"

[[ $("$script" list | jq -c '[.classes, [.files[].name], .entries]') == \
  "[[\"a\",\"b\"],[\"hyprland.lua\",\"autostart.lua\"],[{\"id\":\"sys app.desktop\",\"userPath\":\"$auto/sys app.desktop\",\"missing\":true,\"systemPath\":\"$work/xdg/autostart/sys app.desktop\",\"user\":null,\"system\":\"S\\nTryExec=no-such-program-0\\n\"}]]" ]] || fail "lists files, windows and entries"

[[ $(status "$script" save "$hypr/autostart.lua" $'one\n\n' $'two "x" \\\n') == 0 ]] || fail "saves"
[[ -L $hypr/autostart.lua && $(stat -c %a "$work/dotfiles/autostart.lua") == 600 ]] || fail "keeps links and permissions"
printf 'two "x" \\\n' | cmp -s - "$hypr/autostart.lua" || fail "writes the text as given"
[[ $(status "$script" save "$hypr/autostart.lua" $'one\n\n' three) == 3 ]] || fail "refuses a file that changed"
[[ $(status "$script" save "$hypr/autostart.lua" $'two "x" \\\n' BROKEN) == 4 ]] || fail "reports a rejected edit"
printf 'two "x" \\\n' | cmp -s - "$hypr/autostart.lua" || fail "puts the old text back"
[[ $(status "$script" save "$hypr/off.lua" "" x) == 1 ]] || fail "only writes loaded files"

[[ $(status "$script" entry "sys app.desktop" "" $'Hidden=true\n') == 0 ]] || fail "creates an entry and its folder"
[[ $("$script" list | jq -c '[.entries[] | [.user, .system != null]]') == '[["Hidden=true\n",true]]' ]] || fail "lists it beside the system's"
[[ $(status "$script" entry "sys app.desktop" "" x) == 3 ]] || fail "doesn't replace an entry it didn't know of"
[[ $(status "$script" entry "sys app.desktop" $'Hidden=true\n' "") == 0 && ! -e "$auto/sys app.desktop" && ! -e $work/trash ]] || fail "removes a mask"
[[ $(status "$script" entry a.desktop "" $'Exec=a\n') == 0 && $(status "$script" entry a.desktop $'Exec=a\n' $'Exec=b\n') == 0 ]] || fail "edits an entry"
[[ $(status "$script" entry a.desktop $'Exec=a\n' "") == 3 ]] || fail "keeps an entry that changed"
[[ $(status "$script" entry a.desktop $'Exec=b\n' "") == 0 && ! -e $auto/a.desktop && $(<"$work/trash") == Exec=b ]] || fail "moves an entry to the trash"
[[ $(status "$script" entry ../x.desktop "" x) == 1 && $(status "$script" entry x.lua "" x) == 1 ]] || fail "stays in the autostart folder"
[[ -z $(find "$work" -name '.startup-apps.*') ]] || fail "leaves no temporary files"
echo "save tests passed"
