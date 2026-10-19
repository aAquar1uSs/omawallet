import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Ui
import "data" as Data

// Bar entry: wallet glyph + this month's balance in the default currency.
// Left click toggles the panel; middle click hides/shows the amount (the same
// persisted setting as the panel's Settings tab, so every bar stays in sync).
BarWidget {
    id: root
    moduleName: "io.github.aaquar1uss.omawallet"

    // md-wallet (U+F0584) as a UTF-16 surrogate pair — QML has no \U escape.
    readonly property string walletGlyph: "󰖄"

    // Bar.findPanelWidget requires open/close/opened on the bar-widget root,
    // and the popout coordinator compares against the widget, not the panel.
    readonly property bool opened: panelItem ? panelItem.opened === true : false
    readonly property bool popoutSwitchClosing: panelItem ? panelItem.popoutSwitchClosing === true : false
    function open() { if (panelItem) panelItem.open() }
    function close() { if (panelItem) panelItem.close() }
    function togglePanel() { if (panelItem) panelItem.toggle() }
    function closeForPopoutSwitch() { if (panelItem) panelItem.closeForPopoutSwitch() }

    property var panelItem: null

    function injectPanel() {
        var target = panelLoader.item
        if (!target) return
        panelItem = target
        if ("bar" in target) target.bar = root.bar
        if ("settings" in target) target.settings = root.settings
        if ("anchorItem" in target) target.anchorItem = button
        if ("hostWidget" in target) target.hostWidget = root
    }

    onBarChanged: {
        injectPanel()
        Qt.callLater(root.electLeader)
    }
    onSettingsChanged: injectPanel()

    // ------------------------------------------------------------------ balance
    // Own Db instance pinned to the current month; the panel has its own so it
    // can browse other months. The db file watcher keeps both in sync.
    // One bar widget exists per monitor; only the first ("leader") runs the
    // primary duties (daily rates, recurring payments, reminders) so nothing is
    // fetched or notified twice. Re-checked periodically since monitors come and go.
    property bool leader: true
    function electLeader() {
        var items = root.bar && typeof root.bar.moduleWidgets === "function" ? root.bar.moduleWidgets(root.moduleName) : []
        root.leader = items.length === 0 || items[0] === root
    }
    Timer {
        interval: 30000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.electLeader()
    }

    Data.Db {
        id: db
        primary: root.leader
        Component.onCompleted: db.init()
    }

    // With exchange rates: the whole month converted into the main currency.
    // Without: the most-used currency this month (totals are ordered by entry
    // count), so a one-off entry in another currency doesn't flip the bar.
    readonly property bool converting: db.hasRates
    readonly property string balanceCurrency: root.converting ? db.mainCurrency
        : (db.monthCurrencies.length > 0 ? db.monthCurrencies[0] : db.defaultCurrency)
    readonly property var balanceTotals: root.converting ? db.convertedTotals() : db.totalsFor(root.balanceCurrency)
    readonly property string balanceText: (root.converting && db.monthCurrencies.some(function(c) { return c !== db.mainCurrency }) ? "≈" : "")
        + db.format(root.balanceTotals.balance, root.balanceCurrency, { sign: true, compact: true })

    function tooltip() {
        if (db.totals.length === 0) return "omawallet — no entries this month"
        var lines = ["omawallet — this month"]
        for (var i = 0; i < db.totals.length; ++i) {
            var c = String(db.totals[i].currency)
            var t = db.totalsFor(c)
            lines.push(c + ": +" + db.format(t.income, c) + "  −" + db.format(t.expense, c)
                + "  = " + db.format(t.balance, c, { sign: true }))
        }
        var dt = db.debtTotals()
        if (dt.nextDue) {
            var nd = dt.nextDue
            lines.push((nd.direction === "owed" ? nd.person + " owes you " : "Pay " + nd.person + " ")
                + db.format(db.debtRemaining(nd), nd.currency) + " — " + db.dueLabel(nd.dueDate))
        }
        var sv = db.savingsStatus()
        if (sv.targetAmount !== null)
            lines.push("Saved " + db.format(sv.saved, db.mainCurrency, { compact: true }) + " of "
                + db.format(sv.targetAmount, db.mainCurrency, { compact: true }) + " target (" + Math.round(sv.fraction * 100) + "%)")
        var nr = root.nextRecurring()
        if (nr) lines.push("Next recurring: " + nr.name + " " + (nr.type === "income" ? "+" : "−")
            + db.format(nr.amount, nr.currency) + " on " + nr.nextDate)
        if (root.converting && db.monthCurrencies.some(function(c) { return c !== db.mainCurrency })) {
            var m = db.convertedTotals()
            lines.push("All in " + db.mainCurrency + ": " + db.format(m.balance, db.mainCurrency, { sign: true })
                + "  (rates " + db.ratesDate + ")")
        }
        return lines.join("\n")
    }

    // ------------------------------------------------------------------ IPC
    // qs ipc call omawallet addExpense 12.50 USD Food "lunch"
    function ipcAdd(type, amount, currency, category, note) {
        var cur = String(currency || "").trim().toUpperCase() || db.defaultCurrency
        if (!/^[A-Z]{3}$/.test(cur)) return JSON.stringify({ ok: false, error: "invalid currency: " + currency })
        var value = db.parseAmount(amount, cur)
        if (value === "") return JSON.stringify({ ok: false, error: "invalid amount for " + cur + ": " + amount })
        if (!db.addTransactionByName(type, value, cur, category, note))
            return JSON.stringify({ ok: false, error: db.lastError })
        return JSON.stringify({ ok: true })
    }

    function ipcSummary() {
        var out = { year: db.year, month: db.month + 1, defaultCurrency: db.defaultCurrency, currencies: [] }
        for (var i = 0; i < db.totals.length; ++i) {
            var c = String(db.totals[i].currency)
            var t = db.totalsFor(c)
            out.currencies.push({ currency: c, income: t.income, expense: t.expense, balance: t.balance })
        }
        if (db.hasRates) {
            var m = db.convertedTotals()
            var mc = db.mainCurrency
            out.main = { currency: mc, income: db.amountString(m.income, mc), expense: db.amountString(m.expense, mc),
                balance: db.amountString(m.balance, mc), unconvertible: m.unconvertible, ratesDate: db.ratesDate }
        }
        return JSON.stringify(out)
    }

    function nextRecurring() {
        var best = null
        for (var i = 0; i < db.recurring.length; ++i) {
            var r = db.recurring[i]
            if (Number(r.active) === 1 && (!best || r.nextDate < best.nextDate)) best = r
        }
        return best
    }

    function ipcDebts() {
        var t = db.debtTotals()
        return JSON.stringify({
            mainCurrency: db.mainCurrency, owe: db.amountString(t.owe, db.mainCurrency), owed: db.amountString(t.owed, db.mainCurrency), open: t.openCount, overdue: t.overdue,
            debts: db.debts.map(function(d) {
                return { id: d.id, direction: d.direction, person: d.person, currency: d.currency,
                    amount: d.amount, remaining: db.debtRemaining(d), dueDate: d.dueDate || null }
            })
        })
    }

    function ipcSavings() {
        var s = db.savingsStatus()
        var mc = db.mainCurrency
        var t = db.totalSavings()
        function amt(v) { return v === null ? null : db.amountString(v, mc) }
        return JSON.stringify({
            mainCurrency: mc, target: s.target, targetAmount: amt(s.targetAmount), saved: amt(s.saved),
            leftToSpend: amt(s.leftToSpend), inGoals: amt(s.inGoals), movedToGoals: amt(s.contributed),
            existing: t ? t.existing : null, savedSince: t && t.existing ? amt(t.since) : null,
            repaidToSavings: t ? amt(t.repaid) : null, total: t ? amt(t.total) : null,
            goals: db.goals.map(function(g) {
                var p = db.goalProgress(g)
                var need = db.goalMonthlyNeeded(g)
                var opening = db.goalOpening(g)
                return { id: g.id, name: g.name, currency: g.currency, target: g.target, saved: p.saved,
                    alreadySaved: opening === "0" ? null : opening,
                    remaining: p.remaining, reached: p.reached, deadline: g.deadline || null,
                    perMonth: need && !need.overdue ? db.amountString(need.perMonth, g.currency) : null }
            })
        })
    }

    function ipcUpcoming() {
        return JSON.stringify(db.recurring.filter(function(r) { return Number(r.active) === 1 }).map(function(r) {
            return { id: r.id, name: r.name, type: r.type, amount: r.amount, currency: r.currency,
                nextDate: r.nextDate, schedule: db.scheduleText(r) }
        }))
    }

    // qs ipc call omawallet convert 100 USD UAH — at the newest saved rates.
    function ipcConvert(amount, from, to) {
        var f = String(from || "").trim().toUpperCase()
        var t = String(to || "").trim().toUpperCase() || db.mainCurrency
        var value = db.parseAmount(amount, f)
        if (value === "") return JSON.stringify({ ok: false, error: "invalid amount for " + f + ": " + amount })
        var out = db.convertLatest(value, f, t)
        if (out === null) return JSON.stringify({ ok: false, error: db.hasRates ? "no rate for " + f + " or " + t : "no exchange rates saved yet" })
        return JSON.stringify({ ok: true, amount: value, from: f, to: t, result: db.amountString(out, t),
            text: db.format(out, t), ratesDate: db.ratesDate })
    }

    IpcHandler {
        target: "omawallet"

        function open(): void { root.open() }
        function close(): void { root.close() }
        function show(): void { root.open() }
        function hide(): void { root.close() }
        function toggle(): void { root.togglePanel() }
        // add | transactions | summary | debts | recurring | savings | convert | settings | categories
        function openTab(name: string): string {
            if (!root.panelItem || !root.panelItem.showTab(name))
                return JSON.stringify({ ok: false, error: "unknown tab: " + name })
            root.open()
            return JSON.stringify({ ok: true })
        }

        function ping(): string { return "ok" }
        function addExpense(amount: string, currency: string, category: string, note: string): string {
            return root.ipcAdd("expense", amount, currency, category, note)
        }
        function addIncome(amount: string, currency: string, category: string, note: string): string {
            return root.ipcAdd("income", amount, currency, category, note)
        }
        function summary(): string { return root.ipcSummary() }
        function convert(amount: string, from: string, to: string): string { return root.ipcConvert(amount, from, to) }
        function debts(): string { return root.ipcDebts() }
        function savings(): string { return root.ipcSavings() }
        // Opens Settings and checks the plugin's git repository for updates.
        function checkUpdates(): string {
            if (!root.panelItem || !root.panelItem.checkUpdates()) return JSON.stringify({ ok: false })
            root.open()
            return JSON.stringify({ ok: true, started: true })
        }
        function upcoming(): string { return root.ipcUpcoming() }
        // Opens the payment confirmation card (used by reminder notifications).
        // Never records anything itself; only the card's Confirm button does.
        function payDebt(id: string): string {
            if (!root.panelItem || !root.panelItem.showDebtPayment(Number(id)))
                return JSON.stringify({ ok: false, error: "no open debt " + id })
            root.open()
            return JSON.stringify({ ok: true, opened: "confirmation" })
        }
    }

    // ------------------------------------------------------------------ view
    Loader {
        id: panelLoader
        active: true
        source: Qt.resolvedUrl("Panel.qml")
        visible: false
        onLoaded: {
            root.injectPanel()
            Qt.callLater(root.injectPanel)
        }
    }

    implicitWidth: button.implicitWidth
    implicitHeight: button.implicitHeight

    WidgetButton {
        id: button
        anchors.fill: parent
        bar: root.bar
        readonly property bool withAmount: db.showBalance && !root.vertical && db.ready
        text: withAmount ? root.walletGlyph + "  " + root.balanceText : root.walletGlyph
        fixedWidth: withAmount ? -1 : Style.bar.iconSlot
        tooltipText: root.tooltip()

        onPressed: function(b) {
            if (b === Qt.MiddleButton) db.setShowBalance(!db.showBalance)
            else if (b === Qt.LeftButton) root.togglePanel()
        }
    }
}
