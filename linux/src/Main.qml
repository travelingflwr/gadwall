import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts

ApplicationWindow {
    id: win
    width: 1100
    height: 760
    minimumWidth: 640
    minimumHeight: 420
    visible: true
    title: backend.current.title ? backend.current.title + " · Gadwall" : "Gadwall"
    color: theme.background

    Material.theme: theme.light ? Material.Light : Material.Dark
    Material.accent: theme.accent
    Material.background: theme.background
    Material.foreground: theme.foreground

    readonly property bool rightToLeft: Qt.application.layoutDirection === Qt.RightToLeft

    function blend(a, b, t) { return Qt.rgba(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, 1) }

    // Plumage's look: five states, each with a shape and a color of its own,
    // and everything else quiet. The colors are the theme's.
    readonly property var look: ({
        text: 15, small: 13,
        dim: blend(theme.foreground, theme.background, 0.38),
        edge: blend(theme.foreground, theme.background, 0.84),
        raised: blend(theme.foreground, theme.background, 0.94),
        states: {
            blocked: { icon: "◆", color: theme.colors.magenta || "#c678dd", loud: true, title: qsTr("Needs you") },
            trouble: { icon: "✘", color: theme.colors.red || "#e06c75", loud: true, title: qsTr("Trouble") },
            done: { icon: "●", color: theme.colors.green || "#98c379", loud: false, title: qsTr("Done") },
            working: { icon: "◐", color: theme.colors.yellow || "#e5c07b", loud: false, title: qsTr("Working") },
            idle: { icon: "○", color: theme.colors.blue || "#61afef", loud: false, title: qsTr("Ended") }
        }
    })
    // What reads on a pill of a state's color.
    function inkOn(fill) {
        const light = c => 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
        const f = light(Qt.color(fill))
        return Math.abs(light(theme.background) - f) > Math.abs(light(theme.foreground) - f) ? theme.background : theme.foreground
    }

    // Ages move on by the minute, only while someone may be looking.
    property double now: Date.now()
    Timer { interval: 20000; repeat: true; running: win.active; triggeredOnStart: true; onTriggered: win.now = Date.now() }
    Connections { target: backend; function onCurrentChanged() { win.now = Date.now() } }
    function age(then) {
        const minutes = Math.floor((now - then) / 60000)
        if (minutes < 1) return qsTr("now")
        const number = n => n.toLocaleString(Qt.locale(), 'f', 0)
        if (minutes < 60) return qsTr("%1m", "minutes").arg(number(minutes))
        if (minutes < 1440) return qsTr("%1h", "hours").arg(number(Math.floor(minutes / 60)))
        return qsTr("%1d", "days").arg(number(Math.floor(minutes / 1440)))
    }

    // Each agent keeps its own unsent words.
    property var drafts: ({})
    property string drafting: ""
    function swapDraft() {
        if (drafting === backend.selected) return
        if (drafting !== "") drafts[drafting] = composer.text
        drafting = backend.selected
        composer.text = drafts[drafting] || ""
        composer.cursorPosition = composer.length
    }
    Connections {
        target: backend
        function onCurrentChanged() { win.swapDraft() }
        function onSent(id, text) {
            if (id !== win.drafting) { if (win.drafts[id] === text) delete win.drafts[id] }
            else if (composer.text === text) composer.clear()
        }
    }

    // You type here most of the time, so every shortcut has a modifier.
    Shortcut { sequence: "F1"; onActivated: help.opened ? help.close() : help.open() }
    Shortcut { sequence: "Ctrl+?"; onActivated: help.opened ? help.close() : help.open() }
    Shortcut { sequence: "Ctrl+Down"; onActivated: backend.step(1) }
    Shortcut { sequence: "Ctrl+Up"; onActivated: backend.step(-1) }
    Shortcut { sequence: "Ctrl+."; onActivated: backend.stop() }
    Shortcut { sequence: "Ctrl+Y"; enabled: asked.visible; onActivated: asked.yes() }
    Shortcut { sequence: "Ctrl+D"; enabled: asked.visible; onActivated: asked.no() }
    Repeater {
        model: 9
        delegate: Item {
            required property int index
            Shortcut { sequence: "Ctrl+" + (index + 1); enabled: asked.visible; onActivated: asked.pick(index + 1) }
        }
    }
    Binding { target: backend; property: "looking"; value: win.active }
    Shortcut { sequence: "Ctrl+W"; onActivated: win.close() }
    Shortcut { sequence: "Ctrl+Q"; onActivated: Qt.quit() }

    Item {
        anchors.fill: parent
        LayoutMirroring.enabled: win.rightToLeft
        LayoutMirroring.childrenInherit: true

        RowLayout {
            anchors.fill: parent
            spacing: 0
            visible: backend.link === "on"

            Rectangle {
                Layout.preferredWidth: Math.min(320, win.width * 0.34)
                Layout.fillHeight: true
                color: win.look.raised

                ListView {
                    id: list
                    objectName: "agents"
                    anchors.fill: parent
                    anchors.margins: 8
                    clip: true
                    spacing: 6
                    model: backend.agents
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {}

                    delegate: Rectangle {
                        id: card
                        required property var row
                        readonly property bool picked: row.key === backend.selected
                        readonly property var state_: win.look.states[row.state]
                        width: ListView.view.width
                        height: facts.implicitHeight + 20
                        radius: theme.radius
                        color: picked ? win.blend(theme.accent, theme.background, 0.8) : "transparent"
                        border.color: state_.loud ? state_.color : picked ? win.blend(theme.accent, theme.background, 0.5) : win.look.edge

                        ColumnLayout {
                            id: facts
                            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 10 }
                            spacing: 3

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 6
                                // A fill of color goes only around an agent that wants you.
                                Rectangle {
                                    Layout.maximumWidth: facts.width - 48
                                    implicitWidth: name.implicitWidth + (card.state_.loud ? 16 : 0)
                                    implicitHeight: name.implicitHeight + 4
                                    radius: height / 2
                                    color: card.state_.loud ? card.state_.color : "transparent"
                                    RowLayout {
                                        id: name
                                        anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter
                                                  leftMargin: card.state_.loud ? 8 : 0; rightMargin: card.state_.loud ? 8 : 0 }
                                        spacing: 6
                                        Label {
                                            Layout.preferredWidth: 12
                                            horizontalAlignment: Text.AlignHCenter
                                            text: card.state_.icon
                                            color: card.state_.loud ? win.inkOn(card.state_.color) : card.state_.color
                                            font.pixelSize: 13
                                        }
                                        Label {
                                            Layout.fillWidth: true
                                            text: card.row.project
                                            textFormat: Text.PlainText
                                            elide: Text.ElideRight
                                            color: card.state_.loud ? win.inkOn(card.state_.color) : win.look.dim
                                            font.bold: card.state_.loud
                                            font.pixelSize: 13
                                        }
                                    }
                                }
                                Item { Layout.fillWidth: true }
                                Label {
                                    text: win.age(card.row.updated)
                                    color: win.look.dim
                                    font.pixelSize: 12
                                }
                            }
                            Label {
                                Layout.fillWidth: true
                                text: card.row.title
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                font.pixelSize: 14
                            }
                            Label {
                                Layout.fillWidth: true
                                visible: text !== ""
                                text: card.row.asks || (card.row.state === "working" || card.row.state === "blocked" ? card.row.activity : "")
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                color: win.look.dim
                                font.pixelSize: 12
                            }
                        }
                        TapHandler { onTapped: { backend.select(card.row.key); composer.forceActiveFocus() } }
                    }
                }
                Label {
                    anchors.centerIn: parent
                    width: parent.width - 48
                    visible: list.count === 0
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    text: qsTr("No agents yet. Start claude in a Rex tab and it shows up here.")
                    color: win.look.dim
                }
            }

            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                ColumnLayout {
                    anchors.fill: parent
                    spacing: 0
                    visible: backend.selected !== ""

                    ListView {
                        id: talk
                        objectName: "turns"
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true
                        spacing: 14
                        // Newest first, from the bottom up, so it opens at the
                        // end and stays there while the agent writes.
                        verticalLayoutDirection: ListView.BottomToTop
                        model: backend.turns
                        boundsBehavior: Flickable.StopAtBounds
                        header: Item { height: 16 }
                        footer: Item { height: 24 }
                        cacheBuffer: 1200
                        ScrollBar.vertical: ScrollBar {}
                        delegate: Item {
                            id: place
                            required property var row
                            width: ListView.view.width
                            height: words.implicitHeight
                            Turn {
                                id: words
                                anchors.horizontalCenter: parent.horizontalCenter
                                width: Math.min(760, parent.width - 48)
                                row: place.row
                                look: win.look
                            }
                        }
                        Label {
                            anchors.centerIn: parent
                            visible: talk.count === 0
                            text: backend.loading ? qsTr("Loading…") : qsTr("Nothing said yet")
                            color: win.look.dim
                        }
                    }

                    RequestCard {
                        id: asked
                        objectName: "request"
                        Layout.fillWidth: true
                        Layout.maximumWidth: 760
                        Layout.alignment: Qt.AlignHCenter
                        Layout.leftMargin: 24
                        Layout.rightMargin: 24
                        Layout.topMargin: 8
                        Layout.bottomMargin: 10
                        visible: request.id !== undefined
                        request: backend.current.request || ({})
                        look: win.look
                        inkOn: win.inkOn
                        room: win.height * 0.4
                    }

                    // What it's doing, or what it wants, just above where you type.
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.maximumWidth: 760
                        Layout.alignment: Qt.AlignHCenter
                        Layout.leftMargin: 24
                        Layout.rightMargin: 24
                        Layout.bottomMargin: 6
                        spacing: 8
                        visible: !asked.visible || backend.problem !== ""
                        readonly property var state_: win.look.states[backend.current.state || "idle"]
                        Label {
                            text: parent.state_.icon
                            color: parent.state_.color
                            font.pixelSize: win.look.small
                        }
                        Label {
                            objectName: "status"
                            Layout.fillWidth: true
                            readonly property var agent: backend.current
                            text: backend.problem !== "" ? backend.problem
                                : agent.state === "blocked" ? qsTr("Answer it in Rex. %1").arg(agent.asks || agent.activity || "")
                                : agent.state === "working" && agent.activity ? agent.activity
                                : parent.state_.title
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: backend.problem !== "" ? win.look.states.trouble.color
                                : agent.state === "blocked" ? theme.foreground : win.look.dim
                            font.pixelSize: win.look.small
                        }
                        Button {
                            objectName: "stop"
                            visible: backend.current.state === "working"
                            flat: true
                            text: qsTr("Stop")
                            Material.roundedScale: theme.radius
                            focusPolicy: Qt.NoFocus
                            onClicked: backend.stop()
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.maximumWidth: 760
                        Layout.alignment: Qt.AlignHCenter
                        Layout.leftMargin: 24
                        Layout.rightMargin: 24
                        Layout.bottomMargin: 20
                        Layout.preferredHeight: Math.min(200, Math.max(48, composer.implicitHeight))
                        radius: theme.radius
                        color: win.look.raised
                        border.color: composer.activeFocus ? theme.accent : win.look.edge

                        ScrollView {
                            anchors.fill: parent
                            TextArea {
                                id: composer
                                objectName: "composer"
                                focus: true
                                enabled: backend.current.reachable === true && !asked.visible
                                readOnly: backend.sending
                                wrapMode: TextArea.Wrap
                                textFormat: TextEdit.PlainText
                                font.pixelSize: win.look.text
                                leftPadding: 14; rightPadding: 14; topPadding: 13; bottomPadding: 13
                                background: null
                                Keys.onPressed: event => {
                                    if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && !(event.modifiers & Qt.ShiftModifier)) {
                                        backend.send(text)
                                        event.accepted = true
                                    }
                                }
                                // Material's placeholder is a floating label,
                                // which a box this low has no room for.
                                Label {
                                    x: composer.leftPadding
                                    y: composer.topPadding
                                    width: composer.width - 28
                                    visible: composer.length === 0 && composer.preeditText === ""
                                    text: composer.enabled ? qsTr("Message %1").arg(backend.current.project || "")
                                        : asked.visible ? qsTr("It's waiting for your answer")
                                        : backend.current.ended ? qsTr("This session has ended")
                                        : qsTr("This session isn't in Rex, so it can't be sent a message")
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    color: win.look.dim
                                    font: composer.font
                                }
                            }
                        }
                    }
                }
            }
        }

        // No bridge: say so, and offer to start it.
        ColumnLayout {
            objectName: "offline"
            anchors.centerIn: parent
            width: Math.min(460, parent.width - 48)
            spacing: 16
            visible: backend.link !== "on"

            Label {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: backend.link === "connecting" || backend.starting ? qsTr("Connecting…") : qsTr("The bridge isn't running")
                font.pixelSize: 22
            }
            Label {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                visible: backend.link === "off" && !backend.starting
                wrapMode: Text.Wrap
                text: qsTr("Gadwall reaches your agents through agentpad's bridge. Starting it keeps it running, now and each time you log in. It listens on this computer and on your Tailscale network, where a device has to be paired first.")
                color: win.look.dim
            }
            Label {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                visible: backend.problem !== ""
                wrapMode: Text.Wrap
                text: backend.problem
                textFormat: Text.PlainText
                color: win.look.states.trouble.color
            }
            Button {
                id: startButton
                objectName: "startBridge"
                Layout.alignment: Qt.AlignHCenter
                visible: backend.link === "off" && !backend.starting
                text: qsTr("Start the Bridge")
                highlighted: true
                Material.roundedScale: theme.radius
                onClicked: backend.startBridge()
                contentItem: Label {
                    text: startButton.text
                    font: startButton.font
                    color: theme.accentForeground
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                }
            }
        }
    }

    Popup {
        id: help
        objectName: "help"
        anchors.centerIn: Overlay.overlay
        modal: true
        focus: true
        padding: 24
        background: Rectangle {
            color: theme.background
            border.color: win.look.edge
            radius: theme.radius
        }
        ColumnLayout {
            spacing: 8
            LayoutMirroring.enabled: win.rightToLeft
            LayoutMirroring.childrenInherit: true
            Repeater {
                model: [
                    { keys: "Enter", action: qsTr("Send") },
                    { keys: "Shift+Enter", action: qsTr("New line") },
                    { keys: "Ctrl+↑ ↓", action: qsTr("Previous or next agent") },
                    { keys: "Ctrl+.", action: qsTr("Stop what it's doing") },
                    { keys: "Ctrl+Y", action: qsTr("Allow, or send your answer") },
                    { keys: "Ctrl+D", action: qsTr("Deny") },
                    { keys: "Ctrl+1–9", action: qsTr("Pick an answer") },
                    { keys: "F1", action: qsTr("Show or hide the shortcuts") },
                    { keys: "Ctrl+Q", action: qsTr("Quit") }
                ]
                delegate: RowLayout {
                    required property var modelData
                    spacing: 24
                    Label {
                        Layout.preferredWidth: 110
                        text: modelData.keys
                        color: theme.accent
                        font.bold: true
                    }
                    Label { text: modelData.action }
                }
            }
        }
    }
}
