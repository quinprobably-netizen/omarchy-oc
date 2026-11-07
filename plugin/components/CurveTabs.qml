import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../lib/focus.js" as Focus
import "../lib/tokens.js" as Tokens

// The fan curves (Quiet … Full, then the active profile's own, named after
// it) as tabs on top of the curve card (the A+B Fans page):
//
//    Quiet  Normal ┌▔▔▔▔┐ Full  Custom
//   ┌──────────────┘Cool└──────────────────┐
//   │ the card: the picked fan's curve │
//
// The selected tab is filled with the card's colour (`fill`) and opens
// into it, with an accent bar along its top; the others are plain dim
// words. Same contract as Segmented: `options` [{value, label}], bind
// `value` ("" selects none: the BIOS runs the fans), act on
// `changed(value)`. `hasCursor` rings the strip; Left/Right (`keyStep`)
// pick the neighbouring set. `firstSelected` tells the card to square its
// top-left corner under the first tab. `tooltipText`: what a tab does,
// shown on a hover over the strip.
Item {
  id: tabs

  required property var root
  property var options: []
  property string value: ""
  property color fill: root.wellFill
  property real fontSize: root.typeSmall
  property bool hasCursor: false
  property string tooltipText: ""
  // The rounding of the tab's top corners and the card's.
  property real radius: Style.space(8)

  signal changed(string value)

  // The tab just clicked shows at once until `value` catches up.
  property string requested: ""
  readonly property string shownValue: requested !== "" ? requested : value
  onValueChanged: if (value === requested) requested = ""
  Timer { id: requestTimer; interval: 1500; onTriggered: tabs.requested = "" }
  function request(v) {
    requested = v
    requestTimer.restart()
    changed(v)
  }

  readonly property bool firstSelected: options.length > 0 && String(options[0].value) === shownValue

  function keyStep(dx) {
    var v = Focus.optionStep(Focus.optionValues(options), shownValue, dx)
    if (v !== null) request(v)
  }

  implicitWidth: row.implicitWidth
  implicitHeight: Style.space(36)
  opacity: enabled ? 1 : Tokens.DISABLED_OPACITY

  Row {
    id: row
    height: parent.height

    Repeater {
      model: tabs.options

      Item {
        id: cell
        required property var modelData
        readonly property bool on: String(modelData.value) === tabs.shownValue

        width: label.implicitWidth + Style.space(28)
        height: row.height

        // The selected tab: the card's fill, square at the bottom where it
        // meets the card, so the two read as one surface.
        Rectangle {
          visible: cell.on
          anchors.fill: parent
          color: tabs.fill
          topLeftRadius: tabs.radius
          topRightRadius: tabs.radius
          bottomLeftRadius: 0
          bottomRightRadius: 0
        }
        Rectangle {
          visible: cell.on
          x: Style.space(14)
          y: Style.space(2)
          width: parent.width - Style.space(28)
          height: Math.max(2, Style.space(2))
          radius: height / 2
          color: tabs.root.accent
        }

        Text {
          id: label
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: String(cell.modelData.label)
          color: cell.on || mouse.containsMouse ? tabs.root.fg : tabs.root.dim
          font.family: tabs.root.sansFamily
          font.pixelSize: tabs.fontSize
          font.weight: cell.on ? Font.DemiBold : Font.Normal
        }

        MouseArea {
          id: mouse
          anchors.fill: parent
          enabled: tabs.enabled
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: if (!cell.on) tabs.request(String(cell.modelData.value))
        }
      }
    }
  }

  HoverHandler { id: stripHover }
  Controls.ToolTip {
    visible: stripHover.hovered && tabs.tooltipText !== ""
    delay: 700
    y: tabs.height + Style.space(4)
    width: Math.min(implicitWidth, Style.space(340))
    contentItem: Text {
      textFormat: Text.PlainText
      text: tabs.tooltipText
      wrapMode: Text.WordWrap
      color: Commons.Color.tooltip.text
      font.family: tabs.root.sansFamily
      font.pixelSize: tabs.root.typeSmall
    }
    background: Rectangle {
      color: Commons.Color.tooltip.background
      border.width: 1
      border.color: Commons.Color.tooltip.border
    }
  }

  Item {
    x: -Style.space(2)
    y: Style.space(2)
    width: row.width + Style.space(4)
    height: parent.height - Style.space(4)
    CursorRing { visible: tabs.hasCursor; baseRadius: tabs.radius; foreground: tabs.root.fg; accent: tabs.root.accent }
  }
}
