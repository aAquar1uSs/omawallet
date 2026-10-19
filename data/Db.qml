import QtQuick
import Quickshell
import Quickshell.Io
import "Db.js" as Db
import "Decimal.js" as Dec

// omawallet data layer — the single entry point for database access.
//
// Views never build SQL: they call the methods below. All SQL lives in Db.js
// (pure, Node-tested); this component owns the sqlite3 Processes, the db file
// watcher, and the cached month data the UI binds to.
//
// Lifecycle:
//   Component.onCompleted -> init()          (mkdir + schema + seed, idempotent)
//   init done             -> load()          (one JSON round-trip for the month)
//   db file changed       -> debounced load() (our writes AND other instances')
//
// Writes are queued and run one at a time; loads coalesce while one is running.
//
// Schedules: the `primary` instance (the bar's) also adds due recurring
// transactions and sends debt/recurring reminders via omarchy-notification-send.
// Debts never reach transactions on their own — only confirmDebtPayment()
// (called from the explicit confirmation card) records anything.
//
// Exchange rates: with `primary` (the bar's instance) the latest public USD
// rate table is fetched at most once per local day via curl and stored in the
// `rates` table; dated snapshots are backfilled for days that have foreign-
// currency entries. Only fiat codes are kept. Nothing user-specific is sent.
QtObject {
    id: root

    // ------------------------------------------------------------------ paths
    readonly property string dataDir: {
        var xdg = Quickshell.env("XDG_DATA_HOME")
        var base = (xdg && String(xdg) !== "") ? String(xdg) : String(Quickshell.env("HOME")) + "/.local/share"
        return base + "/omawallet"
    }
    readonly property string dbPath: root.dataDir + "/omawallet.db"
    // Before the rename the plugin was "omabudget"; init() copies that database once.
    readonly property string legacyDbPath: root.dataDir.replace(/\/omawallet$/, "/omabudget") + "/omabudget.db"

    // ------------------------------------------------------------------ view month
    property int year: new Date().getFullYear()
    property int month: new Date().getMonth()          // 0-based
    readonly property bool isCurrentMonth: {
        var d = new Date()
        return root.year === d.getFullYear() && root.month === d.getMonth()
    }
    onYearChanged: root.load()
    onMonthChanged: root.load()

    function shiftMonth(delta) {
        var d = new Date(root.year, root.month + delta, 1)
        root.year = d.getFullYear()
        root.month = d.getMonth()
    }
    function resetMonth() {
        var d = new Date()
        root.year = d.getFullYear()
        root.month = d.getMonth()
    }

    // ------------------------------------------------------------------ state
    property bool ready: false
    property string lastError: ""
    property var data: Db.emptyLoad()

    readonly property var categories: root.data.categories || []
    readonly property var transactions: root.data.transactions || []
    readonly property var totals: root.data.totals || []
    readonly property var debts: root.data.debts || []
    readonly property var recurring: root.data.recurring || []
    readonly property var goals: root.data.goals || []
    // Monthly savings target ({ mode: "amount"|"percent", value, currency }) or null.
    readonly property var savingsTarget: Db.savingsTarget(root.data)
    // Savings the user already had ({ amount, currency, date }) or null.
    readonly property var existingSavings: Db.existingSavings(root.data)

    function setting(key, fallback) {
        var v = root.data.settings ? root.data.settings[key] : undefined
        return v === undefined || v === null ? fallback : String(v)
    }
    readonly property bool notifyDebts: root.setting("notify_debts", "1") !== "0"
    readonly property bool notifyRecurringAdded: root.setting("notify_recurring_added", "1") !== "0"
    readonly property bool notifyRecurringRemind: root.setting("notify_recurring_remind", "1") !== "0"

    // Locale currency ("UAH", "EUR", …) as the first-run default.
    readonly property string localeCurrency: {
        var c = String(Qt.locale().currencySymbol(Locale.CurrencyIsoCode) || "").toUpperCase()
        return Db.isFiat(c) ? c : "USD"
    }

    // ------------------------------------------------------------------ conversion state
    property bool primary: false                   // downloads rates, runs schedules, notifies
    readonly property string mainCurrency: root.data.main ? String(root.data.main) : root.localeCurrency
    readonly property bool ratesAuto: !(root.data.settings && root.data.settings.rates_auto === "0")
    readonly property string ratesDate: root.data.ratesDate ? String(root.data.ratesDate) : ""
    readonly property bool hasRates: root.ratesDate !== ""
    readonly property string ratesChecked: (root.data.settings && root.data.settings.rates_checked)
        ? String(root.data.settings.rates_checked) : ""
    property string ratesError: ""
    readonly property bool ratesBusy: root.ratesProcess.running || root._fetchQueue.length > 0
    // Last currency used for an entry, else the locale's.
    readonly property string defaultCurrency: (root.data.settings && root.data.settings.currency)
        ? String(root.data.settings.currency) : root.localeCurrency

    // Bar balance visibility (settings key "show_balance", "0" hides it).
    readonly property bool showBalance: !(root.data.settings && root.data.settings.show_balance === "0")

    // Every fiat code for the entry picker: last used, main, ever-used and
    // common ones first, then the rest alphabetically (the picker is searchable).
    readonly property var currencyOptions: {
        var out = [root.defaultCurrency]
        var used = root.data.currencies || []
        var common = ["USD", "EUR", "UAH", "GBP", "PLN", "CHF", "CZK", "CAD", "AUD", "JPY", "CNY", "INR", "TRY", "SEK", "NOK"]
        var all = [root.mainCurrency].concat(used, common, Db.FIAT)
        for (var i = 0; i < all.length; ++i)
            if (out.indexOf(all[i]) < 0 && Db.isFiat(all[i])) out.push(all[i])
        return out
    }
    // { value, label: code, description: name } for SearchableDropdown.
    readonly property var currencyPickerOptions: root.currencyOptions.map(function(c) { return Db.currencyOption(c) })

    // Main-currency picker: main first, then every fiat code alphabetically.
    readonly property var mainCurrencyOptions: {
        var out = [Db.currencyOption(root.mainCurrency)]
        for (var i = 0; i < Db.FIAT.length; ++i)
            if (Db.FIAT[i] !== root.mainCurrency) out.push(Db.currencyOption(Db.FIAT[i]))
        return out
    }

    // Currencies that have entries in the viewed month (summary tabs).
    readonly property var monthCurrencies: {
        var out = []
        for (var i = 0; i < root.totals.length; ++i) out.push(String(root.totals[i].currency))
        return out
    }

    // Money semantics read the same in every theme (many themes have a grey
    // accent/urgent pair that can't tell income from spending apart).
    readonly property color incomeColor: "#33d17a"
    readonly property color expenseColor: "#f66151"

    signal changed()
    signal saved(string kind)
    signal failed(string message)

    function fail(message) {
        root.lastError = message
        console.error("omawallet db: " + message)
        root.failed(message)
    }

    // ------------------------------------------------------------------ helpers (view-facing)
    // Amounts are exact decimal strings ("12.5"); converted values are Numbers.
    function format(amount, currency, opts) { return Db.formatMoney(amount, currency, opts) }
    // "" when the text isn't a positive amount for the currency's decimals.
    function parseAmount(text, currency) { return Db.parseAmount(text, currency) || "" }
    function currencyDecimals(code) { return Db.currencyDecimals(code) }
    function amountPositive(a) { return a !== "" && a !== null && a !== undefined && Dec.isPositive(String(a)) }
    function amountCmp(a, b) { return Dec.cmp(String(a), String(b)) }
    function amountSub(a, b) { return Dec.sub(String(a), String(b)) }
    function amountAdd(a, b) { return Dec.add(String(a), String(b)) }
    function amountText(a) { return Db.amountText(a) }
    // Half of an amount, truncated to the currency's decimals ("" if that's 0).
    function amountHalf(a, currency) {
        var h = Dec.trunc(Dec.divInt(String(a), 2), Db.currencyDecimals(currency))
        return Dec.isPositive(h) ? h : ""
    }
    // Number (converted value) or decimal string → plain decimal string for JSON.
    function amountString(x, currency) {
        return typeof x === "number" ? Dec.fromNumber(x, Db.currencyDecimals(currency)) : String(x)
    }
    function parseDate(text) { return Db.parseDate(text) }
    function isoDate(date) { return Db.isoDate(date) }
    function totalsFor(currency) { return Db.totalsFor(root.data, currency) }
    function dailySeries(currency) { return Db.dailySeries(root.data, currency, root.year, root.month) }
    function categorySlices(currency, type) { return Db.categorySlices(root.data, currency, type) }
    function palette() { return Db.PALETTE }
    function convertedTotals() { return Db.convertedTotals(root.data) }
    function convertedSlices(type) { return Db.convertedSlices(root.data, type) }
    function convertedDaily() { return Db.convertedDaily(root.data, root.year, root.month) }
    function convertLatest(amount, from, to) { return Db.convertLatest(root.data, amount, from, to) }
    function rateLatest(from, to) { return Db.rateLatest(root.data, from, to) }
    function today() { return Db.today() }
    function daysUntil(dateIso) { return Db.daysBetween(Db.today(), dateIso) }
    function addDays(dateIso, n) { return Db.addDays(dateIso, n) }
    function addPeriod(dateIso, freq, every, anchorDay) { return Db.addPeriod(dateIso, freq, every, anchorDay) }
    function isIsoDate(text) { return Db.isIsoDate(text) }
    function scheduleText(rule) { return Db.scheduleText(rule) }
    function debtRemaining(debt) { return Db.debtRemaining(debt) }
    function debtTotals() { return Db.debtTotals(root.data, root.mainCurrency) }
    function recurringMonthly() { return Db.recurringMonthly(root.data, root.mainCurrency) }
    function recurringMonth() { return Db.recurringMonth(root.data, root.mainCurrency, root.year, root.month) }
    // ---- savings (main currency; goal balances at the latest rates)
    function savingsStatus() { return Db.savingsStatus(root.data, root.year, root.month, root.mainCurrency) }
    function savingsHistory() { return Db.savingsHistory(root.data, root.year, root.month) }
    function savingsStats(history) {
        var d = new Date()
        return Db.savingsStats(history, d.getFullYear() + "-" + Db.pad2(d.getMonth() + 1))
    }
    function totalSavings() { return Db.totalSavings(root.data, root.mainCurrency) }
    function goalProgress(goal) { return Db.goalProgress(goal) }
    function goalOpening(goal) { return Db.goalOpening(goal) }
    function goalMonthlyNeeded(goal) { return Db.goalMonthlyNeeded(goal, Db.today()) }
    function goalSlices() { return Db.goalSlices(root.data, root.mainCurrency) }
    function categoryIdByName(name, type) {
        for (var i = 0; i < root.categories.length; ++i)
            if (root.categories[i].name === name && root.categories[i].type === type) return Number(root.categories[i].id)
        return -1
    }
    // "due in 3 days" / "due today" / "overdue by 2 days"
    function dueLabel(dateIso) {
        if (!dateIso) return ""
        var n = root.daysUntil(dateIso)
        if (n === 0) return "due today"
        if (n === 1) return "due tomorrow"
        if (n > 1) return "due in " + n + " days"
        return "overdue by " + (-n) + (n === -1 ? " day" : " days")
    }

    function categoriesOf(type, includeArchived) {
        var out = []
        for (var i = 0; i < root.categories.length; ++i) {
            var c = root.categories[i]
            if (c.type !== type) continue
            if (!includeArchived && Number(c.archived) === 1) continue
            out.push(c)
        }
        return out
    }

    // ------------------------------------------------------------------ reads
    property bool _reloadPending: false

    property Process loadProcess: Process {
        stdout: StdioCollector { id: loadStdout; waitForEnd: true }
        stderr: StdioCollector { id: loadStderr; waitForEnd: true }
        onExited: function(exitCode) {
            if (exitCode !== 0) {
                root.fail("load failed: " + (String(loadStderr.text || "").trim() || ("exit " + exitCode)))
            } else {
                root.data = Db.parseLoad(loadStdout.text)
                root.changed()
                root.refreshRates(false)
                root.processSchedules()
            }
            if (root._reloadPending) {
                root._reloadPending = false
                root.load()
            }
        }
    }

    function load() {
        if (!root.ready) return
        if (root.loadProcess.running) { root._reloadPending = true; return }
        root.loadProcess.command = Db.sqliteCommand(root.dbPath, Db.loadSql(root.year, root.month, root.localeCurrency))
        root.loadProcess.running = true
    }

    // ------------------------------------------------------------------ writes
    property var _queue: []
    property var _current: null

    property Process writeProcess: Process {
        stdout: StdioCollector { id: writeStdout; waitForEnd: true }
        stderr: StdioCollector { id: writeStderr; waitForEnd: true }
        onExited: function(exitCode) {
            var job = root._current
            root._current = null
            if (exitCode !== 0) {
                var err = String(writeStderr.text || "").trim()
                if (/UNIQUE constraint failed: categories/.test(err)) err = "A category with that name already exists"
                root.fail(err || ("sqlite3 exited " + exitCode))
            } else if (job.kind === "init") {
                root.ready = true
                root.dbFile.reload()
                root.load()
            } else {
                if (job.done) {
                    try { job.done(String(writeStdout.text || "").trim()) }
                    catch (e) { console.error("omawallet db: " + e) }
                }
                root.saved(job.kind)
                root.postWriteReload.restart()
            }
            root._next()
        }
    }

    function _next() {
        if (root.writeProcess.running || root._queue.length === 0) return
        var q = root._queue
        root._current = q.shift()
        root._queue = q
        root.writeProcess.command = root._current.command
        root.writeProcess.running = true
    }

    function _enqueue(kind, command, done) {
        var q = root._queue
        q.push({ kind: kind, command: command, done: done || null })
        root._queue = q
        root._next()
    }

    // Build SQL defensively: Db.js throws on invalid input.
    // `done(stdout)` runs after a successful write (e.g. to read SELECT changes()).
    function _write(kind, build, done) {
        if (!root.ready) { root.fail("database not ready"); return false }
        var sql
        try { sql = build() } catch (e) { root.fail(String(e.message || e)); return false }
        root._enqueue(kind, Db.sqliteCommand(root.dbPath, sql), done)
        return true
    }

    // ------------------------------------------------------------------ exchange rates
    property var _fetchQueue: []                   // [{ date: "latest" | "YYYY-MM-DD" }]
    property var _fetchJob: null
    property int _fetchUrlIndex: 0
    property var _attempted: ({})                  // dated snapshots tried this session
    property real _lastLatestAttempt: 0            // ms; throttles failed "latest" retries

    property Process ratesProcess: Process {
        stdout: StdioCollector { id: ratesStdout; waitForEnd: true }
        stderr: StdioCollector { id: ratesStderr; waitForEnd: true }
        onExited: function(exitCode) {
            var job = root._fetchJob
            var snap = exitCode === 0 ? Db.parseRates(ratesStdout.text) : null
            if (!snap && root._fetchUrlIndex === 0) {
                root._fetchUrlIndex = 1                // mirror
                root._startFetch()
                return
            }
            root._fetchJob = null
            if (!snap) {
                root.ratesError = "Couldn't download exchange rates"
                    + (exitCode !== 0 ? " (" + (String(ratesStderr.text || "").trim() || "curl exit " + exitCode) + ")" : "")
                console.warn("omawallet rates: " + root.ratesError + " [" + job.date + "]")
            } else {
                root.ratesError = ""
                root._write("rates", function() {
                    var sql = Db.saveRatesSql(snap)
                    if (job.date === "latest") sql += " " + Db.setSettingSql("rates_checked", Db.isoDate(new Date()))
                    return sql
                })
            }
            root._nextFetch()
        }
    }

    function _startFetch() {
        root.ratesProcess.command = ["curl", "-fsS", "--max-time", "10",
            Db.ratesUrls(root._fetchJob.date)[root._fetchUrlIndex]]
        root.ratesProcess.running = true
    }

    function _nextFetch() {
        if (root.ratesProcess.running || root._fetchJob || root._fetchQueue.length === 0) return
        var q = root._fetchQueue
        root._fetchJob = q.shift()
        root._fetchQueue = q
        root._fetchUrlIndex = 0
        root._startFetch()
    }

    function _queueFetch(date) {
        var q = root._fetchQueue
        if (root._fetchJob && root._fetchJob.date === date) return
        for (var i = 0; i < q.length; ++i) if (q[i].date === date) return
        q.push({ date: date })
        root._fetchQueue = q
        root._nextFetch()
    }

    // Called after every load. `force` (Settings → Update now) skips the
    // once-a-day check and the auto-download switch.
    function refreshRates(force) {
        if (!root.ready) return
        if (!force && !root.ratesAuto) return
        var today = Db.isoDate(new Date())
        if (force || (root.primary && root.ratesChecked !== today
                && Date.now() - root._lastLatestAttempt > 30 * 60 * 1000)) {
            root._lastLatestAttempt = Date.now()
            root._queueFetch("latest")
        }
        // Backfill: the bar's instance covers the current month; the panel's
        // covers whatever other month is being browsed.
        if (!(root.primary || !root.isCurrentMonth)) return
        var days = root.data.missingDays || []
        var queued = 0
        for (var i = 0; i < days.length && queued < 5; ++i) {
            var d = String(days[i])
            if (root._attempted[d]) continue
            var a = root._attempted
            a[d] = true
            root._attempted = a
            root._queueFetch(d)
            queued++
        }
    }

    // ------------------------------------------------------------------ schedules (primary only)
    // In-memory guards so a reload racing a pending write never repeats work.
    property var _applying: ({})                   // "ruleId@nextDate" → true
    property var _notified: ({})                   // "debt:id@date" / "rec:id@date" → true
    property var _added: []                        // recurring adds awaiting one combined notification

    readonly property string debtGlyph: "\uDB84\uDE18"     // md-handshake (U+F1218)
    readonly property string recurGlyph: "\uDB81\uDC56"    // md-repeat (U+F0456)
    readonly property string savingsGlyph: "\uDB81\uDFD1"  // md-piggy-bank (U+F07D1)

    function notify(glyph, urgency, headline, body, ipc) {
        Quickshell.execDetached(["omarchy-notification-send", "--app-name", "omawallet", "-g", glyph,
            "-u", urgency, headline, body, "--exec", "omarchy-shell", "omawallet"].concat(ipc))
    }

    function _mark(map, key) {
        if (root[map][key]) return false
        var m = root[map]
        m[key] = true
        root[map] = m
        return true
    }

    function processSchedules() {
        if (!root.primary || !root.ready) return
        var t = Db.today()

        // 1. Due recurring rules → transactions (catch-up included).
        for (var i = 0; i < root.recurring.length; ++i) {
            var r = root.recurring[i]
            if (Number(r.active) !== 1 || String(r.nextDate) > t) continue
            if (!root._mark("_applying", r.id + "@" + r.nextDate)) continue
            var due = Db.dueOccurrences(r, t, 60)
            if (due.dates.length === 0) continue
            ;(function(rule, occ) {
                root._write("recurring-apply", function() { return Db.applyRecurringSql(rule, occ) }, function(out) {
                    if (out.split("\n").pop() !== "1") return      // already applied elsewhere
                    var a = root._added
                    a.push({ rule: rule, count: occ.dates.length })
                    root._added = a
                    root.addedNotifyTimer.restart()
                })
            })(r, due)
        }

        // 2. Renewal reminders, once per occurrence.
        if (root.notifyRecurringRemind) {
            for (var j = 0; j < root.recurring.length; ++j) {
                var rr = root.recurring[j]
                if (Number(rr.active) !== 1 || Number(rr.remindDays) <= 0) continue
                var days = Db.daysBetween(t, rr.nextDate)
                if (days <= 0 || days > Number(rr.remindDays) || rr.lastReminded === rr.nextDate) continue
                if (!root._mark("_notified", "rec:" + rr.id + "@" + rr.nextDate)) continue
                var when = days === 1 ? "tomorrow" : "in " + days + " days"
                var amount = (rr.type === "income" ? "+" : "\u2212") + Db.formatMoney(rr.amount, rr.currency)
                root.notify(root.recurGlyph, "normal",
                    rr.type === "income" ? rr.name + " expected " + when : rr.name + " renews " + when,
                    amount + " · " + Db.scheduleText(rr) + " · added automatically", ["openTab", "recurring"])
                ;(function(id, d) {
                    root._write("remind", function() { return Db.markRecurringRemindedSql(id, d) })
                })(rr.id, rr.nextDate)
            }
        }

        // 3. Debt reminders, once per day inside the window or when overdue.
        if (root.notifyDebts) {
            for (var k = 0; k < root.debts.length; ++k) {
                var d = root.debts[k]
                var rem = Db.debtRemaining(d)
                if (!Dec.isPositive(rem) || !d.dueDate) continue
                var left = Db.daysBetween(t, d.dueDate)
                if (left > Number(d.remindDays) || d.lastNotified === t) continue
                if (!root._mark("_notified", "debt:" + d.id + "@" + t)) continue
                var money = Db.formatMoney(rem, d.currency)
                var label = root.dueLabel(d.dueDate)
                var head = d.direction === "owed" ? d.person + " owes you " + money + " — " + label
                                                  : "Pay " + d.person + " " + money + " — " + label
                root.notify(root.debtGlyph, left < 0 ? "critical" : "normal", head,
                    "Click to confirm a payment. Nothing is recorded until you confirm.", ["payDebt", String(d.id)])
                ;(function(id) {
                    root._write("remind", function() { return Db.markDebtNotifiedSql(id, t) })
                })(d.id)
            }
        }
    }

    // Collapse a burst of recurring adds (catch-up, several rules) into one notification.
    property Timer addedNotifyTimer: Timer {
        interval: 800
        onTriggered: {
            var list = root._added
            root._added = []
            if (!root.notifyRecurringAdded || list.length === 0) return
            var total = 0, parts = []
            for (var i = 0; i < list.length; ++i) {
                var r = list[i].rule
                total += list[i].count
                parts.push(r.name + " " + (r.type === "income" ? "+" : "\u2212") + Db.formatMoney(r.amount, r.currency)
                    + (list[i].count > 1 ? " ×" + list[i].count : ""))
            }
            root.notify(root.recurGlyph, "low",
                total === 1 ? "Added recurring payment" : "Added " + total + " recurring payments",
                parts.join(", "), ["openTab", "transactions"])
        }
    }

    // ------------------------------------------------------------------ watcher
    // Watch-only: preload is off so the shell never reads the db into memory
    // (the sqlite3 CLI checkpoints the WAL into the main file when it exits,
    // so every write touches it). reload() after init re-binds the watcher
    // once the file exists on first run.
    property FileView dbFile: FileView {
        path: root.dbPath
        preload: false
        watchChanges: true
        printErrors: false
        onFileChanged: if (root.ready) root.externalReloadDebounce.restart()
    }
    property Timer externalReloadDebounce: Timer { interval: 250; onTriggered: root.load() }
    property Timer postWriteReload: Timer { interval: 60; onTriggered: root.load() }
    // Month rollover (and a safety net for missed watcher events).
    property Timer refreshTimer: Timer {
        interval: 5 * 60 * 1000
        running: root.ready
        repeat: true
        onTriggered: root.load()
    }

    // ------------------------------------------------------------------ public API
    function init() {
        if (root.ready || root._current) return
        root._enqueue("init", Db.initCommand(root.dataDir, root.dbPath, root.legacyDbPath))
    }

    function addTransaction(type, amount, currency, categoryId, note, occurredAt) {
        return root._write("add", function() {
            return Db.addTransactionSql(type, amount, currency, categoryId, note, occurredAt)
        })
    }
    function addTransactionByName(type, amount, currency, categoryName, note) {
        return root._write("add", function() {
            return Db.addTransactionByNameSql(type, amount, currency, categoryName, note, 0)
        })
    }
    function deleteTransaction(id) {
        return root._write("delete", function() { return Db.deleteTransactionSql(id) })
    }
    function addCategory(name, type, color) {
        return root._write("category", function() { return Db.addCategorySql(name, type, color) })
    }
    function renameCategory(id, name) {
        return root._write("category", function() { return Db.renameCategorySql(id, name) })
    }
    function setCategoryColor(id, color) {
        return root._write("category", function() { return Db.setCategoryColorSql(id, color) })
    }
    function setShowBalance(show) {
        return root._write("setting", function() { return Db.setSettingSql("show_balance", show ? "1" : "0") })
    }
    // ---- debts
    function addDebt(f) { return root._write("debt", function() { return Db.addDebtSql(f) }) }
    function findDebt(id) {
        for (var i = 0; i < root.debts.length; ++i) if (Number(root.debts[i].id) === Number(id)) return root.debts[i]
        return null
    }
    function updateDebt(id, f) {
        var d = root.findDebt(id)
        if (d && Dec.cmp(String(f.amount), String(d.paid)) < 0) {        // exact guard
            root.fail("The amount can't be less than what's already been repaid")
            return false
        }
        return root._write("debt", function() { return Db.updateDebtSql(id, f) }, function(out) {
            if (out.split("\n").pop() !== "1") root.fail("The amount can't be less than what's already been repaid")
        })
    }
    function deleteDebt(id) {
        return root._write("debt-delete", function() { return Db.deleteDebtSql(id) }, function(out) {
            if (out.split("\n").pop() !== "1") root.fail("Can't delete it: a goal has already spent a repayment it received")
        })
    }
    // The only path from a debt into transactions. `done(ok)` reports the outcome.
    // `dest` (money owed to you): "income" (default) | "savings" | "goal:<id>";
    // the last two record no transaction (see Db.confirmDebtPaymentSql).
    function confirmDebtPayment(id, amount, dateIso, note, done, dest) {
        var d = root.findDebt(id)
        if (!d || Dec.cmp(String(amount), Db.debtRemaining(d)) > 0) {      // exact guard
            root.fail("Payment not recorded: it's more than what's left on this debt")
            if (done) done(false)
            return false
        }
        return root._write("debt-payment", function() {
            return Db.confirmDebtPaymentSql(id, amount, dateIso, note, dest)
        }, function(out) {
            var ok = out.split("\n").pop() === "1"
            if (!ok) root.fail(dest && dest !== "income" ? "Payment not recorded: the goal is gone or uses another currency"
                                                         : "Payment not recorded: it's more than what's left on this debt")
            if (done) done(ok)
        })
    }
    function deleteDebtPayment(paymentId) {
        return root._write("delete", function() { return Db.deleteDebtPaymentSql(paymentId) }, function(out) {
            if (out.split("\n").pop() !== "1") root.fail("Can't remove it: the goal it went into has spent it since")
        })
    }

    // ---- recurring
    function addRecurring(f) { return root._write("recurring", function() { return Db.addRecurringSql(f) }) }
    function updateRecurring(id, f) { return root._write("recurring", function() { return Db.updateRecurringSql(id, f) }) }
    function setRecurringActive(rule, active) {
        return root._write("recurring", function() {
            return Db.setRecurringActiveSql(rule.id, active, active ? Db.nextOnOrAfter(rule, Db.today()) : null)
        })
    }
    function deleteRecurring(id) { return root._write("recurring", function() { return Db.deleteRecurringSql(id) }) }

    // ---- savings
    // Goal moves are transfers: they never add transactions.
    function findGoal(id) {
        for (var i = 0; i < root.goals.length; ++i) if (Number(root.goals[i].id) === Number(id)) return root.goals[i]
        return null
    }
    function addGoal(f) { return root._write("goal", function() { return Db.addGoalSql(f) }) }
    // `f.opening` (optional) sets the opening balance; it can't drop below
    // what was taken out since.
    function updateGoal(id, f) {
        var g = root.findGoal(id)
        if (g && f.opening !== undefined) {                                  // exact guard
            var after = Dec.add(Dec.sub(Db.goalBalance(g), Db.goalOpening(g)), f.opening === "" ? "0" : String(f.opening))
            if (after.charAt(0) === "-") {
                root.fail("Already saved can't be less than what was taken out of the goal")
                return false
            }
        }
        return root._write("goal", function() { return Db.updateGoalSql(id, f) }, function(out) {
            var lines = out.split("\n")
            if (lines[0] !== "1") root.fail("The currency can't change once money is in the goal")
            else if (f.opening !== undefined && lines[1] !== "1")
                root.fail("Already saved can't be less than what was taken out of the goal")
        })
    }
    function deleteGoal(id) { return root._write("goal-delete", function() { return Db.deleteGoalSql(id) }) }
    // `done(ok)` reports the outcome. Reaching the target notifies once.
    function moveGoal(id, direction, amount, dateIso, note, done) {
        var g = root.findGoal(id)
        var before = g ? Db.goalBalance(g) : "0"
        if (!g || (direction === "out" && Dec.cmp(String(amount), before) > 0)) {   // exact guard
            root.fail("Not moved: that's more than is saved in this goal")
            if (done) done(false)
            return false
        }
        return root._write("goal-move", function() {
            return Db.addGoalMoveSql(id, direction, amount, dateIso, note)
        }, function(out) {
            var ok = out.split("\n").pop() === "1"
            if (!ok) root.fail("Not moved: that's more than is saved in this goal")
            if (ok && direction === "in" && Dec.cmp(before, String(g.target)) < 0
                    && Dec.cmp(Dec.add(before, String(amount)), String(g.target)) >= 0)
                root.notify(root.savingsGlyph, "normal", "Goal reached: " + g.name,
                    Db.formatMoney(g.target, g.currency) + " saved", ["openTab", "savings"])
            if (done) done(ok)
        })
    }
    function deleteGoalMove(moveId) {
        return root._write("delete", function() { return Db.deleteGoalMoveSql(moveId) }, function(out) {
            if (out.split("\n").pop() !== "1") root.fail("Can't remove it: money taken out later depends on it")
        })
    }
    function setSavingsTarget(mode, value) {
        return root._write("setting", function() { return Db.setSavingsTargetSql(mode, value, root.mainCurrency) })
    }
    function clearSavingsTarget() {
        return root._write("setting", function() { return Db.clearSavingsTargetSql() })
    }
    function setExistingSavings(amount, currency, dateIso) {
        return root._write("setting", function() { return Db.setExistingSavingsSql(amount, currency, dateIso) })
    }
    function clearExistingSavings() {
        return root._write("setting", function() { return Db.clearExistingSavingsSql() })
    }

    function setNotify(key, on) {
        return root._write("setting", function() {
            if (["notify_debts", "notify_recurring_added", "notify_recurring_remind"].indexOf(key) < 0) throw new Error("unknown setting " + key)
            return Db.setSettingSql(key, on ? "1" : "0")
        })
    }

    function setMainCurrency(code) {
        return root._write("setting", function() {
            if (!Db.isFiat(code)) throw new Error("unknown currency: " + code)
            return Db.setSettingSql("main_currency", String(code).toUpperCase())
        })
    }
    function setRatesAuto(on) {
        return root._write("setting", function() { return Db.setSettingSql("rates_auto", on ? "1" : "0") })
    }
    function updateRatesNow() {
        root.ratesError = ""
        root.refreshRates(true)
    }
    function setCategoryArchived(id, archived) {
        return root._write("category", function() { return Db.setCategoryArchivedSql(id, archived) })
    }
}
