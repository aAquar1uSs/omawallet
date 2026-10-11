pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls as QQC
import QtQuick.Layouts
import qs.Commons
import qs.Ui

// The viewed month's transactions, newest first, grouped by day.
// Filter by type; deleting needs a second click within a few seconds.
Item {
    id: root

    property QtObject db: null
    property var toast: null
    property color foreground: Color.foreground

    property string filter: "all"               // all | expense | income
    property int armedId: -1

    readonly property var rows: {
        var list = root.db ? root.db.transactions : []
        if (root.filter === "all") return list
        return list.filter(function(t) { return t.type === root.filter })
    }

    function dayLabel(ts) {
        var d = new Date(Number(ts) * 1000)
        return Qt.locale().toString(d, "dddd, d MMMM")
    }

    function remove(id) {
        if (root.armedId === id) {
            root.armedId = -1
            disarmTimer.stop()
            root.db.deleteTransaction(id)
            return
        }
        root.armedId = id
        disarmTimer.restart()
        if (root.toast) root.toast.show("Click again to delete")
    }

    Timer {
        id: disarmTimer
        interval: 3000
        onTriggered: root.armedId = -1
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: Style.space(8)

        ButtonGroup {
            options: [
                { value: "all", label: "All" },
                { value: "expense", label: "Expenses" },
                { value: "income", label: "Income" }
            ]
            value: root.filter
            foreground: root.foreground
            onChanged: function(v) { root.filter = v }
        }

        ListView {
            id: list
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: Style.space(2)
            model: root.rows
            boundsBehavior: Flickable.StopAtBounds
            QQC.ScrollBar.vertical: QQC.ScrollBar { policy: QQC.ScrollBar.AsNeeded }

            delegate: Item {
                id: row
                required property var modelData
                required property int index
                readonly property bool newDay: index === 0
                    || root.dayLabel(root.rows[index - 1].occurredAt) !== root.dayLabel(modelData.occurredAt)
                readonly property bool isIncome: modelData.type === "income"

                width: list.width
                height: content.implicitHeight + (newDay ? header.implicitHeight + Style.space(8) : 0)

                Text {
                    id: header
                    visible: row.newDay
                    y: Style.space(4)
                    text: root.dayLabel(row.modelData.occurredAt)
                    color: Qt.darker(root.foreground, 1.4)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                    font.bold: true
                }

                RowLayout {
                    id: content
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    spacing: Style.spacing.controlGap

                    Rectangle {
                        Layout.preferredWidth: Style.space(8)
                        Layout.preferredHeight: Style.space(8)
                        radius: width / 2
                        color: row.modelData.color || Color.muted
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        Text {
                            Layout.fillWidth: true
                            // ↻ added by a recurring rule · handshake: confirmed debt payment
                            text: (row.modelData.recurringId !== null && row.modelData.recurringId !== undefined ? "\uDB81\uDC56  "
                                : (row.modelData.debtPaymentId !== null && row.modelData.debtPaymentId !== undefined ? "\uDB84\uDE18  " : ""))
                                + (row.modelData.category || "Uncategorized")
                            color: root.foreground
                            font.family: Style.font.family
                            font.pixelSize: Style.font.body
                            elide: Text.ElideRight
                        }
                        Text {
                            Layout.fillWidth: true
                            visible: text !== ""
                            text: row.modelData.note || ""
                            color: Qt.darker(root.foreground, 1.5)
                            font.family: Style.font.family
                            font.pixelSize: Style.font.caption
                            elide: Text.ElideRight
                        }
                    }
                    ColumnLayout {
                        spacing: 0
                        Text {
                            Layout.alignment: Qt.AlignRight
                            text: (row.isIncome ? "+" : "−") + root.db.format(row.modelData.amount, row.modelData.currency)
                            color: row.isIncome ? root.db.incomeColor : root.foreground
                            font.family: Style.font.family
                            font.pixelSize: Style.font.body
                            font.bold: true
                        }
                        // Converted into the main currency at the entry day's rate.
                        Text {
                            Layout.alignment: Qt.AlignRight
                            readonly property bool foreign: row.modelData.currency !== root.db.mainCurrency
                            visible: foreign && row.modelData.converted !== null && row.modelData.converted !== undefined
                            text: visible ? "≈ " + root.db.format(row.modelData.converted, root.db.mainCurrency) : ""
                            color: Qt.darker(root.foreground, 1.5)
                            font.family: Style.font.family
                            font.pixelSize: Style.font.caption
                        }
                    }
                    Button {
                        iconText: root.armedId === row.modelData.id ? "" : ""
                        tooltipText: root.armedId === row.modelData.id ? "Confirm delete" : "Delete"
                        foreground: root.armedId === row.modelData.id ? Color.urgent : Qt.darker(root.foreground, 1.4)
                        onClicked: root.remove(row.modelData.id)
                    }
                }
            }

            Text {
                anchors.centerIn: parent
                visible: list.count === 0
                text: "No transactions this month"
                color: Qt.darker(root.foreground, 1.6)
                font.family: Style.font.family
                font.pixelSize: Style.font.body
            }
        }
    }
}
