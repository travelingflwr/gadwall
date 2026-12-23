import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// A quiet duck, until an agent needs you: then how many, in the bar's urgent
// color. `gadwall --watch` says so as it changes, so nothing is polled.
BarWidget {
  id: root
  moduleName: "travelingflwr.gadwall"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  property bool on: false
  property int needsYou: 0
  property int trouble: 0
  property int working: 0
  property int done: 0
  readonly property int wanting: needsYou + trouble

  function take(line) {
    let said = null
    try { said = JSON.parse(line) } catch (e) { return }
    const count = n => Math.max(0, Math.min(999, Math.floor(Number(n) || 0)))
    on = said.on === true
    needsYou = count(said.blocked)
    trouble = count(said.trouble)
    working = count(said.working)
    done = count(said.done)
  }

  function summary() {
    if (!on) return strings.t("off")
    const parts = []
    if (needsYou) parts.push(strings.tn("needsYou", needsYou).arg(Commons.I18n.formatNumber(needsYou)))
    if (trouble) parts.push(strings.tn("trouble", trouble).arg(Commons.I18n.formatNumber(trouble)))
    if (working) parts.push(strings.tn("working", working).arg(Commons.I18n.formatNumber(working)))
    if (done) parts.push(strings.tn("done", done).arg(Commons.I18n.formatNumber(done)))
    return parts.length ? parts.join(" · ") : strings.t("quiet")
  }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  Process {
    id: watch
    command: ["gadwall", "--watch"]
    running: true
    stdout: SplitParser { onRead: line => root.take(line) }
    onExited: { root.on = false; root.needsYou = root.trouble = root.working = root.done = 0; again.start() }
  }
  // Only after it stopped, as when Gadwall is updated or not installed yet.
  Timer { id: again; interval: 60000; onTriggered: watch.running = true }

  WidgetButton {
    anchors.fill: parent
    id: button
    bar: root.bar
    text: root.wanting ? "\u{F01E5} " + Commons.I18n.formatNumber(root.wanting) : "\u{F01E5}"
    active: root.wanting > 0
    dimmed: !root.on
    tooltipText: root.summary()
    onPressed: root.bar.run("omarchy-launch-or-focus '^gadwall$' -- gadwall")
  }
}
