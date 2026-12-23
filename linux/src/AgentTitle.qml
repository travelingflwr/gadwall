import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// An agent's shape and name. A pill, the loudest thing there is, goes around
// one that wants you or that you picked.
Rectangle {
    id: title
    property string name
    property string text
    property bool strong: false
    property var look
    property int size: 14
    readonly property color hue: look.state(name).color
    readonly property color ink: strong ? look.inkOn(hue) : look.plain

    implicitWidth: row.implicitWidth + (strong ? 20 : 0)
    implicitHeight: row.implicitHeight + 6
    radius: height / 2
    color: strong ? hue : "transparent"

    RowLayout {
        id: row
        anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter
                  leftMargin: title.strong ? 10 : 0; rightMargin: title.strong ? 10 : 0 }
        spacing: 7
        StateMark { name: title.name; color: title.strong ? title.ink : title.hue }
        Label {
            Layout.fillWidth: true
            text: title.text
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: title.ink
            font.bold: true
            font.pixelSize: title.size
        }
    }
}
