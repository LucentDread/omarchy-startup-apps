# Omarchy Startup Apps

Everything that starts with your session, in one list. Startup Apps shows what your Hyprland configuration launches next to the autostart entries applications add on their own, and lets you turn each one on or off, change its command, delay it, or add an application.

![Startup Apps: what starts with the session on the left, the command and delay of one application on the right](preview.png)

## Compatibility

Built for and tested on Omarchy 4.6.2 with Hyprland 0.57, whose configuration is written in Lua. Older `hyprland.conf` configurations are not supported.

## Install

```bash
omarchy plugin add https://github.com/LucentDread/omarchy-startup-apps.git --enable
```

To place it precisely: `omarchy bar move lucentdread.startup-apps --section right --index 0`.

## Use

Click the rocket in the bar. **Esc** closes the list.

- **Turn one off or on** with its switch.
- **Add an application**: search for it, or pick one that is open now, then **Add to startup**. Type a command that isn't an application to add that instead.
- **Change one**: click it to edit its command, or to wait some seconds before it starts. **Run now** tries the command.
- **Delete** removes it. An autostart entry goes to the trash.

Changes apply the next time you log in; nothing that is running is stopped.

To choose the workspace an application opens on, make a window rule, for example with [Window Rules](https://github.com/LucentDread/omarchy-window-rules).

It can also be opened from a terminal or a keybinding:

```bash
omarchy-shell shell toggle lucentdread.startup-apps '{}'
```

## What it lists

- `o.launch_on_start(...)`, `o.exec_on_start(...)`, and `hl.exec_cmd(...)` inside `hl.on("hyprland.start", ...)`, in `~/.config/hypr/hyprland.lua` and the files under `~/.config/hypr` that it requires. One that is commented out on its own line is shown as turned off. What Omarchy itself starts is not listed.
- The `.desktop` files in `~/.config/autostart` and `/etc/xdg/autostart`, except those meant for another desktop or skipped by systemd.

Services enabled with `systemctl --user` are not listed.

## What it does to your configuration

- New ones go at the end of `autostart.lua`, or of `hyprland.lua` if `autostart.lua` isn't loaded.
- Turning one off comments its line out. An edit replaces only the call that changed.
- Commands set by code, such as a variable, are shown and can be turned off, but not edited. Use **Open file** for those.
- After writing, it has Hyprland check the configuration. If there is a new error, the file is put back as it was and the error is shown.
- Turning off an autostart entry sets `Hidden=true` in it. For one installed by the system, that goes in a file of the same name in `~/.config/autostart`, and nothing outside your home folder is changed.
- If a file changed since it was read, nothing is written.

The interface is in English and French, following Omarchy's language.

## Update

```bash
omarchy plugin update lucentdread.startup-apps
```

Then restart the shell so the new version takes over: `omarchy-restart-shell`.

## Remove

```bash
omarchy plugin remove lucentdread.startup-apps
```

What you added is part of your configuration and stays there.

## Development

```bash
node tests/startup-store-test.js
bash tests/save-test.sh
```

- `BarWidget.qml` is the bar icon
- `Editor.qml` is the editor panel
- `StartupStore.js` finds and edits startup commands in Lua text and autostart entries
- `startup-apps.sh` reads and saves the configuration

## License

MIT. See [LICENSE](LICENSE).
