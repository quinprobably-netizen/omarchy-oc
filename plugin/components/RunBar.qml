import QtQuick
import qs.Ui as Ui
import qs.Commons as Commons
import "../lib/qathode"

// The Test page's progress bar while a run shows: the fill in the accent
// (the run is the state), a 1 px cut at each phase boundary of a per-core
// run with the current phase's span tinted (lib/test.js phaseMarks), an
// urgent tick at the time of each error the page saw arrive (logErrors),
// and under the bar the elapsed time at its left end and what is left at
// its right, in caption.
//
// When errors are known but not when they came (the page opened mid-run),
// `failed` colours the whole fill urgent instead.
Column {
  id: bar

  property real pct: 0
  property var ticks: []
  property var current: null
  property var errorTicks: []
  // One tooltip line per error tick, in the same order (lib/test.js
  // errorTips); a tick without one has no tooltip.
  property var errorTips: []
  property bool failed: false
  property string elapsedText: ""
  property string remainingText: ""
  property color foreground: Phos.ink
  property color accent: Phos.phosphor
  property color urgent: Phos.fault
  property color background: Phos.surface
  property string fontFamily: Commons.Style.font.family
  readonly property color dim: Qt.darker(foreground, 1.4)

  spacing: Commons.Style.space(3)

  Item {
    width: bar.width
    // Room above and below the track for the error ticks.
    height: track.height + Commons.Style.space(4)

    Rectangle {
      id: track
      anchors.verticalCenter: parent.verticalCenter
      width: parent.width
      height: Math.max(4, Commons.Style.space(6))
      color: Qt.rgba(bar.foreground.r, bar.foreground.g, bar.foreground.b, 0.1)
      clip: true

      // The current phase's span, under the fill.
      Rectangle {
        visible: bar.current !== null
        x: bar.current ? Math.round(bar.current.from * track.width) : 0
        width: bar.current ? Math.round((bar.current.to - bar.current.from) * track.width) : 0
        height: parent.height
        color: Qt.rgba(bar.foreground.r, bar.foreground.g, bar.foreground.b, 0.12)
      }

      Rectangle {
        width: parent.width * Math.max(0, Math.min(100, bar.pct)) / 100
        height: parent.height
        color: bar.failed ? bar.urgent : bar.accent
        Behavior on width {
          NumberAnimation { duration: Commons.Style.duration(200); easing.type: Easing.Bezier; easing.bezierCurve: Commons.Style.easeOut }
        }
      }

      // Phase boundaries: 1 px cuts in the panel background.
      Repeater {
        model: bar.ticks
        Rectangle {
          required property var modelData
          x: Math.round(Number(modelData) * track.width)
          width: 1
          height: track.height
          color: bar.background
        }
      }
    }

    // An error at the moment it arrived: a 2 px urgent mark standing past
    // the track's edges. Hovering it (a wider hit area round the mark)
    // shows its `errorTips` line ("error at 1:12 · core 3 · 84 °C").
    Repeater {
      model: bar.errorTicks
      Rectangle {
        id: errorTick
        required property var modelData
        required property int index
        readonly property string tip: bar.errorTips && index < bar.errorTips.length ? String(bar.errorTips[index]) : ""
        x: Math.round(Math.min(track.width - width, Number(modelData) * track.width))
        width: Math.max(2, Commons.Style.space(2))
        height: parent.height
        color: bar.urgent

        MouseArea {
          id: tickMouse
          anchors.centerIn: parent
          width: Commons.Style.space(10)
          height: parent.height + Commons.Style.space(4)
          hoverEnabled: true
          acceptedButtons: Qt.NoButton
          LazyTip {
            shown: tickMouse.containsMouse && errorTick.tip !== ""
            delay: 200
            text: errorTick.tip
            maxWidth: Commons.Style.space(320)
          }
        }
      }
    }
  }

  Item {
    visible: bar.elapsedText !== "" || bar.remainingText !== ""
    width: bar.width
    implicitHeight: elapsedLabel.implicitHeight

    Text {
      id: elapsedLabel
      anchors.left: parent.left
      textFormat: Text.PlainText
      text: bar.elapsedText
      color: bar.dim
      font.family: bar.fontFamily
      font.pixelSize: Commons.Style.font.caption
    }
    Text {
      anchors.right: parent.right
      textFormat: Text.PlainText
      text: bar.remainingText
      color: bar.dim
      font.family: bar.fontFamily
      font.pixelSize: Commons.Style.font.caption
    }
  }
}
