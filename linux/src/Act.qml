import QtQuick
import QtQuick.Controls

// Something to press. `fill` makes it a pill, for the one that's yours to
// decide; the others are plain words until the pointer is on them.
AbstractButton {
    id: act
    property var look
    property color fill: "transparent"
    readonly property bool filled: fill.a > 0
    focusPolicy: Qt.TabFocus
    leftPadding: filled ? 18 : 10
    rightPadding: leftPadding
    topPadding: 7
    bottomPadding: 7
    font.pixelSize: look.small + 1
    font.bold: filled
    HoverHandler { cursorShape: Qt.PointingHandCursor }
    background: Rectangle {
        radius: height / 2
        color: !act.filled ? "transparent" : act.enabled ? act.fill : act.look.edge
        opacity: act.down ? 0.8 : 1
        border.color: act.filled ? (act.visualFocus ? act.look.plain : "transparent")
            : act.enabled && (act.hovered || act.visualFocus) ? act.look.dim : "transparent"
    }
    contentItem: Label {
        text: act.text
        textFormat: Text.PlainText
        font: act.font
        color: act.filled && act.enabled ? act.look.inkOn(act.fill) : act.enabled ? act.look.plain : act.look.dim
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
    }
}
