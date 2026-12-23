import QtQuick

// A state's shape: ◆ needs you, ✖ trouble, ● done, ◐ working, ○ idle. Drawn,
// since a font may lack one or show it as an emoji. Only working moves.
Canvas {
    id: mark
    property string name: "idle"
    property color color: "white"
    property bool still: false
    implicitWidth: 13
    implicitHeight: 13
    onNameChanged: requestPaint()
    onColorChanged: requestPaint()
    onPaint: {
        const c = getContext("2d"), m = width / 2, r = m - 1.5
        c.reset()
        c.fillStyle = c.strokeStyle = mark.color
        c.lineWidth = 1.6
        c.beginPath()
        if (name === "blocked") {
            c.moveTo(m, 0.5); c.lineTo(width - 0.5, m); c.lineTo(m, height - 0.5); c.lineTo(0.5, m); c.closePath(); c.fill()
        } else if (name === "trouble") {
            c.lineWidth = 3
            c.moveTo(2, 2); c.lineTo(width - 2, height - 2); c.moveTo(width - 2, 2); c.lineTo(2, height - 2); c.stroke()
        } else {
            c.arc(m, m, r, 0, 2 * Math.PI)
            if (name === "done") c.fill(); else c.stroke()
            if (name === "working") { c.beginPath(); c.arc(m, m, r, Math.PI / 2, Math.PI * 1.5); c.fill() }
        }
    }
    RotationAnimator on rotation {
        from: 0; to: 360; duration: 2400; loops: Animation.Infinite
        running: mark.name === "working" && !mark.still && mark.visible && Application.active
        onRunningChanged: if (!running) mark.rotation = 0
    }
}
