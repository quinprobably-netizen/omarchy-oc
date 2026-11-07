import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../lib/focus.js" as Focus
import "../lib/tokens.js" as Tokens

// The panel's one set of card tabs: the fan curves on the Fans page
// (Quiet … Full, then the active profile's own, named after it) and the test
// kinds on the Test page (All cores … CO search), one size and one look:
//
//    Quiet  Normal ┌▔▔▔▔┐ Full  Custom
//   ┌──────────────┘Cool└──────────────────┐
//   │ the card                              │
//
// The selected tab is filled with the card's colour (`fill`) and opens
// into it; its label is fg at DemiBold with a 2 px accent bar under it —
// the panel's one in-page "selected" marker, the same as a Segmented
// strip's chosen cell. The others are plain dim words.
//
// Same contract as Segmented: `options` [{value, label}], bind `value`
// ("" selects none: on Fans the BIOS runs the fans), act on
// `changed(value)`. `hasCursor` rings the strip; Left/Right (`keyStep`)
// pick the neighbouring tab. `enabled: false` locks it (a test running,
// fans calibrating): the selected tab stays lit, the others fade, nothing
// takes a click. `firstSelected` tells the card to square its top-left
// corner under the first tab; `radius` is the card's corner rounding.
// `tooltipText`: what a tab does, shown on a hover over the strip.
Item {
  id: tabs

  required property var root
  property var options: []
  property string value: ""
  property color fill: root.wellFill
  // One size on every page: the body size on a tab row Style.space(36)
  // high.
  property real fontSize: root.typeBody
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
  // Segmented.markHeight: the selected marker's thickness.
  readonly property real markHeight: Math.max(2, Style.space(2))

  function keyStep(dx) {
    var v = Focus.optionStep(Focus.optionValues(options), shownValue, dx)
    if (v !== null) request(v)
  }

  implicitWidth: row.implicitWidth
  implicitHeight: Style.space(36)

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

        Text {
          id: label
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: String(cell.modelData.label)
          color: cell.on || mouse.containsMouse && tabs.enabled ? tabs.root.fg
            : tabs.enabled ? tabs.root.dim : Qt.rgba(tabs.root.dim.r, tabs.root.dim.g, tabs.root.dim.b, 0.6)
          font.family: tabs.root.sansFamily
          font.pixelSize: tabs.fontSize
          font.weight: cell.on ? Font.DemiBold : Font.Normal
        }
        // The selected marker (Segmented draws the same one).
        Rectangle {
          visible: cell.on
          anchors.horizontalCenter: label.horizontalCenter
          y: label.y + label.height + Style.space(1)
          width: label.width
          height: tabs.markHeight
          radius: height / 2
          color: tabs.root.accent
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
