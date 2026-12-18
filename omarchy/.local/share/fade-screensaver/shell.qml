// Calm screensaver: the davidkhanks logo, blue <-> red.
// Burn-in care: the picture drifts slowly on a non-repeating path, and every
// color change happens while the screen is dipped almost to black.
// Launched by ~/.local/bin/fade-screensaver. Any key, click or real mouse
// movement dismisses it.
import QtQuick
import Quickshell
import Quickshell.Wayland

ShellRoot {
  id: root

  readonly property string bgDir: Quickshell.env("HOME") + "/.config/omarchy/backgrounds/tokyo-night/"
  readonly property string blue: bgDir + "davidkhanks-3440x1440-omarchy.png"
  readonly property string red: bgDir + "davidkhanks-3440x1440-omarchy-red.png"
  readonly property real artW: 3440
  readonly property real artH: 1440

  // Timings in ms. Tune here.
  readonly property int fadeIn: 4000     // desktop -> logo when the saver starts
  readonly property int hold: 30000      // time resting on each color
  readonly property int dimDown: 8000    // fade into the dark dip
  readonly property int swap: 4000       // blue <-> red, hidden in the dark
  readonly property int dimUp: 8000      // fade back out of the dip
  readonly property real dipDepth: 0.92  // 1.0 = fully black at the bottom of the dip
  readonly property int inputGrace: 1500 // ignore input right after launch

  // Drift. The picture is enlarged so it can move without showing an edge.
  readonly property real overscale: 1.15
  readonly property real maxTravel: 0.10 // fraction of the screen, each way
  readonly property int driftPeriodX: 410000 // ms; different periods so the path never repeats exactly
  readonly property int driftPeriodY: 290000

  property bool armed: false
  Timer { interval: root.inputGrace; running: true; onTriggered: root.armed = true }

  function dismiss() { if (root.armed) Qt.quit() }

  // Shared values so every monitor stays in sync.
  property real redLevel: 0
  property real dim: 0
  SequentialAnimation {
    running: true
    loops: Animation.Infinite
    PauseAnimation { duration: root.hold }
    NumberAnimation { target: root; property: "dim"; to: root.dipDepth; duration: root.dimDown; easing.type: Easing.InOutSine }
    NumberAnimation { target: root; property: "redLevel"; to: 1; duration: root.swap; easing.type: Easing.InOutSine }
    NumberAnimation { target: root; property: "dim"; to: 0; duration: root.dimUp; easing.type: Easing.InOutSine }
    PauseAnimation { duration: root.hold }
    NumberAnimation { target: root; property: "dim"; to: root.dipDepth; duration: root.dimDown; easing.type: Easing.InOutSine }
    NumberAnimation { target: root; property: "redLevel"; to: 0; duration: root.swap; easing.type: Easing.InOutSine }
    NumberAnimation { target: root; property: "dim"; to: 0; duration: root.dimUp; easing.type: Easing.InOutSine }
  }

  property real phaseX: 0
  property real phaseY: 0
  NumberAnimation on phaseX { from: 0; to: 1; duration: root.driftPeriodX; loops: Animation.Infinite }
  NumberAnimation on phaseY { from: 0; to: 1; duration: root.driftPeriodY; loops: Animation.Infinite }

  Variants {
    model: Quickshell.screens

    PanelWindow {
      id: win
      required property var modelData
      screen: modelData
      anchors { top: true; bottom: true; left: true; right: true }
      exclusionMode: ExclusionMode.Ignore
      color: "transparent"
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
      WlrLayershell.namespace: "fade-screensaver"

      Item {
        id: stage
        anchors.fill: parent
        focus: true
        clip: true
        opacity: 0
        NumberAnimation on opacity { to: 1; duration: root.fadeIn; easing.type: Easing.InOutQuad }
        Keys.onPressed: root.dismiss()

        Item {
          id: art
          readonly property real scale0: Math.max(stage.width / root.artW, stage.height / root.artH) * root.overscale
          readonly property real travelX: Math.min((width - stage.width) / 2, stage.width * root.maxTravel)
          readonly property real travelY: Math.min((height - stage.height) / 2, stage.height * root.maxTravel)
          width: root.artW * scale0
          height: root.artH * scale0
          x: (stage.width - width) / 2 + travelX * Math.sin(2 * Math.PI * root.phaseX)
          y: (stage.height - height) / 2 + travelY * Math.sin(2 * Math.PI * root.phaseY)

          Image {
            anchors.fill: parent
            source: "file://" + root.blue
            sourceSize.width: art.width
            smooth: true
          }
          Image {
            anchors.fill: parent
            source: "file://" + root.red
            sourceSize.width: art.width
            smooth: true
            opacity: root.redLevel
          }
        }

        Rectangle {
          anchors.fill: parent
          color: "black"
          opacity: root.dim
        }
      }

      MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.BlankCursor
        property point origin: Qt.point(-1, -1)
        onPressed: root.dismiss()
        onWheel: root.dismiss()
        onPositionChanged: (mouse) => {
          if (!root.armed || origin.x < 0) { origin = Qt.point(mouse.x, mouse.y); return }
          if (Math.abs(mouse.x - origin.x) + Math.abs(mouse.y - origin.y) > 12) root.dismiss()
        }
      }
    }
  }
}
