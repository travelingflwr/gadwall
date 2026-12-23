import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts

// Both directions of pairing: the computers whose agents show here, and the
// devices that may reach this one's.
Popup {
    id: devices
    property var look
    property bool rightToLeft: false
    // A device or computer to unpair, once you've said so twice.
    property string leaving: ""

    anchors.centerIn: Overlay.overlay
    width: Math.min(560, parent ? parent.width - 48 : 560)
    height: Math.min(body.implicitHeight + 48, parent ? parent.height - 48 : 600)
    modal: true
    focus: true
    padding: 24
    onOpened: { leaving = ""; backend.loadDevices() }
    onClosed: { backend.stopPairing(); linkField.clear() }
    background: Rectangle { color: theme.background; border.color: devices.look.edge; radius: devices.look.round }

    component Heading: Label {
        Layout.fillWidth: true
        font.bold: true
        font.pixelSize: devices.look.text
        wrapMode: Text.Wrap
    }
    component Note: Label {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        color: devices.look.dim
        font.pixelSize: devices.look.small
    }
    component Unpair: Act {
        property string who
        look: devices.look
        text: devices.leaving === who ? qsTr("Really unpair?") : qsTr("Unpair")
        fill: devices.leaving === who ? devices.look.state("trouble").color : "transparent"
        signal sure()
        onClicked: if (devices.leaving === who) { devices.leaving = ""; sure() } else devices.leaving = who
    }

    contentItem: Flickable {
        contentHeight: body.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}

        ColumnLayout {
            id: body
            width: parent.width
            spacing: 10
            LayoutMirroring.enabled: devices.rightToLeft
            LayoutMirroring.childrenInherit: true

            Heading { text: qsTr("Other computers") }
            Note { text: qsTr("Their agents show here beside this computer's. On the other computer, run agentpad serve pair and paste the link it prints.") }

            Repeater {
                model: backend.machines
                delegate: ColumnLayout {
                    id: machine
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 2
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8
                        StateMark { name: machine.modelData.on ? "done" : "idle"; color: devices.look.state(name).color }
                        Label {
                            objectName: "machineName"
                            Layout.fillWidth: true
                            text: machine.modelData.name
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                        }
                        Unpair { who: "m" + machine.modelData.id; onSure: backend.leave(machine.modelData.id) }
                    }
                    Note {
                        visible: text !== ""
                        text: !machine.modelData.on ? (machine.modelData.trouble || qsTr("Can't reach it right now"))
                            : machine.modelData.canType ? ""
                            : qsTr("You can read, answer and stop its agents. To send them messages too, run there: %1").arg("agentpad serve trust " + machine.modelData.id)
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                TextField {
                    id: linkField
                    objectName: "pairLink"
                    Layout.fillWidth: true
                    implicitHeight: 38
                    leftPadding: 12
                    verticalAlignment: TextInput.AlignVCenter
                    font.pixelSize: devices.look.small
                    background: Rectangle { color: "transparent"; radius: devices.look.round; border.color: linkField.activeFocus ? devices.look.dim : devices.look.edge }
                    onAccepted: backend.join(text)
                    Label {
                        anchors { left: parent.left; leftMargin: 12; verticalCenter: parent.verticalCenter }
                        visible: linkField.length === 0
                        text: "nod://pair…"
                        color: devices.look.dim
                        font: linkField.font
                    }
                    Connections {
                        target: backend
                        function onMachinesChanged() { linkField.clear() }
                    }
                }
                Act {
                    look: devices.look
                    text: backend.joining ? qsTr("Pairing…") : qsTr("Pair")
                    enabled: linkField.length > 0 && !backend.joining
                    onClicked: backend.join(linkField.text)
                }
            }

            Rectangle { Layout.fillWidth: true; Layout.topMargin: 8; Layout.bottomMargin: 8; implicitHeight: 1; color: devices.look.edge }

            Heading { text: qsTr("Devices that can reach this computer") }
            Note {
                visible: backend.link !== "on" || backend.devices.length === 0 && !backend.pairing.link
                text: backend.link !== "on" ? qsTr("The bridge isn't running") : qsTr("None yet. A paired phone or computer sees this computer's agents and can answer them.")
            }
            Repeater {
                model: backend.devices
                delegate: RowLayout {
                    id: device
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 8
                    Label {
                        objectName: "deviceName"
                        Layout.fillWidth: true
                        text: device.modelData.name
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                    }
                    Label { text: qsTr("May type"); color: devices.look.dim; font.pixelSize: devices.look.small }
                    Switch {
                        checked: device.modelData.can_type === true
                        onToggled: backend.trust(device.modelData.id, checked)
                    }
                    Unpair { who: "d" + device.modelData.id; onSure: backend.unpair(device.modelData.id) }
                }
            }

            // Black on white whatever the theme, or a camera can't read it.
            Rectangle {
                id: paper
                objectName: "qr"
                readonly property var rows: backend.pairing.qr || []
                Layout.alignment: Qt.AlignHCenter
                visible: rows.length > 0
                implicitWidth: (rows.length + 8) * 5
                implicitHeight: implicitWidth
                color: "white"
                Canvas {
                    anchors.fill: parent
                    property var rows: paper.rows
                    onRowsChanged: requestPaint()
                    onPaint: {
                        const c = getContext("2d")
                        c.reset()
                        c.fillStyle = "black"
                        rows.forEach((row, y) => { for (let x = 0; x < row.length; ++x) if (row[x] === "1") c.fillRect((x + 4) * 5, (y + 4) * 5, 5, 5) })
                    }
                }
            }
            Note {
                visible: !!backend.pairing.link
                horizontalAlignment: Text.AlignHCenter
                text: qsTr("Scan this in the Gadwall iPhone app, or copy the link for another computer. It works once, for a few minutes. The iPhone app keeps one computer at a time, so this one would replace the other.")
            }
            TextEdit { id: clipboard; visible: false; text: backend.pairing.link || "" }
            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                visible: backend.link === "on"
                Act {
                    objectName: "pairDevice"
                    look: devices.look
                    text: backend.pairing.link ? qsTr("Cancel") : qsTr("Pair a Device…")
                    onClicked: backend.pairing.link ? backend.stopPairing() : backend.startPairing()
                }
                Act {
                    look: devices.look
                    visible: !!backend.pairing.link
                    text: qsTr("Copy the Link")
                    onClicked: { clipboard.selectAll(); clipboard.copy() }
                }
            }
            Note {
                objectName: "devicesProblem"
                visible: text !== ""
                text: backend.devicesProblem
                color: devices.look.state("trouble").color
            }
        }
    }
}
