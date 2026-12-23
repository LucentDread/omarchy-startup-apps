// Run: node tests/startup-store-test.js
const fs = require("fs")
const path = require("path")
const assert = require("assert")
const { execFileSync } = require("child_process")

// StartupStore.js is a QML JS library; drop its pragma and load it as a script.
const src = fs.readFileSync(path.join(__dirname, "..", "StartupStore.js"), "utf8").replace(".pragma library", "")
const S = new Function(src + "; return { parseStartup, applyDraft, toggle, remove, problem, needsShell, describeDesktop, toggleDesktop, setKey, words, appCommand, appFor, searchApps }")()

const file = `-- Extra autostart processes.
-- o.launch_on_start("my-service")
--[[ o.launch_on_start("block") ]]
o.launch_on_start("pear-desktop")
-- o.launch_on_start("off --flag") -- note
hl.exec_cmd("not at startup")
-- hl.exec_cmd("not at startup either")
function o.launch_on_start(x) end
hl.on("hyprland.start", function()
  hl.exec_cmd("qs -c cava")
  --hl.exec_cmd(os.getenv("HOME") .. "/bin/x")
  hl.exec_cmd("sleep 2 && " .. o.launch("steam -silent"), { workspace = "3" }) -- games
  if x then hl.exec_cmd("cond") end
  hl.exec_cmd(
    "multi"
  )
end)
o.exec_on_start('sleep 5; uwsm-app -- "my app"')
hl.on("config.reloaded", function() hl.exec_cmd("no") end)
local s = 'o.launch_on_start("string")'
`
const all = S.parseStartup(file)
const brief = e => [e.line, e.enabled, e.locked ? null : e.command, e.delay, e.app]
assert.deepStrictEqual(all.map(brief), [
  [4, true, "pear-desktop", 0, true],
  [5, false, "off --flag", 0, true],
  [10, true, "qs -c cava", 0, false],
  [11, false, null, 0, false],
  [12, true, "steam -silent", 2, true],
  [13, true, "cond", 0, false],
  [14, true, "multi", 0, false],
  [18, true, '"my app"', 5, true]
])
assert.deepStrictEqual(all.map(e => e.toggleable), [true, true, true, true, true, false, false, true])
assert.deepStrictEqual(all.map(e => e.removable), [true, true, true, true, true, false, true, true])

const line = (text, n) => text.split("\n")[n - 1]
const edited = []
const change = (i, command, delay) => { const t = S.applyDraft(file, i, { command, delay }).text; edited.push(t); return t }

// Leaving the form alone leaves the file alone.
all.forEach((e, i) => assert.equal(S.applyDraft(file, i, { command: e.command, delay: e.delay || null }).text, file))

assert.equal(line(change(0, "pear-desktop --x", null), 4), 'o.launch_on_start("pear-desktop --x")')
assert.equal(line(change(0, "pear-desktop", "10"), 4), 'o.exec_on_start("sleep 10; " .. o.launch("pear-desktop"))')
assert.equal(line(change(1, "off", null), 5), '-- o.launch_on_start("off") -- note')
assert.equal(line(change(2, "qs -c cava", "3"), 10), '  hl.exec_cmd("sleep 3; qs -c cava")')
assert.equal(line(change(4, "steam", null), 12), '  hl.exec_cmd(o.launch("steam"), { workspace = "3" }) -- games')
assert.equal(line(change(7, "a && b", null), 18), 'o.exec_on_start("a && b")')
assert.equal(change(3, "anything", "4"), file, "locked commands are left alone")

// Turning off and on again gives the file back.
for (const i of [0, 2, 4, 7]) {
  const off = S.toggle(file, i); assert(off, "toggles " + i)
  edited.push(off)
  assert.equal(S.parseStartup(off)[i].enabled, false)
  assert.equal(S.parseStartup(off).length, all.length)
  assert.equal(S.toggle(off, i), file)
}
assert.equal(line(S.toggle(file, 3), 11), '  hl.exec_cmd(os.getenv("HOME") .. "/bin/x")')
assert.equal(S.toggle(file, 5), null)
assert.equal(S.toggle(file, 6), null)

assert.equal(S.remove(file, 0), file.replace('o.launch_on_start("pear-desktop")\n', ""))
assert.equal(S.remove(file, 1), file.replace('-- o.launch_on_start("off --flag") -- note\n', ""))
assert.equal(S.remove(file, 6), file.replace('  hl.exec_cmd(\n    "multi"\n  )\n', ""))
assert.equal(S.remove(file, 5), null)

// Adding; text can't break out of its string.
assert.equal(S.applyDraft("-- x", -1, { command: "firefox", delay: null }).text, '-- x\no.launch_on_start("firefox")\n')
assert.equal(S.applyDraft("", -1, { command: "A=1 x", delay: "2" }).source, 'o.exec_on_start("sleep 2; A=1 x")')
const hostile = S.applyDraft("", -1, { command: 'x") os.execute("y\\', delay: null })
edited.push(hostile.text)
assert.equal(S.parseStartup(hostile.text)[0].command, 'x") os.execute("y\\')
for (const command of ["firefox", "a 'b c'", 'a "x&y"', "a; b", "cd x && y"]) for (const delay of [null, "1.5"]) {
  const made = S.applyDraft(file, -1, { command, delay })
  const back = S.parseStartup(made.text)[made.index]
  assert.deepStrictEqual([back.command, back.delay], [command, Number(delay) || 0], made.source)
}
assert(!S.needsShell('web "https://x?a=1&b=2"') && !S.needsShell("app --a=b") && S.needsShell("a | b"))

