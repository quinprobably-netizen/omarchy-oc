pragma ComponentBehavior: Bound
import QtQuick
import qs.Ui as Ui
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "../lib/tokens.js" as Tokens

// The page rail: one button per rail page, an icon over a small sans
// label, top to bottom, with the `foot` page (Safety) pinned to the bottom;
// a hairline on its right edge parts it from the page.
//
//   pages        Model.RAIL: [{key, icon, label, foot}], in rail order
//   labels       {key: text} shown under the icons (en.json rail.*); a
//                missing key falls back to the page's `label`
//   tips         {key: text} hover tooltips (en.json rail.<key>.tip)
//   current      the lit page's key (a sub-page lights the page it belongs
//                to: Model.railKey)
//   cursor       the keyboard cursor's index into `pages` (−1: none)
//   lineBleed    how far the hairline runs past the rail's top and bottom
//                (the panel's padding, so it meets the card's border)
//   selected(key)  a click
Item {
  id: rail

  property var pages: []
  property var labels: ({})
  property var tips: ({})
  property string current: ""
  property int cursor: -1
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property string fontFamily: Style.font.family
  property string sansFamily: Tokens.SANS_FAMILY
  property real labelSize: Style.font.bodySmall
  property real iconSize: Style.font.iconLarge
  property real lineBleed: 0
  // The first button's top; Panel.qml levels it with the page title and
  // drops it to 0 while a card sits above the page.
  property real topPadding: Style.space(8)
  Behavior on topPadding { NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }

  signal selected(string name)

  readonly property real tileWidth: Style.space(46)
  readonly property real tileHeight: Style.space(48)
  readonly property color dim: Qt.darker(foreground, 1.4)

  implicitWidth: tileWidth + 2 * Style.space(5)

  function labelFor(p) {
    return labels && labels[p.key] !== undefined ? String(labels[p.key]) : String(p.label || p.key)
  }

  component RailButton: Item {
    id: btn
    required property var page
    required property int index
    readonly property bool active: rail.current === btn.page.key
    readonly property bool hot: mouse.containsMouse
    width: rail.tileWidth
    height: rail.tileHeight
    scale: mouse.pressed ? Tokens.PRESS_SCALE : 1
    Behavior on scale { NumberAnimation { duration: Style.duration(90) } }

    Rectangle {
      anchors.fill: parent
      radius: Style.cornerRadius
      color: btn.active
        ? Qt.rgba(rail.accent.r, rail.accent.g, rail.accent.b, 0.16)
        : btn.hot ? Qt.rgba(rail.foreground.r, rail.foreground.g, rail.foreground.b, Tokens.HOVER_FILL * 0.6) : "transparent"
      Behavior on color { ColorAnimation { duration: Style.duration(120) } }
    }

    CursorRing {
      visible: rail.cursor === btn.index
      baseRadius: Style.cornerRadius
      foreground: rail.foreground
      accent: rail.accent
    }

    Column {
      anchors.centerIn: parent
      spacing: Style.space(2)
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: btn.page.icon
        color: btn.active ? rail.accent : btn.hot ? rail.foreground : rail.dim
        font.family: rail.fontFamily
        font.pixelSize: rail.iconSize
      }
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(implicitWidth, rail.tileWidth + Style.space(8))
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: rail.labelFor(btn.page)
        color: btn.active || btn.hot ? rail.foreground : rail.dim
        font.family: rail.sansFamily
        font.pixelSize: rail.labelSize
        font.weight: btn.active ? Font.DemiBold : Font.Normal
      }
    }

    MouseArea {
      id: mouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: rail.selected(btn.page.key)
    }

    Ui.PanelToolTip {
      visible: mouse.containsMouse && !!rail.tips && !!rail.tips[btn.page.key]
      delay: 600
      text: rail.tips && rail.tips[btn.page.key] ? String(rail.tips[btn.page.key]) : ""
      width: Math.min(implicitWidth, Style.space(320))
    }
  }

  Column {
    id: topColumn
    anchors.horizontalCenter: parent.horizontalCenter
    y: rail.topPadding
    spacing: Style.space(6)
    Repeater {
      model: rail.pages
      RailButton {
        required property var modelData
        page: modelData
        visible: modelData.foot !== true
      }
    }
  }

  Column {
    anchors.horizontalCenter: parent.horizontalCenter
    anchors.bottom: parent.bottom
    spacing: Style.space(6)
    Repeater {
      model: rail.pages
      RailButton {
        required property var modelData
        page: modelData
        visible: modelData.foot === true
      }
    }
  }

  Rectangle {
    anchors.right: parent.right
    y: -rail.lineBleed
    width: 1
    height: rail.height + 2 * rail.lineBleed
    color: Qt.rgba(rail.foreground.r, rail.foreground.g, rail.foreground.b, Tokens.LINE_ALPHA)
  }
}
