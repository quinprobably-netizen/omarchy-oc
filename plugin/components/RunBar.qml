import QtQuick
import qs.Commons
import qs.Commons as Commons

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
  property bool failed: false
  property string elapsedText: ""
  property string remainingText: ""
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color urgent: Commons.Color.urgent
  property color background: Commons.Color.popups.background
  property string fontFamily: Style.font.family
  readonly property color dim: Qt.darker(foreground, 1.4)

  spacing: Style.space(3)

  Item {
    width: bar.width
    // Room above and below the track for the error ticks.
    height: track.height + Style.space(4)

    Rectangle {
      id: track
      anchors.verticalCenter: parent.verticalCenter
      width: parent.width
      height: Math.max(4, Style.space(6))
      radius: height / 2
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
        radius: parent.radius
        color: bar.failed ? bar.urgent : bar.accent
        Behavior on width {
          NumberAnimation { duration: Style.duration(200); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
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
    // the track's edges.
    Repeater {
      model: bar.errorTicks
      Rectangle {
        required property var modelData
        x: Math.round(Math.min(track.width - width, Number(modelData) * track.width))
        width: Math.max(2, Style.space(2))
        height: parent.height
        color: bar.urgent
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
      font.pixelSize: Style.font.caption
    }
    Text {
      anchors.right: parent.right
      textFormat: Text.PlainText
      text: bar.remainingText
      color: bar.dim
      font.family: bar.fontFamily
      font.pixelSize: Style.font.caption
    }
  }
}
