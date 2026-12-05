import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "FacelockModel.js" as Model

Panel {
  id: root
  moduleName: "bramvanoploo.omarchy-facelock"
  ipcTarget: "bramvanoploo.omarchy-facelock"
  manageIpc: false

  property var status: Model.emptyStatus()
  property bool confirmOpen: false
  property string confirmMessage: ""
  property string confirmButtonText: "Confirm"
  property string confirmCancelText: "Cancel"
  property var confirmAction: null
  property var confirmCancelAction: null
  property int activeTab: 0
  property bool lockPamPromptShownThisOpen: false
  property bool pendingRequireIrEnableNotice: false
  property string pendingRequireIrBaselineToken: ""

  readonly property string pluginDir: Qt.resolvedUrl(".").toString().replace(/^file:\/\//, "").replace(/\/$/, "")
  readonly property string helper: pluginDir + "/scripts/facelock-helper"

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color accent: Commons.Color.accent
  readonly property color dim: Qt.darker(foreground, 1.45)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // Bar geometry lifted off the bar API, mirroring qs.Ui.BarWidget. The host
  // injects fixedEdge because it is declared here (Omarchy 4.5+ bar host).
  property string fixedEdge: "center"
  readonly property bool vertical: bar ? bar.vertical : false
  readonly property int barSize: bar ? bar.barSize : Style.bar.sizeHorizontal

  function checkLockExplorerPam() {
    if (!root.opened || lockPamPromptShownThisOpen) return
    if (root.status.lockExplorerEnabled && !root.status.lockFacePamExists && !root.status.lockExplorerDismissed && !root.confirmOpen && root.activeTab === 0) {
      lockPamPromptShownThisOpen = true
      root.askConfirmation(
        "The \"Lock Screen Explorer\" plugin is present on your computer. Do you want to enable face unlock from the lockscreen?\n\nAll changes are automatically reverted when disabling lock screen support or uninstalling facelock.",
        "Enable",
        function() {
          root.confirmOpen = false
          root.runAction("install-lock-face-pam", undefined, true)
        },
        function() {
          root.confirmOpen = false
          root.runAction("dismiss-lock-explorer-pam", undefined, true)
        }
      )
    }
  }

  function applyStatus(raw) {
    if (!raw || typeof raw !== "string" || !raw.trim()) return
    var parsed = Model.parseStatus(raw)
    if (parsed) {
      status = parsed
      var confirmEval = Model.evaluateEnableConfirmation(parsed, pendingRequireIrEnableNotice, pendingRequireIrBaselineToken)
      if (confirmEval.clearPending) {
        pendingRequireIrEnableNotice = false
        pendingRequireIrBaselineToken = ""
        if (confirmEval.announce && opened && !parsed.hasIrCamera && !confirmOpen) {
          askConfirmation(
            "Require IR camera is now enabled.\n\nPlease note that no infrared (IR) camera was detected on this system, so face unlock will not be possible until a compatible IR camera is connected.",
            "OK",
            function() {},
            function() {},
            "Dismiss"
          )
        }
      }
      if (opened) {
        checkLockExplorerPam()
      }
    }
  }

  function refresh() {
    if (statusProc.running) return
    statusProc.command = ["bash", helper, "status"]
    statusProc.running = true
  }

  function runAction(action, arg, keepOpen) {
    if (actionProc.running) {
      // Ignore clicks while an action (or its auth prompt) is pending instead
      // of killing it mid-flight.
      return
    }
    var cmd = ["bash", helper, action]
    if (arg !== undefined && arg !== "") cmd.push(arg)
    actionProc.command = cmd
    actionProc.running = true
    if (keepOpen) return
    var keepOpenActions = [
      "hyprlock-toggle",
      "require-ir-toggle",
      "set-require-ir",
      "dismiss-lock-explorer-pam",
      "install-lock-face-pam",
      "remove-lock-face-pam",
      "clear",
      "uninstall"
    ]
    if (keepOpenActions.indexOf(action) === -1) {
      activeTab = 0
      root.close()
    }
  }

  function askConfirmation(msg, btnText, action, cancelAction, cancelBtnText) {
    confirmMessage = msg
    confirmButtonText = btnText
    confirmCancelText = cancelBtnText !== undefined ? cancelBtnText : "Cancel"
    confirmAction = action
    confirmCancelAction = cancelAction !== undefined ? cancelAction : null
    confirmOpen = true
  }

  function handleConfirmed() {
    confirmOpen = false
    var act = confirmAction
    confirmAction = null
    confirmCancelAction = null
    if (act) {
      act()
    }
  }

  function handleCanceled() {
    confirmOpen = false
    var cancelAct = confirmCancelAction
    confirmAction = null
    confirmCancelAction = null
    if (cancelAct) {
      cancelAct()
    }
  }

  // On a left/right bar (Omarchy 4.5+) the widget is the bar's thickness
  // wide and grows along it; on a top/bottom bar it is a fixed icon slot.
  implicitWidth: vertical ? barSize : button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: {
    if (opened) {
      lockPamPromptShownThisOpen = false
      refresh()
      checkLockExplorerPam()
    } else {
      activeTab = 0
      pendingRequireIrEnableNotice = false
      pendingRequireIrBaselineToken = ""
      if (!confirmOpen) {
        handleCanceled()
      }
    }
  }

  Component.onCompleted: refresh()

  Process {
    id: statusProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyStatus(text)
    }
  }

  Process {
    id: actionProc
    onExited: {
      // Re-query status shortly after an action exits
      refreshTimer.restart()
    }
  }

  Timer {
    id: refreshTimer
    interval: 800
    repeat: false
    onTriggered: root.refresh()
  }

  // Poll only while the panel is open. Status is refreshed once at load, on
  // open, and after every action, so a closed panel's tooltip stays fresh
  // enough without a subprocess sweep every 12 seconds forever.
  Timer {
    running: root.opened
    interval: 3000
    repeat: true
    onTriggered: root.refresh()
  }

  IpcHandler {
    target: "bramvanoploo.omarchy-facelock"
    function open(): void { root.open() }
    function close(): void { root.activeTab = 0; root.close() }
    function show(): void { root.open() }
    function hide(): void { root.activeTab = 0; root.close() }
    function toggle(): void { root.toggle() }
    function selectTab(index: int): void {
      root.activeTab = index === 1 ? 1 : 0
    }
    function openTools(): void {
      root.open()
      root.activeTab = 1
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: Model.barIcon()
    tooltipText: Model.tooltip(root.status)
    onPressed: function(mouse) {
      root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: {
        if (root.confirmOpen) root.handleCanceled()
        else root.close()
      }
      Keys.onPressed: function(event) {
        if (root.confirmOpen) {
          if (confirmDialog.handleKey(event)) {
            event.accepted = true
          }
        }
      }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(12)

        // Header
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.height, heroLabels.implicitHeight, headerActions.implicitHeight)

          Item {
            id: heroIcon
            width: Style.font.display
            height: Style.font.display
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter

            OpticalGlyph {
              anchors.fill: parent
              text: Model.barIcon()
              fontFamily: root.fontFamily
              fontSize: Style.font.display
              color: button.foreground
            }
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(14)
            anchors.right: headerActions.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              width: parent.width
              text: "Omarchy Facelock"
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
            }

            Text {
              width: parent.width
              text: actionProc.running
                ? "Action running - check the terminal window"
                : root.status.installed
                  ? (root.status.enrolled
                      ? (root.status.modelCount === 1
                          ? "1 face model enrolled"
                          : root.status.modelCount + " face models enrolled")
                      : "No face enrolled · Setup needed")
                  : "Biometric authentication not installed"
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
          }

          Row {
            id: headerActions
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)

            PanelActionButton {
              id: settingsButton
              focusable: true
              visible: root.status.installed
              anchors.verticalCenter: parent.verticalCenter
              iconText: "󰒓"
              tooltipText: root.activeTab === 1 ? "Switch to Face & Camera" : "Switch to Tools & System"
              outlined: root.activeTab === 1
              foreground: root.activeTab === 1 ? root.accent : root.foreground
              fontFamily: root.fontFamily
              fontSize: Style.font.subtitle
              size: Style.space(26)
              onClicked: root.activeTab = root.activeTab === 1 ? 0 : 1
            }

            PanelActionButton {
              id: closeButton
              focusable: true
              anchors.verticalCenter: parent.verticalCenter
              iconText: "󰅖"
              tooltipText: "Close"
              foreground: root.foreground
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              size: Style.space(24)
              onClicked: root.close()
            }
          }
        }

        PanelSeparator { foreground: root.foreground }

        // STEP 1: Not Installed
        Column {
          width: parent.width
          spacing: Style.space(8)
          visible: !root.status.installed

          Text {
            width: parent.width
            wrapMode: Text.WordWrap
            text: "Facelock is an open-source face authentication system for Linux. Click below to install it."
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }

          Button {
            focusable: true
            width: parent.width
            text: "Install Facelock"
            iconText: "󰇚"
            tooltipText: "Install facelock-bin"
            bordered: true
            accent: root.accent
            onClicked: root.runAction("install")
          }
        }

        // STEP 2 & FULL TABBED CONTROLS: Installed
        Column {
          id: installedView
          width: parent.width
          spacing: Style.space(12)
          visible: root.status.installed

          // Segmented Tab Bar
          Row {
            id: tabBar
            width: parent.width
            spacing: Style.space(8)
            readonly property real cellWidth: (width - spacing) / 2

            Button {
              id: faceTabButton
              focusable: true
              width: tabBar.cellWidth
              text: "Face & Camera"
              iconText: "󰱻"
              tooltipText: "Face enrollment, recognition & camera preview"
              bordered: true
              selected: root.activeTab === 0
              foreground: root.activeTab === 0 ? root.foreground : root.dim
              accent: root.accent
              onClicked: root.activeTab = 0

              Rectangle {
                visible: root.activeTab === 0
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: Math.max(2, Style.space(2))
                color: root.accent
              }
            }

            Button {
              id: toolsTabButton
              focusable: true
              width: tabBar.cellWidth
              text: "Tools & System"
              iconText: "󰒓"
              tooltipText: "Lock screen, IR camera, daemon & diagnostics"
              bordered: true
              selected: root.activeTab === 1
              foreground: root.activeTab === 1 ? root.foreground : root.dim
              accent: root.accent
              onClicked: root.activeTab = 1

              Rectangle {
                visible: root.activeTab === 1
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: Math.max(2, Style.space(2))
                color: root.accent
              }
            }
          }

          // Equal-height Tab Body Stack (no height jump when switching tabs)
          Item {
            id: tabBody
            width: parent.width
            implicitHeight: Math.max(faceTab.implicitHeight, toolsTab.implicitHeight)

            // TAB 0: Face & Camera
            Column {
              id: faceTab
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.top: parent.top
              spacing: Style.space(10)
              visible: root.activeTab === 0

              Button {
                focusable: true
                width: parent.width
                text: "Run Setup Wizard"
                iconText: "󰒃"
                bordered: true
                accent: root.accent
                onClicked: root.runAction("setup")
              }

              PanelSectionHeader {
                text: "FACE AUTHENTICATION"
                fontFamily: root.fontFamily
                foreground: root.foreground
              }

              Row {
                width: parent.width
                spacing: Style.space(8)
                readonly property real cellWidth: (width - spacing) / 2

                Button {
                  focusable: true
                  width: root.status.enrolled ? parent.cellWidth : parent.width
                  text: "Enroll Face"
                  iconText: "󰱻"
                  tooltipText: "Capture and enroll face"
                  bordered: true
                  onClicked: root.runAction("enroll")
                }

                Button {
                  focusable: true
                  visible: root.status.enrolled
                  width: parent.cellWidth
                  text: "Test Recognition"
                  iconText: "󰄬"
                  tooltipText: "Test camera face match"
                  bordered: true
                  onClicked: root.runAction("test")
                }
              }

              Row {
                visible: root.status.enrolled
                width: parent.width
                spacing: Style.space(8)
                readonly property real cellWidth: (width - spacing) / 2

                Button {
                  focusable: true
                  width: parent.cellWidth
                  text: "List Models"
                  iconText: "󰡉"
                  tooltipText: "View enrolled face models"
                  bordered: true
                  onClicked: root.runAction("models")
                }

                Button {
                  focusable: true
                  width: parent.cellWidth
                  text: "Clear Models"
                  iconText: "󰆴"
                  tooltipText: "Delete all enrolled faces"
                  bordered: true
                  onClicked: root.askConfirmation("Are you sure you want to clear all enrolled face models?", "Clear", function() { root.runAction("clear") })
                }
              }

              PanelSectionHeader {
                text: "CAMERA & PREVIEW"
                fontFamily: root.fontFamily
                foreground: root.foreground
              }

              Row {
                width: parent.width
                spacing: Style.space(8)
                readonly property real cellWidth: (width - spacing) / 2

                Button {
                  focusable: true
                  width: parent.cellWidth
                  text: "Live Preview"
                  iconText: "󰄀"
                  tooltipText: "Open live camera feed"
                  bordered: true
                  onClicked: root.runAction("preview")
                }

                Button {
                  focusable: true
                  width: parent.cellWidth
                  text: "List Cameras"
                  iconText: "󰖠"
                  tooltipText: "Show available video devices"
                  bordered: true
                  onClicked: root.runAction("devices")
                }
              }

              PanelSeparator {
                width: parent.width
                foreground: root.foreground
              }

              Item {
                width: parent.width
                implicitHeight: Math.max(statusSummaryLeft.implicitHeight, statusSummaryRight.implicitHeight)

                Text {
                  id: statusSummaryLeft
                  anchors.left: parent.left
                  anchors.right: statusSummaryRight.left
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  text: (root.status.version ? "Facelock v" + root.status.version + " · " : "")
                    + (root.status.daemonRunning ? "Daemon active" : "Daemon stopped")
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }

                Text {
                  id: statusSummaryRight
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  text: !root.status.requireIrKnown ? "IR policy unknown" : (root.status.requireIr ? "IR required" : "RGB allowed")
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }
            }

            // TAB 1: Tools & System
            Column {
              id: toolsTab
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.top: parent.top
              spacing: Style.space(10)
              visible: root.activeTab === 1

              PanelSectionHeader {
                text: "SECURITY & LOCK SCREEN"
                fontFamily: root.fontFamily
                foreground: root.foreground
              }

              Button {
                focusable: true
                width: parent.width
                text: "Require IR camera"
                iconText: !root.status.requireIrKnown ? "󰋗" : (root.status.requireIr ? "󰄲" : "󰄱")
                tooltipText: "Uncheck this option if you don't have an infrared camera but still want to face-unlock. This won't work well in darker environments!"
                bordered: true
                selected: root.status.requireIrKnown && root.status.requireIr
                onClicked: {
                  if (!root.status.requireIrKnown) {
                    root.askConfirmation(
                      "The current require_ir policy in /etc/facelock/config.toml cannot be read without administrator privileges.\n\nDo you want to require an IR camera (enable require_ir)?",
                      "Enable IR",
                      function() {
                        root.pendingRequireIrBaselineToken = root.status.requireIrEnableToken || ""
                        root.pendingRequireIrEnableNotice = true
                        root.runAction("set-require-ir", "true")
                      },
                      function() {},
                      "Cancel"
                    )
                  } else if (root.status.requireIr) {
                    root.askConfirmation(
                      "Using a non-IR (regular RGB) camera is less secure because it lacks infrared depth and liveness detection, making it more vulnerable to spoofing (such as photos or digital screens).\n\nAre you sure you want to use a non-IR camera for face unlock?",
                      "Understood",
                      function() {
                        root.pendingRequireIrEnableNotice = false
                        root.pendingRequireIrBaselineToken = ""
                        root.runAction("set-require-ir", "false")
                      },
                      function() {
                        if (!root.status.hasIrCamera) {
                          root.askConfirmation(
                            "Since you declined using a non-IR camera, require_ir remains enabled.\n\nIt will not be possible to use face unlock since there is no camera available to use.",
                            "OK",
                            function() {},
                            function() {},
                            "Dismiss"
                          )
                        }
                      },
                      "Cancel"
                    )
                  } else {
                    root.pendingRequireIrBaselineToken = root.status.requireIrEnableToken || ""
                    root.pendingRequireIrEnableNotice = true
                    root.runAction("set-require-ir", "true")
                  }
                }
              }

              Button {
                focusable: true
                visible: root.status.lockFacePamExists || root.status.lockExplorerEnabled
                width: parent.width
                text: root.status.lockFacePamExists ? "Remove lock screen support" : "Install lock screen support"
                iconText: root.status.lockFacePamExists ? "󰚴" : "󰯄"
                tooltipText: root.status.lockFacePamExists ? "Remove /etc/pam.d/omarchy-lock-face" : "Install /etc/pam.d/omarchy-lock-face for Lock Screen Explorer"
                bordered: true
                onClicked: {
                  if (root.status.lockFacePamExists) {
                    root.askConfirmation(
                      "Are you sure you want to remove lock screen support? This will delete /etc/pam.d/omarchy-lock-face.",
                      "Remove",
                      function() { root.runAction("remove-lock-face-pam") }
                    )
                  } else {
                    root.askConfirmation(
                      "Are you sure you want to enable face unlock from the lockscreen?\n\nIt will be removed automatically when disabling lock screen support or uninstalling facelock.",
                      "Enable",
                      function() { root.runAction("install-lock-face-pam") }
                    )
                  }
                }
              }

              Button {
                id: hyprlockButton
                focusable: true
                visible: root.status.hyprlockInstalled
                width: parent.width
                text: root.status.hyprlockIntegrated ? "Disable Hyprlock" : "Enable Hyprlock"
                iconText: "󰌾"
                tooltipText: root.status.hyprlockIntegrated ? "Disable lock screen auth" : "Enable lock screen auth"
                bordered: true
                selected: root.status.hyprlockIntegrated
                onClicked: {
                  if (root.status.hyprlockIntegrated) {
                    root.askConfirmation("Are you sure you want to disable Facelock for Hyprlock?", "Disable", function() { root.runAction("hyprlock-toggle") })
                  } else {
                    root.askConfirmation("Are you sure you want to enable Facelock for Hyprlock?", "Enable", function() { root.runAction("hyprlock-toggle") })
                  }
                }
              }

              PanelSectionHeader {
                text: "SYSTEM & DIAGNOSTICS"
                fontFamily: root.fontFamily
                foreground: root.foreground
              }

              Row {
                width: parent.width
                spacing: Style.space(8)
                readonly property real cellWidth: (width - spacing) / 2

                Button {
                  focusable: true
                  width: parent.cellWidth
                  text: "Restart Daemon"
                  iconText: "󰜉"
                  tooltipText: "Restart background daemon service"
                  bordered: true
                  onClicked: root.runAction("daemon-restart")
                }

                Button {
                  focusable: true
                  width: parent.cellWidth
                  text: "Edit Configuration"
                  iconText: "󰏫"
                  tooltipText: "Open /etc/facelock/config.toml in your editor"
                  bordered: true
                  onClicked: root.runAction("edit-config")
                }
              }

              Row {
                width: parent.width
                spacing: Style.space(6)
                readonly property real cellWidth: (width - spacing * 2) / 3

                Button {
                  focusable: true
                  width: parent.cellWidth
                  text: "Status"
                  iconText: "󰋼"
                  tooltipText: "Check overall system status"
                  bordered: true
                  onClicked: root.runAction("run", "status")
                }

                Button {
                  focusable: true
                  width: parent.cellWidth
                  text: "TPM"
                  iconText: "󰌋"
                  tooltipText: "View TPM security status"
                  bordered: true
                  onClicked: root.runAction("run", "tpm")
                }

                Button {
                  focusable: true
                  width: parent.cellWidth
                  text: "Benchmark"
                  iconText: "󱑎"
                  tooltipText: "Run performance calibration benchmarks"
                  bordered: true
                  onClicked: root.runAction("run", "bench")
                }
              }

              PanelSeparator {
                width: parent.width
                foreground: root.foreground
              }

              Button {
                focusable: true
                width: parent.width
                text: "Uninstall Facelock"
                iconText: "󰆴"
                tooltipText: "Uninstall Facelock package"
                bordered: true
                accent: Commons.Color.urgent
                onClicked: {
                  root.askConfirmation(
                    "Uninstall the Facelock package and remove its PAM configuration?\n\nSystem-wide biometric enrollments in /var/lib/facelock will be kept unless you also confirm deleting them separately in the terminal.",
                    "Uninstall Package",
                    function() { root.runAction("uninstall") }
                  )
                }
              }
            }
          }
        }
      }
    }
  }

  PanelWindow {
    id: confirmModalWindow
    visible: root.confirmOpen
    screen: button && button.QsWindow && button.QsWindow.window ? button.QsWindow.window.screen : null
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "omarchy-facelock-dialog"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: root.confirmOpen ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore

    onVisibleChanged: {
      if (visible) {
        Qt.callLater(function() {
          if (confirmModalWindow.visible) modalKeyCatcher.forceActiveFocus()
        })
      }
    }

    Item {
      id: modalKeyCatcher
      anchors.fill: parent
      focus: true

      Keys.onPressed: function(event) {
        if (confirmDialog.handleKey(event)) {
          event.accepted = true
        }
      }

      ConfirmDialog {
        id: confirmDialog
        anchors.fill: parent
        opened: root.confirmOpen
        message: root.confirmMessage
        confirmText: root.confirmButtonText
        cancelText: root.confirmCancelText
        background: Commons.Color.popups.background
        foreground: root.foreground
        scrim: Qt.rgba(0, 0, 0, 0.6)
        selectedText: root.accent
        fontFamily: root.fontFamily
        cornerRadius: Style.cornerRadius
        onCanceled: root.handleCanceled()
        onConfirmed: root.handleConfirmed()
      }
    }
  }
}
