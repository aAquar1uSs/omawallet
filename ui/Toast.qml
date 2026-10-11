import QtQuick
import qs.Commons

// Transient one-line feedback ("Saved", errors). show(text) restarts the timer.
Rectangle {
    id: root

    function show(text) {
        label.text = String(text || "")
        root.opacity = 1
        hideTimer.restart()
    }

    implicitWidth: label.implicitWidth + Style.space(24)
    implicitHeight: label.implicitHeight + Style.space(10)
    radius: Style.cornerRadius
    color: Color.popups.background
    border.width: 1
    border.color: Color.popups.border
    opacity: 0
    visible: opacity > 0

    Behavior on opacity { NumberAnimation { duration: 140 } }

    Text {
        id: label
        anchors.centerIn: parent
        color: Color.popups.text
        font.family: Style.font.family
        font.pixelSize: Style.font.body
    }

    Timer {
        id: hideTimer
        interval: 2200
        onTriggered: root.opacity = 0
    }
}
