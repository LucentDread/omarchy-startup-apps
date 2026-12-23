import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "StartupStore.js" as StartupStore

// Startup apps editor. Opened from the bar widget, or with
// `omarchy-shell shell toggle lucentdread.startup-apps '{}'`.
Item {
  id: root

  property var shell: null
  property var manifest: null

  readonly property string pluginId: "lucentdread.startup-apps"
  property string script: decodeURIComponent(String(Qt.resolvedUrl("startup-apps.sh")).replace(/^file:\/\//, ""))

  property bool opened: false
  property bool loaded: false
  property var targetScreen: null

  property var files: []
  property var apps: []       // Installed applications, as StartupStore takes them.
  property var startup: []    // Rows for what starts with the session.
  property var openApps: []   // Installed applications with a window open.
  readonly property var rows: buildRows(startup, openApps, apps, searchField.text)
  property alias search: searchField.text

  // The row the form is about: one of startup, or { kind: "new", app } to add.
  property var current: null
  property bool delayOn: false

  property string status: ""
  property bool statusIsError: false
  property bool confirmDelete: false
  // Set while saving: what to select and say once everything is read again.
  property var pending: null

  // Themes make this translucent, counting on a blur that is only set up for
  // Omarchy's own menu; the card draws it opaque to stay readable.
  readonly property color background: Commons.Color.menu.background
  readonly property color foreground: Commons.Color.menu.text
  readonly property color accent: Commons.Color.accent
  readonly property string fontFamily: Style.font.menuFamily

  readonly property bool editing: current !== null
  readonly property bool isDesktop: editing && current.kind === "desktop"
  readonly property bool editable: editing && (current.kind === "new" || (isDesktop ? current.info.own : !current.info.locked))
  readonly property var draft: ({ command: commandField.text, delay: delayOn && !isDesktop ? delayField.text : null })
  readonly property string problem: editable ? StartupStore.problem(draft) : ""
  readonly property var result: editable && problem === "" ? resultOf(current, draft) : null
  readonly property bool dirty: !!result && result.text !== result.before
  readonly property bool busy: saveProc.running || listProc.running || pending !== null

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ------------------------------------------------------------ open / close

  function open(payloadJson) {
    targetScreen = focusedScreen()
    current = null
    loaded = false
    pending = null
    searchField.text = ""
    say("", false)
    opened = true
    searchField.forceActiveFocus()
    refresh()
  }

  function close() { opened = false }

  function dismiss() {
    if (shell && typeof shell.hide === "function" && shell.hide((manifest && manifest.id) || pluginId)) return
    close()
  }

  function focusedScreen() {
    var monitor = Hyprland.focusedMonitor
    var name = monitor ? String(monitor.name || "") : ""
    for (var i = 0; i < Quickshell.screens.length; i++)
      if (Quickshell.screens[i].name === name) return Quickshell.screens[i]
    return Quickshell.screens.length > 0 ? Quickshell.screens[0] : null
  }

  function say(text, isError) {
    status = text
    statusIsError = isError
    confirmDelete = false
  }

  // ----------------------------------------------------------------- loading

  function refresh() { listProc.running = true }

  function finishList(text) {
    var data = null
    try { data = JSON.parse(text) } catch (e) { data = null }
    var next = pending
    pending = null
    if (!data || !Array.isArray(data.files) || data.files.length === 0) {
      say(strings.t("error.load"), true)
      return
    }
    files = data.files
    apps = installedApps()
    startup = startupRows(data)
    openApps = runningApps(data.classes)
    loaded = true

    // The form keeps what was typed when something else was changed.
    if (current && current.kind !== "new") {
      var again = rowByKey(current.key)
      current = again && again.source === current.source ? again : null
    }
    if (!next) return
    if (next.select) edit(rowByKey(next.select))
    say(next.status, next.isError === true)
  }

  function installedApps() {
    var out = []
    var values = DesktopEntries.applications.values || []
    for (var i = 0; i < values.length; i++) {
      var e = values[i]
      var command = []
      for (var w = 0; w < e.command.length; w++) command.push(String(e.command[w]))
      if (command.length > 0) out.push({ id: String(e.id), name: String(e.name || e.id), icon: String(e.icon || ""), command: command, terminal: e.runInTerminal === true, folder: String(e.workingDirectory || "") })
    }
    return out
  }

  function startupRows(data) {
    var out = []
    for (var f = 0; f < data.files.length; f++) {
      var entries = StartupStore.parseStartup(data.files[f].text)
      for (var i = 0; i < entries.length; i++) {
        var e = entries[i]
        var app = e.locked ? null : StartupStore.appFor(e.command, apps)
        out.push({ kind: "hypr", key: data.files[f].path + ":" + i, source: e.raw, info: e, app: app,
          path: data.files[f].path, fileName: data.files[f].name,
          name: app ? app.name : e.locked ? e.raw : e.command, icon: app ? app.icon : "",
          enabled: e.enabled, toggleable: e.toggleable, removable: e.removable })
      }
    }
    // By file name, so one keeps its place when it is turned on or off.
    data.entries.sort(function(a, b) { return a.id.toLowerCase() < b.id.toLowerCase() ? -1 : 1 })
    for (var d = 0; d < data.entries.length; d++) {
      var file = data.entries[d]
      var info = StartupStore.describeDesktop(file, data.desktop, Commons.I18n.formatLocale)
      if (!info) continue
      out.push({ kind: "desktop", key: file.id, source: info.command, info: info, app: StartupStore.appFor(info.command, apps),
        file: file, path: info.own ? file.userPath : file.systemPath, fileName: file.id,
        name: info.name, icon: info.icon, enabled: info.enabled, toggleable: true, removable: info.removable })
    }
    return out
  }

  function runningApps(classes) {
    var out = []
    for (var i = 0; i < classes.length; i++) {
      // Omarchy names the windows of terminal applications after their command.
      var id = classes[i].replace(/^org\.omarchy\./, "")
      var entry = DesktopEntries.heuristicLookup(id)
      if (!entry) continue
      for (var a = 0; a < apps.length; a++)
        if (apps[a].id === String(entry.id) && out.indexOf(apps[a]) < 0 && !startupOf(apps[a])) out.push(apps[a])
    }
    return out
  }

  function startupOf(app) {
    for (var i = 0; i < startup.length; i++) if (startup[i].app && startup[i].app.id === app.id) return startup[i]
    return null
  }

  function rowByKey(key) {
    for (var i = 0; i < startup.length; i++) if (startup[i].key === key) return startup[i]
    return null
  }

  function buildRows(startup, openApps, apps, search) {
    var query = search.trim()
    var lower = query.toLowerCase()
    var shown = startup.filter(function(r) { return (r.name + " " + r.source).toLowerCase().indexOf(lower) >= 0 })
    var out = []
    if (shown.length > 0 || query === "") out.push({ kind: "section", title: "section.startup" })
    out = out.concat(shown)
    if (shown.length === 0 && query === "" && loaded) out.push({ kind: "none" })
    var found = query === "" ? openApps : StartupStore.searchApps(apps, query).slice(0, 40)
    if (found.length > 0) out.push({ kind: "section", title: query === "" ? "section.open" : "section.apps" })
    for (var i = 0; i < found.length; i++) {
      var own = startupOf(found[i])
      out.push({ kind: "app", app: found[i], already: !!own && own.enabled })
    }
    if (query !== "") out.push({ kind: "command", command: query })
    return out
  }

  function fileText(path) {
    for (var i = 0; i < files.length; i++) if (files[i].path === path) return files[i].text
    return ""
  }

  // New ones go where Omarchy keeps them, or in the main file without it.
  function defaultFile() {
    for (var i = 0; i < files.length; i++) if (files[i].name === "autostart.lua") return files[i]
    return files[0]
  }

  // ----------------------------------------------------------------- editing

  function choose(row) {
    if (row.kind === "hypr" || row.kind === "desktop") edit(row)
    else if (row.kind === "app") add(row.app)
    else if (row.kind === "command") add(null, row.command)
  }

  function add(app, command) {
    var existing = app ? startupOf(app) : null
    if (existing) { edit(existing); return }
    fill({ kind: "new", key: "", source: "", app: app, name: app ? app.name : "", path: defaultFile().path, fileName: defaultFile().name,
      enabled: true, toggleable: true, removable: false }, app ? StartupStore.appCommand(app) : command, 0)
  }

  function edit(row) {
    if (row) fill(row, row.info.command, row.info.delay || 0)
    else current = null
  }

  function fill(row, command, delay) {
    current = row
    commandField.text = command
    commandField.cursorPosition = 0
    delayOn = delay > 0
    delayField.text = delay > 0 ? String(delay) : "5"
    say("", false)
  }

  // The text a draft makes of its file, with the line to show for it.
  function resultOf(row, draft) {
    if (row.kind === "desktop") {
      var command = draft.command.trim()
      return { before: row.file.user, source: "Exec=" + command,
        text: command === row.info.command ? row.file.user : StartupStore.setKey(row.file.user, "Exec", command) }
    }
    var before = fileText(row.path)
    var made = StartupStore.applyDraft(before, row.kind === "new" ? -1 : row.info.index, draft)
    return { before: before, text: made.text, source: made.source, key: row.path + ":" + made.index }
  }

  function save() {
    if (!dirty || busy) return
    write(current, result.text, { select: isDesktop ? current.key : result.key, status: strings.t("status.saved").arg(current.fileName) })
  }

  function toggleRow(row) {
    if (busy || !row.toggleable) return
    var text = row.kind === "desktop" ? StartupStore.toggleDesktop(row.file, row.info) : StartupStore.toggle(fileText(row.path), row.info.index)
    if (text !== null) write(row, text, { status: strings.t(row.enabled ? "status.off" : "status.on").arg(row.name) })
  }

  function removeCurrent() {
    if (busy) return
    if (!confirmDelete) { confirmDelete = true; return }
    var row = current
    var text = row.kind === "desktop" ? "" : StartupStore.remove(fileText(row.path), row.info.index)
    if (text === null) return
    current = null
    write(row, text, { status: strings.t("status.deleted").arg(row.name) })
  }

  function write(row, text, after) {
    say("", false)
    saveProc.after = after
    saveProc.command = row.kind === "desktop" ? ["bash", script, "entry", row.file.id, row.file.user || "", text]
      : ["bash", script, "save", row.path, fileText(row.path), text]
    saveProc.running = true
  }

  function finishSave(code, message) {
    if (code === 0) {
      pending = saveProc.after
      refresh()
    } else if (code === 3) {
      pending = { status: strings.t("error.changed"), isError: true }
      refresh()
    } else {
      say(strings.t(code === 4 ? "error.rejected" : "error.save").arg(message.replace(/\s+/g, " ").trim()), true)
    }
  }

  function runNow() {
    if (isDesktop) Quickshell.execDetached(["gio", "launch", current.path])
    else {
      var command = draft.command.trim()
      var scoped = (current.kind === "new" || current.info.app) && !StartupStore.needsShell(command)
      Quickshell.execDetached(["bash", script, "run", (scoped ? "uwsm-app -- " : "") + command])
    }
    say(strings.t("status.run").arg(current.name || draft.command), false)
  }

  function openFile() {
    Quickshell.execDetached(["omarchy-launch-editor", current.path])
    dismiss()
  }

  // ------------------------------------------------------------------- texts

  function rowTitle(row) {
    return row.kind === "app" ? row.app.name : row.kind === "command" ? row.command : row.name || ""
  }

  function rowSummary(row) {
    if (row.kind === "app") return StartupStore.appCommand(row.app)
    if (row.kind === "command") return strings.t("list.command")
    if (row.kind !== "hypr" && row.kind !== "desktop") return ""
    if (row.kind === "desktop") return row.info.command
    var parts = [row.fileName]
    if (row.info.delay > 0) parts.push(strings.t("list.delay").arg(Commons.I18n.formatNumber(row.info.delay)))
    if (!row.info.locked && row.info.command !== row.name) parts.push(row.info.command)
    return parts.join(" · ")
  }

  function sourceText(row) {
    if (row.kind === "hypr") return strings.t("source.hypr").arg(row.fileName).arg(row.info.line)
    if (row.kind === "desktop") return strings.t(row.info.own ? "source.own" : "source.system").arg(row.path.replace(/\/[^\/]*$/, "").replace(Quickshell.env("HOME"), "~"))
    return row.fileName
  }

  function iconSource(name) {
    if (!name) return ""
    return name[0] === "/" ? "file://" + encodeURI(name) : Quickshell.iconPath(name, true)
  }

  function tint(alpha) { return Qt.rgba(foreground.r, foreground.g, foreground.b, alpha) }

  // --------------------------------------------------------------- processes

  // Applications installed, or first listed, while the editor is open.
  Connections {
    target: DesktopEntries.applications
    function onValuesChanged() { if (root.opened && root.loaded) reload.restart() }
  }
  Timer { id: reload; interval: 200; onTriggered: if (!root.busy) root.refresh() }

  Process {
    id: listProc
    command: ["bash", root.script, "list"]
    stdout: StdioCollector { id: listOut; waitForEnd: true }
    onExited: root.finishList(listOut.text)
  }

  Process {
    id: saveProc
    property var after: null
    stderr: StdioCollector { id: saveErr; waitForEnd: true }
    onExited: function(code) { root.finishSave(code, saveErr.text) }
  }

  // -------------------------------------------------------------- components

  component Label: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
  }

  component Input: TextField {
    foreground: root.foreground
    font.family: root.fontFamily
    selectByMouse: true
    onAccepted: root.save()
    Keys.onEscapePressed: root.dismiss()
  }

  component Action: Button {
    foreground: root.foreground
    fontFamily: root.fontFamily
    bordered: true
    opacity: enabled ? 1 : 0.4
  }

  // ------------------------------------------------------------------ window

  PanelWindow {
    id: panel
    visible: root.opened && !!root.targetScreen
    screen: root.targetScreen
    anchors { top: true; bottom: true; left: true; right: true }
    exclusionMode: ExclusionMode.Ignore
    color: "transparent"
    WlrLayershell.namespace: "lucentdread-startup-apps"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    Rectangle { anchors.fill: parent; color: Commons.Color.menu.scrim }
    MouseArea { anchors.fill: parent; onClicked: root.dismiss() }

    BorderSurface {
      id: card
      width: Math.min(Style.space(920), panel.width - Style.gapsOut * 2)
      height: Math.min(Style.space(600), panel.height - Style.gapsOut * 2)
      anchors.centerIn: parent
      radius: Style.cornerRadius
      color: Qt.rgba(root.background.r, root.background.g, root.background.b, 1)
      borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.menu.border, Math.max(1, Style.space(2)))
      padding: Style.spacing.panelPadding

      MouseArea { anchors.fill: parent; onClicked: keys.forceActiveFocus() }

      FocusScope {
        id: keys
        focus: true
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset
        Keys.onEscapePressed: root.dismiss()

        // -------------------------------------------------------------- list
        Item {
          id: side
          width: Math.round(parent.width * 0.44)
          height: parent.height

          Label {
            id: title
            width: parent.width
            text: strings.t("title")
            font.pixelSize: Style.font.heading
            font.bold: true
          }
          Input {
            id: searchField
            anchors.top: title.bottom
            anchors.topMargin: Style.spacing.lg
            width: parent.width
            focus: true
            placeholderText: strings.t("search")
            onAccepted: {
              if (text.trim() === "" || root.busy) return
              for (var i = 0; i < root.rows.length; i++)
                if (root.rows[i].kind !== "section") { root.choose(root.rows[i]); return }
            }
          }

          ListView {
            id: list
            anchors.top: searchField.bottom
            anchors.topMargin: Style.spacing.sm
            anchors.bottom: parent.bottom
            width: parent.width
            clip: true
            model: root.rows
            boundsBehavior: Flickable.StopAtBounds
            // A new model scrolls to the top; stay put unless it is a new search.
            property real keptY: 0
            property string keptSearch: ""
            onMovementEnded: keptY = contentY
            onModelChanged: {
              if (keptSearch !== searchField.text) keptY = 0
              keptSearch = searchField.text
              Qt.callLater(function() { list.contentY = Math.max(0, Math.min(list.keptY, list.contentHeight - list.height)) })
            }

            delegate: Item {
              id: row
              required property var modelData
              readonly property bool isRow: modelData.kind !== "section" && modelData.kind !== "none"
              readonly property bool isStartup: modelData.kind === "hypr" || modelData.kind === "desktop"
              readonly property bool selected: root.editing && (isStartup ? root.current.key === modelData.key
                : modelData.kind === "app" && root.current.kind === "new" && !!root.current.app && root.current.app.id === modelData.app.id)
              readonly property color ink: selected ? Commons.Color.menu.selectedText : root.foreground
              width: list.width
              height: isRow ? Style.space(46) : Style.space(30)

              Label {
                visible: !row.isRow
                anchors.bottom: parent.bottom
                anchors.bottomMargin: Style.spacing.sm
                width: parent.width
                text: row.isRow ? "" : strings.t(row.modelData.kind === "section" ? row.modelData.title : "list.empty")
                font.pixelSize: Style.font.bodySmall
                opacity: 0.6
              }

              Rectangle {
                visible: row.isRow
                anchors.fill: parent
                radius: Style.cornerRadius
                color: row.selected ? Commons.Color.menu.selectedBackground : rowMouse.containsMouse ? root.tint(0.08) : "transparent"

                MouseArea {
                  id: rowMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  enabled: row.isRow && !root.busy
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.choose(row.modelData)
                }

                Item {
                  id: icon
                  anchors.left: parent.left
                  anchors.leftMargin: Style.spacing.lg
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(24)
                  height: width
                  opacity: texts.opacity
                  Image {
                    id: image
                    anchors.fill: parent
                    source: root.iconSource(row.modelData.kind === "app" ? row.modelData.app.icon : row.modelData.icon)
                    sourceSize: Qt.size(48, 48)
                    asynchronous: true
                    visible: status === Image.Ready
                  }
                  Label {
                    anchors.centerIn: parent
                    visible: !image.visible
                    text: row.modelData.kind === "app" || row.modelData.kind === "desktop" ? "󰣆" : "󰆍"
                    color: row.ink
                    font.pixelSize: Style.font.icon
                  }
                }

                Column {
                  id: texts
                  anchors.verticalCenter: parent.verticalCenter
                  anchors.left: icon.right
                  anchors.leftMargin: Style.spacing.lg
                  anchors.right: end.left
                  anchors.rightMargin: Style.spacing.lg
                  spacing: Style.space(2)
                  opacity: row.isStartup && !row.modelData.enabled ? 0.5 : 1
                  Label {
                    width: parent.width
                    text: root.rowTitle(row.modelData)
                    color: row.ink
                  }
                  Label {
                    width: parent.width
                    text: root.rowSummary(row.modelData)
                    color: row.ink
                    font.pixelSize: Style.font.bodySmall
                    opacity: 0.6
                  }
                }

                Item {
                  id: end
                  anchors.right: parent.right
                  anchors.rightMargin: Style.spacing.lg
                  anchors.verticalCenter: parent.verticalCenter
                  width: row.isStartup ? toggle.width : mark.visible ? mark.implicitWidth : 0
                  height: parent.height
                  ToggleSwitch {
                    id: toggle
                    anchors.verticalCenter: parent.verticalCenter
                    visible: row.isStartup
                    cursorRing: false
                    foreground: root.foreground
                    checked: row.isStartup && row.modelData.enabled
                    enabled: row.isStartup && row.modelData.toggleable
                    opacity: enabled ? 1 : 0.4
                    busy: root.busy
                    onToggled: root.toggleRow(row.modelData)
                  }
                  Label {
                    id: mark
                    anchors.verticalCenter: parent.verticalCenter
                    visible: row.modelData.kind === "app" && row.modelData.already
                    text: strings.t("list.already")
                    color: root.accent
                    font.pixelSize: Style.font.bodySmall
                  }
                }
              }
            }
          }
        }

        Rectangle {
          id: divider
          anchors.left: side.right
          anchors.leftMargin: Style.spacing.panelPadding
          width: 1
          height: parent.height
          color: root.tint(0.15)
        }

        // -------------------------------------------------------------- form
        Item {
          id: main
          anchors.left: divider.right
          anchors.leftMargin: Style.spacing.panelPadding
          anchors.right: parent.right
          height: parent.height

          Label {
            anchors.centerIn: parent
            width: Math.min(implicitWidth, parent.width)
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            visible: !root.editing && root.loaded
            text: strings.t("empty")
            opacity: 0.6
          }

          Column {
            visible: root.editing
            enabled: !root.busy
            width: parent.width
            spacing: Style.spacing.sm

            Label {
              width: parent.width
              text: !root.editing ? "" : root.current.kind !== "new" ? root.current.name
                : root.current.app ? strings.t("heading.new").arg(root.current.name) : strings.t("heading.command")
              font.pixelSize: Style.font.title
              font.bold: true
            }
            Label {
              width: parent.width
              text: root.editing ? root.sourceText(root.current) : ""
              font.pixelSize: Style.font.bodySmall
              elide: Text.ElideMiddle
              opacity: 0.6
            }

            Item { width: 1; height: Style.spacing.md }
            Label { text: strings.t("field.command"); font.pixelSize: Style.font.bodySmall; opacity: 0.6 }
            Input {
              id: commandField
              width: parent.width
              visible: root.editable
            }
            Label {
              width: parent.width
              visible: root.editing && !root.editable
              text: !root.editing || root.editable ? "" : root.isDesktop ? root.current.info.command : strings.t("locked").arg(root.current.info.raw)
              wrapMode: Text.Wrap
              maximumLineCount: 4
            }

            Item { width: 1; height: Style.spacing.sm; visible: delayRow.visible }
            Item {
              id: delayRow
              visible: root.editable && !root.isDesktop
              width: parent.width
              height: Style.space(34)

              ToggleSwitch {
                id: delayToggle
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                cursorRing: false
                foreground: root.foreground
                checked: root.delayOn
                onToggled: root.delayOn = !root.delayOn
              }
              Label {
                anchors.left: delayToggle.right
                anchors.leftMargin: Style.spacing.xl
                anchors.right: delayField.left
                anchors.rightMargin: Style.spacing.md
                anchors.verticalCenter: parent.verticalCenter
                text: strings.t("field.delay")
                opacity: root.delayOn ? 1 : 0.6
                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.delayOn = !root.delayOn }
              }
              Input {
                id: delayField
                anchors.right: unit.left
                anchors.rightMargin: Style.spacing.md
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(64)
                opacity: root.delayOn ? 1 : 0.45
                onTextEdited: root.delayOn = true
              }
              Label {
                id: unit
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: strings.t("field.seconds")
                opacity: root.delayOn ? 1 : 0.45
              }
            }

            Item { width: 1; height: Style.spacing.sm }
            Label {
              width: parent.width
              visible: text !== ""
              text: !root.editing ? "" : !root.current.toggleable ? strings.t("hint.toggle") : !root.current.enabled ? strings.t("hint.off")
                : root.current.kind === "new" ? strings.t("hint.workspace") : ""
              wrapMode: Text.Wrap
              font.pixelSize: Style.font.bodySmall
              opacity: 0.6
            }
          }

          // --------------------------------------------- preview and actions
          Column {
            anchors.bottom: parent.bottom
            width: parent.width
            spacing: Style.spacing.lg

            Rectangle {
              visible: root.editable
              width: parent.width
              height: preview.height + Style.spacing.lg * 2
              radius: Style.cornerRadius
              color: root.tint(0.06)
              Label {
                id: preview
                anchors.centerIn: parent
                width: parent.width - Style.spacing.lg * 2
                text: root.problem !== "" ? strings.t(root.problem) : root.result ? root.result.source : ""
                opacity: root.problem !== "" ? 0.6 : 1
                font.family: Style.font.family
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.Wrap
                maximumLineCount: 5
              }
            }
            Label {
              width: parent.width
              visible: root.status !== ""
              text: root.status
              color: root.statusIsError ? Commons.Color.urgent : root.foreground
              wrapMode: Text.Wrap
              maximumLineCount: 3
              font.pixelSize: Style.font.bodySmall
            }
            Flow {
              visible: root.editing
              width: parent.width
              spacing: Style.spacing.md
              Action {
                visible: root.editable
                text: strings.t(root.editing && root.current.kind === "new" ? "add" : "save")
                selected: enabled
                enabled: root.dirty && !root.busy
                onClicked: root.save()
              }
              Action {
                visible: root.editable || root.isDesktop
                text: strings.t("runNow")
                enabled: root.isDesktop ? !root.dirty : root.problem === ""
                onClicked: root.runNow()
              }
              Action {
                text: strings.t("openFile")
                onClicked: root.openFile()
              }
              Action {
                visible: root.editing && root.current.removable
                text: strings.t(root.confirmDelete ? "delete.confirm" : "delete")
                foreground: root.confirmDelete ? Commons.Color.urgent : root.foreground
                enabled: !root.busy
                onClicked: root.removeCurrent()
              }
            }
          }
        }
      }
    }
  }
}
