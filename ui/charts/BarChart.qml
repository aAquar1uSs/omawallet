import QtQuick
import qs.Commons

// Canvas daily bars: paired income/expense columns per day of the month.
// `income` / `expense` are equal-length arrays of minor units (index 0 = day 1).
// Hover shows the day's values through `formatValue(minor)`.
Item {
    id: root

    property var income: []
    property var expense: []
    property color incomeColor: Color.accent
    property color expenseColor: Color.urgent
    property color foreground: Color.foreground
    property var formatValue: function(v) { return String(v) }
    property int highlightDay: -1                  // 1-based "today" marker, -1 none
    property int hoveredDay: -1

    readonly property int days: Math.max(root.income.length, root.expense.length)
    readonly property real maxValue: {
        var m = 0
        for (var i = 0; i < root.days; ++i)
            m = Math.max(m, Number(root.income[i]) || 0, Number(root.expense[i]) || 0)
        return m
    }
    readonly property real axisHeight: Style.font.caption + 6

    onIncomeChanged: canvas.requestPaint()
    onExpenseChanged: canvas.requestPaint()
    onHoveredDayChanged: canvas.requestPaint()
    onHighlightDayChanged: canvas.requestPaint()
    onForegroundChanged: canvas.requestPaint()

    Canvas {
        id: canvas
        anchors.fill: parent
        renderStrategy: Canvas.Cooperative
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()

        onPaint: {
            var ctx = getContext("2d")
            ctx.reset()
            var n = root.days
            if (n === 0) return
            var plotH = height - root.axisHeight
            var slot = width / n
            var barW = Math.max(1, slot * 0.36)
            var fg = root.foreground

            // Baseline
            ctx.fillStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.15)
            ctx.fillRect(0, plotH, width, 1)

            for (var i = 0; i < n; ++i) {
                var x = i * slot
                if (i + 1 === root.hoveredDay) {
                    ctx.fillStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.06)
                    ctx.fillRect(x, 0, slot, plotH)
                }
                if (root.maxValue > 0) {
                    var inc = (Number(root.income[i]) || 0) / root.maxValue * (plotH - 4)
                    var exp = (Number(root.expense[i]) || 0) / root.maxValue * (plotH - 4)
                    ctx.fillStyle = root.incomeColor
                    if (inc > 0) ctx.fillRect(x + slot / 2 - barW, plotH - Math.max(1, inc), barW, Math.max(1, inc))
                    ctx.fillStyle = root.expenseColor
                    if (exp > 0) ctx.fillRect(x + slot / 2, plotH - Math.max(1, exp), barW, Math.max(1, exp))
                }
                // Day labels: 1, every 5th, last, and today.
                var day = i + 1
                if (day === 1 || day % 5 === 0 || day === n || day === root.highlightDay) {
                    ctx.fillStyle = day === root.highlightDay ? fg : Qt.rgba(fg.r, fg.g, fg.b, 0.5)
                    ctx.font = Style.font.caption + "px \"" + Style.font.family + "\""
                    ctx.textAlign = "center"
                    ctx.fillText(String(day), x + slot / 2, height - 2)
                }
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        onExited: root.hoveredDay = -1
        onPositionChanged: function(mouse) {
            if (root.days === 0) return
            root.hoveredDay = Math.max(1, Math.min(root.days, Math.floor(mouse.x / (width / root.days)) + 1))
        }
    }

    // Hover readout
    Rectangle {
        visible: root.hoveredDay > 0
        x: Math.min(root.width - width, Math.max(0, (root.hoveredDay - 0.5) * root.width / Math.max(1, root.days) - width / 2))
        y: 0
        width: readout.implicitWidth + Style.space(12)
        height: readout.implicitHeight + Style.space(6)
        radius: Style.cornerRadius
        color: Color.tooltip.background
        border.width: 1
        border.color: Color.tooltip.border
        Text {
            id: readout
            anchors.centerIn: parent
            color: Color.tooltip.text
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            text: root.hoveredDay > 0
                ? "Day " + root.hoveredDay
                    + "  +" + root.formatValue(Number(root.income[root.hoveredDay - 1]) || 0)
                    + "  −" + root.formatValue(Number(root.expense[root.hoveredDay - 1]) || 0)
                : ""
        }
    }
}
