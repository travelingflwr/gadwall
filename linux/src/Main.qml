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

    Plumage { id: plumage }
    readonly property var look: plumage

    // Ages move on by the minute, only while someone may be looking.
    property double now: Date.now()
    Timer { interval: 20000; repeat: true; running: win.active; triggeredOnStart: true; onTriggered: win.now = Date.now() }
    Connections { target: backend; function onCurrentChanged() { win.now = Date.now() } }
    function age(then) {
        const minutes = Math.floor((now - then) / 60000)
        if (minutes < 1) return qsTr("now")
        if (minutes < 60) return qsTr("%1m", "minutes").arg(number(minutes))
        if (minutes < 1440) return qsTr("%1h", "hours").arg(number(Math.floor(minutes / 60)))
        return qsTr("%1d", "days").arg(number(Math.floor(minutes / 1440)))
    }

    function number(n) { return n.toLocaleString(Qt.locale(), 'f', 0) }
    // Where an agent is: folder, branch, and computer when there are several.
    function place(row) { return [row.project, row.branch, row.machine].filter(Boolean).join(" · ") }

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
        function onCurrentChanged() {
            win.swapDraft()
            const at = backend.agents.find(backend.selected)
            if (at >= 0) list.positionViewAtIndex(at, ListView.Contain)
        }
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
    Shortcut { sequence: "Ctrl+N"; onActivated: newThread.open() }
    Shortcut { sequence: "Ctrl+E"; onActivated: backend.showEnded = !backend.showEnded }
    Shortcut { sequence: "Ctrl+P"; onActivated: devices.opened ? devices.close() : devices.open() }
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
            visible: backend.ready

            Item {
                Layout.preferredWidth: Math.min(340, win.width * 0.36)
                Layout.fillHeight: true

                ColumnLayout {
                    anchors.fill: parent
                    spacing: 0
                    ListView {
                        id: list
                        objectName: "agents"
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        leftMargin: 10
                        rightMargin: 10
                        topMargin: 6
                        clip: true
                        spacing: 6
                        model: backend.agents
                        boundsBehavior: Flickable.StopAtBounds
                        ScrollBar.vertical: ScrollBar {}

                        // Grouped by state, so a card needn't say it again.
                        section.property: "group"
                        section.delegate: RowLayout {
                            required property string section
                            width: list.width - 20
                            spacing: 8
                            Label {
                                Layout.topMargin: 10
                                Layout.bottomMargin: 6
                                Layout.leftMargin: 4
                                text: win.look.state(section).title
                                color: win.look.state(section).color
                                font.bold: true
                                font.pixelSize: win.look.small
                            }
                            Label {
                                Layout.fillWidth: true
                                Layout.topMargin: 10
                                Layout.bottomMargin: 6
                                text: win.number(backend.counts[section] || 0)
                                color: win.look.dim
                                font.pixelSize: win.look.small
                            }
                        }

                        delegate: Rectangle {
                            id: card
                            required property var row
                            readonly property bool picked: row.key === backend.selected
                            readonly property var state_: win.look.state(row.state)
                            readonly property bool strong: picked || state_.loud
                            objectName: "card-" + row.key
                            width: list.width - 20
                            height: facts.implicitHeight + 18
                            radius: win.look.round
                            color: "transparent"
                            border.color: strong ? state_.color : win.look.quiet(state_.color)

                            ColumnLayout {
                                id: facts
                                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 9; leftMargin: 11; rightMargin: 11 }
                                spacing: 3
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6
                                    AgentTitle {
                                        objectName: "cardTitle"
                                        Layout.fillWidth: true
                                        Layout.maximumWidth: implicitWidth
                                        name: card.row.state
                                        text: card.row.title || qsTr("New thread")
                                        strong: card.strong
                                        look: win.look
                                    }
                                    Item { Layout.fillWidth: true }
                                    Label {
                                        objectName: "cardAge"
                                        text: win.age(card.row.updated)
                                        color: card.state_.color
                                        font.pixelSize: 12
                                    }
                                }
                                Label {
                                    Layout.fillWidth: true
                                    text: win.place(card.row)
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    color: card.strong ? win.look.plain : win.look.dim
                                    font.pixelSize: 12
                                }
                                Label {
                                    Layout.fillWidth: true
                                    visible: text !== ""
                                    text: card.row.words
                                    textFormat: Text.PlainText
                                    wrapMode: Text.Wrap
                                    maximumLineCount: card.strong ? 2 : 1
                                    elide: Text.ElideRight
                                    font.italic: true
                                    color: card.strong ? win.look.plain : win.look.dim
                                    font.pixelSize: 12
                                }
                            }
                            TapHandler { onTapped: { backend.select(card.row.key); composer.forceActiveFocus() } }
                        }
                        Label {
                            anchors.centerIn: parent
                            width: parent.width - 48
                            visible: list.count === 0
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.Wrap
                            text: qsTr("No agents yet. Start a thread here, or run claude in a Rex tab.")
                            color: win.look.dim
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.margins: 6
                        Act {
                            objectName: "ended"
                            look: win.look
                            visible: (backend.counts.ended || 0) > 0
                            text: (backend.showEnded ? "▾ " : "▸ ") + qsTr("%Ln ended", "", backend.counts.ended || 0)
                            font.pixelSize: win.look.small
                            onClicked: backend.showEnded = !backend.showEnded
                        }
                        Item { Layout.fillWidth: true }
                        Act {
                            objectName: "newThreadButton"
                            look: win.look
                            text: qsTr("New thread")
                            font.pixelSize: win.look.small
                            onClicked: newThread.open()
                        }
                        Act {
                            objectName: "devicesButton"
                            look: win.look
                            text: qsTr("Devices")
                            font.pixelSize: win.look.small
                            onClicked: devices.open()
                        }
                    }
                }
            }
            Rectangle { Layout.fillHeight: true; implicitWidth: 1; color: win.look.edge }

            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                ColumnLayout {
                    anchors.fill: parent
                    spacing: 0
                    visible: backend.selected !== ""

                    // What this is, with the thin rainbow under it.
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.margins: 12
                        Layout.leftMargin: 24
                        Layout.rightMargin: 24
                        spacing: 12
                        Label {
                            objectName: "heading"
                            Layout.fillWidth: true
                            text: backend.current.title || qsTr("New thread")
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            font.bold: true
                            font.pixelSize: win.look.text
                        }
                        Label {
                            Layout.maximumWidth: win.width * 0.3
                            text: win.place(backend.current)
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: win.look.dim
                            font.pixelSize: win.look.small
                        }
                    }
                    Row {
                        id: rule
                        Layout.fillWidth: true
                        Repeater {
                            model: win.look.rainbow
                            delegate: Rectangle {
                                required property color modelData
                                width: rule.width / 6
                                height: 1
                                color: modelData
                            }
                        }
                    }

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
                        // Done and ended are said by the list already.
                        visible: backend.problem !== "" || !asked.visible && ["working", "blocked"].includes(backend.current.state)
                        readonly property string state_: backend.problem !== "" ? "trouble" : backend.current.state || "idle"
                        StateMark { name: parent.state_; color: win.look.state(name).color }
                        Label {
                            objectName: "status"
                            Layout.fillWidth: true
                            readonly property var agent: backend.current
                            text: backend.problem !== "" ? backend.problem
                                : agent.state === "blocked" ? qsTr("Answer it in Rex. %1").arg(agent.activity || "")
                                : agent.activity || win.look.state(agent.state).title
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: backend.problem !== "" ? win.look.states.trouble.color
                                : agent.state === "blocked" ? theme.foreground : win.look.dim
                            font.pixelSize: win.look.small
                        }
                        Act {
                            objectName: "stop"
                            look: win.look
                            visible: backend.current.state === "working"
                            text: qsTr("Stop")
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
                        Layout.topMargin: 4
                        Layout.preferredHeight: Math.min(200, Math.max(48, composer.implicitHeight))
                        radius: win.look.round
                        color: "transparent"
                        border.color: composer.activeFocus ? win.look.dim : win.look.edge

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
                                    readonly property string why: backend.current.why || ""
                                    text: composer.enabled ? qsTr("Say something")
                                        : asked.visible ? qsTr("It's waiting for your answer")
                                        : why === "ended" ? qsTr("This session has ended")
                                        : why === "away" ? qsTr("Its computer can't be reached right now")
                                        : why === "trust" ? qsTr("Not allowed to type on %1 yet: see Devices").arg(backend.current.machine)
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
            visible: !backend.ready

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
            Act {
                look: win.look
                objectName: "startBridge"
                Layout.alignment: Qt.AlignHCenter
                visible: backend.link === "off" && !backend.starting
                text: qsTr("Start the Bridge")
                fill: win.look.state("blocked").color
                onClicked: backend.startBridge()
            }
            Act {
                Layout.alignment: Qt.AlignHCenter
                look: win.look
                text: qsTr("Devices")
                onClicked: devices.open()
            }
        }
    }

    NewThread {
        id: newThread
        objectName: "newThread"
        look: win.look
        rightToLeft: win.rightToLeft
        onClosed: composer.forceActiveFocus()
    }
    Devices { id: devices; objectName: "devices"; look: win.look; rightToLeft: win.rightToLeft }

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
            radius: win.look.round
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
                    { keys: "Ctrl+N", action: qsTr("New thread") },
                    { keys: "Ctrl+E", action: qsTr("Show or hide ended sessions") },
                    { keys: "Ctrl+P", action: qsTr("Devices") },
                    { keys: "F1", action: qsTr("Show or hide the shortcuts") },
                    { keys: "Ctrl+Q", action: qsTr("Quit") }
                ]
                delegate: RowLayout {
                    required property var modelData
                    spacing: 24
                    Label {
                        Layout.preferredWidth: 110
                        text: modelData.keys
                        font.bold: true
                    }
                    Label { text: modelData.action; color: win.look.dim }
                }
            }
        }
    }
}
