pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls as QQC
import QtQuick.Layouts
import qs.Commons
import qs.Ui
import "charts" as Charts

// Savings: the user decides how much to save each month (a fixed amount or a
// share of income) and keeps goals (pots) with targets and deadlines.
//
// Overview: this month's savings against the target, what's left to spend,
// money in goals and the last 12 months as a chart.
// Goals: put money in / take it out. Moving money into a goal is a transfer,
// not spending — it never adds a transaction or changes the statistics.
Item {
    id: root

    property QtObject db: null
    property var toast: null
    property color foreground: Color.foreground

    property string section: "overview"            // overview | goals

    readonly property string main: root.db ? root.db.mainCurrency : ""
    readonly property var status: root.db ? root.db.savingsStatus() : null
    readonly property var history: root.db ? root.db.savingsHistory() : []
    readonly property var stats: root.db ? root.db.savingsStats(root.history) : null
    readonly property var target: root.db ? root.db.savingsTarget : null
    readonly property var total: root.db ? root.db.totalSavings() : null
    readonly property var existing: root.db ? root.db.existingSavings : null
    readonly property color muted: Qt.darker(root.foreground, 1.5)

    function money(v, opts) { return root.db ? root.db.format(v, root.main, opts) : "" }
    function goalMoney(v, g) { return root.db ? root.db.format(v, g.currency) : "" }
    function monthName(m, long) { return Qt.locale().standaloneMonthName(m, long ? Locale.LongFormat : Locale.ShortFormat) }
    function targetText() {
        var t = root.target
        if (!t) return ""
        return t.mode === "percent" ? t.value + "% of income" : root.db.format(t.value, t.currency) + " a month"
    }

    // ---- target editor
    property bool targetOpen: false
    property string tMode: "amount"

    function openTarget() {
        var t = root.target
        root.tMode = t ? t.mode : "amount"
        targetField.text = t ? String(t.value) : ""
        root.targetOpen = true
        Qt.callLater(function() { targetField.forceActiveFocus(); targetField.selectAll() })
    }
    function saveTarget() {
        var v
        if (root.tMode === "percent") {
            v = parseInt(targetField.text, 10)
            if (isNaN(v) || v < 1 || v > 100) { root.toast.show("Enter a share between 1 and 100%"); return }
        } else {
            v = root.db.parseAmount(targetField.text, root.main)
            if (v === "") { root.toast.show("Enter how much to save, e.g. 5000"); return }
        }
        if (root.db.setSavingsTarget(root.tMode, v)) root.targetOpen = false
    }

    // ---- existing savings editor
    property bool existingOpen: false
    property string eCurrency: ""

    function openExisting() {
        var e = root.db.existingSavings
        root.eCurrency = e ? e.currency : root.main
        existingCurrency.value = root.eCurrency
        existingField.text = e ? root.db.amountText(e.amount) : ""
        existingDate.text = e ? e.date : root.db.today()
        root.existingOpen = true
        Qt.callLater(function() { existingField.forceActiveFocus(); existingField.selectAll() })
    }
    function saveExisting() {
        var v = root.db.parseAmount(existingField.text, root.eCurrency)
        if (v === "") { root.toast.show("Enter how much you already have, e.g. 50000"); existingField.forceActiveFocus(); return }
        if (!root.db.isIsoDate(existingDate.text)) { root.toast.show("Date must be YYYY-MM-DD"); existingDate.forceActiveFocus(); return }
        if (root.db.setExistingSavings(v, root.eCurrency, existingDate.text)) root.existingOpen = false
    }

    // ---- goal form (new / edit)
    property bool formOpen: false
    property int editId: -1
    property string fCurrency: ""
    property string fColor: ""
    readonly property var editGoal: root.db && root.editId >= 0 ? root.db.findGoal(root.editId) : null
    readonly property bool currencyLocked: root.editGoal !== null && root.editGoal.moves.length > 0

    function openNew() {
        root.moveId = -1
        root.editId = -1
        root.fCurrency = root.main
        currencyPicker.value = root.fCurrency
        var p = root.db.palette()
        root.fColor = p[(root.db.goals.length + 1) % p.length]
        nameField.text = ""
        goalTargetField.text = ""
        openingField.text = ""
        deadlineField.text = ""
        root.formOpen = true
        Qt.callLater(function() { nameField.forceActiveFocus() })
    }
    function openEdit(g) {
        root.moveId = -1
        root.editId = Number(g.id)
        root.fCurrency = g.currency
        currencyPicker.value = g.currency
        root.fColor = g.color
        nameField.text = g.name
        goalTargetField.text = root.db.amountText(g.target)
        var opening = root.db.goalOpening(g)
        openingField.text = opening === "0" ? "" : root.db.amountText(opening)
        deadlineField.text = g.deadline || ""
        root.formOpen = true
        Qt.callLater(function() { nameField.forceActiveFocus() })
    }
    function saveForm() {
        var amount = root.db.parseAmount(goalTargetField.text, root.fCurrency)
        if (nameField.text.trim() === "") { root.toast.show("What are you saving for?"); nameField.forceActiveFocus(); return }
        if (amount === "") { root.toast.show("Enter the target, e.g. 40000"); goalTargetField.forceActiveFocus(); return }
        var opening = openingField.text.trim() === "" ? "" : root.db.parseAmount(openingField.text, root.fCurrency)
        if (openingField.text.trim() !== "" && opening === "") {
            root.toast.show("Already saved: enter an amount or leave it empty"); openingField.forceActiveFocus(); return
        }
        var dl = deadlineField.text.trim()
        if (dl !== "" && !root.db.isIsoDate(dl)) { root.toast.show("Deadline must be YYYY-MM-DD or empty"); deadlineField.forceActiveFocus(); return }
        var f = { name: nameField.text, target: amount, currency: root.fCurrency, deadline: dl, color: root.fColor, opening: opening }
        var ok = root.editId >= 0 ? root.db.updateGoal(root.editId, f) : root.db.addGoal(f)
        if (ok) root.formOpen = false
    }
    function shiftDeadline(months) {
        var base = root.db.isIsoDate(deadlineField.text) ? deadlineField.text : root.db.today()
        deadlineField.text = root.db.addPeriod(base, "month", months, 0)
    }

    // ---- put in / take out
    property int moveId: -1
    property string moveDir: "in"
    readonly property var moveGoal: root.db && root.moveId >= 0 ? root.db.findGoal(root.moveId) : null
    readonly property var moveProgress: root.moveGoal ? root.db.goalProgress(root.moveGoal) : null
    readonly property string moveValue: root.moveGoal ? root.db.parseAmount(moveAmount.text, root.moveGoal.currency) : ""
    readonly property bool moveTooMuch: root.moveDir === "out" && root.moveValue !== "" && root.moveProgress !== null
        && root.db.amountCmp(root.moveValue, root.moveProgress.saved) > 0

    function startMove(g, dir) {
        root.formOpen = false
        root.moveId = Number(g.id)
        root.moveDir = dir
        var p = root.db.goalProgress(g)
        var need = root.db.goalMonthlyNeeded(g)
        moveAmount.text = dir === "out" ? root.db.amountText(p.saved)
            : (need ? root.db.amountString(Math.min(need.perMonth, Number(p.remaining)), g.currency) : "")
        moveDate.text = root.db.today()
        moveNote.text = ""
        Qt.callLater(function() { moveAmount.forceActiveFocus(); moveAmount.selectAll() })
    }
    function confirmMove() {
        var g = root.moveGoal
        if (!g) return
        if (root.moveValue === "") { root.toast.show("Enter an amount"); return }
        if (root.moveTooMuch) { root.toast.show("Only " + root.goalMoney(root.moveProgress.saved, g) + " is in this goal"); return }
        if (!root.db.isIsoDate(moveDate.text)) { root.toast.show("Date must be YYYY-MM-DD"); return }
        var dir = root.moveDir, value = root.moveValue
        var reaches = dir === "in" && !root.moveProgress.reached && root.db.amountCmp(value, root.moveProgress.remaining) >= 0
        root.db.moveGoal(g.id, dir, value, moveDate.text, moveNote.text, function(ok) {
            if (!ok) return
            root.toast.show(reaches ? "Goal reached: " + g.name + "!" : (dir === "in" ? "Put aside" : "Taken out"))
        })
        root.moveId = -1
    }

    // Called by the panel after switching tabs: keep focus in an open card.
    function resetFocus() {
        if (root.moveGoal) { moveAmount.forceActiveFocus(); return true }
        if (root.formOpen) { nameField.forceActiveFocus(); return true }
        if (root.targetOpen) { targetField.forceActiveFocus(); return true }
        if (root.existingOpen) { existingField.forceActiveFocus(); return true }
        return false
    }

    property var expanded: ({})                    // goal id → history visible
    property int armedId: -1                       // two-click delete (goals: id, moves: -id - 1)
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

    component StatCard: Rectangle {
        id: card
        property string title: ""
        property string value: ""
        property string caption: ""
        property color valueColor: root.foreground
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.preferredWidth: 1                   // equal widths
        implicitHeight: statColumn.implicitHeight + Style.space(16)
        radius: Style.cornerRadius
        color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.05)
        border.width: 1
        border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.10)
        Column {
            id: statColumn
            anchors.fill: parent
            anchors.margins: Style.space(8)
            spacing: Style.space(2)
            Text {
                width: parent.width
                text: card.title
                color: root.muted
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                elide: Text.ElideRight
            }
            Text {
                width: parent.width
                text: card.value
                color: card.valueColor
                font.family: Style.font.family
                font.pixelSize: Style.font.heading
                font.bold: true
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: Style.font.body
            }
            Text {
                width: parent.width
                visible: card.caption !== ""
                text: card.caption
                color: root.muted
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                elide: Text.ElideRight
            }
        }
    }

    component ProgressBar: Rectangle {
        property real fraction: 0
        property color fill: root.db ? root.db.incomeColor : Color.accent
        Layout.fillWidth: true
        Layout.preferredHeight: Style.space(6)
        radius: height / 2
        color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.10)
        Rectangle {
            width: parent.width * Math.max(0, Math.min(1, parent.fraction))
            height: parent.height
            radius: parent.radius
            color: parent.fill
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: Style.space(8)

        ButtonGroup {
            options: [
                { value: "overview", label: "Overview" },
                { value: "goals", label: "Goals" + (root.db && root.db.goals.length > 0 ? " (" + root.db.goals.length + ")" : "") }
            ]
            value: root.section
            foreground: root.foreground
            onChanged: function(v) { root.section = v }
        }

        // ================================================================ overview
        ColumnLayout {
            visible: root.section === "overview"
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: Style.space(8)

            RowLayout {
                Layout.fillWidth: true
                spacing: Style.spacing.controlGap
                Text {
                    Layout.fillWidth: true
                    text: root.target ? "Monthly target: " + root.targetText()
                                      : "No monthly target yet — decide how much you want to save"
                    color: root.foreground
                    font.family: Style.font.family
                    font.pixelSize: Style.font.subtitle
                    elide: Text.ElideRight
                }
                Button {
                    visible: !root.targetOpen
                    text: root.target ? "Change" : "Set target"
                    iconText: root.target ? "" : ""
                    bordered: true
                    foreground: root.foreground
                    onClicked: root.openTarget()
                }
            }

            Card {
                visible: root.targetOpen
                ButtonGroup {
                    options: [{ value: "amount", label: "Fixed amount" }, { value: "percent", label: "Share of income" }]
                    value: root.tMode
                    foreground: root.foreground
                    onChanged: function(v) {
                        root.tMode = v
                        targetField.text = ""
                        targetField.forceActiveFocus()
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.spacing.controlGap
                    TextField {
                        id: targetField
                        Layout.preferredWidth: Style.space(140)
                        placeholderText: root.tMode === "percent" ? "e.g. 20" : "e.g. 5000"
                        foreground: root.foreground
                        validator: RegularExpressionValidator {
                            regularExpression: root.tMode === "percent" ? /[0-9]{0,3}/ : /[0-9 .,']{0,16}/
                        }
                        onAccepted: root.saveTarget()
                    }
                    Caption { text: root.tMode === "percent" ? "% of each month's income" : root.main + " every month" }
                    Item { Layout.fillWidth: true }
                    Repeater {
                        model: root.tMode === "percent" ? [10, 20, 30] : []
                        delegate: Button {
                            required property int modelData
                            text: modelData + "%"
                            bordered: true
                            foreground: root.foreground
                            onClicked: targetField.text = String(modelData)
                        }
                    }
                }
                Caption {
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    text: {
                        var s = root.stats
                        if (!s || s.months === 0) return "Pick an amount you can keep up. You can change it any time."
                        return "Over the last " + (s.months === 1 ? "month" : s.months + " months") + " you saved ≈ "
                            + root.money(s.average, { compact: true }) + " a month on average. Pick an amount you can keep up."
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    Button {
                        visible: root.target !== null
                        text: "Remove target"
                        bordered: true
                        foreground: root.foreground
                        onClicked: { root.db.clearSavingsTarget(); root.targetOpen = false }
                    }
                    Item { Layout.fillWidth: true }
                    Button { text: "Cancel"; bordered: true; foreground: root.foreground; onClicked: root.targetOpen = false }
                    Button {
                        text: "Save target"
                        iconText: ""
                        bordered: true
                        selected: true
                        foreground: root.foreground
                        onClicked: root.saveTarget()
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Style.spacing.controlGap
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Style.space(2)
                    Text {
                        Layout.fillWidth: true
                        text: {
                            var t = root.total
                            if (!t) return "Already have savings? Add them to see your total"
                            return "Total savings: " + (t.total === null ? "—" : root.money(t.total))
                        }
                        color: root.total && root.total.total !== null && root.total.total < 0 && root.db ? root.db.expenseColor : root.foreground
                        font.family: Style.font.family
                        font.pixelSize: Style.font.subtitle
                        elide: Text.ElideRight
                    }
                    Caption {
                        visible: root.total !== null
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        text: {
                            var t = root.total
                            if (!t) return ""
                            var parts = []
                            if (t.existing) {
                                parts.push(root.db.format(t.existing.amount, t.existing.currency) + " on " + t.existing.date)
                                parts.push(root.money(t.since, { sign: true }) + " saved since")
                                if (t.existingMain === null) parts.push("no " + t.existing.currency + " rate yet")
                            }
                            if (t.repaidCount > 0)
                                parts.push((t.existing ? root.money(t.repaid, { sign: true }) + " from " : "from ")
                                    + (t.repaidCount === 1 ? "a repaid debt" : t.repaidCount + " repaid debts"))
                            if (!t.existing) parts.push("add what you already have for the full picture")
                            if (t.unconvertible > 0) parts.push(t.unconvertible + " without a rate, not counted")
                            return parts.join(" · ")
                        }
                    }
                }
                Button {
                    visible: !root.existingOpen
                    text: root.existing ? "Change" : "Add savings"
                    iconText: root.existing ? "" : ""
                    bordered: true
                    foreground: root.foreground
                    onClicked: root.openExisting()
                }
            }

            Card {
                visible: root.existingOpen
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.spacing.controlGap
                    TextField {
                        id: existingField
                        Layout.preferredWidth: Style.space(140)
                        placeholderText: "e.g. 50000"
                        foreground: root.foreground
                        validator: RegularExpressionValidator { regularExpression: /[0-9 .,']{0,16}/ }
                        onAccepted: root.saveExisting()
                        KeyNavigation.tab: existingDate
                    }
                    SearchableDropdown {
                        id: existingCurrency
                        showLabel: false
                        implicitWidth: Style.space(150)
                        placeholderText: "Code or name…"
                        options: root.db ? root.db.currencyPickerOptions : []
                        onChanged: function(v) { root.eCurrency = v }
                    }
                    Caption { text: "as of" }
                    TextField {
                        id: existingDate
                        Layout.preferredWidth: Style.space(120)
                        placeholderText: "YYYY-MM-DD"
                        foreground: root.foreground
                        onAccepted: root.saveExisting()
                        KeyNavigation.tab: existingField
                    }
                    Item { Layout.fillWidth: true }
                }
                Caption {
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    text: "Everything you have saved up to that day, goals included. Income minus expenses from that day on is added to it,"
                        + " and so are debt repayments you send to savings."
                        + " Nothing is added to Transactions."
                }
                RowLayout {
                    Layout.fillWidth: true
                    Button {
                        visible: root.existing !== null
                        text: "Remove"
                        bordered: true
                        foreground: root.foreground
                        onClicked: { root.db.clearExistingSavings(); root.existingOpen = false }
                    }
                    Item { Layout.fillWidth: true }
                    Button { text: "Cancel"; bordered: true; foreground: root.foreground; onClicked: root.existingOpen = false }
                    Button {
                        text: "Save"
                        iconText: ""
                        bordered: true
                        selected: true
                        foreground: root.foreground
                        onClicked: root.saveExisting()
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.fillHeight: false        // cards fill the row, the row stays compact
                spacing: Style.space(8)
                StatCard {
                    title: "Saved this month"
                    value: root.status ? root.money(root.status.saved, { sign: true, compact: true }) : ""
                    valueColor: root.status && root.status.saved < 0 && root.db ? root.db.expenseColor : root.foreground
                    caption: {
                        var s = root.status
                        if (!s) return ""
                        if (s.targetAmount !== null && s.targetAmount > 0)
                            return Math.round(s.fraction * 100) + "% of " + root.money(s.targetAmount, { compact: true })
                        if (s.targetAmount !== null) return "no income yet"
                        return s.income > 0 ? Math.round(s.saved / s.income * 100) + "% of income" : ""
                    }
                }
                StatCard {
                    title: "Left to spend"
                    value: root.status && root.status.leftToSpend !== null ? root.money(root.status.leftToSpend, { compact: true }) : "—"
                    valueColor: root.status && root.status.leftToSpend !== null && root.status.leftToSpend < 0 && root.db
                        ? root.db.expenseColor : root.foreground
                    caption: root.status && root.status.leftToSpend !== null
                        ? (root.status.leftToSpend < 0 ? "over the target budget" : "still on target")
                        : "needs a target"
                }
                StatCard {
                    title: "In goals"
                    value: root.status ? root.money(root.status.inGoals, { compact: true }) : ""
                    caption: {
                        var s = root.status
                        if (!s || s.goalCount === 0) return "no goals yet"
                        return s.goalCount + (s.goalCount === 1 ? " goal" : " goals")
                            + (s.reachedCount > 0 ? " · " + s.reachedCount + " reached" : "")
                    }
                }
                StatCard {
                    title: "Not in a goal"
                    value: root.status ? root.money(Math.max(0, root.status.unallocated), { compact: true }) : ""
                    caption: root.status && root.status.contributed !== 0
                        ? root.money(root.status.contributed, { sign: true, compact: true }) + " moved to goals"
                        : "this month"
                }
            }

            ProgressBar {
                visible: root.status !== null && root.status.targetAmount !== null && root.status.targetAmount > 0
                fraction: root.status ? root.status.fraction : 0
                fill: root.status && root.status.saved < 0 && root.db ? root.db.expenseColor : (root.db ? root.db.incomeColor : Color.accent)
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: Style.space(4)
                spacing: Style.space(10)
                Text {
                    text: "Last 12 months"
                    color: Qt.darker(root.foreground, 1.4)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                    font.bold: true
                    Layout.fillWidth: true
                }
                Rectangle { Layout.preferredWidth: Style.space(8); Layout.preferredHeight: Style.space(8); radius: 2; color: root.db ? root.db.incomeColor : Color.accent }
                Caption { text: "saved" }
                Rectangle { Layout.preferredWidth: Style.space(8); Layout.preferredHeight: Style.space(8); radius: 2; color: root.db ? root.db.expenseColor : Color.urgent }
                Caption { text: "overspent" }
                Caption { visible: root.target !== null; text: "- - target" }
            }

            Charts.TrendChart {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumHeight: Style.space(90)
                values: root.history.map(function(h) { return h.saved })
                targets: root.history.map(function(h) { return h.target })
                labels: root.history.map(function(h) { return root.monthName(h.month, false) })
                titles: root.history.map(function(h) { return root.monthName(h.month, true) + " " + h.year })
                highlightIndex: root.history.length - 1
                positiveColor: root.db ? root.db.incomeColor : Color.accent
                negativeColor: root.db ? root.db.expenseColor : Color.urgent
                foreground: root.foreground
                formatValue: function(v) { return root.money(v, { compact: true }) }
            }

            Caption {
                Layout.fillWidth: true
                elide: Text.ElideRight
                text: {
                    var s = root.stats
                    if (!s || s.months === 0) return "No entries in the last 12 months yet."
                    var parts = ["Average " + root.money(s.average, { compact: true }) + " a month"]
                    if (s.best && s.best.saved > 0)
                        parts.push("best " + root.monthName(s.best.month, false) + " " + root.money(s.best.saved, { compact: true }))
                    if (s.hasTarget)
                        parts.push(s.streak > 0 ? "target hit " + s.streak + (s.streak === 1 ? " month" : " months in a row") : "target not hit lately")
                    if (root.status && root.status.unconvertible > 0)
                        parts.push(root.status.unconvertible + " without a rate, not counted")
                    return parts.join(" · ")
                }
            }
        }

        // ================================================================ goals
        ColumnLayout {
            visible: root.section === "goals"
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: Style.space(8)

            RowLayout {
                Layout.fillWidth: true
                Text {
                    Layout.fillWidth: true
                    text: !root.status || root.status.goalCount === 0 ? "Save toward something: a trip, a car, a safety cushion"
                        : "In goals ≈ " + root.money(root.status.inGoals)
                    color: root.foreground
                    font.family: Style.font.family
                    font.pixelSize: Style.font.subtitle
                    elide: Text.ElideRight
                }
                Button {
                    text: "New goal"
                    iconText: ""
                    bordered: true
                    visible: !root.formOpen && root.moveId < 0
                    foreground: root.foreground
                    onClicked: root.openNew()
                }
            }

            // ---------------- new / edit form
            Card {
                visible: root.formOpen
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.spacing.controlGap
                    TextField {
                        id: nameField
                        Layout.fillWidth: true
                        placeholderText: "Goal, e.g. Vacation"
                        foreground: root.foreground
                        onAccepted: root.saveForm()
                        KeyNavigation.tab: goalTargetField
                    }
                    TextField {
                        id: goalTargetField
                        Layout.preferredWidth: Style.space(130)
                        placeholderText: "Target"
                        foreground: root.foreground
                        validator: RegularExpressionValidator { regularExpression: /[0-9 .,']{0,16}/ }
                        onAccepted: root.saveForm()
                        KeyNavigation.tab: openingField
                    }
                    SearchableDropdown {
                        id: currencyPicker
                        visible: !root.currencyLocked
                        showLabel: false
                        implicitWidth: Style.space(150)
                        placeholderText: "Code or name…"
                        options: root.db ? root.db.currencyPickerOptions : []
                        onChanged: function(v) { root.fCurrency = v }
                    }
                    Caption { visible: root.currencyLocked; text: root.fCurrency }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.spacing.controlGap
                    TextField {
                        id: openingField
                        Layout.preferredWidth: Style.space(130)
                        placeholderText: "Already saved"
                        foreground: root.foreground
                        validator: RegularExpressionValidator { regularExpression: /[0-9 .,']{0,16}/ }
                        onAccepted: root.saveForm()
                        KeyNavigation.tab: deadlineField
                    }
                    TextField {
                        id: deadlineField
                        Layout.preferredWidth: Style.space(130)
                        placeholderText: "By YYYY-MM-DD"
                        foreground: root.foreground
                        onAccepted: root.saveForm()
                        KeyNavigation.tab: nameField
                    }
                    Button { text: "+6 months"; bordered: true; foreground: root.foreground; onClicked: root.shiftDeadline(6) }
                    Button { text: "+1 year"; bordered: true; foreground: root.foreground; onClicked: root.shiftDeadline(12) }
                    Button { text: "No deadline"; bordered: true; foreground: root.foreground; onClicked: deadlineField.text = "" }
                    Item { Layout.fillWidth: true }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.space(6)
                    Caption { text: "Color" }
                    Repeater {
                        model: root.db ? root.db.palette() : []
                        delegate: Rectangle {
                            id: swatch
                            required property string modelData
                            Layout.preferredWidth: Style.space(18)
                            Layout.preferredHeight: Style.space(18)
                            radius: Style.cornerRadius
                            color: modelData
                            border.width: root.fColor.toLowerCase() === modelData.toLowerCase() || swatchMouse.containsMouse ? 2 : 0
                            border.color: root.foreground
                            MouseArea {
                                id: swatchMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.fColor = swatch.modelData
                            }
                        }
                    }
                    Item { Layout.fillWidth: true }
                }
                RowLayout {
                    Layout.fillWidth: true
                    Caption {
                        Layout.fillWidth: true
                        text: "Already saved: money you had for this before omawallet. It counts toward the goal, not toward this month."
                            + " Money you put in is set aside, not spent: it doesn't add a transaction."
                        wrapMode: Text.WordWrap
                    }
                    Button { text: "Cancel"; bordered: true; foreground: root.foreground; onClicked: root.formOpen = false }
                    Button {
                        text: root.editId >= 0 ? "Save changes" : "Add goal"
                        iconText: ""
                        bordered: true
                        selected: true
                        foreground: root.foreground
                        onClicked: root.saveForm()
                    }
                }
            }

            // ---------------- put in / take out
            Card {
                visible: root.moveGoal !== null
                Text {
                    Layout.fillWidth: true
                    text: !root.moveGoal ? "" : (root.moveDir === "in" ? "Put money into " : "Take money out of ") + root.moveGoal.name
                    color: root.foreground
                    font.family: Style.font.family
                    font.pixelSize: Style.font.title
                    font.bold: true
                    elide: Text.ElideRight
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.spacing.controlGap
                    TextField {
                        id: moveAmount
                        Layout.preferredWidth: Style.space(160)
                        foreground: root.foreground
                        font.pixelSize: Style.font.heading
                        validator: RegularExpressionValidator { regularExpression: /[0-9 .,']{0,16}/ }
                        onAccepted: root.confirmMove()
                        KeyNavigation.tab: moveDate
                    }
                    Caption { text: root.moveGoal ? root.moveGoal.currency : "" }
                    Button {
                        text: root.moveDir === "in" ? "Remaining" : "All"
                        bordered: true
                        foreground: root.foreground
                        onClicked: if (root.moveProgress)
                            moveAmount.text = root.db.amountText(root.moveDir === "in" ? root.moveProgress.remaining : root.moveProgress.saved)
                    }
                    TextField {
                        id: moveDate
                        Layout.preferredWidth: Style.space(120)
                        placeholderText: "YYYY-MM-DD"
                        foreground: root.foreground
                        onAccepted: root.confirmMove()
                        KeyNavigation.tab: moveNote
                    }
                    TextField {
                        id: moveNote
                        Layout.fillWidth: true
                        placeholderText: "Note (optional)"
                        foreground: root.foreground
                        onAccepted: root.confirmMove()
                        KeyNavigation.tab: moveAmount
                    }
                }
                Caption {
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    color: root.moveTooMuch && root.db ? root.db.expenseColor : root.muted
                    text: {
                        var g = root.moveGoal, p = root.moveProgress
                        if (!g || !p) return ""
                        if (root.moveValue === "") return "Enter an amount."
                        if (root.moveTooMuch) return "Only " + root.goalMoney(p.saved, g) + " is in this goal."
                        var after = root.moveDir === "in" ? root.db.amountAdd(p.saved, root.moveValue) : root.db.amountSub(p.saved, root.moveValue)
                        return root.goalMoney(after, g) + " of " + root.goalMoney(g.target, g) + " afterwards"
                            + (root.db.amountCmp(after, g.target) >= 0 ? " — goal reached!" : "")
                            + " · No transaction is added."
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    Item { Layout.fillWidth: true }
                    Button { text: "Cancel"; bordered: true; foreground: root.foreground; onClicked: root.moveId = -1 }
                    Button {
                        text: root.moveDir === "in" ? "Put in" : "Take out"
                        iconText: ""
                        bordered: true
                        selected: true
                        foreground: root.foreground
                        onClicked: root.confirmMove()
                    }
                }
            }

            // ---------------- list + share donut
            RowLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: Style.space(12)

                ListView {
                    id: list
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: Style.space(8)
                    model: root.db ? root.db.goals : []
                    boundsBehavior: Flickable.StopAtBounds
                    QQC.ScrollBar.vertical: QQC.ScrollBar { policy: QQC.ScrollBar.AsNeeded }

                    delegate: Item {
                        id: row
                        required property var modelData
                        readonly property var goal: modelData
                        readonly property var progress: root.db.goalProgress(goal)
                        readonly property var need: root.db.goalMonthlyNeeded(goal)
                        readonly property bool open: root.expanded[goal.id] === true

                        width: list.width - Style.space(10)
                        height: body.implicitHeight

                        ColumnLayout {
                            id: body
                            width: parent.width
                            spacing: Style.space(4)

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Style.spacing.controlGap

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: Style.space(3)
                                    RowLayout {
                                        Layout.fillWidth: true
                                        Rectangle {
                                            Layout.preferredWidth: Style.space(10)
                                            Layout.preferredHeight: Style.space(10)
                                            radius: 2
                                            color: row.goal.color
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            text: row.goal.name
                                            color: root.foreground
                                            font.family: Style.font.family
                                            font.pixelSize: Style.font.body
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            text: row.progress.reached ? "reached"
                                                : (row.goal.deadline ? (row.need && row.need.overdue ? "deadline passed · " : "by ") + row.goal.deadline : "no deadline")
                                            color: row.progress.reached && root.db ? root.db.incomeColor
                                                : (row.need && row.need.overdue && root.db ? root.db.expenseColor : root.muted)
                                            font.family: Style.font.family
                                            font.pixelSize: Style.font.caption
                                            font.bold: row.progress.reached
                                        }
                                    }
                                    ProgressBar {
                                        fraction: row.progress.fraction
                                        fill: row.goal.color
                                    }
                                    Caption {
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                        text: root.goalMoney(row.progress.saved, row.goal) + " of " + root.goalMoney(row.goal.target, row.goal)
                                            + " · " + Math.floor(row.progress.fraction * 100) + "%"
                                            + (row.need && !row.need.overdue
                                                ? " · ≈ " + root.goalMoney(row.need.perMonth, row.goal) + " a month to make it" : "")
                                            + (row.need && row.need.overdue ? " · " + root.goalMoney(row.progress.remaining, row.goal) + " to go" : "")
                                    }
                                }
                                Button {
                                    visible: !row.progress.reached
                                    text: "Put in"
                                    bordered: true
                                    foreground: root.foreground
                                    onClicked: root.startMove(row.goal, "in")
                                }
                                Button {
                                    visible: root.db.amountPositive(row.progress.saved)
                                    text: "Take out"
                                    bordered: true
                                    foreground: root.foreground
                                    onClicked: root.startMove(row.goal, "out")
                                }
                                Button {
                                    iconText: row.open ? "" : ""
                                    tooltipText: "History"
                                    foreground: root.foreground
                                    onClicked: {
                                        var e = root.expanded
                                        e[row.goal.id] = !row.open
                                        root.expanded = e
                                    }
                                }
                                Button {
                                    iconText: ""
                                    tooltipText: "Edit"
                                    foreground: root.foreground
                                    onClicked: root.openEdit(row.goal)
                                }
                                Button {
                                    iconText: root.armedId === Number(row.goal.id) ? "" : ""
                                    tooltipText: "Delete goal (its history too; transactions aren't affected)"
                                    foreground: root.armedId === Number(row.goal.id) ? Color.urgent : Qt.darker(root.foreground, 1.4)
                                    onClicked: if (root.arm(Number(row.goal.id))) root.db.deleteGoal(row.goal.id)
                                }
                            }

                            Repeater {
                                model: row.open ? row.goal.moves : []
                                delegate: RowLayout {
                                    id: mv
                                    required property var modelData
                                    readonly property int key: -Number(modelData.id) - 1
                                    Layout.fillWidth: true
                                    Layout.leftMargin: Style.space(14)
                                    readonly property bool opening: Number(modelData.opening) === 1
                                    Caption { text: mv.opening ? "before" : mv.modelData.date; Layout.preferredWidth: Style.space(90) }
                                    Caption {
                                        Layout.fillWidth: true
                                        text: (mv.modelData.direction === "out" ? "−" : "+") + root.goalMoney(mv.modelData.amount, row.goal)
                                            + (mv.opening ? "  ·  already saved" : "")
                                            + (mv.modelData.note ? "  ·  " + mv.modelData.note : "")
                                        color: mv.modelData.direction === "out" && root.db ? root.db.expenseColor : root.foreground
                                        elide: Text.ElideRight
                                    }
                                    Button {
                                        iconText: root.armedId === mv.key ? "" : ""
                                        tooltipText: "Delete this entry"
                                        foreground: root.armedId === mv.key ? Color.urgent : Qt.darker(root.foreground, 1.4)
                                        onClicked: if (root.arm(mv.key)) root.db.deleteGoalMove(mv.modelData.id)
                                    }
                                }
                            }
                            Caption {
                                visible: row.open && row.goal.moves.length === 0
                                Layout.leftMargin: Style.space(14)
                                text: "Nothing put in yet"
                            }
                        }
                    }

                    Text {
                        anchors.centerIn: parent
                        width: parent.width - Style.space(20)
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        visible: list.count === 0 && !root.formOpen
                        text: "No goals yet. Use “New goal” to start saving toward something."
                        color: Qt.darker(root.foreground, 1.6)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.body
                    }
                }

                Charts.DonutChart {
                    id: donut
                    readonly property var goalSlices: root.db ? root.db.goalSlices() : []
                    visible: goalSlices.length > 1 && !root.formOpen && root.moveId < 0
                    Layout.preferredWidth: Style.space(150)
                    Layout.preferredHeight: Style.space(150)
                    Layout.alignment: Qt.AlignTop
                    slices: goalSlices
                    foreground: root.foreground
                    centerText: donut.hoveredIndex >= 0 && donut.hoveredIndex < goalSlices.length
                        ? root.money(goalSlices[donut.hoveredIndex].amount, { compact: true })
                        : root.money(root.status ? root.status.inGoals : 0, { compact: true })
                    centerCaption: donut.hoveredIndex >= 0 && donut.hoveredIndex < goalSlices.length
                        ? goalSlices[donut.hoveredIndex].label : "in goals"
                }
            }
        }
    }
}
