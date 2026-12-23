#!/bin/bash

# Everything the startup apps editor does outside QML.
#
#   startup-apps.sh list                     the loaded config files, autostart entries and open windows, as JSON
#   startup-apps.sh save FILE BEFORE AFTER   replace FILE's text, if it still is BEFORE
#   startup-apps.sh entry ID BEFORE AFTER    the same for ~/.config/autostart/ID, "" being no file
#   startup-apps.sh run COMMAND              start a command now, as at login
#
# save and entry exit 3 when the file changed meanwhile, and save 4 when
# Hyprland reports a new error with it, after putting the old text back.

set -uo pipefail

config_home=${XDG_CONFIG_HOME:-$HOME/.config}
hypr=$config_home/hypr
autostart=$config_home/autostart

declare -A seen=()
files=()

# hyprland.lua and the files under ~/.config/hypr it requires, in load order.
collect() {
  local file=$1 module candidate
  [[ -f $file && -z ${seen[$file]:-} ]] || return 0
  seen[$file]=1
  files+=("$file")
  while IFS= read -r module; do
    module=${module//.//}
    for candidate in "$config_home/$module.lua" "$hypr/$module.lua"; do
      [[ $candidate == "$hypr"/* && $candidate != *..* && -f $candidate ]] || continue
      collect "$candidate"
      break
    done
  done < <(sed 's/--.*$//' "$file" | grep -oP "\brequire\s*\(?\s*[\"']\K[\w./-]+(?=[\"'])")
}

# Autostart entries by file name, the user's text beside the system's.
entries() {
  local dir dir_system file id user system missing try
  local -A listed=()
  local system_dirs
  IFS=: read -ra system_dirs <<<"${XDG_CONFIG_DIRS:-/etc/xdg}"
  shopt -s nullglob
  for dir in "$config_home" "${system_dirs[@]}"; do
    for file in "$dir"/autostart/*.desktop; do
      id=${file##*/}
      [[ -z ${listed[$id]:-} && -f $file ]] || continue
      (($(stat -Lc %s "$file") < 100000)) || continue
      listed[$id]=1
      user=/dev/null system=/dev/null missing=false
      [[ -f $autostart/$id ]] && user=$autostart/$id
      for dir_system in "${system_dirs[@]}"; do
        [[ -f $dir_system/autostart/$id ]] && { system=$dir_system/autostart/$id; break; }
      done
      try=$(sed -n 's/^TryExec=//p' "$file" | head -n 1)
      [[ -n $try ]] && ! command -v -- "$try" >/dev/null && missing=true
      jq -n --arg id "$id" --arg userPath "$autostart/$id" --arg systemPath "$system" --argjson missing "$missing" \
        --rawfile user "$user" --rawfile system "$system" '{
          id: $id, userPath: $userPath, missing: $missing,
          systemPath: (if $systemPath == "/dev/null" then "" else $systemPath end),
          user: (if $user == "" then null else $user end),
          system: (if $system == "" then null else $system end)}'
    done
  done
}

list() {
  local file
  collect "$hypr/hyprland.lua"
  jq -n --arg desktop "${XDG_CURRENT_DESKTOP:-Hyprland}" --argjson clients "$(hyprctl clients -j)" \
    --slurpfile entries <(entries) --slurpfile files <(
      for file in "${files[@]}"; do
        # Past this a save would not fit on a command line.
        (($(stat -Lc %s "$file") < 100000)) || continue
        jq -n --arg path "$file" --arg name "${file#"$hypr"/}" --rawfile text "$file" '{path: $path, name: $name, text: $text}'
      done
    ) '{
      desktop: $desktop, files: $files, entries: $entries,
      classes: [$clients | sort_by(.focusHistoryID)[] | select(.mapped != false) | .initialClass // .class | select(. != "")]
    }'
}

# Loads the configuration in a separate, headless check. hyprctl configerrors
# can't be relied on: in 0.57 it stays empty after a Lua error.
config_errors() {
  Hyprland --verify-config -c "$hypr/hyprland.lua" 2>&1 |
    sed '1,/Config parsing result/d' | grep '[^[:space:]]' | grep -vx 'config ok'
}

# Through a temporary file, so the config is never half written. Written to
# where a link points, so dotfile links survive.
write() {
  local target=$1 text=$2 tmp
  tmp=$(mktemp "$(dirname "$target")/.startup-apps.XXXXXX") || return 1
  if chmod --reference="$target" "$tmp" && printf '%s' "$text" >"$tmp" && mv "$tmp" "$target"; then return 0; fi
  rm -f "$tmp"
  return 1
}

reload() { hyprctl reload config-only >/dev/null 2>&1; }

save() {
  local file=$1 before=$2 after=$3 target errors_before errors_after
  collect "$hypr/hyprland.lua"
  [[ -n ${seen[$file]:-} ]] || { echo "Not a loaded Hyprland file: $file" >&2; exit 1; }
  target=$(realpath "$file") || exit 1
  printf '%s' "$before" | cmp -s - "$target" || exit 3

  errors_before=$(config_errors)
  write "$target" "$after" || exit 1
  errors_after=$(config_errors)
  if (($(grep -c . <<<"$errors_after") > $(grep -c . <<<"$errors_before"))); then
    write "$target" "$before"
    reload
    head -c 600 <<<"$errors_after" >&2
    exit 4
  fi
  reload
}

# A symbolic link is written through, and only the link removed. An entry with a
# command goes to the trash; one that only turned the system's off is no loss.
entry() {
  local id=$1 before=$2 after=$3 file target
  [[ $id == *.desktop && $id != */* ]] || { echo "Not an autostart entry: $id" >&2; exit 1; }
  file=$autostart/$id
  if [[ -z $before ]]; then
    [[ ! -s $file ]] || exit 3
    mkdir -p "$autostart" || exit 1
  else
    printf '%s' "$before" | cmp -s - "$file" || exit 3
  fi
  if [[ -z $after ]]; then
    if grep -q '^Exec=' "$file" && gio trash -- "$file" 2>/dev/null; then return; fi
    rm -f -- "$file" || exit 1
    return
  fi
  [[ -e $file ]] || (umask 077 && : >"$file") || exit 1
  target=$(realpath "$file") && write "$target" "$after" || exit 1
}

case ${1:-} in
list) list ;;
save) (($# == 4)) || exit 2; save "$2" "$3" "$4" ;;
entry) (($# == 4)) || exit 2; entry "$2" "$3" "$4" ;;
run) (($# == 2)) || exit 2; cd "$HOME" && exec setsid -f sh -c "$2" >/dev/null 2>&1 </dev/null ;;
*) sed -n '3,12s/^# \{0,1\}//p' "$0" >&2; exit 2 ;;
esac
