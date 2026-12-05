import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "jinzoro.plugin-sync"

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  // The bar owns IPC identity; the panel is loaded lazily on first open so
  // the shell does not pay for its lists and dialogs at login.
  readonly property bool opened: panelItem ? panelItem.opened === true : false
  property var panelItem: null
  property string pendingCall: ""

  function withPanel(call) {
    if (panelItem) {
      panelItem[call]()
      return
    }
    pendingCall = call
    panelLoader.active = true
  }

  function open() { withPanel("open") }
  function close() { if (panelItem) panelItem.close() }
  function togglePanel() { withPanel("toggle") }
  function refresh() { withPanel("refresh") }

  readonly property bool popoutSwitchClosing: panelItem ? panelItem.popoutSwitchClosing === true : false
  function closeForPopoutSwitch() { if (panelItem) panelItem.closeForPopoutSwitch() }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    panelItem = target
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
  }

  onBarChanged: injectPanel()
  onSettingsChanged: injectPanel()

  Loader {
    id: panelLoader
    active: false
    asynchronous: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
      if (root.pendingCall === "") return
      var call = root.pendingCall
      root.pendingCall = ""
      Qt.callLater(function() { root.withPanel(call) })
    }
  }

  IpcHandler {
    target: "jinzoro.plugin-sync"
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.togglePanel() }
    function refresh(): void { root.refresh() }
  }

  // Top/bottom bars lay widgets out horizontally; left/right bars turn the same
  // slot vertically. BarIconButton already swaps its fixed axis, but the widget
  // itself must still claim the bar's full thickness across a vertical bar and
  // the button's own icon slot along it, or neighbouring widgets overlap.
  // fixedEdge stays exactly as the host sets it, so moving the widget between
  // sections never makes the icon or its popup jump.
  readonly property bool verticalBar: vertical

  implicitWidth: verticalBar ? barSize : button.implicitWidth
  implicitHeight: verticalBar ? button.implicitHeight : barSize

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰏖"
    tooltipText: strings.t("bar.tooltip")

    onPressed: function(b) {
      if (b === Qt.LeftButton) root.togglePanel()
    }
  }
}