assert.equal(S.problem({ command: " ", delay: null }), "problem.command")
assert.equal(S.problem({ command: "a", delay: "0" }), "problem.delay")
assert.equal(S.problem({ command: "a", delay: "1; x" }), "problem.delay")
assert.equal(S.problem({ command: "a", delay: "5" }), "")

// Desktop entries.
const entry = "[Desktop Entry]\nName=App\nName[fr]=Appli\nExec=app --bg %U\nIcon=app\n\n[Desktop Action x]\nExec=other\n"
const show = (user, system, extra) => S.describeDesktop({ id: "app.desktop", user, system, ...extra }, "Hyprland", "fr")
const own = show(entry, null)
assert.deepStrictEqual(own, { id: "app.desktop", name: "Appli", icon: "app", command: "app --bg %U", enabled: true, own: true, removable: true })
const offText = S.toggleDesktop({ user: entry, system: null }, own)
assert.equal(show(offText, null).enabled, false)
assert.equal(S.toggleDesktop({ user: offText }, show(offText, null)), entry)
const sys = show(null, entry)
assert(sys.enabled && !sys.own && !sys.removable)
const mask = S.toggleDesktop({ user: null, system: entry }, sys)
assert.equal(mask, "[Desktop Entry]\nHidden=true\n")
assert(!show(mask, entry).enabled && show(mask, entry).name === "Appli")
assert.equal(S.toggleDesktop({ user: mask, system: entry }, show(mask, entry)), "")
assert(!show(entry, entry).removable)
assert.equal(show(mask, null), null, "nothing left to turn on")
assert.equal(show(null, entry, { missing: true }), null)
for (const [key, value] of [["OnlyShowIn", "GNOME;KDE;"], ["NotShowIn", "Hyprland;"], ["X-systemd-skip", "true"], ["X-GNOME-Autostart-Phase", "Initialization"]])
  assert.equal(show(null, S.setKey(entry, key, value)), null, key)
assert(show(null, S.setKey(entry, "OnlyShowIn", "Hyprland;")))
assert.equal(S.setKey(entry, "Exec", "new"), entry.replace("app --bg %U", "new"))
assert.equal(S.setKey("[Desktop Entry]", "Hidden", "true"), "[Desktop Entry]\nHidden=true\n")

// Applications.
const apps = [
  { id: "firefox", name: "Firefox", command: ["/usr/lib/firefox/firefox", "%u"], terminal: false },
  { id: "music", name: "Music", command: ["pear-desktop"], terminal: false },
  { id: "btop", name: "btop", command: ["btop"], terminal: true },
  { id: "web1", name: "One", command: ["launch-webapp", "https://one?a&b"], terminal: false },
  { id: "web2", name: "Two", command: ["launch-webapp", "https://two"], terminal: false }
]
assert.equal(S.appCommand(apps[0]), "/usr/lib/firefox/firefox")
assert.equal(S.appCommand(apps[2]), "omarchy-launch-tui btop")
assert.equal(S.appCommand(apps[3]), "launch-webapp 'https://one?a&b'")
apps.forEach(a => assert.equal(S.appFor(S.appCommand(a), apps), a))
assert.equal(S.appFor("A=1 firefox --headless", apps).id, "firefox")
assert.equal(S.appFor("web2 --x", apps).id, "web2")
assert.equal(S.appFor("music.desktop", apps).id, "music")
assert.equal(S.appFor("launch-webapp https://three", apps), null)
assert.equal(S.appFor("nothing", apps), null)
const inFolder = { id: "My Game", name: "Game", command: ["bash", "game.sh"], terminal: false, folder: "/games" }
assert.equal(S.appCommand(inFolder), "gtk-launch 'My Game'")
assert.equal(S.appFor("gtk-launch 'My Game'", [inFolder]), inFolder)
assert.equal(S.appFor("gtk-launch other", [inFolder]), null)
assert.equal(S.appFor("bash x.sh", [inFolder]), null)
assert.deepStrictEqual(S.words(`a "b \\"c" 'd e' f\\ g`), ["a", 'b "c', "d e", "f g"])
assert.deepStrictEqual(S.searchApps(apps, "o").map(a => a.id), ["web1", "btop", "firefox", "web2", "music"])

// Every edited file still compiles, where Lua is around to say so.
for (const text of edited) {
  try { execFileSync("luajit", ["-e", "local s=io.read('*a'); local f,e=loadstring(s); if not f then io.stderr:write(e) os.exit(1) end"], { input: text }) }
  catch (e) { if (e.code !== "ENOENT") throw e }
}
console.log("startup store tests passed")
