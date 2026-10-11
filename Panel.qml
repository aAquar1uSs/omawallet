pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Ui
import "data" as Data
import "ui" as Views

// omawallet popup: month switcher + Add · Transactions · Summary · Debts ·
// Recurring · Savings · Convert · Settings (Categories live inside Settings).
// Tabs live in ui/ and are wired through this file's directory import
// (Quickshell ignores single-file imports), as is the shared Toast.
//
// Keys: Esc closes · Ctrl+1..8 switch tabs · Ctrl+←/→ change month.
Panel {
    id: root
    moduleName: "io.github.aaquar1uss.omawallet"
    // BarWidget owns the "omawallet" IpcHandler. The kit Panel registers its
    // own handler regardless, so give it a distinct target to avoid a clash.
    ipcTarget: "omawallet-panel"
    manageIpc: false

    property var anchorItem: null
    property var hostWidget: null
    readonly property var barIdentity: hostWidget || root
    readonly property color foreground: bar ? bar.barForeground : Color.foreground

    property int activeTab: 0
    readonly property var tabNames: ["Add", "Transactions", "Summary", "Debts", "Recurring", "Savings", "Convert", "Settings"]

    Data.Db {
        id: db
        Component.onCompleted: db.init()
        onFailed: function(message) { toast.show(message) }
        onSaved: function(kind) {
            if (kind === "add" || kind === "debt" || kind === "recurring" || kind === "goal") toast.show("Saved")
            else if (kind === "delete" || kind === "debt-delete" || kind === "goal-delete") toast.show("Deleted")
        }
    }

    onOpenedChanged: {
        if (!root.opened) return
        db.load()
        focusTimer.restart()
    }
    onActiveTabChanged: focusTimer.restart()

    // The layer surface maps a beat after `opened` flips; focus after that.
    Timer {
        id: focusTimer
        interval: 120
        onTriggered: if (root.opened) root.focusActiveTab()
    }

    function tabIndex(name) {
        return root.tabNames.map(function(n) { return n.toLowerCase() }).indexOf(String(name).toLowerCase())
    }

    // IPC/keybinding entry: select a tab by (case-insensitive) name.
    // "categories" opens Settings › Categories.
    function showTab(name) {
        var n = String(name).toLowerCase()
        if (n === "categories") {
            settingsTab.section = "categories"
            root.activeTab = root.tabIndex("settings")
            return true
        }
        var i = root.tabIndex(n)
        if (i < 0) return false
        if (n === "settings") settingsTab.section = "general"
        root.activeTab = i
        return true
    }

    // Reminder notification → Debts tab with that debt's confirmation card.
    // Opening the card records nothing; only its Confirm button does.
    function showDebtPayment(id) {
        root.activeTab = root.tabIndex("debts")
        return debtsTab.startPayment(Number(id))
    }

    // Settings › General with an update check started (IPC checkUpdates).
    function checkUpdates() {
        settingsTab.section = "general"
        root.activeTab = root.tabIndex("settings")
        settingsTab.updater.check()
        return true
    }

    function focusActiveTab() {
        var name = root.tabNames[root.activeTab]
        if (name === "Add") addTab.resetFocus()
        else if (name === "Convert") convertTab.resetFocus()
        else if (name === "Debts" && debtsTab.resetFocus()) return
        else if (name === "Savings" && savingsTab.resetFocus()) return
        else keyCatcher.forceActiveFocus()
    }

    function monthLabel() {
        return Qt.locale().standaloneMonthName(db.month, Locale.LongFormat) + " " + db.year
    }

    function handleGlobalKey(event) {
        if (event.key === Qt.Key_Escape) {
            root.close()
            event.accepted = true
        } else if (event.modifiers & Qt.ControlModifier) {
            if (event.key >= Qt.Key_1 && event.key <= Qt.Key_8) {
                root.activeTab = event.key - Qt.Key_1
                event.accepted = true
            } else if (event.key === Qt.Key_Left) {
                db.shiftMonth(-1)
                event.accepted = true
            } else if (event.key === Qt.Key_Right) {
                db.shiftMonth(1)
                event.accepted = true
            }
        }
    }

    KeyboardPanel {
        id: panel
        anchorItem: root.anchorItem
        owner: root.barIdentity
        bar: root.bar
        open: root.opened
        contentWidth: panel.fittedContentWidth(Style.space(690))
        contentHeight: panel.fittedContentHeight(Style.space(560))

        // Receives keys when no text field has focus.
        Item {
            id: keyCatcher
            focus: true
            Keys.onPressed: function(event) { root.handleGlobalKey(event) }
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: Style.space(14)
            spacing: Style.space(10)
            Keys.onPressed: function(event) { root.handleGlobalKey(event) }

            // Header: title + month switcher.
            RowLayout {
                Layout.fillWidth: true
                spacing: Style.spacing.controlGap

                Text {
                    text: "omawallet"
                    color: root.foreground
                    font.family: Style.font.family
                    font.pixelSize: Style.font.heading
                    font.bold: true
                    Layout.fillWidth: true
                }
                Button {
                    iconText: ""
                    tooltipText: "Previous month (Ctrl+←)"
                    foreground: root.foreground
                    onClicked: db.shiftMonth(-1)
                }
                Text {
                    text: root.monthLabel()
                    color: root.foreground
                    font.family: Style.font.family
                    font.pixelSize: Style.font.title
                    horizontalAlignment: Text.AlignHCenter
                    Layout.preferredWidth: Style.space(130)
                }
                Button {
                    iconText: ""
                    tooltipText: "Next month (Ctrl+→)"
                    foreground: root.foreground
                    onClicked: db.shiftMonth(1)
                }
                Button {
                    text: "Today"
                    visible: !db.isCurrentMonth
                    foreground: root.foreground
                    onClicked: db.resetMonth()
                }
            }

            Views.TabBar {
                Layout.fillWidth: true
                foreground: root.foreground
                options: root.tabNames.map(function(name, i) {
                    return { value: String(i), label: name, tooltip: "Ctrl+" + (i + 1) }
                })
                value: String(root.activeTab)
                onChanged: function(v) { root.activeTab = Number(v) }
            }

            StackLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                currentIndex: root.activeTab

                Views.AddTab {
                    id: addTab
                    db: db
                    toast: toast
                    foreground: root.foreground
                }
                Views.TransactionsTab {
                    db: db
                    toast: toast
                    foreground: root.foreground
                }
                Views.SummaryTab {
                    db: db
                    foreground: root.foreground
                    onNavigate: function(tab) { root.showTab(tab) }
                }
                Views.DebtsTab {
                    id: debtsTab
                    db: db
                    toast: toast
                    foreground: root.foreground
                }
                Views.RecurringTab {
                    db: db
                    toast: toast
                    foreground: root.foreground
                }
                Views.SavingsTab {
                    id: savingsTab
                    db: db
                    toast: toast
                    foreground: root.foreground
                }
                Views.ConvertTab {
                    id: convertTab
                    db: db
                    foreground: root.foreground
                }
                Views.SettingsTab {
                    id: settingsTab
                    db: db
                    toast: toast
                    foreground: root.foreground
                }
            }
        }

        Views.Toast {
            id: toast
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: Style.space(8)
            z: 10
        }
    }
}
