import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Ui

// Top-level navigation: plain labels on a hairline, the active tab bold with
// an underline. Deliberately unlike ButtonGroup, which the tabs themselves use
// for their sub-sections (Overview / Goals, Spending / Income, …), so the two
// levels never look alike.
//
// `options` is [{ value, label, tooltip? }]; emits `changed(value)`.
Item {
    id: root

    property var options: []
    property string value: ""
    property color foreground: Color.foreground

    signal changed(string value)

    implicitHeight: Style.font.body + Style.space(18)

    // Hairline under the whole strip
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
        color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.15)
    }

    // Tabs keep their natural width; the spare width becomes equal gaps, so
    // long labels ("Transactions") don't get extra room.
    readonly property real pad: Style.space(6)
    Row {
        id: strip
        anchors.fill: parent
        readonly property real used: {
            var w = 0
            for (var i = 0; i < tabs.count; ++i) if (tabs.itemAt(i)) w += tabs.itemAt(i).width
            return w
        }
        spacing: tabs.count > 1 ? Math.max(0, (width - used) / (tabs.count - 1)) : 0

        Repeater {
            id: tabs
            model: root.options
            delegate: Item {
                id: tab
                required property var modelData
                readonly property bool active: String(modelData.value) === root.value
                // Sized for the bold label so selecting a tab never shifts the row.
                width: boldMetrics.advanceWidth + root.pad * 2
                height: strip.height

                TextMetrics {
                    id: boldMetrics
                    text: tab.modelData.label
                    font.family: Style.font.family
                    font.pixelSize: Style.font.body
                    font.bold: true
                }

                Text {
                    id: label
                    anchors.centerIn: parent
                    anchors.verticalCenterOffset: -1
                    text: tab.modelData.label
                    color: tab.active || mouse.containsMouse ? root.foreground : Qt.darker(root.foreground, 1.6)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.body
                    font.bold: tab.active
                }

                // Underline: full for the active tab, a faint hint on hover
                Rectangle {
                    anchors.bottom: parent.bottom
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: parent.width
                    height: 2
                    radius: 1
                    visible: tab.active || mouse.containsMouse
                    color: tab.active ? root.foreground : Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
                }

                MouseArea {
                    id: mouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: if (!tab.active) root.changed(String(tab.modelData.value))
                }

                PanelToolTip {
                    visible: mouse.containsMouse && !!tab.modelData.tooltip
                    text: tab.modelData.tooltip || ""
                }
            }
        }
    }
}
