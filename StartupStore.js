.pragma library

// Reads and edits what starts with the session, without running any of it:
//
// - in Hyprland's Lua configuration, o.launch_on_start(...), o.exec_on_start(...)
//   and the hl.exec_cmd(...) calls in an hl.on("hyprland.start", ...) handler.
//   One that is commented out on a line of its own counts as turned off.
// - XDG autostart entries, the .desktop files in ~/.config/autostart and
//   /etc/xdg/autostart.
//
// An edit replaces only the characters it has to. Commands built by code
// (variables, function calls) are reported as locked and never touched.

// ----------------------------------------------------------------------- lua

function longBracket(text, i) {
  var m = /^\[(=*)\[/.exec(text.substr(i, 40))
  if (!m) return null
  var close = text.indexOf("]" + m[1] + "]", i + m[0].length)
  return { open: m[0].length, close: close < 0 ? text.length : close, end: close < 0 ? text.length : close + m[0].length }
}

// The end of the comment or whitespace at i, or i itself.
function skipTrivia(text, i) {
  while (i < text.length) {
    if (/\s/.test(text[i])) { i++; continue }
    if (text.substr(i, 2) !== "--") break
    var long = longBracket(text, i + 2)
    if (long) { i = long.end; continue }
    var eol = text.indexOf("\n", i)
    i = eol < 0 ? text.length : eol
  }
  return i
}

function stringEnd(text, i) {
  if (text[i] === "[") {
    var long = longBracket(text, i)
    return long ? long.end : i
  }
  if (text[i] !== '"' && text[i] !== "'") return i
  var quote = text[i]
  for (var j = i + 1; j < text.length; j++) {
    if (text[j] === "\\") j++
    else if (text[j] === quote || text[j] === "\n") return j + 1
  }
  return text.length
}

function unquote(raw) {
  if (raw[0] === "[") {
    var long = longBracket(raw, 0)
    return raw.slice(long.open, long.close).replace(/^\n/, "")
  }
  var plain = { n: "\n", t: "\t", r: "\r", a: "\x07", b: "\b", f: "\f", v: "\v" }
  return raw.slice(1, -1).replace(/\\(x[0-9a-fA-F]{2}|\d{1,3}|[\s\S])/g, function(all, c) {
    if (/^x./.test(c)) return String.fromCharCode(parseInt(c.slice(1), 16))
    if (/^\d/.test(c)) return String.fromCharCode(Number(c))
    return plain[c] || c
  })
}

function quote(value) {
  return '"' + String(value).replace(/[\x00-\x1f\x7f]/g, "").replace(/\\/g, "\\\\").replace(/"/g, '\\"') + '"'
}

// Whatever stands at i up to the , ; } or ) that ends it.
function expressionEnd(text, i) {
  var depth = 0
  var end = i
  while (i < text.length) {
    i = skipTrivia(text, i)
    if (i >= text.length) break
    var after = stringEnd(text, i)
    var word = after > i ? null : /^[A-Za-z_]\w*/.exec(text.substr(i, 80))
    if (after > i) i = after
    else if (word) {
      if (/^(function|if|do|repeat)$/.test(word[0])) depth++
      else if (/^(end|until)$/.test(word[0])) depth--
      i += word[0].length
    } else {
      var c = text[i]
      if (depth === 0 && /[,;})]/.test(c)) break
      if (/[({[]/.test(c)) depth++
      else if (/[)}\]]/.test(c)) depth--
      i++
    }
    end = i
  }
  return end
}

var CALL = /^(?:(o)\s*\.\s*(launch_on_start|exec_on_start)|(hl)\s*\.\s*(exec_cmd))\s*\(/

// Calls fn(position, previous token) at every token that starts a word, and
// comment(start, end) for every line comment.
function walk(text, word, comment) {
  var i = 0
  var previous = ""
  while (i < text.length) {
    if (/\s/.test(text[i])) { i++; continue }
    if (text.substr(i, 2) === "--") {
      var long = longBracket(text, i + 2)
      var end = long ? long.end : text.indexOf("\n", i)
      if (!long) {
        if (end < 0) end = text.length
        if (comment) comment(i, end)
      }
      i = end
      continue
    }
    var after = stringEnd(text, i)
    if (after > i) { i = after; previous = "string"; continue }
    var m = /^[A-Za-z_]\w*/.exec(text.substr(i, 80))
    if (!m) { previous = text[i]; i++; continue }
    var next = word(i, previous)
    previous = next ? ")" : m[0]
    i = next || i + m[0].length
  }
}

// The bodies of the hl.on("hyprland.start", function() ... end) handlers.
function startHandlers(text) {
  var ranges = []
  walk(text, function(i) {
    var m = /^hl\s*\.\s*on\s*\(\s*(["'])hyprland\.start\1\s*,\s*(?=function\b)/.exec(text.substr(i, 200))
    if (m) ranges.push({ start: i + m[0].length, end: expressionEnd(text, i + m[0].length) })
    return 0
  })
  return ranges
}

// The call at i, or null: its function's name and its first argument's place.
function parseCall(text, i) {
  var m = CALL.exec(text.substr(i, 120))
  if (!m) return null
  var argStart = skipTrivia(text, i + m[0].length)
  var argEnd = expressionEnd(text, argStart)
  if (argEnd <= argStart) return null
  var close = skipTrivia(text, argEnd)
  while (text[close] === ",") {
    var start = skipTrivia(text, close + 1)
    close = skipTrivia(text, expressionEnd(text, start))
    if (close <= start) break
  }
  if (text[close] !== ")") return null
  return { fn: (m[1] || m[3]) + "." + (m[2] || m[4]), start: i, end: close + 1, argStart: argStart, argEnd: argEnd }
}

// What an argument runs: { command, delay, app }, app being a launch through
// uwsm-app, or null when code decides.
function parseCommand(source, fn) {
  var i = 0
  var parts = [] // Strings, and o.launch(string) as { launch }.
  while (true) {
    i = skipTrivia(source, i)
    var launch = /^o\s*\.\s*launch\s*\(\s*/.exec(source.slice(i))
    if (launch) i += launch[0].length
    var end = stringEnd(source, i)
    if (end === i) return null
    var value = unquote(source.slice(i, end))
    i = skipTrivia(source, end)
    if (launch) {
      if (source[i] !== ")") return null
      i = skipTrivia(source, i + 1)
    }
    parts.push(launch ? { launch: value } : value)
    if (i >= source.length) break
    if (source.substr(i, 2) !== "..") return null
    i += 2
  }
  if (parts.length > 2 || (parts.length === 2 && (typeof parts[0] !== "string" || typeof parts[1] === "string"))) return null
  var out = { command: "", delay: 0, app: fn === "o.launch_on_start" }
  var last = parts[parts.length - 1]
  var text = typeof last === "string" ? last : parts.length === 2 ? parts[0] : ""
  if (out.app) {
    if (parts.length > 1 || typeof last !== "string") return null
    out.command = last
    return out
  }
  var sleep = /^\s*sleep\s+(\d+(?:\.\d+)?)s?\s*(?:&&|;)\s*/.exec(text)
  if (sleep) { out.delay = Number(sleep[1]); text = text.slice(sleep[0].length) }
  if (typeof last !== "string") {
    if (text !== "") return null
    out.app = true
    out.command = last.launch
    return out
  }
  var scoped = /^\s*uwsm-app\s+--\s+/.exec(text)
  out.app = !!scoped
  out.command = scoped ? text.slice(scoped[0].length) : text
  return out
}

function parseStartup(text) {
  text = String(text || "")
  var handlers = startHandlers(text)
  var entries = []
  function starts(call) {
    return call.fn !== "hl.exec_cmd" || handlers.some(function(h) { return call.start > h.start && call.start < h.end })
  }
  function add(call, enabled, markStart) {
    var source = text.slice(call.argStart, call.argEnd)
    var parsed = parseCommand(source, call.fn)
    var lineStart = text.lastIndexOf("\n", markStart - 1) + 1
    var alone = /^\s*$/.test(text.slice(lineStart, markStart)) && /^[ \t]*;?[ \t]*(--[^\n]*)?(?=\n|$)/.test(text.slice(call.end))
    entries.push({
      index: entries.length, enabled: enabled, fn: call.fn, start: call.start, end: call.end, markStart: markStart,
      argStart: call.argStart, argEnd: call.argEnd,
      line: text.slice(0, call.start).split("\n").length,
      raw: source.replace(/\s+/g, " "),
      locked: !parsed,
      command: parsed ? parsed.command : "", delay: parsed ? parsed.delay : 0, app: !!parsed && parsed.app,
      // Only a call alone on its lines can be taken out safely, and only one
      // on a single line can be commented out and found again.
      removable: alone,
      toggleable: alone && text.slice(call.start, call.end).indexOf("\n") < 0
    })
  }
  walk(text, function(i, previous) {
    if (/^(function|\.|:)$/.test(previous)) return 0
    var call = parseCall(text, i)
    if (!call || !starts(call)) return 0
    add(call, true, call.start)
    return call.end
  }, function(start, end) {
    var lead = /^--+\s*/.exec(text.slice(start, end))[0].length
    var line = text.slice(0, end)
    var call = parseCall(line, start + lead)
    if (!call || !starts(call) || !/^[ \t]*;?[ \t]*(--.*)?$/.test(line.slice(call.end))) return
    // The example in Omarchy's stock autostart.lua is nobody's application.
    if (/^o\.launch_on_start\("my-service"\)$/.test(line.slice(call.start, call.end))) return
    var lineStart = text.lastIndexOf("\n", start - 1) + 1
    if (/^\s*$/.test(text.slice(lineStart, start))) add(call, false, start)
  })
  return entries
}

// Whether a command needs the shell itself, so it can't be handed to uwsm-app.
function needsShell(command) {
  var bare = String(command).replace(/\\./g, "").replace(/'[^']*'|"[^"]*"/g, "")
  return /[;&|()<>\n]/.test(bare) || /^\s*(\w+=|(cd|exec|export|source|if|for|while|\.)\s)/.test(bare)
}

// The function and argument that run a draft, { command, delay }. inHandler
// keeps to hl.exec_cmd, which is what works there.
function callFor(draft, app, inHandler) {
  var command = draft.command.trim()
  var delay = Number(draft.delay) || 0
  var wait = delay > 0 ? "sleep " + delay + "; " : ""
  if (!app) return { fn: inHandler ? "hl.exec_cmd" : "o.exec_on_start", arg: quote(wait + command) }
  if (!inHandler && !wait) return { fn: "o.launch_on_start", arg: quote(command) }
  return { fn: inHandler ? "hl.exec_cmd" : "o.exec_on_start", arg: (wait ? quote(wait) + " .. " : "") + "o.launch(" + quote(command) + ")" }
}

// The file with the draft in it, as { text, source, index }. index -1 adds one.
function applyDraft(text, index, draft) {
  text = String(text || "")
  if (index < 0) {
    var made = callFor(draft, !needsShell(draft.command), false)
    var source = made.fn + "(" + made.arg + ")"
    var glue = text === "" || /\n$/.test(text) ? "" : "\n"
    return { text: text + glue + source + "\n", source: source, index: parseStartup(text).length }
  }
  var entry = parseStartup(text)[index]
  if (entry.locked || (entry.command === draft.command.trim() && entry.delay === (Number(draft.delay) || 0)))
    return { text: text, source: text.slice(entry.start, entry.end), index: index }
  var call = callFor(draft, entry.app && !needsShell(draft.command), entry.fn === "hl.exec_cmd")
  var name = /^[^(]*/.exec(text.slice(entry.start, entry.end))[0]
  var middle = text.slice(entry.start + name.length, entry.argStart)
  var tail = text.slice(entry.argEnd, entry.end)
  var out = call.fn + middle + call.arg + tail
  return { text: text.slice(0, entry.start) + out + text.slice(entry.end), source: out, index: index }
}

// The file with an entry commented out, or back in; null when it can't be.
function toggle(text, index) {
  var entry = parseStartup(text)[index]
  if (!entry || !entry.toggleable) return null
  var out = entry.enabled ? text.slice(0, entry.start) + "-- " + text.slice(entry.start)
    : text.slice(0, entry.markStart) + text.slice(entry.start)
  var after = parseStartup(out)[index]
  return after && after.enabled !== entry.enabled && after.raw === entry.raw ? out : null
}

function remove(text, index) {
  var entry = parseStartup(text)[index]
  if (!entry || !entry.removable) return null
  var start = text.lastIndexOf("\n", entry.markStart - 1) + 1
  var end = text.indexOf("\n", entry.end)
  return text.slice(0, start) + (end < 0 ? "" : text.slice(end + 1))
}

// What is wrong with a draft, as a translation key, or "".
function problem(draft) {
  if (!draft.command.trim()) return "problem.command"
  if (/[\x00-\x1f\x7f]/.test(draft.command)) return "problem.command"
  if (draft.delay !== null && !(/^\d{1,4}(\.\d+)?$/.test(String(draft.delay).trim()) && Number(draft.delay) > 0)) return "problem.delay"
  return ""
}

// ----------------------------------------------------------- desktop entries

// The place of each key's line in the [Desktop Entry] group.
function desktopLines(text) {
  var found = {}
  var inside = false
  var at = 0
  String(text || "").split("\n").forEach(function(line) {
    var group = /^\s*\[([^\]]*)\]\s*$/.exec(line)
    if (group) inside = group[1] === "Desktop Entry"
    var m = inside && /^([A-Za-z0-9-]+(?:\[[^\]]+\])?)\s*=\s*(.*?)\s*$/.exec(line)
    if (m) found[m[1]] = { value: m[2], start: at, end: at + line.length }
    at += line.length + 1
  })
  return found
}

function setKey(text, key, value) {
  var line = desktopLines(text)[key]
  if (line) return text.slice(0, line.start) + key + "=" + value + text.slice(line.end)
  var head = /^[ \t]*\[Desktop Entry\][^\n]*(\n|$)/m.exec(text)
  if (!head) return "[Desktop Entry]\n" + key + "=" + value + "\n" + text
  var at = head.index + head[0].length
  return text.slice(0, at) + (head[1] ? "" : "\n") + key + "=" + value + "\n" + text.slice(at)
}

function dropKey(text, key) {
  var line = desktopLines(text)[key]
  return line ? text.slice(0, line.start) + text.slice(line.end + 1) : text
}

// An autostart entry as the editor shows it, or null when it never starts in
// this session. file is { id, user, system, missing }: the user's text and the
// system's, each null without one, and whether TryExec's program is missing.
function describeDesktop(file, desktop, language) {
  var user = file.user === null ? null : desktopLines(file.user)
  var system = file.system === null ? null : desktopLines(file.system)
  // A user file without a command is only there to turn the system's off.
  var mask = !!user && !user.Exec
  var keys = mask ? system : (user || system)
  if (!keys || !keys.Exec || file.missing) return null
  function value(key) { return keys[key] ? keys[key].value : "" }
  function lists(key) {
    var names = value(key).split(";")
    return String(desktop || "").split(":").some(function(d) { return d !== "" && names.indexOf(d) >= 0 })
  }
  if (value("X-systemd-skip") === "true" || value("X-GNOME-Autostart-Phase")) return null
  if ((keys.OnlyShowIn && !lists("OnlyShowIn")) || lists("NotShowIn")) return null
  var hidden = (mask ? user : keys).Hidden
  var lang = String(language || "").replace("-", "_")
  return {
    id: file.id,
    name: value("Name[" + lang + "]") || value("Name[" + lang.split("_")[0] + "]") || value("Name") || file.id.replace(/\.desktop$/, ""),
    icon: value("Icon"),
    command: value("Exec"),
    enabled: !(hidden && hidden.value === "true"),
    own: !!user && !mask,
    // Without the user's file the system's would start again.
    removable: !!user && !mask && !system
  }
}

// The user's file with the entry turned on or off; "" for no file at all.
function toggleDesktop(file, info) {
  if (info.enabled) return file.user === null ? "[Desktop Entry]\nHidden=true\n" : setKey(file.user, "Hidden", "true")
  return info.own ? dropKey(file.user, "Hidden") : ""
}

// -------------------------------------------------------------- applications

// A shell command's words, as far as quotes go.
function words(command) {
  var out = []
  var re = /(?:[^\s"'\\]|\\.|"(?:[^"\\]|\\.)*"|'[^']*')+/g
  var m
  while ((m = re.exec(String(command)))) out.push(m[0].replace(/\\(.)|"((?:[^"\\]|\\.)*)"|'([^']*)'/g, function(all, c, d, s) {
    return c !== undefined ? c : d !== undefined ? d.replace(/\\(["\\$`])/g, "$1") : s
  }))
  return out
}

function shellWord(word) {
  return /^[\w@%+=:,.\/~-]+$/.test(word) && word !== "" ? word : "'" + String(word).replace(/'/g, "'\\''") + "'"
}

// An application's command as a startup command: without the field codes left
// for a launcher to fill in, and in a terminal if that is where it belongs.
// One that has to run in its own folder is left to its launcher.
function appCommand(app) {
  if (app.folder) return "gtk-launch " + shellWord(app.id)
  var list = (app.command || []).filter(function(w) { return !/^%[a-zA-Z]$/.test(w) })
  // Flatpak's markers around the files it is given.
  list = list.filter(function(w) { return w !== "@@" && w !== "@@u" })
  return (app.terminal ? ["omarchy-launch-tui"] : []).concat(list).map(shellWord).join(" ")
}

function program(list) {
  var rest = list.slice()
  if (/(^|\/)env$/.test(rest[0] || "")) rest.shift()
  while (/^\w+=/.test(rest[0] || "")) rest.shift()
  return String(rest[0] || "").replace(/^.*\//, "")
}

// The application a command starts, from [{ id, name, command, terminal, folder }], or
// null. One that shares its program with others has to match in full.
function appFor(command, apps) {
  var target = words(command)
  if (target.length === 0) return null
  var id = target[0].replace(/\.desktop$/, "")
  var full = target.join("\n")
  var name = program(target)
  var byProgram = []
  for (var i = 0; i < apps.length; i++) {
    if (target[0] !== id && apps[i].id === id) return apps[i]
    var own = words(appCommand(apps[i]))
    if (own.length === 0) continue
    if (own.join("\n") === full) return apps[i]
    if (program(own) === name && !apps[i].folder) byProgram.push(apps[i])
  }
  if (byProgram.length === 1) return byProgram[0]
  // A program is often named like its application's launcher.
  return apps.filter(function(a) { return a.id === name })[0] || null
}

function searchApps(apps, query) {
  var q = String(query || "").trim().toLowerCase()
  function rank(app) {
    var name = app.name.toLowerCase()
    return name.indexOf(q) === 0 ? 0 : name.indexOf(q) > 0 ? 1 : (app.id + " " + app.command.join(" ")).toLowerCase().indexOf(q) >= 0 ? 2 : 3
  }
  return apps.map(function(a) { return { app: a, rank: rank(a) } }).filter(function(r) { return r.rank < 3 })
    .sort(function(a, b) { return a.rank - b.rank || a.app.name.localeCompare(b.app.name) })
    .map(function(r) { return r.app })
}
