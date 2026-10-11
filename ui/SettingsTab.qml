pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls as QQC
import QtQuick.Layouts
import qs.Commons
import qs.Ui
import "../data" as Data

// Plugin preferences, persisted in the database's settings table so every
// bar instance (one per monitor) picks them up through the file watcher.
// Sub-views: General (scrolls) and Categories (the category manager).
Item {
    id: root

    property QtObject db: null
    property var toast: null
    property color foreground: Color.foreground
    property string section: "general"         // general | categories

    readonly property alias updater: updater

    Data.Updater {
        id: updater
        pluginId: "io.github.aaquar1uss.omawallet"
    }

    component NotifyToggle: Toggle {
        id: nt
        property string key: ""
        property bool value: true
        Layout.fillWidth: true
        checked: nt.value
        foreground: root.foreground
        onClicked: if (root.db) root.db.setNotify(nt.key, !nt.value)
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: Style.space(10)

        ButtonGroup {
            options: [{ value: "general", label: "General" }, { value: "categories", label: "Categories" }]
            value: root.section
            foreground: root.foreground
            onChanged: function(v) { root.section = v }
        }

        CategoriesTab {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: root.section === "categories"
            db: root.db
            toast: root.toast
            foreground: root.foreground
        }

        Flickable {
            id: flick
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: root.section === "general"
            clip: true
            contentHeight: general.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            QQC.ScrollBar.vertical: QQC.ScrollBar { policy: QQC.ScrollBar.AsNeeded }

            ColumnLayout {
                id: general
                width: flick.width - Style.space(10)
                spacing: Style.space(10)

                PanelSectionHeader {
                    Layout.fillWidth: true
                    text: "Plugin"
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.spacing.controlGap
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Style.space(2)
                        Text {
                            text: "omawallet " + (updater.localVersion || "")
                            color: root.foreground
                            font.family: Style.font.family
                            font.pixelSize: Style.font.subtitle
                        }
                        Text {
                            Layout.fillWidth: true
                            text: updater.statusText() || (updater.origin ? updater.origin : "Checks the plugin's git repository when you press the button.")
                            color: updater.state === "failed" || updater.state === "dirty" || updater.state === "ahead"
                                ? (root.db ? root.db.expenseColor : Color.urgent)
                                : (updater.state === "available" || updater.state === "updated"
                                    ? (root.db ? root.db.incomeColor : Color.accent) : Qt.darker(root.foreground, 1.5))
                            font.family: Style.font.family
                            font.pixelSize: Style.font.caption
                            wrapMode: Text.WordWrap
                        }
                        Text {
                            visible: updater.checkedAt !== "" && !updater.busy
                            text: "Last checked " + updater.checkedAt
                            color: Qt.darker(root.foreground, 1.7)
                            font.family: Style.font.family
                            font.pixelSize: Style.font.caption
                        }
                    }
                    Button {
                        visible: updater.state !== "available" && updater.state !== "updated"
                        text: updater.busy ? (updater.state === "updating" ? "Updating…" : "Checking…") : "Check for updates"
                        iconText: "\uf021"
                        bordered: true
                        foreground: root.foreground
                        onClicked: updater.check()
                    }
                    Button {
                        visible: updater.state === "available"
                        text: "Update now"
                        iconText: "\uf019"
                        bordered: true
                        selected: true
                        foreground: root.foreground
                        onClicked: updater.update()
                    }
                    Button {
                        visible: updater.state === "updated"
                        text: "Restart shell"
                        iconText: "\uf01e"
                        bordered: true
                        selected: true
                        foreground: root.foreground
                        onClicked: updater.restartShell()
                    }
                }

                // What's new (commit subjects) when an update is available.
                Repeater {
                    model: updater.state === "available" ? updater.changes : []
                    delegate: Text {
                        required property var modelData
                        Layout.fillWidth: true
                        Layout.leftMargin: Style.space(12)
                        text: "• " + String(modelData).replace(/^[0-9a-f]+ /, "")
                        color: Qt.darker(root.foreground, 1.3)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        elide: Text.ElideRight
                    }
                }

                PanelSectionHeader {
                    Layout.fillWidth: true
                    text: "Bar"
                }

                Toggle {
                    Layout.fillWidth: true
                    label: "Show balance in the bar"
                    description: "Off shows only the wallet icon; the balance stays in its tooltip. Middle-click the icon to flip this quickly."
                    checked: root.db ? root.db.showBalance : true
                    foreground: root.foreground
                    onClicked: if (root.db) root.db.setShowBalance(!root.db.showBalance)
                }

                PanelSectionHeader {
                    Layout.fillWidth: true
                    text: "Currency"
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.spacing.controlGap
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        Text {
                            text: "Main currency"
                            color: root.foreground
                            font.family: Style.font.family
                            font.pixelSize: Style.font.subtitle
                        }
                        Text {
                            Layout.fillWidth: true
                            text: "Mixed-currency totals are converted into it (bar, Summary, Transactions)."
                            color: Qt.darker(root.foreground, 1.5)
                            font.family: Style.font.family
                            font.pixelSize: Style.font.caption
                            wrapMode: Text.WordWrap
                        }
                    }
                    SearchableDropdown {
                        id: mainPicker
                        showLabel: false
                        implicitWidth: Style.space(190)
                        placeholderText: "Code or name…"
                        options: root.db ? root.db.mainCurrencyOptions : []
                        value: root.db ? root.db.mainCurrency : ""
                        onChanged: function(v) { if (root.db) root.db.setMainCurrency(v) }
                    }
                }

                Toggle {
                    Layout.fillWidth: true
                    label: "Download exchange rates daily"
                    description: "One public request a day (plus dated ones for past entries) to cdn.jsdelivr.net / currency-api.pages.dev. Nothing about your data is sent. Off: conversion uses the last saved rates."
                    checked: root.db ? root.db.ratesAuto : true
                    foreground: root.foreground
                    onClicked: if (root.db) root.db.setRatesAuto(!root.db.ratesAuto)
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.spacing.controlGap
                    Text {
                        Layout.fillWidth: true
                        wrapMode: Text.WordWrap
                        text: {
                            if (!root.db) return ""
                            if (root.db.ratesBusy) return "Downloading rates…"
                            if (root.db.ratesError !== "") return root.db.ratesError
                            if (!root.db.hasRates) return root.db.ratesAuto ? "No rates saved yet." : "No rates saved — downloads are off."
                            return "Rates from " + root.db.ratesDate + (root.db.ratesAuto ? "" : " · downloads off")
                        }
                        color: root.db && root.db.ratesError !== "" ? root.db.expenseColor : Qt.darker(root.foreground, 1.5)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }
                    Button {
                        text: "Update now"
                        iconText: "\uf021"
                        bordered: true
                        foreground: root.foreground
                        onClicked: if (root.db) root.db.updateRatesNow()
                    }
                }

                PanelSectionHeader {
                    Layout.fillWidth: true
                    text: "Notifications"
                }

                NotifyToggle {
                    key: "notify_debts"
                    value: root.db ? root.db.notifyDebts : true
                    label: "Debt reminders"
                    description: "Before a debt's due date (per-debt \"remind N days before\") and daily while overdue. Clicking opens the payment confirmation."
                }
                NotifyToggle {
                    key: "notify_recurring_remind"
                    value: root.db ? root.db.notifyRecurringRemind : true
                    label: "Upcoming recurring payments"
                    description: "A heads-up N days before a subscription or other recurring payment is added."
                }
                NotifyToggle {
                    key: "notify_recurring_added"
                    value: root.db ? root.db.notifyRecurringAdded : true
                    label: "Recurring payment added"
                    description: "When a recurring payment is added to Transactions automatically."
                }

                PanelSectionHeader {
                    Layout.fillWidth: true
                    text: "Data"
                }

                Text {
                    Layout.fillWidth: true
                    text: "Stored locally in " + (root.db ? root.db.dbPath : "")
                    color: Qt.darker(root.foreground, 1.5)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                    wrapMode: Text.WrapAnywhere
                }
            }
        }
    }
}
