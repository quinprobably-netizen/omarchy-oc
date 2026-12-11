pragma Singleton
import QtQuick

// Stand-in for the shell's Commons/Style.qml at base size 12, for offscreen
// shots and memory runs: the qathode harness values plus the members oc
// reads (cornerRadius, easeOut, focusBorderFor, selectedFillFor).
QtObject {
  property bool reduceMotion: false
  function duration(ms) { return reduceMotion ? 0 : ms }
  property real spacingScale: 1
  function spaceReal(px) { var n = Number(px); return isFinite(n) && n > 0 ? n * spacingScale : 0 }
  function space(px) { var n = spaceReal(px); return n <= 0 ? 0 : Math.max(1, Math.round(n)) }
  property real cornerRadius: 0
  property var easeOut: [0.22, 1, 0.36, 1, 1, 1]
  function focusBorderFor(fg, accent) { return accent }
  function selectedFillFor(fg, accent) { return Qt.rgba(accent.r, accent.g, accent.b, 0.18) }

  readonly property QtObject font: QtObject {
    readonly property string family: "JetBrainsMono Nerd Font"
    readonly property real baseSize: 12
    readonly property int caption: 10
    readonly property int bodySmall: 11
    readonly property int body: 12
    readonly property int subtitle: 13
    readonly property int title: 14
    readonly property int heading: 16
    readonly property int display: 24
    readonly property int iconLarge: 18
  }

  readonly property QtObject spacing: QtObject {
    readonly property int hairline: 1
    readonly property int xxs: 2
    readonly property int xs: 3
    readonly property int sm: 4
    readonly property int md: 6
    readonly property int lg: 8
    readonly property int xl: 10
    readonly property int xxl: 12
    readonly property int panelPadding: 18
    readonly property int popupPadding: 18
  }
}
