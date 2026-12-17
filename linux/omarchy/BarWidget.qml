import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// RAM Disk: a view of the state ramdisk.service publishes, plus its controls.
// The widget never polls: it watches the monitor's status file and redraws when it changes.
// Every control runs one `ramdisk` command; the monitor publishes the result.
//
// Two views, laid out like Omarchy's Network and Display panels:
//   usage    — hero with a ••• button, the usage bar, two stats, two actions
//   settings — back + title, then RAM toggle, Size, Warn at, Auto-clear
Panel {
  id: root
  moduleName: "framework.ramdisk"
  ipcTarget: "ramdisk"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property string cli: Quickshell.env("HOME") + "/.local/bin/ramdisk"
  readonly property string statusPath: (Quickshell.env("XDG_RUNTIME_DIR") || "/run/user/1000") + "/ramdisk/status.json"

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color dim: Qt.darker(foreground, 1.4)
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  property var info: ({})
  property bool showSettings: false
  property string error: ""

  readonly property bool running: info.backing !== undefined
  readonly property bool inRam: info.backing === "ram"
  readonly property bool ramNext: info.nextBacking !== "ssd"
  readonly property bool alerting: inRam && info.pct >= info.threshold
  readonly property var swatches: info.palette && info.palette.length ? info.palette : [Commons.Color.accent]

  onOpenedChanged: if (opened) { showSettings = false; error = "" }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function human(bytes) {
    const units = ["B", "KB", "MB", "GB", "TB"]
    let i = 0, v = Number(bytes) || 0
    while (v >= 1024 && i < units.length - 1) { v /= 1024; i++ }
    return Commons.I18n.formatNumber(v, v >= 10 || i === 0 ? 0 : 1) + " " + units[i]
  }

  function run(args) {
    if (command.running) return
    error = ""
    command.command = [cli].concat(args)
    command.running = true
  }

  FileView {
    path: root.statusPath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: { try { root.info = JSON.parse(text()) } catch (e) {} }
    onLoadFailed: root.info = ({})
  }

  Process {
    id: command
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.error = String(text || "").replace(/^ramdisk: /, "").trim()
    }
  }

  // ---- bar -----------------------------------------------------------------

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    active: root.alerting
    text: !root.running ? "\u{F035B}"
        : root.inRam ? "\u{F035B} " + Commons.I18n.formatNumber(Math.round(root.info.pct), 0) + "%"
        : "\u{F02CA}"
    tooltipText: root.opened || !root.running ? ""
        : root.inRam ? strings.t("tooltip").arg(root.human(root.info.used)).arg(root.human(root.info.size))
        : strings.t("tooltipSsd")
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.run(["open"])
      else root.toggle()
    }
  }

  // ---- panel ---------------------------------------------------------------

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(360))
    contentHeight: panel.fittedContentHeight(root.showSettings ? settingsView.implicitHeight : usageView.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.showSettings ? root.showSettings = false : root.close()

      // ---- usage view ----
      Column {
        id: usageView
        visible: !root.showSettings
        width: parent.width
        spacing: Style.space(14)

        PanelHero {
          width: parent.width
          title: strings.t("title")
          meta: (!root.running ? strings.t("stopped")
              : root.inRam ? strings.t("usage").arg(root.human(root.info.used)).arg(root.human(root.info.size))
              : strings.t("onSsd")).toUpperCase()
          foreground: root.foreground
          fontFamily: root.fontFamily
          iconComponent: Component {
            Text {
              textFormat: Text.PlainText
              text: root.inRam || !root.running ? "\u{F035B}" : "\u{F02CA}"
              color: root.alerting ? root.urgent : root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
            }
          }
          trailingControl: Component {
            PanelActionButton {
              visible: root.running
              iconText: "\u{F01D8}"
              tooltipText: strings.t("settings")
              foreground: root.foreground
              fontFamily: root.fontFamily
              fontSize: Style.font.subtitle * 1.5
              onClicked: root.showSettings = true
            }
          }
        }

        UsageBar { visible: root.inRam; width: parent.width }

        // Two figures, laid out like the Network panel's stats.
        GridLayout {
          visible: root.inRam
          width: parent.width
          columns: 4
          columnSpacing: Style.space(24)
          Stat { label: strings.t("free") }
          Value { text: root.human(root.info.avail) }
          Stat { label: strings.t("clearable") }
          Value { text: root.human(root.info.clearable) }
        }

        RowLayout {
          visible: root.running
          width: parent.width
          spacing: Style.space(8)
          Button {
            Layout.fillWidth: true
            text: strings.t("clear")
            iconText: "\u{F00E2}"
            bordered: true
            enabled: !command.running && root.info.clearable > 0
            opacity: enabled ? 1 : 0.5
            onClicked: root.run(["clear", "--all"])
          }
          Button {
            Layout.fillWidth: true
            text: strings.t("open")
            iconText: "\u{F024B}"
            bordered: true
            onClicked: { root.run(["open"]); root.close() }
          }
        }

        Caption { visible: !root.running; text: strings.t("notRunning") }
        ErrorText {}
      }

      // ---- settings view ----
      Column {
        id: settingsView
        visible: root.showSettings
        width: parent.width
        spacing: Style.space(14)

        // Navigation title.
        RowLayout {
          width: parent.width
          spacing: Style.space(8)
          PanelActionButton {
            iconText: "\u{F0141}"
            tooltipText: strings.t("back")
            foreground: root.foreground
            fontFamily: root.fontFamily
            fontSize: Style.font.subtitle * 1.5
            onClicked: root.showSettings = false
          }
          Text {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            text: strings.t("settings")
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
          }
        }

        PanelSeparator { foreground: root.foreground }

        Toggle {
          width: parent.width
          label: strings.t("keepInRam")
          description: root.info.nextBacking !== root.info.backing
              ? (root.ramNext ? strings.t("pendingRam") : strings.t("pendingSsd"))
              : strings.t("keepInRamCaption")
          checked: root.ramNext
          foreground: root.foreground
          fontFamily: root.fontFamily
          onClicked: root.run(["set", "backing", root.ramNext ? "ssd" : "ram"])
        }

        PanelSeparator { visible: root.ramNext; foreground: root.foreground }

        Section {
          visible: root.ramNext
          title: strings.t("size")
          value: (root.info.sizeGiB || "") + " GB"
          Choices {
            options: [8, 16, 24, 32].map(n => ({ value: String(n), label: n + " GB" }))
            value: String(root.info.sizeGiB || "")
            onChosen: function(v) { root.run(["set", "size", v]) }
          }
        }

        PanelSeparator { visible: root.ramNext; foreground: root.foreground }

        Section {
          visible: root.ramNext
          title: strings.t("warnAt")
          value: (root.info.threshold || "") + "%"
          Choices {
            options: [75, 85, 90, 95].map(n => ({ value: String(n), label: n + "%" }))
            value: String(root.info.threshold || "")
            onChosen: function(v) { root.run(["set", "threshold", v]) }
          }
        }

        PanelSeparator { visible: root.ramNext; foreground: root.foreground }

        Toggle {
          visible: root.ramNext
          width: parent.width
          label: strings.t("autoClear")
          description: root.info.autoClear ? strings.t("autoClearOn").arg(root.info.target) : strings.t("autoClearOff")
          checked: !!root.info.autoClear
          foreground: root.foreground
          fontFamily: root.fontFamily
          onClicked: root.run(["set", "auto-clear", root.info.autoClear ? "off" : "on"])
        }

        ErrorText {}
      }
    }
  }

  // ---- components ------------------------------------------------------------

  component Caption: Text {
    width: parent ? parent.width : implicitWidth
    textFormat: Text.PlainText
    wrapMode: Text.Wrap
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
  }

  component ErrorText: Caption {
    visible: root.error !== ""
    text: root.error
    color: root.urgent
  }

  component Stat: Text {
    property string label
    text: label
    textFormat: Text.PlainText
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
  }

  component Value: Text {
    Layout.fillWidth: true
    horizontalAlignment: Text.AlignRight
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
  }

  // A captioned group as in the Display panel: SECTION TITLE ··· value, then its control.
  component Section: Column {
    id: section
    property string title
    property string value
    default property alias content: holder.data
    width: parent ? parent.width : 0
    spacing: Style.space(8)

    Item {
      width: parent.width
      implicitHeight: header.implicitHeight
      PanelSectionHeader {
        id: header
        text: section.title.toUpperCase()
        foreground: root.foreground
        fontFamily: root.fontFamily
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
      }
      Text {
        textFormat: Text.PlainText
        text: section.value
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
      }
    }
    Item {
      id: holder
      width: parent.width
      implicitHeight: childrenRect.height
    }
  }

  // Equal-width chips filling the row, like the Display panel's Scale.
  component Choices: Grid {
    id: choices
    property var options: []
    property string value: ""
    signal chosen(string value)
    width: parent ? parent.width : 0
    columns: Math.max(1, options.length)
    spacing: Style.spacing.xs
    readonly property real cellWidth: (width - spacing * (columns - 1)) / columns

    Repeater {
      model: choices.options
      Button {
        required property var modelData
        width: choices.cellWidth
        text: modelData.label
        bordered: true
        selected: modelData.value === choices.value
        foreground: root.foreground
        fontFamily: root.fontFamily
        onClicked: if (modelData.value !== choices.value) choices.chosen(modelData.value)
      }
    }
  }

  // The RAM disk as colored blocks, largest items first; hover one to see what it is.
  component UsageBar: Rectangle {
    id: usageBar
    readonly property var items: (root.info.entries || []).concat(
      root.info.otherBytes ? [{ name: strings.t("other"), bytes: root.info.otherBytes, other: true }] : [])

    height: Style.space(16)
    radius: Style.cornerRadius > 0 ? Style.space(4) : 0
    color: Qt.alpha(root.foreground, 0.07)
    border.color: Qt.alpha(root.foreground, 0.12)

    Row {
      anchors.fill: parent
      anchors.margins: 1

      Repeater {
        model: usageBar.items
        Rectangle {
          id: segment
          required property var modelData
          required property int index
          height: parent.height
          width: Math.max(2, (usageBar.width - 2) * modelData.bytes / (root.info.size || 1))
          color: modelData.other ? Qt.alpha(root.foreground, 0.3) : root.swatches[index % root.swatches.length]
          opacity: hover.containsMouse ? 1 : 0.85

          MouseArea { id: hover; anchors.fill: parent; hoverEnabled: true }
          PanelToolTip {
            visible: hover.containsMouse
            text: segment.modelData.name + "  ·  " + root.human(segment.modelData.bytes)
            fontFamily: root.fontFamily
          }
        }
      }
    }

    // Where a warning or auto-clear kicks in.
    Rectangle {
      x: usageBar.width * (root.info.threshold || 90) / 100
      width: 2
      height: parent.height
      color: root.urgent
      opacity: 0.8
    }
  }
}
