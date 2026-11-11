import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

// Home's first block (Model.homeStatus): what is running, then what needs
// the owner, or, when nothing does, what is fine. The page's one answer to
// "do I have to do anything?", so it sits above the readings and the
// profile list.
//
//   co-test 󱐋
//   Stock + CO all −5 · applies at boot
//   ───────────────────────────────────────────────────────────────
//   ○  Per-core test not run                                Run test ›
//      The 30 s all-core pass does not prove the offset
//   ↻  CPU power limit still 120 W                               CPU ›
//      Back to stock when you reboot
//
// With nothing to do the items give way to one dim line:
//
//   ✓  Watchdog on, never tripped · no hardware errors
//
//   view      Model.homeStatus's object (null draws nothing)
//   act(item) an item's action was pressed (the page opens the test or
//             the page the item names)
// A Keep/Revert window turns the well accent, heads the name with "Trying
// out" and shows the window running out as a bar; Keep and Revert stay the
// pinned bar's (Panel.qml), as on every page. An item's tone is its icon's
// colour: urgent for a failure, the attention tone for a to-do.
// Keyboard: each item's action is a stop of its own (`stops`); the page
// rings the one under its cursor through `cursorItem`.
Rectangle {
  id: block

  required property var root
  property var view: null
  // The action under the page's keyboard cursor (one of `stops`), or null.
  property var cursorItem: null

  signal act(var item)

  readonly property var items: view && view.items ? view.items : []
  readonly property bool trying: !!(view && view.pending)
  readonly property color attention: root.attention
  readonly property real pad: Style.space(12)
  readonly property int typeCaption: Style.font.caption
  // The actions, in order, for the page's Tab ring.
  readonly property var stops: {
    var out = []
    for (var i = 0; i < itemRepeater.count; i++) {
      var it = itemRepeater.itemAt(i)
      if (it) out.push(it.actionItem)
    }
    return out
  }

  visible: view !== null
  implicitHeight: body.implicitHeight + 2 * pad - Style.space(2)
  radius: Style.cornerRadius
  color: trying ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.13) : root.wellFill
  border.width: trying ? 1 : 0
  border.color: Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.55)

  function toneColor(tone) { return tone === "fail" ? root.urgent : block.attention }
  // Nerd Font glyphs: a cross, a turning arrow (a reboot), an open ring.
  function iconGlyph(icon) {
    return String.fromCodePoint(icon === "cross" ? 0xF0156 : icon === "reboot" ? 0xF0709 : 0xF0766)
  }

  Column {
    id: body
    x: block.pad
    y: block.pad
    width: block.width - 2 * block.pad
    spacing: Style.space(8)

    // ---- what is running ----
    Item {
      width: parent.width
      implicitHeight: head.implicitHeight

      Column {
        id: head
        width: parent.width
        spacing: Style.space(3)

        // Only a Keep window heads the name ("Trying out").
        Text {
          visible: text !== ""
          textFormat: Text.PlainText
          text: block.view ? String(block.view.eyebrow) : ""
          color: block.root.accent
          font.family: block.root.sansFamily
          font.pixelSize: block.typeCaption
        }
        Row {
          spacing: Style.space(8)
          Text {
            id: nameText
            width: Math.min(implicitWidth, head.width - (mark.visible ? mark.width + Style.space(8) : 0))
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: block.view ? String(block.view.name) : ""
            color: block.root.fg
            font.family: block.root.sansFamily
            font.pixelSize: block.root.typeHero
            font.weight: Font.DemiBold
          }
          Text {
            id: mark
            visible: !!(block.view && block.view.risky)
            anchors.verticalCenter: nameText.verticalCenter
            textFormat: Text.PlainText
            text: String.fromCodePoint(0xF140B)
            color: block.root.accent
            font.family: block.root.fontFamily
            font.pixelSize: block.root.typeBody
          }
        }
        Text {
          width: parent.width
          wrapMode: Text.Wrap
          maximumLineCount: 2
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: block.view ? String(block.view.sub) : ""
          color: block.trying ? block.root.fg : block.root.dim
          font.family: block.root.sansFamily
          font.pixelSize: block.root.typeSmall
        }
      }
    }

    // The Keep window running out.
    Rectangle {
      visible: block.trying && block.view.pending.frac !== null
      width: parent.width
      height: Style.space(3)
      color: Qt.rgba(block.root.fg.r, block.root.fg.g, block.root.fg.b, 0.14)
      Rectangle {
        height: parent.height
        width: parent.width * (block.trying && block.view.pending.frac !== null ? block.view.pending.frac : 0)
        color: block.root.accent
        Behavior on width { NumberAnimation { duration: Style.duration(900) } }
      }
    }

    Rectangle {
      visible: block.items.length > 0 || okLine.visible
      width: parent.width
      height: 1
      color: block.root.lineColor
    }

    // ---- what needs the owner ----
    Repeater {
      id: itemRepeater
      model: block.items.length
      Item {
        id: row
        required property int index
        readonly property var entry: block.items[index] || ({})
        readonly property var action: entry.action || null
        readonly property alias actionItem: actionArea
        width: body.width
        implicitHeight: Math.max(words.implicitHeight, actionArea.height)

        Text {
          id: glyph
          y: Style.space(1)
          width: Style.space(16)
          horizontalAlignment: Text.AlignHCenter
          textFormat: Text.PlainText
          text: block.iconGlyph(row.entry.icon)
          color: block.toneColor(row.entry.tone)
          font.family: block.root.fontFamily
          font.pixelSize: block.root.typeBody
        }
        Column {
          id: words
          x: Style.space(26)
          width: parent.width - x - actionArea.width - Style.space(10)
          spacing: Style.space(1)
          Text {
            width: parent.width
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: String(row.entry.title || "")
            color: block.root.fg
            font.family: block.root.sansFamily
            font.pixelSize: block.root.typeBody
            font.weight: Font.DemiBold
          }
          Text {
            visible: text !== ""
            width: parent.width
            wrapMode: Text.Wrap
            maximumLineCount: 2
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: String(row.entry.detail || "")
            color: block.root.dim
            font.family: block.root.sansFamily
            font.pixelSize: block.root.typeSmall
          }
        }

        // The item's action, a plain link: every one opens a page (the
        // Test page on the test it names, or the page it points at).
        Rectangle {
          id: actionArea
          readonly property bool hot: actionMouse.containsMouse
          function keyActivate() { block.act(row.entry) }
          visible: !!row.action
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          width: actionText.implicitWidth + Style.space(12)
          height: Style.space(26)
          radius: Style.cornerRadius * 0.6
          color: hot ? block.root.restFill : "transparent"
          scale: actionMouse.pressed ? block.root.pressScale : 1

          CursorRing { visible: block.cursorItem === actionArea; baseRadius: parent.radius; foreground: block.root.fg; accent: block.root.accent }
          Text {
            id: actionText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: row.action ? String(row.action.label) + " ›" : ""
            color: actionArea.hot ? block.root.fg : block.root.accent
            font.family: block.root.sansFamily
            font.pixelSize: block.root.typeSmall
          }
          MouseArea {
            id: actionMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: block.act(row.entry)
          }
        }
      }
    }

    // ---- what is fine, when nothing needs the owner ----
    Item {
      id: okLine
      visible: block.items.length === 0 && !block.trying && okText.text !== ""
      width: parent.width
      implicitHeight: okText.implicitHeight
      Text {
        width: Style.space(16)
        horizontalAlignment: Text.AlignHCenter
        textFormat: Text.PlainText
        text: String.fromCodePoint(0xF012C)
        color: block.root.dim
        font.family: block.root.fontFamily
        font.pixelSize: block.root.typeSmall
      }
      Text {
        id: okText
        x: Style.space(26)
        width: parent.width - x
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: block.view ? String(block.view.ok) : ""
        color: block.root.dim
        font.family: block.root.sansFamily
        font.pixelSize: block.root.typeSmall
      }
    }
  }
}
