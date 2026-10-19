pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls as QQC
import QtQuick.Layouts
import qs.Commons
import qs.Ui

// Debts: what I owe and what others owe me.
//
// A debt never touches Transactions or the statistics by itself. Money only
// moves when the user presses Pay and then explicitly confirms the payment
// on the confirmation card (full or partial); that single confirmation
// writes the payment and its transaction together.
Item {
    id: root

    property QtObject db: null
    property var toast: null
    property color foreground: Color.foreground

    // ---- form state (new / edit)
    property bool formOpen: false
    property int editId: -1
    property string fDirection: "owe"
    property string fCurrency: ""

    // ---- confirmation state
    property int payId: -1
    readonly property var payDebt: root.findDebt(root.payId)
    readonly property string payValue: root.db && root.payDebt ? root.db.parseAmount(payAmount.text, root.payDebt.currency) : ""
    readonly property string payRemaining: root.db && root.payDebt ? root.db.debtRemaining(root.payDebt) : "0"
    readonly property bool payTooMuch: root.payValue !== "" && root.db.amountCmp(root.payValue, root.payRemaining) > 0
    // Where money owed to you goes: "income" (a transaction), "savings" or "goal:<id>".
    property string payDest: "income"
    readonly property bool payToSavings: root.payDebt !== null && root.payDebt.direction === "owed" && root.payDest !== "income"
    readonly property var payDestOptions: {
        var out = [{ value: "income", label: "Income (adds a transaction)" }, { value: "savings", label: "Savings (no transaction)" }]
        var goals = root.db && root.payDebt ? root.db.goals : []
        for (var i = 0; i < goals.length; ++i)
            if (goals[i].currency === root.payDebt.currency)                 // moves are in the goal's currency
                out.push({ value: "goal:" + goals[i].id, label: "Goal: " + goals[i].name })
        return out
    }
    function destLabel(v) {
        var o = root.payDestOptions
        for (var i = 0; i < o.length; ++i) if (o[i].value === v) return o[i].label
        return ""
    }

    property bool showSettled: false
    property var expanded: ({})            // debt id → history visible
    property int armedId: -1               // two-click delete (debts: id, payments: -id - 1)

    readonly property var totals: root.db ? root.db.debtTotals() : null
    readonly property color muted: Qt.darker(root.foreground, 1.5)

    function findDebt(id) {
        var list = root.db ? root.db.debts : []
        for (var i = 0; i < list.length; ++i) if (Number(list[i].id) === Number(id)) return list[i]
        return null
    }
    function money(amount, cur) { return root.db ? root.db.format(amount, cur) : "" }
    function isOpen(d) { return root.db.amountPositive(root.db.debtRemaining(d)) }

    // Rows: open "You owe", open "Owed to you", then settled (when expanded).
    readonly property var rows: {
        var list = root.db ? root.db.debts : []
        var owe = [], owed = [], settled = []
        for (var i = 0; i < list.length; ++i) {
            var d = list[i]
            if (!root.isOpen(d)) settled.push(d)
            else if (d.direction === "owed") owed.push(d)
            else owe.push(d)
        }
        function tag(arr, group) { return arr.map(function(d) { return { debt: d, group: group } }) }
        var out = tag(owe, "You owe").concat(tag(owed, "Owed to you"))
        if (settled.length > 0) out.push({ debt: null, group: "Settled (" + settled.length + ")", toggle: true })
        if (root.showSettled) out = out.concat(tag(settled, "Settled"))
        return out
    }

    // ------------------------------------------------------------------ form
    function openNew() {
        root.payId = -1
        root.editId = -1
        root.fDirection = "owe"
        root.fCurrency = root.db ? root.db.defaultCurrency : "USD"
        currencyPicker.value = root.fCurrency
        personField.text = ""
        amountField.text = ""
        dueField.text = ""
        remindField.text = "3"
        noteField.text = ""
        root.formOpen = true
        Qt.callLater(function() { personField.forceActiveFocus() })
    }

    function openEdit(d) {
        root.payId = -1
        root.editId = Number(d.id)
        root.fDirection = d.direction
        root.fCurrency = d.currency
        currencyPicker.value = d.currency
        personField.text = d.person
        amountField.text = root.db.amountText(d.amount)
        dueField.text = d.dueDate || ""
        remindField.text = String(d.remindDays)
        noteField.text = d.note || ""
        root.formOpen = true
        Qt.callLater(function() { personField.forceActiveFocus() })
    }

    function saveForm() {
        var amount = root.db.parseAmount(amountField.text, root.fCurrency)
        if (personField.text.trim() === "") { root.toast.show("Who is it with?"); personField.forceActiveFocus(); return }
        if (amount === "") { root.toast.show("Enter an amount, e.g. 2000"); amountField.forceActiveFocus(); return }
        var due = dueField.text.trim()
        if (due !== "" && !root.db.isIsoDate(due)) { root.toast.show("Due date must be YYYY-MM-DD or empty"); dueField.forceActiveFocus(); return }
        var remind = parseInt(remindField.text, 10)
        var f = {
            direction: root.fDirection, person: personField.text, amount: amount, currency: root.fCurrency,
            dueDate: due, remindDays: isNaN(remind) ? 3 : Math.max(0, remind), note: noteField.text,
            startDate: root.editId >= 0 && root.findDebt(root.editId) ? root.findDebt(root.editId).startDate : root.db.today()
        }
        var ok = root.editId >= 0 ? root.db.updateDebt(root.editId, f) : root.db.addDebt(f)
        if (ok) root.formOpen = false
    }

    function shiftDue(days, months) {
        var base = root.db.isIsoDate(dueField.text) ? dueField.text : root.db.today()
        dueField.text = months > 0 ? root.db.addPeriod(base, "month", months, 0) : root.db.addDays(base, days)
    }

    // ------------------------------------------------------------------ confirmation
    // Opens the card only; nothing is recorded until confirmPayment().
    function startPayment(id) {
        var d = root.findDebt(id)
        if (!d || !root.isOpen(d)) {
            if (root.toast) root.toast.show(d ? "That debt is already settled" : "Debt not found")
            return false
        }
        root.formOpen = false
        root.payId = Number(id)
        payAmount.text = root.db.amountText(root.db.debtRemaining(d))
        payDate.text = root.db.today()
        payNote.text = ""
        root.payDest = "income"
        payDestPicker.value = "income"
        Qt.callLater(function() { payAmount.forceActiveFocus(); payAmount.selectAll() })
        return true
    }

    function confirmPayment() {
        var d = root.payDebt
        if (!d) return
        var rem = root.payRemaining
        if (root.payValue === "") { root.toast.show("Enter the amount paid"); return }
        if (root.payTooMuch) { root.toast.show("That's more than the " + root.money(rem, d.currency) + " left"); return }
        if (!root.db.isIsoDate(payDate.text)) { root.toast.show("Date must be YYYY-MM-DD"); return }
        var settles = root.db.amountCmp(root.payValue, rem) === 0
        var dest = root.payToSavings ? root.payDest : "income"
        var where = dest === "income" ? "" : " · " + (dest === "savings" ? "added to savings" : "put into " + root.destLabel(dest).replace(/^Goal: /, ""))
        root.db.confirmDebtPayment(d.id, root.payValue, payDate.text, payNote.text, function(ok) {
            if (!ok) return
            root.toast.show((settles ? "Payment recorded · debt settled" : "Payment recorded") + where)
        }, dest)
        root.payId = -1
    }

    // Called by the panel after it maps/switches tabs: keep focus in an open
    // card. Returns false when there's nothing to focus.
    function resetFocus() {
        if (root.payDebt) { payAmount.forceActiveFocus(); payAmount.selectAll(); return true }
        if (root.formOpen) { personField.forceActiveFocus(); return true }
        return false
    }

    function arm(key) {
        if (root.armedId === key) { root.armedId = -1; disarm.stop(); return true }
        root.armedId = key
        disarm.restart()
        if (root.toast) root.toast.show("Click again to delete")
        return false
    }
    Timer { id: disarm; interval: 3000; onTriggered: root.armedId = -1 }

    // ------------------------------------------------------------------ view
    component Card: Rectangle {
        default property alias content: cardColumn.data
        Layout.fillWidth: true
        implicitHeight: cardColumn.implicitHeight + Style.space(20)
        radius: Style.cornerRadius
        color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.05)
        border.width: 1
        border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12)
        ColumnLayout {
            id: cardColumn
            anchors.fill: parent
            anchors.margins: Style.space(10)
            spacing: Style.space(8)
        }
    }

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
                    var t = root.totals
                    if (!t || t.openCount === 0) return "No open debts"
                    var cur = root.db.mainCurrency
                    return "You owe ≈ " + root.db.format(t.owe, cur) + "   ·   Owed to you ≈ " + root.db.format(t.owed, cur)
                }
                color: root.foreground
                font.family: Style.font.family
                font.pixelSize: Style.font.subtitle
                elide: Text.ElideRight
            }
            Button {
                text: "New debt"
                iconText: ""
                bordered: true
                visible: !root.formOpen && root.payId < 0
                foreground: root.foreground
                onClicked: root.openNew()
            }
        }

        // ---------------- new / edit form
        Card {
            visible: root.formOpen
            ButtonGroup {
                options: [{ value: "owe", label: "I owe" }, { value: "owed", label: "Owed to me" }]
                value: root.fDirection
                foreground: root.foreground
                onChanged: function(v) { root.fDirection = v }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Style.spacing.controlGap
                TextField {
                    id: personField
                    Layout.fillWidth: true
                    placeholderText: root.fDirection === "owe" ? "Who you owe" : "Who owes you"
                    foreground: root.foreground
                    onAccepted: root.saveForm()
                    KeyNavigation.tab: amountField
                }
                TextField {
                    id: amountField
                    Layout.preferredWidth: Style.space(130)
                    placeholderText: "Amount"
                    foreground: root.foreground
                    validator: RegularExpressionValidator { regularExpression: /[0-9 .,']{0,16}/ }
                    onAccepted: root.saveForm()
                    KeyNavigation.tab: dueField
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
                TextField {
                    id: dueField
                    Layout.preferredWidth: Style.space(130)
                    placeholderText: "Due YYYY-MM-DD"
                    foreground: root.foreground
                    onAccepted: root.saveForm()
                    KeyNavigation.tab: remindField
                }
                Button { text: "+1 week"; bordered: true; foreground: root.foreground; onClicked: root.shiftDue(7, 0) }
                Button { text: "+1 month"; bordered: true; foreground: root.foreground; onClicked: root.shiftDue(0, 1) }
                Button { text: "No due date"; bordered: true; foreground: root.foreground; onClicked: dueField.text = "" }
                Item { Layout.fillWidth: true }
                Caption { text: "remind" }
                TextField {
                    id: remindField
                    Layout.preferredWidth: Style.space(48)
                    horizontalAlignment: TextInput.AlignHCenter
                    foreground: root.foreground
                    validator: IntValidator { bottom: 0; top: 365 }
                    onAccepted: root.saveForm()
                    KeyNavigation.tab: noteField
                }
                Caption { text: "days before" }
            }
            TextField {
                id: noteField
                Layout.fillWidth: true
                placeholderText: "Note (optional)"
                foreground: root.foreground
                onAccepted: root.saveForm()
                KeyNavigation.tab: personField
            }
            RowLayout {
                Layout.fillWidth: true
                Caption {
                    Layout.fillWidth: true
                    text: "Saving a debt doesn't add a transaction. Payments are added only when you confirm them."
                    wrapMode: Text.WordWrap
                }
                Button { text: "Cancel"; bordered: true; foreground: root.foreground; onClicked: root.formOpen = false }
                Button {
                    text: root.editId >= 0 ? "Save changes" : "Add debt"
                    iconText: ""
                    bordered: true
                    selected: true
                    foreground: root.foreground
                    onClicked: root.saveForm()
                }
            }
        }

        // ---------------- payment confirmation (the only path into Transactions)
        Card {
            visible: root.payDebt !== null
            Text {
                Layout.fillWidth: true
                text: !root.payDebt ? "" : (root.payDebt.direction === "owe"
                    ? "Confirm you paid " + root.payDebt.person
                    : "Confirm " + root.payDebt.person + " paid you")
                color: root.foreground
                font.family: Style.font.family
                font.pixelSize: Style.font.title
                font.bold: true
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Style.spacing.controlGap
                TextField {
                    id: payAmount
                    Layout.preferredWidth: Style.space(160)
                    foreground: root.foreground
                    font.pixelSize: Style.font.heading
                    validator: RegularExpressionValidator { regularExpression: /[0-9 .,']{0,16}/ }
                    onAccepted: root.confirmPayment()   // Enter = Confirm (still on the card)
                    KeyNavigation.tab: payDate
                }
                Caption { text: root.payDebt ? root.payDebt.currency : "" }
                Button {
                    text: "All"
                    bordered: true
                    foreground: root.foreground
                    onClicked: if (root.payDebt) payAmount.text = root.db.amountText(root.payRemaining)
                }
                Button {
                    text: "Half"
                    bordered: true
                    foreground: root.foreground
                    onClicked: if (root.payDebt) payAmount.text = root.db.amountText(root.db.amountHalf(root.payRemaining, root.payDebt.currency))
                }
                TextField {
                    id: payDate
                    Layout.preferredWidth: Style.space(120)
                    placeholderText: "YYYY-MM-DD"
                    foreground: root.foreground
                    onAccepted: root.confirmPayment()   // Enter = Confirm (still on the card)
                    KeyNavigation.tab: payNote
                }
                TextField {
                    id: payNote
                    Layout.fillWidth: true
                    placeholderText: "Note (optional)"
                    foreground: root.foreground
                    onAccepted: root.confirmPayment()   // Enter = Confirm (still on the card)
                    KeyNavigation.tab: payAmount
                }
            }
            RowLayout {
                visible: root.payDebt !== null && root.payDebt.direction === "owed"
                Layout.fillWidth: true
                spacing: Style.spacing.controlGap
                Caption { text: "Goes to" }
                Dropdown {
                    id: payDestPicker
                    showLabel: false
                    implicitWidth: Style.space(260)
                    value: "income"
                    options: root.payDestOptions
                    foreground: root.foreground
                    onChanged: function(v) { root.payDest = v }
                }
                Item { Layout.fillWidth: true }
            }
            Text {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                text: {
                    var d = root.payDebt
                    if (!d) return ""
                    var rem = root.payRemaining
                    if (root.payValue === "") return "Enter the amount that was paid."
                    if (root.payTooMuch) return "That's more than the " + root.money(rem, d.currency) + " left on this debt."
                    var what = d.direction === "owe" ? "an expense" : "income"
                    var after = root.db.amountSub(rem, root.payValue)
                    var left = !root.db.amountPositive(after) ? "the debt will be settled." : root.money(after, d.currency) + " will remain."
                    if (root.payToSavings)
                        return root.money(root.payValue, d.currency) + " goes straight to "
                            + (root.payDest === "savings" ? "your savings" : "the goal " + root.destLabel(root.payDest).replace(/^Goal: /, ""))
                            + ": no transaction, this month's income stays the same, Total savings grows · " + left
                    return "This adds " + what + " of " + root.money(root.payValue, d.currency) + " (category Debt) to Transactions and statistics · " + left
                }
                color: root.payTooMuch ? root.db.expenseColor : root.muted
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
            }
            RowLayout {
                Layout.fillWidth: true
                Item { Layout.fillWidth: true }
                Button { text: "Cancel"; bordered: true; foreground: root.foreground; onClicked: root.payId = -1 }
                Button {
                    text: "Confirm payment"
                    iconText: ""
                    bordered: true
                    selected: true
                    foreground: root.foreground
                    onClicked: root.confirmPayment()
                }
            }
        }

        // ---------------- list
        ListView {
            id: list
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: Style.space(4)
            model: root.rows
            boundsBehavior: Flickable.StopAtBounds
            QQC.ScrollBar.vertical: QQC.ScrollBar { policy: QQC.ScrollBar.AsNeeded }

            delegate: Item {
                id: row
                required property var modelData
                required property int index
                readonly property var debt: modelData.debt
                readonly property bool newGroup: index === 0 || root.rows[index - 1].group !== modelData.group
                readonly property string remaining: debt ? root.db.debtRemaining(debt) : "0"
                readonly property bool settled: debt !== null && !root.db.amountPositive(remaining)
                readonly property bool overdue: debt !== null && !settled && !!debt.dueDate && root.db.daysUntil(debt.dueDate) < 0
                readonly property bool open: debt !== null && root.expanded[debt.id] === true

                width: list.width - Style.space(10)
                height: body.implicitHeight

                ColumnLayout {
                    id: body
                    width: parent.width
                    spacing: Style.space(4)

                    // Group header (also the Settled toggle row)
                    Text {
                        visible: row.newGroup && !row.modelData.toggle && row.modelData.group !== "Settled"
                        Layout.topMargin: row.index === 0 ? 0 : Style.space(6)
                        text: row.modelData.group
                        color: Qt.darker(root.foreground, 1.4)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        font.bold: true
                    }
                    Text {
                        visible: row.modelData.toggle === true
                        Layout.topMargin: Style.space(6)
                        text: (root.showSettled ? "  " : "  ") + row.modelData.group
                        color: Qt.darker(root.foreground, 1.4)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        font.bold: true
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.showSettled = !root.showSettled
                        }
                    }

                    RowLayout {
                        visible: row.debt !== null
                        Layout.fillWidth: true
                        spacing: Style.spacing.controlGap
                        opacity: row.settled ? 0.55 : 1

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: Style.space(2)
                            RowLayout {
                                Layout.fillWidth: true
                                Text {
                                    Layout.fillWidth: true
                                    text: row.debt ? row.debt.person + (row.debt.note ? "  ·  " + row.debt.note : "") : ""
                                    color: root.foreground
                                    font.family: Style.font.family
                                    font.pixelSize: Style.font.body
                                    elide: Text.ElideRight
                                }
                                Text {
                                    text: !row.debt ? "" : (row.settled ? "settled"
                                        : (row.debt.dueDate ? root.db.dueLabel(row.debt.dueDate) + " · " + row.debt.dueDate : "no due date"))
                                    color: row.overdue ? root.db.expenseColor : root.muted
                                    font.family: Style.font.family
                                    font.pixelSize: Style.font.caption
                                    font.bold: row.overdue
                                }
                            }
                            // Repaid share
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: Style.space(4)
                                radius: height / 2
                                color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.10)
                                Rectangle {
                                    width: row.debt ? parent.width * Math.min(1, Number(row.debt.paid) / Math.max(Number(row.debt.amount), 1e-18)) : 0
                                    height: parent.height
                                    radius: parent.radius
                                    color: row.debt && row.debt.direction === "owed" ? root.db.incomeColor : root.db.expenseColor
                                }
                            }
                            Caption {
                                text: row.debt ? root.money(row.remaining, row.debt.currency) + " left of " + root.money(row.debt.amount, row.debt.currency)
                                    + (row.debt.payments.length > 0 ? "  ·  " + row.debt.payments.length + (row.debt.payments.length === 1 ? " payment" : " payments") : "") : ""
                            }
                        }
                        Button {
                            visible: !row.settled
                            text: row.debt && row.debt.direction === "owed" ? "Got paid" : "Pay"
                            bordered: true
                            foreground: root.foreground
                            onClicked: root.startPayment(row.debt.id)
                        }
                        Button {
                            iconText: row.open ? "" : ""
                            tooltipText: "Payment history"
                            foreground: root.foreground
                            onClicked: {
                                var e = root.expanded
                                e[row.debt.id] = !row.open
                                root.expanded = e
                            }
                        }
                        Button {
                            iconText: ""
                            tooltipText: "Edit"
                            foreground: root.foreground
                            onClicked: root.openEdit(row.debt)
                        }
                        Button {
                            iconText: root.armedId === (row.debt ? row.debt.id : -999) ? "" : ""
                            tooltipText: "Delete debt (and its recorded payments)"
                            foreground: root.armedId === (row.debt ? row.debt.id : -999) ? Color.urgent : Qt.darker(root.foreground, 1.4)
                            onClicked: if (root.arm(row.debt.id)) root.db.deleteDebt(row.debt.id)
                        }
                    }

                    // Payment history
                    Repeater {
                        model: row.open && row.debt ? row.debt.payments : []
                        delegate: RowLayout {
                            id: pay
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.leftMargin: Style.space(14)
                            Caption { text: pay.modelData.date; Layout.preferredWidth: Style.space(90) }
                            Caption {
                                Layout.fillWidth: true
                                text: root.money(pay.modelData.amount, row.debt.currency)
                                    + (Number(pay.modelData.toSavings) === 1
                                        ? "  ·  → " + (pay.modelData.goalName ? pay.modelData.goalName : "savings") : "")
                                    + (pay.modelData.note ? "  ·  " + pay.modelData.note : "")
                                color: root.foreground
                                elide: Text.ElideRight
                            }
                            Button {
                                readonly property int key: -Number(pay.modelData.id) - 1
                                iconText: root.armedId === key ? "" : ""
                                tooltipText: Number(pay.modelData.toSavings) === 1
                                    ? "Delete payment (also takes it back out of savings)" : "Delete payment (also removes its transaction)"
                                foreground: root.armedId === key ? Color.urgent : Qt.darker(root.foreground, 1.4)
                                onClicked: if (root.arm(key)) root.db.deleteDebtPayment(pay.modelData.id)
                            }
                        }
                    }
                    Caption {
                        visible: row.open && row.debt !== null && row.debt.payments.length === 0
                        Layout.leftMargin: Style.space(14)
                        text: "No payments confirmed yet"
                    }
                }
            }

            Text {
                anchors.centerIn: parent
                visible: list.count === 0 && !root.formOpen
                text: "No debts. Use “New debt” to track money you owe or are owed."
                color: Qt.darker(root.foreground, 1.6)
                font.family: Style.font.family
                font.pixelSize: Style.font.body
            }
        }
    }
}
