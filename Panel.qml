pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// All UI lives in one lazily loaded panel behind the bar icon. The Python
// helper owns every CLI/git/filesystem call; this file only starts it with
// argument arrays and renders bounded, plain-text results.
Panel {
  id: root
  moduleName: "jinzoro.plugin-sync"
  ipcTarget: "jinzoro.plugin-sync"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  readonly property string helperPath: String(Qt.resolvedUrl("bin/plugin-sync.py")).replace(/^file:\/\//, "")
  readonly property string homePath: Quickshell.env("HOME") || ""
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.5)
  readonly property color surface: Commons.Color.popups.background
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  // ------------------------------------------------------------------ state

  property string tab: "installed"
  property var rows: []
  property var previewRows: []
  property var progressRows: []
  property var summary: ({})
  property string message: ""
  property string messageKind: "info"
  property bool busy: false
  property bool includeLayout: false
  property bool pinCommit: false
  property bool restoreLayout: false
  property string exportPath: (Quickshell.env("HOME") || "") + "/omarchy-plugins.json"
  property string importPath: ""
  property string pastedText: ""
  property int selectedIndex: 0
  property int actionIndex: 0
  property string focusZone: "tabs"
  property bool confirmOpen: false
  property int consumedLines: 0
  property bool fieldFocused: false

  readonly property var actionNames: root.tab === "export" ? ["refresh", "export"]
    : root.tab === "import" ? ["refresh", "import", "dryRun"]
    : ["refresh"]
  readonly property int rowCount: root.tab === "installed" ? root.rows.length
    : root.tab === "import" && root.progressRows.length > 0 ? root.progressRows.length
    : root.previewRows.length

  function setMessage(value, kind) {
    root.message = Model.clean(value, 400)
    root.messageKind = kind === "error" || kind === "warning" || kind === "success" ? kind : "info"
  }

  function open() {
    root.controller.show()
    root.refresh()
    Qt.callLater(function() {
      if (root.opened) keyCatcher.forceActiveFocus()
    })
  }

  function close() {
    root.controller.hide()
    root.confirmOpen = false
    picker.dismiss()
    root.fieldFocused = false
    root.focusZone = "tabs"
  }

  function toggle() { root.opened ? root.close() : root.open() }

  function closeForPopoutSwitch() {
    root.popoutSwitchClosing = true
    root.close()
    Qt.callLater(function() { root.popoutSwitchClosing = false })
  }

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }

  function selectTab(name) {
    root.tab = name
    root.selectedIndex = 0
    root.actionIndex = 0
    root.focusZone = "tabs"
  }

  function cycleZone(direction) {
    var zones = ["tabs", "content", "actions"]
    var at = zones.indexOf(root.focusZone)
    if (at < 0) at = 0
    root.focusZone = zones[((at + direction) % zones.length + zones.length) % zones.length]
  }

  function switchTab(delta) {
    var tabs = ["installed", "export", "import"]
    var at = tabs.indexOf(root.tab)
    selectTab(tabs[((at + delta) % tabs.length + tabs.length) % tabs.length])
  }

  function moveSelection(delta) {
    if (root.rowCount === 0) return
    root.focusZone = "content"
    root.selectedIndex = Model.clampIndex(root.selectedIndex + delta, root.rowCount)
  }

  function triggerAction(name) {
    if (name === "refresh") root.refresh()
    else if (name === "export") { root.selectTab("export"); root.doExport() }
    else if (name === "import") root.importAction()
    else if (name === "dryRun") { root.selectTab("import"); root.doPreview() }
  }

  function activateFocused() {
    if (root.focusZone === "tabs") return
    if (root.focusZone === "actions") {
      root.triggerAction(root.actionNames[Model.clampIndex(root.actionIndex, root.actionNames.length)])
      return
    }
    if (root.tab === "import" && root.previewRows.length > 0) root.confirmOpen = true
  }

  // ------------------------------------------------------------------ helper IO

  function start(proc, args) {
    if (proc.running) return false
    proc.command = [root.helperPath].concat(args)
    proc.running = true
    return true
  }

  function refresh() {
    root.setMessage("", "info")
    if (!start(listProc, ["list"])) root.setMessage(strings.t("status.busy"), "info")
  }

  function applyList(value, code) {
    if (code !== 0 || !value || value.ok !== true) {
      root.rows = []
      root.setMessage(value && value.error ? value.error : strings.t("status.error"), "error")
      return
    }
    root.rows = Array.isArray(value.plugins) ? value.plugins : []
    root.setMessage("", "info")
  }

  function doExport() {
    var args = ["export", "--out", root.exportPath]
    if (root.includeLayout) args.push("--include-layout")
    if (!start(exportProc, args)) return
    root.setMessage(strings.t("status.busy"), "info")
  }

  function applyExport(value, code, stderr) {
    if (code !== 0 || !value || value.ok !== true) {
      root.setMessage(value && value.error ? value.error : (Model.clean(stderr, 200) || strings.t("status.error")), "error")
      return
    }
    var count = Commons.I18n.formatNumber(Number(value.exported) || 0)
    var path = Model.clean(value.path, 300)
    root.setMessage(strings.t("export.success").arg(count).arg(path), "success")
    var skipped = Array.isArray(value.skipped) ? value.skipped.length : 0
    if (skipped > 0)
      root.setMessage(strings.tn("export.skipped", skipped).arg(Commons.I18n.formatNumber(skipped))
        + " · " + root.message, "warning")
  }

  function copyExport() {
    if (!start(copyProc, ["export", "--text"])) return
    root.setMessage(strings.t("status.busy"), "info")
  }

  function applyCopy(value, code, stderr) {
    if (code !== 0 || !value) {
      root.setMessage(Model.clean(stderr, 200) || strings.t("status.error"), "error")
      return
    }
    root.pastedText = String(value.output || "")
    if (root.pastedText.trim() === "") {
      root.setMessage(strings.t("status.error"), "error")
      return
    }
    if (!start(clipboardCopyProc, ["copy", "--text", root.pastedText])) return
    root.setMessage(strings.t("export.copySuccess"), "success")
  }

  function pasteText() {
    if (!start(clipboardPasteProc, ["paste"])) return
    root.setMessage(strings.t("status.busy"), "info")
  }

  function previewArgs() {
    return root.pastedText.trim() !== ""
      ? ["preview", "--text", root.pastedText]
      : ["preview", "--file", root.importPath]
  }

  function doPreview() {
    if (root.importPath.trim() === "" && root.pastedText.trim() === "") {
      root.pickImportPath()
      return
    }
    if (!start(previewProc, previewArgs())) return
    root.progressRows = []
    root.summary = ({})
    root.setMessage(strings.t("status.busy"), "info")
  }

  function applyPreview(value, code, stderr) {
    if (code !== 0 || !value || value.ok !== true) {
      root.previewRows = []
      root.setMessage(value && value.error ? value.error : (Model.clean(stderr, 200) || strings.t("status.error")), "error")
      return
    }
    root.previewRows = Array.isArray(value.preview) ? value.preview : []
    root.progressRows = []
    root.setMessage("", "info")
    if (Array.isArray(value.warnings) && value.warnings.length > 0)
      root.setMessage(Model.clean(value.warnings[0], 240), "warning")
  }

  function importAction() {
    if (root.previewRows.length === 0) {
      root.doPreview()
      return
    }
    root.confirmOpen = true
  }

  function runImport() {
    root.confirmOpen = false
    var args = ["import"]
    if (root.pastedText.trim() !== "") args = args.concat(["--text", root.pastedText])
    else args = args.concat(["--file", root.importPath])
    if (root.pinCommit) args.push("--pin")
    if (root.restoreLayout) args.push("--restore-layout")
    root.progressRows = []
    root.summary = ({})
    root.consumedLines = 0
    root.selectedIndex = 0
    if (!start(importProc, args)) return
    root.busy = true
    root.setMessage(strings.t("status.busy"), "info")
  }

  function consumeImport(text) {
    var parsed = Model.parseLines(text, root.consumedLines)
    root.consumedLines = parsed.seen
    for (var i = 0; i < parsed.events.length; i++) {
      var event = parsed.events[i]
      if (event.event === undefined && typeof event.error === "string") {
        root.setMessage(event.error, "error")
        continue
      }
      if (event.event === "summary") {
        root.summary = event
        var installed = Commons.I18n.formatNumber(Number(event.installed) || 0)
        var skipped = Commons.I18n.formatNumber(Number(event.skipped) || 0)
        var failed = Commons.I18n.formatNumber(Number(event.failed) || 0)
        var summary = strings.t("import.summary").arg(installed).arg(skipped).arg(failed)
        if (Number(event.failed) > 0) root.setMessage(summary + " · " + strings.t("import.failed"), "error")
        else if (Number(event.installed) === 0) root.setMessage(strings.t("import.noChanges"), "success")
        else root.setMessage(summary + " · " + strings.t("import.success"), "success")
        continue
      }
      var row = {
        id: Model.clean(event.id, 100),
        status: Model.clean(event.status, 40),
        reason: Model.clean(event.reason, 240)
      }
      root.progressRows.push(row)
      root.progressRows = root.progressRows
      if (row.status === "failed") root.setMessage(row.reason || strings.t("import.failed"), "error")
    }
  }

  function pickExportPath() { picker.show(root.exportPath, "save") }
  function pickImportPath() { picker.show(root.importPath || root.homePath, "file") }

  function applyPicked(path) {
    var value = Model.clean(path, 512)
    if (value === "") return
    if (picker.mode === "save") {
      root.exportPath = value
      root.selectTab("export")
    } else {
      root.importPath = value
      root.pastedText = ""
      root.selectTab("import")
      root.doPreview()
    }
  }

  Process {
    id: listProc
    property string captured: ""
    property string errorCaptured: ""
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: listProc.captured = text }
    stderr: StdioCollector { waitForEnd: true; onStreamFinished: listProc.errorCaptured = text }
    onExited: function(code) {
      root.applyList(code === 0 ? Model.parseObject(listProc.captured) : null, code)
      if (listProc.errorCaptured !== "" && code !== 0) root.setMessage(Model.clean(listProc.errorCaptured, 200), "error")
      listProc.captured = ""
      listProc.errorCaptured = ""
    }
  }

  Process {
    id: exportProc
    property string captured: ""
    property string errorCaptured: ""
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: exportProc.captured = text }
    stderr: StdioCollector { waitForEnd: true; onStreamFinished: exportProc.errorCaptured = text }
    onExited: function(code) {
      root.applyExport(Model.parseObject(exportProc.captured), code, exportProc.errorCaptured)
      exportProc.captured = ""
      exportProc.errorCaptured = ""
    }
  }

  Process {
    id: copyProc
    property string captured: ""
    property string errorCaptured: ""
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: copyProc.captured = text }
    stderr: StdioCollector { waitForEnd: true; onStreamFinished: copyProc.errorCaptured = text }
    onExited: function(code) {
      root.applyCopy(code === 0 ? { output: copyProc.captured } : null, code, copyProc.errorCaptured)
      copyProc.captured = ""
      copyProc.errorCaptured = ""
    }
  }

  Process {
    id: clipboardCopyProc
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true }
  }

  Process {
    id: clipboardPasteProc
    property string captured: ""
    property string errorCaptured: ""
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: clipboardPasteProc.captured = text }
    stderr: StdioCollector { waitForEnd: true; onStreamFinished: clipboardPasteProc.errorCaptured = text }
    onExited: function(code) {
      if (code === 0) {
        root.pastedText = String(clipboardPasteProc.captured || "")
        root.doPreview()
      } else {
        root.setMessage(Model.clean(clipboardPasteProc.errorCaptured, 200) || strings.t("status.error"), "error")
      }
      clipboardPasteProc.captured = ""
      clipboardPasteProc.errorCaptured = ""
    }
  }

  Process {
    id: previewProc
    property string captured: ""
    property string errorCaptured: ""
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: previewProc.captured = text }
    stderr: StdioCollector { waitForEnd: true; onStreamFinished: previewProc.errorCaptured = text }
    onExited: function(code) {
      root.applyPreview(Model.parseObject(previewProc.captured), code, previewProc.errorCaptured)
      previewProc.captured = ""
      previewProc.errorCaptured = ""
    }
  }

  Process {
    id: importProc
    stdout: StdioCollector {
      waitForEnd: false
      onTextChanged: root.consumeImport(text)
    }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(code) {
      root.busy = false
      if (code !== 0 && Object.keys(root.summary).length === 0)
        root.setMessage(strings.t("status.error"), "error")
    }
  }

  // ------------------------------------------------------------------ window

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(760))
    contentHeight: panel.fittedContentHeight(Style.space(620))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: picker.open || root.confirmOpen || root.fieldFocused
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.cycleZone(direction) }
      onMoveRequested: function(dx, dy) {
        if (root.focusZone === "tabs") root.switchTab(dx !== 0 ? dx : dy)
        else if (root.focusZone === "actions")
          root.actionIndex = Model.clampIndex(root.actionIndex + (dx !== 0 ? dx : dy), root.actionNames.length)
        else root.moveSelection(dy !== 0 ? dy : dx)
      }
      onActivateRequested: root.activateFocused()
      onTextKey: function(key) {
        if (key === "r" || key === "R") root.refresh()
      }

      ColumnLayout {
        anchors.fill: parent
        anchors.margins: Style.space(16)
        spacing: Style.space(10)

        // Header -------------------------------------------------------
        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(10)

          ColumnLayout {
            Layout.fillWidth: true
            spacing: 0

            Text {
              Layout.fillWidth: true
              textFormat: Text.PlainText
              text: strings.t("app.title")
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.heading
              font.bold: true
              elide: Text.ElideRight
            }

            Text {
              Layout.fillWidth: true
              textFormat: Text.PlainText
              text: strings.t("app.subtitle")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              elide: Text.ElideRight
            }
          }

          Row {
            spacing: Style.space(4)

            Button {
              text: strings.t("action.refresh")
              bordered: true
              visible: true
              hasCursor: root.focusZone === "actions" && root.actionIndex === root.actionNames.indexOf("refresh")
              onClicked: { root.focusZone = "actions"; root.actionIndex = root.actionNames.indexOf("refresh"); root.triggerAction("refresh") }
            }
            Button {
              text: strings.t("action.export")
              bordered: true
              visible: root.tab === "export"
              hasCursor: root.focusZone === "actions" && root.actionIndex === root.actionNames.indexOf("export")
              onClicked: { root.focusZone = "actions"; root.actionIndex = root.actionNames.indexOf("export"); root.triggerAction("export") }
            }
            Button {
              text: strings.t("action.import")
              bordered: true
              visible: root.tab === "import"
              hasCursor: root.focusZone === "actions" && root.actionIndex === root.actionNames.indexOf("import")
              onClicked: { root.focusZone = "actions"; root.actionIndex = root.actionNames.indexOf("import"); root.triggerAction("import") }
            }
            Button {
              text: strings.t("action.dryRun")
              bordered: true
              visible: root.tab === "import"
              hasCursor: root.focusZone === "actions" && root.actionIndex === root.actionNames.indexOf("dryRun")
              onClicked: { root.focusZone = "actions"; root.actionIndex = root.actionNames.indexOf("dryRun"); root.triggerAction("dryRun") }
            }
          }
        }

        // Tabs ----------------------------------------------------------
        Row {
          Layout.fillWidth: true
          spacing: Style.space(4)

          Button {
            text: strings.t("tab.installed")
            selected: root.tab === "installed"
            hasCursor: root.focusZone === "tabs" && root.tab === "installed"
            onClicked: root.selectTab("installed")
          }
          Button {
            text: strings.t("tab.export")
            selected: root.tab === "export"
            hasCursor: root.focusZone === "tabs" && root.tab === "export"
            onClicked: root.selectTab("export")
          }
          Button {
            text: strings.t("tab.import")
            selected: root.tab === "import"
            hasCursor: root.focusZone === "tabs" && root.tab === "import"
            onClicked: root.selectTab("import")
          }
        }

        // Installed -----------------------------------------------------
        Flickable {
          Layout.fillWidth: true
          Layout.fillHeight: true
          visible: root.tab === "installed"
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          contentHeight: Math.max(installedColumn.implicitHeight, height)

          Column {
            id: installedColumn
            width: parent.width
            spacing: Style.space(8)

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: root.rows.length > 0
                ? strings.t("installed.summary")
                    .arg(Commons.I18n.formatNumber(root.rows.length))
                    .arg(Commons.I18n.formatNumber(root.rows.filter(function(row) { return row.portable === true; }).length))
                    .arg(Commons.I18n.formatNumber(root.rows.filter(function(row) { return row.enabled === true; }).length))
                : strings.t("installed.empty.title")
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
            }

            Text {
              width: parent.width
              visible: root.rows.length === 0
              textFormat: Text.PlainText
              text: strings.t("installed.empty.body")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.Wrap
            }

            Repeater {
              model: root.rows

              delegate: Rectangle {
                required property var modelData
                required property int index

                width: parent.width
                height: Style.space(54)
                radius: Style.cornerRadius
                color: root.focusZone === "content" && root.selectedIndex === index
                  ? Style.selectedFillFor(root.foreground, root.accent) : "transparent"
                border.width: 1
                border.color: Qt.darker(root.foreground, 2.2)

                RowLayout {
                  anchors.fill: parent
                  anchors.margins: Style.space(8)
                  spacing: Style.space(8)

                  ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0

                    Text {
                      Layout.fillWidth: true
                      textFormat: Text.PlainText
                      text: Model.clean(modelData.name, 120)
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      elide: Text.ElideRight
                    }
                    Text {
                      Layout.fillWidth: true
                      textFormat: Text.PlainText
                      text: Model.clean(modelData.id, 120) + " · "
                        + strings.t("installed.author").arg(Model.clean(modelData.author, 60))
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      elide: Text.ElideRight
                    }
                    Text {
                      Layout.fillWidth: true
                      textFormat: Text.PlainText
                      text: Model.shortUrl(modelData.gitUrl) + " · "
                        + strings.t("installed.version").arg(Model.clean(modelData.version, 32)).arg(Model.shortCommit(modelData.commit))
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      elide: Text.ElideRight
                    }
                  }

                  Column {
                    spacing: 2

                    Rectangle {
                      width: badge.implicitWidth + Style.space(10)
                      height: Style.space(20)
                      radius: Style.cornerRadius
                      color: modelData.enabled === true
                        ? Style.selectedFillFor(root.foreground, root.accent) : "transparent"
                      border.width: 1
                      border.color: Qt.darker(root.foreground, 1.8)

                      Text {
                        id: badge
                        anchors.centerIn: parent
                        textFormat: Text.PlainText
                        text: modelData.enabled === true ? strings.t("installed.badge.enabled") : strings.t("installed.badge.disabled")
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                    }

                    Text {
                      textFormat: Text.PlainText
                      text: modelData.portable === true ? strings.t("installed.portable") : strings.t("installed.local")
                      color: modelData.portable === true ? root.accent : root.urgent
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }
                }

                MouseArea {
                  anchors.fill: parent
                  onClicked: {
                    root.focusZone = "content"
                    root.selectedIndex = index
                  }
                }
              }
            }
          }
        }

        // Export --------------------------------------------------------
        Flickable {
          Layout.fillWidth: true
          Layout.fillHeight: true
          visible: root.tab === "export"
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          contentHeight: Math.max(exportColumn.implicitHeight, height)

          ColumnLayout {
            id: exportColumn
            width: parent.width
            spacing: Style.space(10)

            Text {
              Layout.fillWidth: true
              textFormat: Text.PlainText
              text: strings.t("export.title")
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.subtitle
            }

            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(8)

              TextField {
                id: exportField
                Layout.fillWidth: true
                text: root.exportPath
                placeholderText: root.homePath + "/omarchy-plugins.json"
                hasCursor: root.focusZone === "content"
                onActiveFocusChanged: root.fieldFocused = activeFocus
                onTextChanged: root.exportPath = text
                Keys.onEscapePressed: { focus = false; root.fieldFocused = false; keyCatcher.forceActiveFocus() }
              }

              Button {
                text: strings.t("action.choose")
                bordered: true
                onClicked: root.pickExportPath()
              }
            }

            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(8)

              ToggleSwitch {
                id: layoutToggle
                checked: root.includeLayout
                onToggled: root.includeLayout = !root.includeLayout
              }

              Text {
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: strings.t("export.includeLayout")
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }
            }

            Text {
              Layout.fillWidth: true
              textFormat: Text.PlainText
              text: strings.t("export.hint")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.Wrap
            }

            Row {
              spacing: Style.space(8)

              Button {
                text: strings.t("action.export")
                bordered: true
                onClicked: root.doExport()
              }
              Button {
                text: strings.t("action.copy")
                bordered: true
                onClicked: root.copyExport()
              }
            }
          }
        }

        // Import --------------------------------------------------------
        Flickable {
          Layout.fillWidth: true
          Layout.fillHeight: true
          visible: root.tab === "import"
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          contentHeight: Math.max(importColumn.implicitHeight, height)

          ColumnLayout {
            id: importColumn
            width: parent.width
            spacing: Style.space(10)

            Rectangle {
              Layout.fillWidth: true
              Layout.preferredHeight: importSecurityColumn.implicitHeight + Style.space(16)
              radius: Style.cornerRadius
              color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.12)
              border.width: 1
              border.color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.45)

              ColumnLayout {
                id: importSecurityColumn
                anchors.fill: parent
                anchors.margins: Style.space(8)
                spacing: 2

                Text {
                  Layout.fillWidth: true
                  textFormat: Text.PlainText
                  text: strings.t("import.security.title")
                  color: root.urgent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  font.bold: true
                }
                Text {
                  Layout.fillWidth: true
                  textFormat: Text.PlainText
                  text: strings.t("import.security.body")
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.Wrap
                }
              }
            }

            Text {
              Layout.fillWidth: true
              textFormat: Text.PlainText
              text: strings.t("import.title")
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.subtitle
            }

            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(8)

              TextField {
                id: importField
                Layout.fillWidth: true
                text: root.importPath
                placeholderText: root.homePath + "/omarchy-plugins.json"
                hasCursor: root.focusZone === "content"
                onActiveFocusChanged: root.fieldFocused = activeFocus
                onTextChanged: root.importPath = text
                Keys.onEscapePressed: { focus = false; root.fieldFocused = false; keyCatcher.forceActiveFocus() }
              }

              Button {
                text: strings.t("action.choose")
                bordered: true
                onClicked: root.pickImportPath()
              }

              Button {
                text: strings.t("action.paste")
                bordered: true
                onClicked: root.pasteText()
              }
            }

            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(8)

              ToggleSwitch {
                id: pinToggle
                checked: root.pinCommit
                onToggled: root.pinCommit = !root.pinCommit
              }
              Text {
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: strings.t("import.pin")
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }
              ToggleSwitch {
                id: restoreToggle
                checked: root.restoreLayout
                onToggled: root.restoreLayout = !root.restoreLayout
              }
              Text {
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: strings.t("import.restoreLayout")
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }
            }

            Text {
              Layout.fillWidth: true
              textFormat: Text.PlainText
              text: root.progressRows.length > 0 ? strings.t("import.progressTitle") : strings.t("import.previewTitle")
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
            }

            Text {
              Layout.fillWidth: true
              visible: root.previewRows.length === 0 && root.progressRows.length === 0
              textFormat: Text.PlainText
              text: strings.t("import.previewEmpty")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.Wrap
            }

            Repeater {
              model: root.progressRows.length > 0 ? root.progressRows : root.previewRows

              delegate: Rectangle {
                required property var modelData
                required property int index

                width: parent.width
                height: Style.space(44)
                radius: Style.cornerRadius
                color: root.focusZone === "content" && root.selectedIndex === index
                  ? Style.selectedFillFor(root.foreground, root.accent) : "transparent"
                border.width: 1
                border.color: Qt.darker(root.foreground, 2.2)

                RowLayout {
                  anchors.fill: parent
                  anchors.margins: Style.space(8)
                  spacing: Style.space(8)

                  Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: Model.clean(modelData.name || modelData.id, 120)
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    elide: Text.ElideRight
                  }
                  Text {
                    textFormat: Text.PlainText
                    text: root.progressRows.length > 0
                      ? strings.t(Model.statusText(modelData.status))
                      : strings.t(Model.actionKey(modelData.action))
                    color: (root.progressRows.length > 0 && modelData.status === "failed")
                      || (root.progressRows.length === 0 && modelData.action === "conflict")
                      ? root.urgent : root.accent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                  Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: Model.clean(modelData.reason, 180)
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                  }
                  Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: modelData.gitUrl ? Model.shortUrl(modelData.gitUrl) : ""
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                  }
                  Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: modelData.commit ? Model.shortCommit(modelData.commit) : ""
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                  }
                }
              }
            }
          }
        }

        // Status --------------------------------------------------------
        Rectangle {
          Layout.fillWidth: true
          Layout.preferredHeight: root.message === "" ? 0 : Math.max(Style.space(34), messageText.implicitHeight + Style.space(12))
          visible: root.message !== ""
          radius: Style.cornerRadius
          color: root.messageKind === "error"
            ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.2)
            : root.messageKind === "success"
              ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.16)
              : Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.08)

          Text {
            id: messageText
            anchors.centerIn: parent
            width: parent.width - Style.space(20)
            textFormat: Text.PlainText
            text: root.message
            color: root.messageKind === "error" ? root.urgent : root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            wrapMode: Text.Wrap
            horizontalAlignment: Text.AlignHCenter
          }
        }
      }
    }

    FilePicker {
      id: picker
      anchors.fill: parent
      helperPath: root.helperPath
      onChosen: function(path) { root.applyPicked(path) }
    }

    // Confirmation sits above the panel and owns the keyboard while open.
    Item {
      id: confirmLayer
      anchors.fill: parent
      visible: root.confirmOpen
      z: 800

      onVisibleChanged: {
        if (visible) Qt.callLater(function() { confirmKeys.forceActiveFocus() })
      }

      Item {
        id: confirmKeys
        anchors.fill: parent
        focus: true
        Keys.priority: Keys.BeforeItem
        Keys.onEscapePressed: root.confirmOpen = false
        Keys.onReturnPressed: {
          if (!confirmList.atBottom) {
            // Scroll the remaining install targets into view before allowing
            // approval; never start the import while any identity is hidden.
            confirmList.contentY = Math.min(confirmList.contentY + confirmList.height,
                                            Math.max(0, confirmList.contentHeight - confirmList.height))
            return
          }
          root.runImport()
        }
        Keys.onEnterPressed: {
          if (!confirmList.atBottom) {
            confirmList.contentY = Math.min(confirmList.contentY + confirmList.height,
                                            Math.max(0, confirmList.contentHeight - confirmList.height))
            return
          }
          root.runImport()
        }
      }

      Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.45)
        MouseArea {
          anchors.fill: parent
          onClicked: root.confirmOpen = false
        }
      }

      Rectangle {
        anchors.centerIn: parent
        width: Math.min(parent.width - Style.space(48), Style.space(420))
        height: Math.min(parent.height - Style.space(48), Style.space(560))
        radius: Style.cornerRadius
        color: root.surface
        border.width: 1
        border.color: root.urgent

        ColumnLayout {
          id: confirmColumn
          anchors.fill: parent
          anchors.margins: Style.space(16)
          spacing: Style.space(10)

          Text {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            text: strings.t("import.security.title")
            color: root.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.heading
            font.bold: true
          }
          Text {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            text: strings.t("import.security.body")
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            wrapMode: Text.Wrap
          }

          // Bounded, scrollable list of install targets so every repository
          // URL and commit SHA stays inspectable before approval.
          Flickable {
            id: confirmList
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            contentWidth: width
            contentHeight: confirmListColumn.implicitHeight

            property bool atBottom: contentHeight <= height
              || contentY + height >= contentHeight - 2

            ColumnLayout {
              id: confirmListColumn
              width: confirmList.width
              spacing: Style.space(6)

              Repeater {
                model: root.previewRows

                delegate: ColumnLayout {
                  required property var modelData
                  visible: modelData.action === "install"
                  Layout.fillWidth: true
                  spacing: 0

                  Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: Model.clean(modelData.id || modelData.name, 120)
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.bold: true
                    elide: Text.ElideRight
                  }
                  Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: strings.t("import.security.gitInfo")
                      .arg(Model.clean(modelData.gitUrl, 512))
                      .arg(Model.clean(modelData.commit, 40))
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    wrapMode: Text.Wrap
                  }
                }
              }
            }
          }
          Row {
            Layout.alignment: Qt.AlignRight
            spacing: Style.space(8)

            Button {
              text: strings.t("action.cancel")
              onClicked: root.confirmOpen = false
            }
            Button {
              text: strings.t("action.confirm")
              bordered: true
              onClicked: root.runImport()
            }
          }
        }
      }
    }
  }
}
