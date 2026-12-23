import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// One row of a conversation: what you said, what Claude said, or a run of
// steps in between, folded to its last one.
Item {
    id: turn
    required property var row
    property var look
    property bool open: false

    implicitHeight: body.implicitHeight

    Loader {
        id: body
        width: parent.width
        sourceComponent: turn.row.kind === "you" ? you
            : turn.row.kind === "steps" ? steps
            : turn.row.kind === "note" ? note : claude
    }

    // What you said has a thin edge; Claude's words are the page itself.
    Component {
        id: you
        Item {
            implicitHeight: bubble.height + 8
            Rectangle {
                id: bubble
                anchors.right: parent.right
                y: 4
                width: Math.min(parent.width * 0.85, words.implicitWidth + 28)
                height: words.height + 20
                radius: turn.look.round
                color: "transparent"
                border.color: turn.look.edge
                TextEdit {
                    id: words
                    objectName: "youText"
                    x: 14
                    y: 10
                    width: parent.width - 28
                    text: turn.row.text
                    textFormat: TextEdit.PlainText
                    wrapMode: TextEdit.Wrap
                    readOnly: true
                    selectByMouse: true
                    color: theme.foreground
                    selectionColor: theme.accent
                    selectedTextColor: theme.accentForeground
                    font.pixelSize: turn.look.text
                }
            }
        }
    }

    Component {
        id: claude
        TextEdit {
            id: said
            objectName: "claudeText"
            readonly property color linkColor: theme.accent
            readonly property color codeColor: theme.foreground
            function dress() { dresser.dress(textDocument, linkColor, codeColor) }
            Component.onCompleted: dress()
            onLinkColorChanged: Qt.callLater(dress)
            onCodeColorChanged: Qt.callLater(dress)
            Connections { target: turn; function onRowChanged() { Qt.callLater(said.dress) } }
            text: turn.row.text
            textFormat: TextEdit.MarkdownText
            wrapMode: TextEdit.Wrap
            readOnly: true
            selectByMouse: true
            color: theme.foreground
            selectionColor: theme.accent
            selectedTextColor: theme.accentForeground
            font.pixelSize: turn.look.text
            // Only a web address opens, and only when clicked.
            onLinkActivated: link => { if (/^https?:\/\//.test(link)) Qt.openUrlExternally(link) }
            HoverHandler { cursorShape: parent.hoveredLink ? Qt.PointingHandCursor : Qt.IBeamCursor }
        }
    }

    Component {
        id: steps
        ColumnLayout {
            spacing: 4
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Label {
                    text: turn.open ? "▾" : "▸"
                    textFormat: Text.PlainText
                    color: turn.look.dim
                    font.pixelSize: turn.look.small
                }
                Label {
                    objectName: "stepsText"
                    Layout.fillWidth: true
                    text: turn.row.count > 1
                        ? qsTr("%Ln steps", "", turn.row.count) + " · " + turn.row.text : turn.row.text
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: turn.look.dim
                    font.pixelSize: turn.look.small
                }
                StateMark { visible: turn.row.failed > 0; name: "trouble"; color: turn.look.states.trouble.color; implicitWidth: 10; implicitHeight: 10 }
                Label {
                    visible: turn.row.failed > 0
                    text: turn.row.failed.toLocaleString(Qt.locale(), 'f', 0)
                    textFormat: Text.PlainText
                    color: turn.look.states.trouble.color
                    font.pixelSize: turn.look.small
                }
                TapHandler { onTapped: turn.open = !turn.open }
                HoverHandler { cursorShape: Qt.PointingHandCursor }
            }
            Repeater {
                model: turn.open ? turn.row.steps : []
                delegate: Label {
                    required property var modelData
                    Layout.fillWidth: true
                    Layout.leftMargin: 18
                    text: modelData.text
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    color: modelData.failed ? turn.look.states.trouble.color : turn.look.dim
                    font.pixelSize: turn.look.small
                }
            }
        }
    }

    Component {
        id: note
        Label {
            text: turn.row.text
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            color: turn.look.dim
            font.italic: true
            font.pixelSize: turn.look.small
        }
    }
}
