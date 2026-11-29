pragma ComponentBehavior: Bound

import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Compact in-theme file picker. It never leaves the shell and never follows
// symlinks, so it cannot be used to wander outside the user's home folder.
Item {
  id: root

  property bool open: false
  property string helperPath: ""
  property string mode: "file"
  property string startPath: ""
  property bool busy: false
  property string currentPath: ""
  property string errorText: ""
  property var entries: []
  property int selectedIndex: 0
  property string focusZone: "list"

  signal chosen(string path)
  signal cancelled()

  readonly property color foreground: Commons.Color.foreground
  readonly property color dim: Qt.darker(foreground, 1.5)
  readonly property color surface: Commons.Color.popups.background
  readonly property color accent: Commons.Color.accent
  readonly property string fontFamily: Style.font.family
  readonly property int visibleRows: 8

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function show(path, pickerMode) {
    root.mode = pickerMode === "save" ? "save" : "file"
    root.startPath = String(path || "")
    root.errorText = ""
    root.selectedIndex = 0
    root.focusZone = "list"
    root.open = true
    Qt.callLater(function() {
      if (root.open) keyCatcher.forceActiveFocus()
      navigate(root.startPath)
    })
  }

  function dismiss() {
    root.open = false
    browseProc.running = false
    errorText = ""
  }

  function navigate(path) {
    if (helperPath === "" || browseProc.running) return
    root.busy = true
    pathField.text = String(path || "")
    browseProc.command = [helperPath, "browse", pathField.text]
    browseProc.running = true
  }

  function applyBrowse(value, code) {
    root.busy = false
    if (code !== 0 || !value || value.ok !== true) {
      root.errorText = value && value.error ? Model.clean(value.error, 200) : "Could not open that folder"
      root.entries = []
      return
    }
    root.errorText = ""
    root.currentPath = Model.clean(value.path, 512)
    root.entries = Array.isArray(value.entries) ? value.entries : []
    pathField.text = root.currentPath
    root.selectedIndex = Model.clampIndex(root.selectedIndex, root.entries.length)
  }

  function moveCursor(delta) {
    if (root.entries.length === 0) return
    root.focusZone = "list"
    root.selectedIndex = Model.clampIndex(root.selectedIndex + delta, root.entries.length)
  }

  function chosenEntry() {
    return root.entries.length > 0 ? root.entries[Model.clampIndex(root.selectedIndex, root.entries.length)] : null
  }

  function accept() {
    if (root.busy) return
    var entry = root.focusZone === "list" ? chosenEntry() : null
    if (entry) {
      if (entry.dir === true) {
        navigate(String(entry.path || ""))
        return
      }
      root.chosen(String(entry.path || ""))
      root.dismiss()
      return
    }
    var typed = Model.clean(pathField.text, 512)
    if (typed === "") return
    root.chosen(typed)
    root.dismiss()
  }

  function cycle(direction) {
    var zones = ["list", "field", "buttons"]
    var at = zones.indexOf(root.focusZone)
    var next = ((at + direction) % zones.length + zones.length) % zones.length
    root.focusZone = zones[next]
    if (root.focusZone === "field") pathField.forceActiveFocus()
    else if (root.focusZone === "buttons") chooseButton.forceActiveFocus()
    else keyCatcher.forceActiveFocus()
  }

  onOpenChanged: {
    if (root.open) Qt.callLater(function() { if (root.open) keyCatcher.forceActiveFocus() })
    else browseProc.running = false
  }

  visible: root.open
  z: 900

  Process {
    id: browseProc
    property string captured: ""
    property string errorCaptured: ""
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: browseProc.captured = text
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: browseProc.errorCaptured = text
    }
    onExited: function(code) {
      var parsed = code === 0 ? Model.parseObject(browseProc.captured) : null
      if (!parsed && browseProc.errorCaptured !== "")
        parsed = { ok: false, error: Model.clean(browseProc.errorCaptured, 200) }
      root.applyBrowse(parsed, code)
      browseProc.captured = ""
      browseProc.errorCaptured = ""
    }
  }

  PanelKeyCatcher {
    id: keyCatcher
    anchors.fill: parent
    visible: root.open
    enabled: root.open
    blocked: pathField.activeFocus && root.focusZone === "field"
    onCloseRequested: root.dismiss()
    onTabRequested: function(direction) { root.cycle(direction) }
    onMoveRequested: function(dx, dy) {
      if (dy !== 0) root.moveCursor(dy)
      else if (root.entries.length > 0) {
        root.selectedIndex = Model.clampIndex(root.selectedIndex + (dx > 0 ? 1 : -1), root.entries.length)
        root.focusZone = "list"
      }
    }
    onActivateRequested: root.accept()

    Rectangle {
      anchors.fill: parent
      color: Qt.rgba(0, 0, 0, 0.45)

      MouseArea {
        anchors.fill: parent
        onClicked: root.dismiss()
      }
    }

    Rectangle {
      id: card
      anchors.centerIn: parent
      width: Math.min(parent.width - Style.space(48), Style.space(560))
      height: Math.min(parent.height - Style.space(48), Style.space(470))
      color: root.surface
      radius: Style.cornerRadius
      border.width: 1
      border.color: Qt.darker(root.foreground, 1.8)

      Column {
        anchors.fill: parent
        anchors.margins: Style.space(16)
        spacing: Style.space(10)

        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: root.mode === "save" ? strings.t("picker.saveTitle") : strings.t("picker.title")
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.heading
          elide: Text.ElideRight
        }

        Row {
          width: parent.width
          spacing: Style.space(8)

          TextField {
            id: pathField
            width: parent.width - upButton.width - chooseButton.width - parent.spacing * 2
            placeholderText: root.currentPath || root.startPath
            hasCursor: root.focusZone === "field"
            onActiveFocusChanged: if (activeFocus) root.focusZone = "field"
            onAccepted: {
              var value = Model.clean(text, 512)
              if (value !== "") navigate(value)
            }
            Keys.onEscapePressed: {
              focus = false
              root.focusZone = "list"
              keyCatcher.forceActiveFocus()
            }
          }

          Button {
            id: upButton
            text: "↑"
            focusable: true
            onClicked: navigate(root.currentPath + "/..")
          }

          Button {
            id: chooseButton
            text: strings.t("action.choose")
            focusable: true
            onClicked: root.accept()
          }
        }

        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: root.errorText !== "" ? root.errorText : (root.currentPath || root.startPath)
          color: root.errorText !== "" ? Commons.Color.urgent : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          elide: Text.ElideMiddle
        }

        Flickable {
          id: list
          width: parent.width
          height: Math.max(Style.space(80), parent.height - Style.space(150))
          clip: true
          contentHeight: Math.max(rows.implicitHeight, root.visibleRows * Style.space(28))
          boundsBehavior: Flickable.StopAtBounds

          Column {
            id: rows
            width: parent.width
            spacing: 2

            Repeater {
              model: root.entries

              delegate: Rectangle {
                required property var modelData
                required property int index

                width: parent.width
                height: Style.space(28)
                radius: Style.cornerRadius * 0.5
                color: root.focusZone === "list" && index === root.selectedIndex
                  ? Style.selectedFillFor(root.foreground, root.accent) : "transparent"

                Row {
                  anchors.fill: parent
                  anchors.leftMargin: Style.space(8)
                  anchors.rightMargin: Style.space(8)
                  spacing: Style.space(8)

                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    textFormat: Text.PlainText
                    text: modelData.dir === true ? "" : "󰈤"
                    color: modelData.dir === true ? root.accent : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                  }

                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - Style.space(30)
                    textFormat: Text.PlainText
                    text: Model.clean(modelData.name, 200)
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    elide: Text.ElideRight
                  }
                }

                MouseArea {
                  anchors.fill: parent
                  hoverEnabled: true
                  onClicked: {
                    root.focusZone = "list"
                    root.selectedIndex = index
                    root.accept()
                  }
                }
              }
            }
          }
        }

        Text {
          width: parent.width
          textFormat: Text.PlainText
          visible: root.entries.length === 0
          text: root.busy ? strings.t("status.busy") : strings.t("picker.empty")
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
      }
    }
  }
}
