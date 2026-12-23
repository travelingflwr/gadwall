import QtQuick

// Plumage for Qt Quick: github.com/travelingflwr/plumage, STYLE.md. The Lua
// library draws our blocks in Rex; this carries the same rules to a window.
// Quiet by default. A pill means "you". Color means something, and never
// says it alone. The theme decides. Still unless working.
QtObject {
    // The five states, in the order they matter. `loud` is for the two that
    // want a person.
    readonly property var states: ({
        blocked: { rank: 1, color: theme.colors.magenta || "#c678dd", loud: true, title: qsTr("Needs you") },
        trouble: { rank: 2, color: theme.colors.red || "#e06c75", loud: true, title: qsTr("Trouble") },
        done: { rank: 3, color: theme.colors.green || "#98c379", loud: false, title: qsTr("Done") },
        working: { rank: 4, color: theme.colors.yellow || "#e5c07b", loud: false, title: qsTr("Working") },
        idle: { rank: 5, color: theme.colors.blue || "#61afef", loud: false, title: qsTr("Idle") },
        ended: { rank: 6, color: theme.colors.blue || "#61afef", loud: false, title: qsTr("Ended") }
    })
    function state(name) { return states[name] || states.idle }

    readonly property color plain: theme.foreground
    readonly property color dim: blend(theme.foreground, theme.background, 0.38)
    readonly property color edge: blend(theme.foreground, theme.background, 0.82)
    readonly property var rainbow: ["red", "yellow", "green", "cyan", "blue", "magenta"].map(c => theme.colors[c] || theme.accent)

    // Thin round edges, rounder still where the desktop's windows are.
    readonly property int round: Math.max(10, theme.radius)
    readonly property int text: 15
    readonly property int small: 13

    function blend(a, b, t) {
        a = Qt.color(a); b = Qt.color(b)
        return Qt.rgba(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, 1)
    }
    // A quiet card's edge: its state's color, held back.
    function quiet(color) { return blend(color, theme.background, 0.6) }
    // What reads on a fill: the theme's background, or its text.
    function inkOn(fill) {
        const part = c => c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4)
        const light = c => 0.2126 * part(c.r) + 0.7152 * part(c.g) + 0.0722 * part(c.b) + 0.05
        const against = c => { const a = light(c), b = light(Qt.color(fill)); return Math.max(a, b) / Math.min(a, b) }
        return against(theme.background) >= against(theme.foreground) ? theme.background : theme.foreground
    }
}
