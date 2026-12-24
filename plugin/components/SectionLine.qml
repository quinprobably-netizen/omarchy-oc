import QtQuick
import qs.Commons as Commons

// A section's line on the CPU and GPU pages, over its always-open
// controls: the name (sans, body size, DemiBold, fg) on the left, what an
// edit in it does on the right, only where that is an exception ("needs
// Apply · holds until reboot", small, faint; accent while `hintHot`: a
// change in it waits for Apply; "" on a live section: nothing said), and
// optional items right after the name (a disclosure, the default
// children). `info` is the section's help, a tooltip on the name, by the
// pointer or by "?" on one of the section's controls. The line between
// sections is drawn above it.
Item {
  id: sec

  required property var root
  property string title: ""
  property string hint: ""
  property var hintParts: []
  property bool hintHot: false
  property string info: ""
  default property alias extra: extraRow.data
  readonly property Item hintItem: hintParts.length > 0 ? hintSegments : hintText

  width: parent ? parent.width : 0
  readonly property real lineGap: Commons.Style.space(11)
  readonly property real headHeight: Commons.Style.space(22)
  // The hint sits at the right of the title row while it fits beside the
  // title and the extras; else it takes its own line under them, whole
  // (it can carry what Apply leads to, never cut).
  readonly property real hintRoom: width - extraRow.x - extraRow.width - Commons.Style.space(10)
  readonly property bool hintBeside: hintItem.implicitWidth <= hintRoom
  implicitHeight: lineGap + headHeight + (hintItem.visible && !hintBeside ? hintItem.implicitHeight : 0)

  Rectangle {
    y: Math.floor(sec.lineGap / 2)
    width: parent.width
    height: 1
    color: sec.root.lineColor
  }

  Item {
    y: sec.lineGap
    width: parent.width
    height: sec.headHeight

    Text {
      id: secTitle
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: sec.title
      color: sec.root.fg
      font.family: sec.root.sansFamily
      font.pixelSize: sec.root.typeBody
      font.weight: Font.DemiBold
      HoverHandler { id: secHover; enabled: sec.info !== "" }
      LazyTip {
        shown: (secHover.hovered || helpMark.keyOpen) && sec.info !== ""
        delay: helpMark.keyOpen ? 0 : 500
        text: sec.info
        maxWidth: Commons.Style.space(320)
      }
    }
    // The mark Panel.toggleHelp finds (lib/focus.js helpFor), as in a
    // Section's header.
    Item {
      id: helpMark
      readonly property bool isInfoTip: true
      readonly property bool helpStop: true
      readonly property string text: sec.info
      property bool keyOpen: false
      height: parent.height
    }
    Row {
      id: extraRow
      anchors.left: secTitle.right
      anchors.leftMargin: Commons.Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
    }
    Text {
      id: hintText
      visible: sec.hintParts.length === 0 && sec.hint !== ""
      x: sec.hintBeside ? parent.width - width : 0
      y: sec.hintBeside ? (parent.height - height) / 2 : parent.height
      width: sec.hintBeside ? implicitWidth : parent.width
      wrapMode: Text.Wrap
      textFormat: Text.PlainText
      text: sec.hint
      color: sec.hintHot ? sec.root.accent : sec.root.dim2
      font.family: sec.root.sansFamily
      font.pixelSize: Math.max(Commons.Style.font.caption, sec.root.typeSmall - 1)
    }
    Segments {
      id: hintSegments
      visible: sec.hintParts.length > 0
      x: sec.hintBeside ? parent.width - width : 0
      y: sec.hintBeside ? (parent.height - height) / 2 : parent.height
      root: sec.root
      size: Math.max(Commons.Style.font.caption, sec.root.typeSmall - 1)
      parts: sec.hintParts
      wordColor: sec.root.dim2
      numberColor: sec.root.dim
    }
  }
}
