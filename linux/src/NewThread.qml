import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts

// Starts Claude in a new Rex tab, in a folder you pick or write.
Popup {
    id: dialog
    property var look
    property bool rightToLeft: false
    readonly property var found: {
        const words = where.text.toLowerCase().split(/\s+/).filter(Boolean)
        const list = backend.folders.filter(f => words.every(w => f.path.toLowerCase().includes(w)))
        // A path of your own, when it isn't one of these.
        const own = where.text.trim()
        return /^[~\/]/.test(own) && !list.some(f => f.path === own || f.shown === own)
            ? list.concat([{ path: own, name: own, shown: "" }]) : list
    }
    readonly property var picked: found[list.currentIndex] || null

    function start() { if (picked) backend.startThread(picked.path) }

    anchors.centerIn: Overlay.overlay
    width: Math.min(520, parent ? parent.width - 48 : 520)
    height: Math.min(470, parent ? parent.height - 48 : 470)
    modal: true
    focus: true
    padding: 24
    onOpened: { where.clear(); list.currentIndex = 0; backend.loadFolders(); where.forceActiveFocus() }
    background: Rectangle { color: theme.background; border.color: dialog.look.edge; radius: dialog.look.round }

    contentItem: ColumnLayout {
        spacing: 10
        LayoutMirroring.enabled: dialog.rightToLeft
        LayoutMirroring.childrenInherit: true

        Label {
            Layout.fillWidth: true
            text: qsTr("New thread")
            font.bold: true
            font.pixelSize: dialog.look.text
        }
        TextField {
            id: where
            objectName: "where"
            Layout.fillWidth: true
            implicitHeight: 38
            leftPadding: 12
            rightPadding: 12
            verticalAlignment: TextInput.AlignVCenter
            font.pixelSize: dialog.look.small + 1
            background: Rectangle { color: "transparent"; radius: dialog.look.round; border.color: where.activeFocus ? dialog.look.dim : dialog.look.edge }
            onTextChanged: list.currentIndex = 0
            Keys.onDownPressed: list.incrementCurrentIndex()
            Keys.onUpPressed: list.decrementCurrentIndex()
            onAccepted: dialog.start()
            Label {
                anchors { left: parent.left; leftMargin: 12; verticalCenter: parent.verticalCenter }
                visible: where.length === 0
                text: qsTr("Find a folder, or write its path")
                color: dialog.look.dim
                font: where.font
            }
        }
        ListView {
            id: list
            objectName: "folders"
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 2
            model: dialog.found
            boundsBehavior: Flickable.StopAtBounds
            highlightMoveDuration: 0
            ScrollBar.vertical: ScrollBar {}
            delegate: Item {
                id: folder
                required property var modelData
                required property int index
                readonly property bool picked: ListView.isCurrentItem
                width: list.width
                height: 34
                // The pill is on the one you've picked.
                Rectangle {
                    id: pill
                    anchors { left: parent.left; leftMargin: 2; verticalCenter: parent.verticalCenter }
                    width: Math.min(name.implicitWidth + 20, parent.width * 0.55)
                    height: 26
                    radius: height / 2
                    color: folder.picked ? theme.accent : "transparent"
                    Label {
                        id: name
                        anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                        verticalAlignment: Text.AlignVCenter
                        text: folder.modelData.name
                        textFormat: Text.PlainText
                        elide: Text.ElideMiddle
                        font.bold: folder.picked
                        color: folder.picked ? dialog.look.inkOn(theme.accent) : dialog.look.plain
                    }
                }
                Label {
                    anchors { left: pill.right; right: parent.right; leftMargin: 8; rightMargin: 8; verticalCenter: parent.verticalCenter }
                    text: folder.modelData.shown
                    textFormat: Text.PlainText
                    elide: Text.ElideMiddle
                    color: dialog.look.dim
                    font.pixelSize: 12
                }
                HoverHandler { cursorShape: Qt.PointingHandCursor }
                TapHandler { onTapped: { list.currentIndex = folder.index; dialog.start() } }
            }
        }
        Label {
            objectName: "threadNote"
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            font.pixelSize: dialog.look.small
            color: backend.threadProblem ? dialog.look.state("trouble").color : dialog.look.dim
            text: backend.threadProblem
                || (backend.threadStarting ? qsTr("Starting it in Rex. If this takes long, look there: Claude may be asking whether you trust the folder.")
                    : qsTr("Opens a tab in Rex and starts Claude there. Say what to do once it shows up here."))
        }
    }
    // It's here: on to saying what it should do.
    Connections {
        target: backend
        function onThreadStarted() { dialog.close() }
    }
}
