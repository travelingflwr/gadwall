import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts

// What the agent wants to do, or asks you, with the answers under it. Allow
// waits until you've had a moment and seen all of it, and whatever destroys
// things or is remembered takes a second yes.
Rectangle {
    id: card
    property var request: ({})
    property var look
    property var inkOn
    property real room: 300

    readonly property string id_: request.id || ""
    readonly property bool diff: (request.lines || []).some(l => l.op === "+" || l.op === "-")
    readonly property bool done: id_ !== "" && backend.answering === id_
    property bool armed: false
    property bool seen: false
    // "", "allow" or "always": what the second yes is for.
    property string confirming: ""
    // For each question, the numbers picked.
    property var picks: []
    readonly property bool answered: (request.questions || []).every((q, i) => (picks[i] || []).length > 0)
    readonly property bool mayAllow: armed && seen && !done && !request.truncated

    // A new request starts over: nothing given to the last one carries on.
    onId_Changed: {
        confirming = ""
        picks = (request.questions || []).map(() => [])
        armed = false
        seen = false
        body.contentY = 0
        if (id_ !== "") rearm(request.danger ? 3000 : 600)
    }
    function rearm(least) {
        armed = false
        arming.interval = Math.max(least, request.armedAt - Date.now(), 1)
        arming.restart()
    }
    Timer { id: arming; onTriggered: { card.armed = true; body.check() } }

    function yes() {
        if (!visible || done || !armed) return
        if (request.question) {
            if (!answered) return
            const answers = {}
            request.questions.forEach((q, i) => {
                answers[q.question] = q.options.filter(o => picks[i].includes(o.number)).map(o => o.label).join(", ")
            })
            backend.answer(id_, "answer", false, answers)
            return
        }
        // More to read: show it rather than allow it.
        if (!seen) { body.page(); return }
        if (request.truncated) return
        if (confirming === "" && request.danger) ask("allow")
        else backend.answer(id_, confirming || "allow", confirming !== "")
    }
    function ask(what) {
        if (!mayAllow) return
        confirming = what
        rearm(1200)
    }
    function no() {
        if (!visible || done || !armed) return
        if (confirming !== "") confirming = ""
        else if (!request.question) backend.answer(id_, "deny", false)
    }
    function pick(number) {
        if (done) return
        const next = picks.slice();
        (request.questions || []).forEach((q, i) => {
            if (!q.options.some(o => o.number === number)) return
            const had = next[i].includes(number)
            next[i] = !q.multi ? [number] : had ? next[i].filter(n => n !== number) : next[i].concat([number])
        })
        picks = next
    }

    readonly property color hot: request.danger ? look.states.trouble.color : look.states.blocked.color
    implicitHeight: content.implicitHeight + 28
    radius: theme.radius
    color: look.raised
    border.color: hot

    component Act: Button {
        id: act
        property color fill: "transparent"
        property color ink: theme.foreground
        focusPolicy: Qt.NoFocus
        Material.roundedScale: theme.radius
        Material.accent: fill
        flat: !highlighted
        contentItem: Label {
            text: act.text
            textFormat: Text.PlainText
            font: act.font
            color: act.ink
            opacity: act.enabled ? 1 : 0.5
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
    }

    ColumnLayout {
        id: content
        anchors { left: parent.left; right: parent.right; top: parent.top; margins: 14 }
        spacing: 8

        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            Label {
                text: card.request.danger ? card.look.states.trouble.icon : card.look.states.blocked.icon
                color: card.hot
                font.pixelSize: card.look.text
            }
            Label {
                objectName: "requestTitle"
                Layout.fillWidth: true
                text: card.request.question ? qsTr("Claude asks") : card.request.title || ""
                textFormat: Text.PlainText
                elide: Text.ElideRight
                font.bold: true
                font.pixelSize: card.look.text
            }
            Label {
                visible: card.request.subagent === true
                text: qsTr("From a subagent")
                color: card.look.dim
                font.pixelSize: card.look.small
            }
        }
        Label {
            Layout.fillWidth: true
            visible: !!card.request.warning
            text: card.request.warning || ""
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            color: card.look.states.trouble.color
            font.bold: true
            font.pixelSize: card.look.small
        }
        Label {
            Layout.fillWidth: true
            visible: !!card.request.detail
            text: card.request.detail || ""
            textFormat: Text.PlainText
            wrapMode: Text.WrapAtWordBoundaryOrAnywhere
            maximumLineCount: 4
            elide: Text.ElideRight
            color: card.look.dim
            font.pixelSize: card.look.small
        }

        Flickable {
            id: body
            objectName: "requestBody"
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(card.room, inside.implicitHeight)
            contentWidth: width
            contentHeight: inside.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar { policy: body.contentHeight > body.height + 2 ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff }

            function check() { if (card.armed && contentY + height >= contentHeight - 2) card.seen = true }
            function page() { contentY = Math.min(contentHeight - height, contentY + Math.max(20, height - 24)) }
            onContentYChanged: check()
            onHeightChanged: check()
            onContentHeightChanged: check()

            ColumnLayout {
                id: inside
                width: body.width - 12
                spacing: 2

                // Code reads left to right in every language.
                Repeater {
                    model: card.request.lines || []
                    delegate: Label {
                        required property var modelData
                        LayoutMirroring.enabled: false
                        horizontalAlignment: Text.AlignLeft
                        Layout.fillWidth: true
                        text: (modelData.op === "+" || modelData.op === "-" ? modelData.op + " " : modelData.op === "…" ? "… " : card.diff ? "  " : "") + modelData.text
                        textFormat: Text.PlainText
                        wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                        font.family: "monospace"
                        font.pixelSize: card.look.small
                        color: modelData.op === "+" ? card.look.states.done.color
                            : modelData.op === "-" ? card.look.states.trouble.color
                            : modelData.op === "…" ? card.look.dim : theme.foreground
                    }
                }
                Label {
                    Layout.fillWidth: true
                    visible: !card.request.question && !!card.request.text
                    text: card.request.text || ""
                    textFormat: Text.PlainText
                    wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                    font.pixelSize: card.look.small
                }
                Label {
                    Layout.fillWidth: true
                    visible: !!card.request.prose
                    text: card.request.prose || ""
                    textFormat: Text.PlainText
                    wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                    font.pixelSize: card.look.small
                }

                Repeater {
                    model: card.request.questions || []
                    delegate: ColumnLayout {
                        id: question
                        required property var modelData
                        required property int index
                        Layout.fillWidth: true
                        Layout.bottomMargin: 6
                        spacing: 4
                        Label {
                            Layout.fillWidth: true
                            text: question.modelData.question
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            font.pixelSize: card.look.text
                        }
                        Label {
                            visible: question.modelData.multi
                            text: qsTr("Pick any that apply")
                            color: card.look.dim
                            font.pixelSize: card.look.small
                        }
                        Repeater {
                            model: question.modelData.options
                            delegate: Rectangle {
                                id: option
                                required property var modelData
                                readonly property bool picked: (card.picks[question.index] || []).includes(modelData.number)
                                objectName: "option" + modelData.number
                                Layout.fillWidth: true
                                implicitHeight: words.implicitHeight + 14
                                radius: theme.radius
                                color: picked ? Qt.alpha(theme.accent, 0.2) : "transparent"
                                border.color: picked ? theme.accent : card.look.edge
                                RowLayout {
                                    id: words
                                    anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter; margins: 10 }
                                    spacing: 10
                                    Label {
                                        text: option.picked ? "✓" : option.modelData.number.toLocaleString(Qt.locale(), 'f', 0)
                                        Layout.preferredWidth: 14
                                        color: option.picked ? theme.accent : card.look.dim
                                        font.pixelSize: card.look.small
                                    }
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 1
                                        Label {
                                            Layout.fillWidth: true
                                            text: option.modelData.label
                                            textFormat: Text.PlainText
                                            wrapMode: Text.Wrap
                                            font.pixelSize: card.look.text - 1
                                        }
                                        Label {
                                            Layout.fillWidth: true
                                            visible: text !== ""
                                            text: option.modelData.description
                                            textFormat: Text.PlainText
                                            wrapMode: Text.Wrap
                                            color: card.look.dim
                                            font.pixelSize: card.look.small
                                        }
                                    }
                                }
                                TapHandler { onTapped: card.pick(option.modelData.number) }
                            }
                        }
                    }
                }
            }
        }

        // Why Allow is waiting, or what the second yes is for.
        Label {
            objectName: "requestHint"
            Layout.fillWidth: true
            visible: text !== ""
            text: card.done ? qsTr("Sent")
                : card.confirming === "always" ? qsTr("From now on, without asking: %1").arg(card.request.always)
                : card.confirming === "allow" ? card.request.confirm || qsTr("Are you sure?")
                : card.request.question ? ""
                : card.request.truncated ? qsTr("This is too long to show in full here. Answer it in Rex, or deny it.")
                : card.armed && !card.seen ? qsTr("Scroll to the end to allow it") : ""
            textFormat: Text.PlainText
            wrapMode: Text.WrapAtWordBoundaryOrAnywhere
            color: card.confirming !== "" && !card.done ? theme.foreground : card.look.dim
            font.pixelSize: card.look.small
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            visible: !card.done
            Act {
                objectName: "yes"
                highlighted: true
                enabled: card.request.question ? card.armed && card.answered : card.mayAllow
                fill: card.request.danger ? card.look.states.trouble.color : theme.accent
                ink: !enabled ? theme.foreground : card.request.danger ? card.inkOn(fill) : theme.accentForeground
                text: card.request.question ? qsTr("Answer")
                    : card.confirming === "always" ? qsTr("Always Allow")
                    : card.request.danger && card.request.act ? card.request.act : qsTr("Allow")
                onClicked: card.yes()
            }
            Act {
                objectName: "always"
                visible: !card.request.question && !!card.request.always && card.confirming === ""
                enabled: card.mayAllow
                text: qsTr("Always Allow…")
                onClicked: card.ask("always")
            }
            Item { Layout.fillWidth: true }
            Act {
                objectName: "no"
                visible: !card.request.question
                enabled: card.armed
                text: card.confirming !== "" ? qsTr("Back") : qsTr("Deny")
                onClicked: card.no()
            }
        }
    }
}
