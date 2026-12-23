import QtQuick
import qs.Commons
import qs.Ui

// Bar button: opens the list of startup applications.
BarWidget {
  id: root
  moduleName: "lucentdread.startup-apps"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  function openEditor() {
    if (bar && bar.shell && typeof bar.shell.toggle === "function" && bar.shell.toggle(moduleName, "{}")) return
    if (bar) bar.run("omarchy-shell shell toggle " + moduleName + " '{}'")
  }

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󱓞"
    tooltipText: strings.t("bar.tooltip")
    onPressed: root.openEditor()
  }
}
