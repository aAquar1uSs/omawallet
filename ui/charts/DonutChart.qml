import QtQuick
import qs.Commons

// Canvas donut: `slices` is [{ label, value, color }]. The centre shows
// `centerText` over `centerCaption`. Hovering a slice reports it via
// `hoveredIndex` (-1 when none) so the legend can highlight it.
Item {
    id: root

    property var slices: []
    property string centerText: ""
    property string centerCaption: ""
    property color foreground: Color.foreground
    property color trackColor: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.08)
    property real thickness: Math.max(8, Math.min(width, height) * 0.16)
    property int hoveredIndex: -1

    readonly property real total: {
        var t = 0
        for (var i = 0; i < root.slices.length; ++i) t += Math.max(0, Number(root.slices[i].value) || 0)
        return t
    }

    onSlicesChanged: canvas.requestPaint()
    onHoveredIndexChanged: canvas.requestPaint()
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
            var cx = width / 2, cy = height / 2
            var r = Math.min(width, height) / 2 - 2
            var t = root.thickness
            ctx.lineWidth = t
            ctx.lineCap = "butt"

            // Track
            ctx.beginPath()
            ctx.strokeStyle = root.trackColor
            ctx.arc(cx, cy, r - t / 2, 0, Math.PI * 2)
            ctx.stroke()
            if (root.total <= 0) return

            var start = -Math.PI / 2
            var gap = root.slices.length > 1 ? 0.012 : 0
            for (var i = 0; i < root.slices.length; ++i) {
                var v = Math.max(0, Number(root.slices[i].value) || 0)
                if (v <= 0) continue
                var sweep = v / root.total * Math.PI * 2
                var hot = i === root.hoveredIndex
                ctx.beginPath()
                ctx.strokeStyle = root.slices[i].color
                ctx.globalAlpha = root.hoveredIndex < 0 || hot ? 1 : 0.45
                ctx.lineWidth = hot ? t + 4 : t
                ctx.arc(cx, cy, r - t / 2, start + gap, start + Math.max(gap, sweep - gap))
                ctx.stroke()
                start += sweep
            }
            ctx.globalAlpha = 1
        }
    }

    Column {
        anchors.centerIn: parent
        width: Math.max(0, Math.min(root.width, root.height) - root.thickness * 2 - 8)
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: root.centerText
            color: root.foreground
            font.family: Style.font.family
            font.pixelSize: Style.font.title
            font.bold: true
            fontSizeMode: Text.HorizontalFit
            minimumPixelSize: Style.font.caption
        }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: root.centerCaption
            color: Qt.darker(root.foreground, 1.5)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
        }
    }

    // Angle → slice hit testing on the ring.
    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        onExited: root.hoveredIndex = -1
        onPositionChanged: function(mouse) {
            var dx = mouse.x - width / 2, dy = mouse.y - height / 2
            var dist = Math.sqrt(dx * dx + dy * dy)
            var r = Math.min(width, height) / 2 - 2
            if (root.total <= 0 || dist > r + 4 || dist < r - root.thickness - 4) {
                root.hoveredIndex = -1
                return
            }
            var a = Math.atan2(dy, dx) + Math.PI / 2
            if (a < 0) a += Math.PI * 2
            var acc = 0
            for (var i = 0; i < root.slices.length; ++i) {
                acc += Math.max(0, Number(root.slices[i].value) || 0) / root.total * Math.PI * 2
                if (a <= acc) { root.hoveredIndex = i; return }
            }
            root.hoveredIndex = -1
        }
    }
}
