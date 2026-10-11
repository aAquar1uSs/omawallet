import QtQuick
import qs.Commons

// Canvas monthly savings: one bar per month (above the baseline when saved,
// below when spent more than earned) and a dashed step line for the target.
// `values` / `targets` / `labels` are equal-length arrays, oldest first;
// a `targets` entry may be null (no target). Hover shows the month through
// `formatValue(n)`.
Item {
    id: root

    property var values: []
    property var targets: []
    property var labels: []
    property var titles: []                        // hover titles ("March 2026"), falls back to labels
    property color positiveColor: Color.accent
    property color negativeColor: Color.urgent
    property color targetColor: root.foreground
    property color foreground: Color.foreground
    property var formatValue: function(v) { return String(v) }
    property int highlightIndex: -1                // the viewed month
    property int hoveredIndex: -1

    readonly property int count: root.values.length
    readonly property real maxValue: {
        var m = 0
        for (var i = 0; i < root.count; ++i) {
            m = Math.max(m, Number(root.values[i]) || 0)
            if (root.targets[i] !== null && root.targets[i] !== undefined) m = Math.max(m, Number(root.targets[i]) || 0)
        }
        return m
    }
    readonly property real minValue: {
        var m = 0
        for (var i = 0; i < root.count; ++i) m = Math.min(m, Number(root.values[i]) || 0)
        return m
    }
    readonly property real axisHeight: Style.font.caption + 6

    onValuesChanged: canvas.requestPaint()
    onTargetsChanged: canvas.requestPaint()
    onHoveredIndexChanged: canvas.requestPaint()
    onHighlightIndexChanged: canvas.requestPaint()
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
            var n = root.count
            if (n === 0) return
            var plotH = height - root.axisHeight
            var span = root.maxValue - root.minValue
            var scale = span > 0 ? (plotH - 6) / span : 0
            var zeroY = 3 + root.maxValue * scale
            var slot = width / n
            var barW = Math.max(2, slot * 0.5)
            var fg = root.foreground

            for (var i = 0; i < n; ++i) {
                var x = i * slot
                if (i === root.hoveredIndex || i === root.highlightIndex) {
                    ctx.fillStyle = Qt.rgba(fg.r, fg.g, fg.b, i === root.hoveredIndex ? 0.07 : 0.04)
                    ctx.fillRect(x, 0, slot, plotH)
                }
                var v = Number(root.values[i]) || 0
                var h = Math.abs(v) * scale
                if (h > 0) {
                    ctx.fillStyle = v >= 0 ? root.positiveColor : root.negativeColor
                    ctx.fillRect(x + (slot - barW) / 2, v >= 0 ? zeroY - Math.max(1, h) : zeroY, barW, Math.max(1, h))
                }
                var label = String(root.labels[i] || "")
                if (label !== "") {
                    ctx.fillStyle = i === root.highlightIndex ? fg : Qt.rgba(fg.r, fg.g, fg.b, 0.5)
                    ctx.font = Style.font.caption + "px \"" + Style.font.family + "\""
                    ctx.textAlign = "center"
                    ctx.fillText(label, x + slot / 2, height - 2)
                }
            }

            // Baseline
            ctx.fillStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.2)
            ctx.fillRect(0, Math.round(zeroY), width, 1)

            // Target: dashed step line across each month that has one.
            var tc = root.targetColor
            ctx.strokeStyle = Qt.rgba(tc.r, tc.g, tc.b, 0.75)
            ctx.lineWidth = 1.5
            ctx.setLineDash([4, 3])
            for (var j = 0; j < n; ++j) {
                var t = root.targets[j]
                if (t === null || t === undefined || !(Number(t) > 0)) continue
                var ty = Math.round(zeroY - (Number(t) || 0) * scale) + 0.5
                ctx.beginPath()
                ctx.moveTo(j * slot + 1, ty)
                ctx.lineTo((j + 1) * slot - 1, ty)
                ctx.stroke()
            }
            ctx.setLineDash([])
        }
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        onExited: root.hoveredIndex = -1
        onPositionChanged: function(mouse) {
            if (root.count === 0) return
            root.hoveredIndex = Math.max(0, Math.min(root.count - 1, Math.floor(mouse.x / (width / root.count))))
        }
    }

    // Hover readout
    Rectangle {
        visible: root.hoveredIndex >= 0
        x: Math.min(root.width - width, Math.max(0, (root.hoveredIndex + 0.5) * root.width / Math.max(1, root.count) - width / 2))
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
            text: {
                var i = root.hoveredIndex
                if (i < 0) return ""
                var v = Number(root.values[i]) || 0
                var t = root.targets[i]
                return String(root.titles[i] || root.labels[i] || "")
                    + "  " + (v >= 0 ? "saved " : "overspent ") + root.formatValue(Math.abs(v))
                    + (t === null || t === undefined ? "" : "  ·  target " + root.formatValue(Number(t)))
            }
        }
    }
}
