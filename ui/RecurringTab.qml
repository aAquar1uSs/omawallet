pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls as QQC
import QtQuick.Layouts
import qs.Commons
import qs.Ui

// Recurring payments (subscriptions, rent, salary…). The bar's primary data
// instance adds each occurrence to Transactions automatically on its date,
// catching up on days the computer was off; pausing stops that.
Item {
    id: root

    property QtObject db: null
    property var toast: null
    property color foreground: Color.foreground

    property bool formOpen: false
    property int editId: -1
    property string fType: "expense"
    property string fCurrency: ""
    property string fCategory: ""
    property string fFreq: "month"
    property int armedId: -1

    readonly property color muted: Qt.darker(root.foreground, 1.5)
    readonly property var monthly: root.db ? root.db.recurringMonthly() : null
    readonly property var categoryOptions: root.db
        ? root.db.categoriesOf(root.fType, false).map(function(c) { return { value: String(c.id), label: String(c.name) } })
        : []


    function syncCategory() {
        var ids = root.categoryOptions.map(function(o) { return o.value })
        if (ids.indexOf(root.fCategory) < 0) {
            var subs = root.db ? root.db.categoryIdByName(root.fType === "expense" ? "Subscriptions" : "Salary", root.fType) : -1
            root.fCategory = subs >= 0 && ids.indexOf(String(subs)) >= 0 ? String(subs) : (ids[0] || "")
        }
        categoryPicker.value = root.fCategory
    }
    onCategoryOptionsChanged: syncCategory()
    onFTypeChanged: {
        syncCategory()
        if (root.editId < 0) remindField.text = root.fType === "expense" ? "1" : "0"
    }

    function openNew() {
        root.editId = -1
        root.fType = "expense"
        root.fFreq = "month"
        root.fCurrency = root.db ? root.db.defaultCurrency : "USD"
        currencyPicker.value = root.fCurrency
        root.fCategory = ""
        root.syncCategory()
        nameField.text = ""
        amountField.text = ""
        everyField.text = "1"
        startField.text = root.db.today()
        endField.text = ""
        remindField.text = "1"
        root.formOpen = true
        Qt.callLater(function() { nameField.forceActiveFocus() })
    }

    function openEdit(r) {
        root.editId = Number(r.id)
        root.fType = r.type
        root.fFreq = r.freq
        root.fCurrency = r.currency
        currencyPicker.value = r.currency
        root.fCategory = r.categoryId === null || r.categoryId === undefined ? "" : String(r.categoryId)
        root.syncCategory()
        nameField.text = r.name
        amountField.text = root.db.amountText(r.amount)
        everyField.text = String(r.every)
        startField.text = r.nextDate
        endField.text = r.endDate || ""
        remindField.text = String(r.remindDays)
        root.formOpen = true
        Qt.callLater(function() { nameField.forceActiveFocus() })
    }

    function saveForm() {
        var amount = root.db.parseAmount(amountField.text, root.fCurrency)
        if (nameField.text.trim() === "") { root.toast.show("Give it a name, e.g. Netflix"); nameField.forceActiveFocus(); return }
        if (amount === "") { root.toast.show("Enter an amount (" + root.fCurrency + ": up to " + root.db.currencyDecimals(root.fCurrency) + " decimals)"); amountField.forceActiveFocus(); return }
        if (!root.db.isIsoDate(startField.text)) { root.toast.show("Date must be YYYY-MM-DD"); startField.forceActiveFocus(); return }
        var end = endField.text.trim()
        if (end !== "" && !root.db.isIsoDate(end)) { root.toast.show("End date must be YYYY-MM-DD or empty"); endField.forceActiveFocus(); return }
        var every = parseInt(everyField.text, 10)
        var remind = parseInt(remindField.text, 10)
        var f = {
            name: nameField.text, type: root.fType, amount: amount, currency: root.fCurrency,
            categoryId: root.fCategory === "" ? -1 : Number(root.fCategory), freq: root.fFreq,
            every: isNaN(every) ? 1 : Math.max(1, every), nextDate: startField.text, endDate: end,
            remindDays: isNaN(remind) ? 0 : Math.max(0, remind)
        }
        var ok = root.editId >= 0 ? root.db.updateRecurring(root.editId, f) : root.db.addRecurring(f)
        if (ok) root.formOpen = false
    }

    // How many past occurrences a start date in the past will add right away.
    readonly property int catchUp: {
        if (!root.formOpen || !root.db || !root.db.isIsoDate(startField.text)) return 0
        var t = root.db.today(), d = startField.text, n = 0
        var anchor = Number(startField.text.split("-")[2])
        var end = root.db.isIsoDate(endField.text) ? endField.text : ""
        while (d <= t && (!end || d <= end) && n < 60) {
            n++
            d = root.db.addPeriod(d, root.fFreq, Math.max(1, parseInt(everyField.text, 10) || 1), anchor)
        }
        return n
    }

    function nextLabel(r) {
        if (Number(r.active) !== 1) return r.endDate && r.nextDate > r.endDate ? "ended " + r.endDate : "paused"
        var n = root.db.daysUntil(r.nextDate)
        var when = n === 0 ? "today" : (n === 1 ? "tomorrow" : (n > 1 ? "in " + n + " days" : "due"))
        return "next " + r.nextDate + " · " + when
    }

    function arm(key) {
        if (root.armedId === key) { root.armedId = -1; disarm.stop(); return true }
        root.armedId = key
        disarm.restart()
        if (root.toast) root.toast.show("Click again to delete (past transactions stay)")
        return false
    }
    Timer { id: disarm; interval: 3000; onTriggered: root.armedId = -1 }

    component Caption: Text {
        color: root.muted
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: Style.space(8)

        RowLayout {
            Layout.fillWidth: true
            Text {
                Layout.fillWidth: true
                text: {
                    var m = root.monthly
                    if (!m || m.activeCount === 0) return "No active recurring payments"
                    var cur = root.db.mainCurrency
                    return "≈ −" + root.db.format(m.expense, cur) + " / month"
                        + (m.income > 0 ? "   ·   +" + root.db.format(m.income, cur) + " / month income" : "")
                }
                color: root.foreground
                font.family: Style.font.family
                font.pixelSize: Style.font.subtitle
                elide: Text.ElideRight
            }
            Button {
                text: "New"
                iconText: ""
                bordered: true
                visible: !root.formOpen
                foreground: root.foreground
                onClicked: root.openNew()
            }
        }

        // ---------------- new / edit form
        Rectangle {
            visible: root.formOpen
            Layout.fillWidth: true
            implicitHeight: form.implicitHeight + Style.space(20)
            radius: Style.cornerRadius
            color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.05)
            border.width: 1
            border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12)

            ColumnLayout {
                id: form
                anchors.fill: parent
                anchors.margins: Style.space(10)
                spacing: Style.space(8)

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.spacing.controlGap
                    ButtonGroup {
                        options: [{ value: "expense", label: "Expense" }, { value: "income", label: "Income" }]
                        value: root.fType
                        foreground: root.foreground
                        onChanged: function(v) { root.fType = v }
                    }
                    Item { Layout.fillWidth: true }
                    ButtonGroup {
                        options: [{ value: "week", label: "Weekly" }, { value: "month", label: "Monthly" }, { value: "year", label: "Yearly" }]
                        value: root.fFreq
                        foreground: root.foreground
                        onChanged: function(v) { root.fFreq = v }
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.spacing.controlGap
                    TextField {
                        id: nameField
                        Layout.fillWidth: true
                        placeholderText: root.fType === "expense" ? "Name, e.g. Netflix" : "Name, e.g. Salary"
                        foreground: root.foreground
                        onAccepted: root.saveForm()
                        KeyNavigation.tab: amountField
                    }
                    TextField {
                        id: amountField
                        Layout.preferredWidth: Style.space(120)
                        placeholderText: "Amount"
                        foreground: root.foreground
                        validator: RegularExpressionValidator { regularExpression: /[0-9 .,']{0,16}/ }
                        onAccepted: root.saveForm()
                        KeyNavigation.tab: startField
                    }
                    SearchableDropdown {
                        id: currencyPicker
                        showLabel: false
                        implicitWidth: Style.space(150)
                        placeholderText: "Code or name…"
                        options: root.db ? root.db.currencyPickerOptions : []
                        onChanged: function(v) { root.fCurrency = v }
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.spacing.controlGap
                    Dropdown {
                        id: categoryPicker
                        showLabel: false
                        Layout.fillWidth: true
                        options: root.categoryOptions
                        onChanged: function(v) { root.fCategory = v }
                    }
                    Caption { text: "every" }
                    TextField {
                        id: everyField
                        Layout.preferredWidth: Style.space(44)
                        horizontalAlignment: TextInput.AlignHCenter
                        foreground: root.foreground
                        validator: IntValidator { bottom: 1; top: 99 }
                        KeyNavigation.tab: startField
                    }
                    Caption { text: root.fFreq === "week" ? "week(s)" : (root.fFreq === "month" ? "month(s)" : "year(s)") }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.spacing.controlGap
                    Caption { text: root.editId >= 0 ? "Next" : "First" }
                    TextField {
                        id: startField
                        Layout.preferredWidth: Style.space(120)
                        placeholderText: "YYYY-MM-DD"
                        foreground: root.foreground
                        onAccepted: root.saveForm()
                        KeyNavigation.tab: endField
                    }
                    Caption { text: "until" }
                    TextField {
                        id: endField
                        Layout.preferredWidth: Style.space(120)
                        placeholderText: "no end"
                        foreground: root.foreground
                        onAccepted: root.saveForm()
                        KeyNavigation.tab: remindField
                    }
                    Item { Layout.fillWidth: true }
                    Caption { text: "remind" }
                    TextField {
                        id: remindField
                        Layout.preferredWidth: Style.space(44)
                        horizontalAlignment: TextInput.AlignHCenter
                        foreground: root.foreground
                        validator: IntValidator { bottom: 0; top: 60 }
                        onAccepted: root.saveForm()
                        KeyNavigation.tab: nameField
                    }
                    Caption { text: "days before (0 = off)" }
                }
                RowLayout {
                    Layout.fillWidth: true
                    Caption {
                        Layout.fillWidth: true
                        wrapMode: Text.WordWrap
                        text: root.catchUp > 0
                            ? "The date is in the past: " + root.catchUp + (root.catchUp === 1 ? " payment" : " payments") + " up to today will be added right away."
                            : "Added to Transactions automatically on each date."
                        color: root.catchUp > 0 && root.db ? root.db.expenseColor : root.muted
                    }
                    Button { text: "Cancel"; bordered: true; foreground: root.foreground; onClicked: root.formOpen = false }
                    Button {
                        text: root.editId >= 0 ? "Save changes" : "Add"
                        iconText: ""
                        bordered: true
                        selected: true
                        foreground: root.foreground
                        onClicked: root.saveForm()
                    }
                }
            }
        }

        // ---------------- list
        ListView {
            id: list
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: Style.space(6)
            model: root.db ? root.db.recurring : []
            boundsBehavior: Flickable.StopAtBounds
            QQC.ScrollBar.vertical: QQC.ScrollBar { policy: QQC.ScrollBar.AsNeeded }

            delegate: RowLayout {
                id: row
                required property var modelData
                readonly property bool active: Number(modelData.active) === 1
                width: list.width - Style.space(10)
                spacing: Style.spacing.controlGap
                opacity: active ? 1 : 0.55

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
                        text: row.modelData.name + (row.modelData.category ? "  ·  " + row.modelData.category : "")
                        color: root.foreground
                        font.family: Style.font.family
                        font.pixelSize: Style.font.body
                        elide: Text.ElideRight
                    }
                    Caption {
                        Layout.fillWidth: true
                        text: root.db.scheduleText(row.modelData) + "  ·  " + root.nextLabel(row.modelData)
                            + (Number(row.modelData.remindDays) > 0 ? "  ·  remind " + row.modelData.remindDays + "d" : "")
                        elide: Text.ElideRight
                    }
                }
                Text {
                    text: (row.modelData.type === "income" ? "+" : "−") + root.db.format(row.modelData.amount, row.modelData.currency)
                    color: row.modelData.type === "income" ? root.db.incomeColor : root.foreground
                    font.family: Style.font.family
                    font.pixelSize: Style.font.body
                    font.bold: true
                }
                Button {
                    iconText: row.active ? "" : ""
                    tooltipText: row.active ? "Pause" : "Resume (continues from the next date, no catch-up)"
                    foreground: root.foreground
                    onClicked: root.db.setRecurringActive(row.modelData, !row.active)
                }
                Button {
                    iconText: ""
                    tooltipText: "Edit"
                    foreground: root.foreground
                    onClicked: root.openEdit(row.modelData)
                }
                Button {
                    iconText: root.armedId === row.modelData.id ? "" : ""
                    tooltipText: "Delete (past transactions stay)"
                    foreground: root.armedId === row.modelData.id ? Color.urgent : Qt.darker(root.foreground, 1.4)
                    onClicked: if (root.arm(row.modelData.id)) root.db.deleteRecurring(row.modelData.id)
                }
            }

            Text {
                anchors.centerIn: parent
                visible: list.count === 0 && !root.formOpen
                text: "No recurring payments. Add subscriptions, rent or salary with “New”."
                color: Qt.darker(root.foreground, 1.6)
                font.family: Style.font.family
                font.pixelSize: Style.font.body
            }
        }
    }
}
