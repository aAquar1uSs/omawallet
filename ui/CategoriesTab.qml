pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls as QQC
import QtQuick.Layouts
import qs.Commons
import qs.Ui

// Manage categories per type: rename inline (Enter / focus out saves),
// click the swatch to cycle its color, archive to hide from the Add picker
// (past transactions keep it). New categories are added at the bottom.
Item {
    id: root

    property QtObject db: null
    property var toast: null
    property color foreground: Color.foreground

    property string type: "expense"

    readonly property var rows: root.db ? root.db.categoriesOf(root.type, true) : []

    function nextColor(current) {
        var p = root.db.palette()
        var i = p.indexOf(String(current).toLowerCase())
        return p[(i + 1) % p.length]
    }

    function add() {
        var name = newName.text.trim()
        if (name === "") { newName.forceActiveFocus(); return }
        var color = root.db.palette()[root.rows.length % root.db.palette().length]
        if (root.db.addCategory(name, root.type, color)) newName.text = ""
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: Style.space(8)

        ButtonGroup {
            options: [
                { value: "expense", label: "Expense categories" },
                { value: "income", label: "Income categories" }
            ]
            value: root.type
            foreground: root.foreground
            onChanged: function(v) { root.type = v }
        }

        ListView {
            id: list
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: Style.space(4)
            model: root.rows
            boundsBehavior: Flickable.StopAtBounds
            QQC.ScrollBar.vertical: QQC.ScrollBar { policy: QQC.ScrollBar.AsNeeded }

            delegate: RowLayout {
                id: row
                required property var modelData
                readonly property bool archived: Number(modelData.archived) === 1
                width: list.width - Style.space(10)
                spacing: Style.spacing.controlGap
                opacity: archived ? 0.5 : 1

                Rectangle {
                    Layout.preferredWidth: Style.space(18)
                    Layout.preferredHeight: Style.space(18)
                    radius: Style.cornerRadius
                    color: row.modelData.color
                    border.width: swatchMouse.containsMouse ? 2 : 0
                    border.color: root.foreground
                    MouseArea {
                        id: swatchMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.db.setCategoryColor(row.modelData.id, root.nextColor(row.modelData.color))
                    }
                }
                TextField {
                    Layout.fillWidth: true
                    text: row.modelData.name
                    foreground: root.foreground
                    function commit() {
                        var name = text.trim()
                        if (name === "" ) { text = row.modelData.name; return }
                        if (name !== row.modelData.name) root.db.renameCategory(row.modelData.id, name)
                    }
                    onAccepted: commit()
                    onActiveFocusChanged: if (!activeFocus) commit()
                }
                Button {
                    iconText: row.archived ? "" : ""
                    tooltipText: row.archived ? "Restore" : "Archive (hide from Add)"
                    foreground: root.foreground
                    onClicked: root.db.setCategoryArchived(row.modelData.id, !row.archived)
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Style.spacing.controlGap
            TextField {
                id: newName
                Layout.fillWidth: true
                placeholderText: root.type === "expense" ? "New expense category" : "New income category"
                foreground: root.foreground
                onAccepted: root.add()
            }
            Button {
                text: "Add"
                iconText: ""
                bordered: true
                foreground: root.foreground
                onClicked: root.add()
            }
        }
    }
}
