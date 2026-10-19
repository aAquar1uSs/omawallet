// Node tests for data/Db.js (loaded with its Decimal.js import via load.mjs).
// SQL is exercised against a real temporary database via the sqlite3 CLI.
import { test } from "node:test"
import assert from "node:assert/strict"
import { mkdtempSync, rmSync, existsSync } from "node:fs"
import { execFileSync } from "node:child_process"
import { tmpdir } from "node:os"
import { join, dirname } from "node:path"
import { Db } from "./load.mjs"

const TINY = "0.000000000000000001"

function withDb(fn) {
  const dir = mkdtempSync(join(tmpdir(), "omawallet-test-"))
  const dbPath = join(dir, "data", "omawallet.db")
  const run = (argv) => execFileSync(argv[0], argv.slice(1), { encoding: "utf8" })
  try {
    run(Db.initCommand(join(dir, "data"), dbPath))
    fn({ dbPath, sql: (s) => run(Db.sqliteCommand(dbPath, s)) })
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
}

const at = (y, m, d) => Math.floor(new Date(y, m, d, 12).getTime() / 1000)

test("parseAmount uses the currency's decimals", () => {
  assert.equal(Db.parseAmount("12", "USD"), "12")
  assert.equal(Db.parseAmount("12,50", "USD"), "12.5")
  assert.equal(Db.parseAmount("1 234,56", "EUR"), "1234.56")
  assert.equal(Db.parseAmount("1,234.56", "USD"), "1234.56")
  assert.equal(Db.parseAmount("1,234", "USD"), "1234")
  assert.equal(Db.parseAmount("0.29", "USD"), "0.29")
  assert.equal(Db.parseAmount("1500", "JPY"), "1500")
  assert.equal(Db.parseAmount("1500.5", "JPY"), null)
  assert.equal(Db.parseAmount("1.234", "KWD"), "1.234")
  for (const bad of ["", "abc", "-5", "0", "0.00", "1.234.5x", "12.345", null, undefined])
    assert.equal(Db.parseAmount(bad, "USD"), null, String(bad))
  assert.equal(Db.currencyDecimals("JPY"), 0)
  assert.equal(Db.currencyDecimals("BHD"), 3)
  assert.equal(Db.currencyDecimals("UAH"), 2)
})

test("formatMoney", () => {
  assert.equal(Db.formatMoney("1234.56", "USD"), "$1,234.56")
  assert.equal(Db.formatMoney("-5", "EUR"), "−€5.00")
  assert.equal(Db.formatMoney("0.05", "UAH"), "₴0.05")
  assert.equal(Db.formatMoney("10", "PLN"), "10.00 zł")
  assert.equal(Db.formatMoney("10", "CHF"), "10.00 CHF")
  assert.equal(Db.formatMoney("1240", "USD", { sign: true, compact: true }), "+$1,240")
  assert.equal(Db.formatMoney("99.5", "USD", { compact: true }), "$99.50")
  assert.equal(Db.formatMoney("0", "USD", { sign: true }), "$0.00")
  assert.equal(Db.formatMoney("1500", "JPY"), "¥1,500")
  assert.equal(Db.formatMoney("12.3456", "KWD"), "12.346 KWD")
  assert.equal(Db.formatMoney(22.274, "USD"), "$22.27")       // Numbers (converted values)
  assert.equal(Db.formatMoney(-0.001, "USD", { sign: true }), "$0.00")
})

test("month helpers", () => {
  const r = Db.monthRange(2026, 1)
  assert.equal(new Date(r.start * 1000).getDate(), 1)
  assert.equal(new Date(r.end * 1000).getMonth(), 2)
  assert.equal(Db.daysInMonth(2028, 1), 29)
  assert.equal(Db.parseDate("2026-02-30"), -1)
  assert.equal(Db.parseDate("nope"), -1)
  assert.equal(new Date(Db.parseDate("2025-03-04") * 1000).getHours(), 12)
  assert.equal(Db.q("it's"), "'it''s'")
})

test("schema seeds default categories once and reaches the current version", () => {
  withDb(({ dbPath, sql }) => {
    assert.equal(sql("SELECT COUNT(*) FROM categories;").trim(), "15") // 12 defaults + Subscriptions + Debt×2
    const [cmd, ...args] = Db.initCommand(dirname(dbPath), dbPath)
    execFileSync(cmd, args) // idempotent
    assert.equal(sql("SELECT COUNT(*) FROM categories;").trim(), "15")
    assert.equal(sql("PRAGMA user_version;").trim(), String(Db.MIGRATIONS.length))
    assert.ok(!existsSync(dbPath + ".bak-v0")) // fresh databases aren't backed up
  })
})

test("add, load and aggregate a month", () => {
  withDb(({ sql }) => {
    const food = Number(sql("SELECT id FROM categories WHERE name = 'Food';").trim())
    const out = sql(Db.addTransactionSql("expense", "12.5", "usd", food, "lunch 'n coffee", at(2026, 9, 5)))
    assert.match(out.trim(), /^\d+$/)
    sql(Db.addTransactionSql("income", "1000", "USD", -1, "", at(2026, 9, 6)))
    sql(Db.addTransactionByNameSql("expense", "3", "EUR", "transport", null, at(2026, 9, 6)))
    sql(Db.addTransactionByNameSql("expense", "7", "USD", "does-not-exist", null, at(2026, 9, 6)))
    sql(Db.addTransactionSql("expense", "9.99", "USD", food, "", at(2026, 10, 1))) // next month: not counted

    const load = Db.parseLoad(sql(Db.loadSql(2026, 9)))
    assert.equal(load.transactions.length, 4)
    assert.equal(load.settings.currency, "USD") // last used
    assert.deepEqual(Db.totalsFor(load, "USD"), { income: "1000", expense: "19.5", balance: "980.5" })
    assert.deepEqual(Db.totalsFor(load, "EUR"), { income: "0", expense: "3", balance: "-3" })
    assert.deepEqual(Db.totalsFor(load, "GBP"), { income: "0", expense: "0", balance: "0" })
    assert.deepEqual(load.totals.map(t => t.currency), ["USD", "EUR"]) // most entries first
    assert.equal(load.transactions.find(t => t.amount === "12.5").note, "lunch 'n coffee")
    assert.equal(load.transactions.find(t => t.currency === "EUR").category, "Transport")
    assert.equal(load.transactions.find(t => t.amount === "7").category, "Other")

    const series = Db.dailySeries(load, "USD", 2026, 9)
    assert.equal(series.expense.length, 31)
    assert.equal(series.expense[4], 12.5)
    assert.equal(series.expense[5], 7)
    assert.equal(series.income[5], 1000)
    assert.deepEqual(Db.categorySlices(load, "USD", "expense").map(s => [s.label, s.amount]), [["Food", "12.5"], ["Other", "7"]])
  })
})

test("18-decimal amounts round-trip and sum exactly", () => {
  withDb(({ sql }) => {
    for (let i = 0; i < 3; i++) sql(Db.addTransactionSql("income", TINY, "USD", null, "", at(2026, 9, 2)))
    sql(Db.addTransactionSql("income", "123456789012345.123456789012345678", "USD", null, "", at(2026, 9, 2)))
    const load = Db.parseLoad(sql(Db.loadSql(2026, 9)))
    assert.equal(load.transactions.filter(t => t.amount === TINY).length, 3)
    assert.equal(Db.totalsFor(load, "USD").income, "123456789012345.123456789012345681")
    assert.throws(() => Db.addTransactionSql("income", "0.0000000000000000001", "USD", null))
    assert.throws(() => Db.addTransactionSql("income", "1.50", "USD", null)) // not canonical
    assert.throws(() => sql("INSERT INTO transactions (type, amount, currency, occurred_at, created_at) VALUES ('income', '1e5', 'USD', 0, 0);"))
  })
})

test("empty month loads cleanly", () => {
  withDb(({ sql }) => {
    const load = Db.parseLoad(sql(Db.loadSql(2026, 0)))
    assert.deepEqual(load.transactions, [])
    assert.deepEqual(load.totals, [])
    assert.equal(load.categories.length, 15)
    assert.deepEqual(Db.totalsFor(load, "USD"), { income: "0", expense: "0", balance: "0" })
  })
})

test("delete, categories and settings", () => {
  withDb(({ sql }) => {
    const id = Number(sql(Db.addTransactionSql("expense", "1", "USD", null, "", 0)).trim().split("\n")[0])
    sql(Db.deleteTransactionSql(id))
    assert.equal(sql("SELECT COUNT(*) FROM transactions;").trim(), "0")

    sql(Db.addCategorySql("Pets", "expense", "#123456"))
    const pets = Number(sql("SELECT id FROM categories WHERE name = 'Pets';").trim())
    sql(Db.renameCategorySql(pets, "Pet care"))
    sql(Db.setCategoryColorSql(pets, "#abcdef"))
    sql(Db.setCategoryArchivedSql(pets, true))
    assert.equal(sql("SELECT name || '|' || color || '|' || archived FROM categories WHERE id = " + pets + ";").trim(), "Pet care|#abcdef|1")
    assert.throws(() => Db.setCategoryColorSql(pets, "red; DROP TABLE x"))
    assert.throws(() => Db.addCategorySql("  ", "expense"))
    assert.throws(() => Db.addTransactionSql("expense", "0", "USD", null))
    assert.throws(() => Db.addTransactionSql("expense", "10", "dollars", null))

    sql(Db.setSettingSql("show_balance", "0"))
    assert.equal(Db.parseLoad(sql(Db.loadSql(2026, 0))).settings.show_balance, "0")
    sql(Db.setSettingSql("currency", "UAH"))
    sql(Db.setSettingSql("currency", "EUR"))
    assert.equal(sql("SELECT value FROM settings WHERE key = 'currency';").trim(), "EUR")
  })
})

test("deleting a category keeps its transactions uncategorized", () => {
  withDb(({ sql }) => {
    sql(Db.addCategorySql("Temp", "expense"))
    const cat = Number(sql("SELECT id FROM categories WHERE name = 'Temp';").trim())
    sql(Db.addTransactionSql("expense", "1", "USD", cat, "", 0))
    sql("DELETE FROM categories WHERE id = " + cat + ";")
    assert.equal(sql("SELECT IFNULL(category_id, 'null') FROM transactions;").trim(), "null")
  })
})

// ------------------------------------------------------------------ exchange rates

const FEED = JSON.stringify({ date: "2026-10-05", usd: { usd: 1, eur: 0.9, uah: 45, btc: 0.00001, xau: 0.0004, pln: -1, abc: 3 } })

test("parseRates keeps fiat only", () => {
  const snap = Db.parseRates(FEED)
  assert.equal(snap.date, "2026-10-05")
  assert.deepEqual(snap.rates, { USD: 1, EUR: 0.9, UAH: 45 })
  assert.equal(Db.parseRates("not json"), null)
  assert.equal(Db.parseRates(JSON.stringify({ date: "x", usd: {} })), null)
  assert.equal(Db.parseRates(JSON.stringify({ date: "2026-10-05", usd: { btc: 1 } })), null)
  assert.ok(Db.isFiat("uah") && !Db.isFiat("BTC"))
  assert.throws(() => Db.ratesUrls("2026-1-1"))
  assert.match(Db.ratesUrls("2025-01-15")[0], /currency-api@2025-01-15\//)
})

const saveRates = (sql, date, rates) => sql(Db.saveRatesSql({ date, rates }))

test("conversion uses the rate snapshot of each entry's day", () => {
  withDb(({ sql }) => {
    saveRates(sql, "2026-10-03", { USD: 1, EUR: 0.5, UAH: 40 })
    saveRates(sql, "2026-10-10", { USD: 1, EUR: 0.8, UAH: 50 })
    sql(Db.setSettingSql("main_currency", "UAH"))
    sql(Db.addTransactionSql("expense", "10", "EUR", null, "", at(2026, 9, 1)))  // before first snapshot → oldest: 10 EUR = 20 USD = 800 UAH
    sql(Db.addTransactionSql("expense", "10", "EUR", null, "", at(2026, 9, 5)))  // snapshot 03 → 800 UAH
    sql(Db.addTransactionSql("income", "10", "USD", null, "", at(2026, 9, 11))) // snapshot 10 → 500 UAH
    sql(Db.addTransactionSql("expense", "50", "UAH", null, "", at(2026, 9, 11))) // main currency: unchanged
    sql(Db.addTransactionSql("expense", "7", "CHF", null, "", at(2026, 9, 11)))  // no CHF rate → unconvertible

    const load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    assert.equal(load.main, "UAH")
    assert.equal(load.ratesDate, "2026-10-10")
    assert.deepEqual(Db.convertedTotals(load), { income: 500, expense: 1650, balance: -1150, unconvertible: 1 })
    const conv = Object.fromEntries(load.transactions.map(x => [x.currency + x.amount + x.type, x.converted]))
    assert.equal(conv["EUR10expense"], 800)
    assert.equal(conv["USD10income"], 500)
    assert.equal(conv["CHF7expense"], null)
    assert.deepEqual(load.missingDays, ["2026-10-05", "2026-10-01"])

    const daily = Db.convertedDaily(load, 2026, 9)
    assert.equal(daily.expense[0], 800)
    assert.equal(daily.expense[10], 50)
    assert.equal(daily.income[10], 500)
    assert.deepEqual(Db.convertedSlices(load, "expense").map(s => [s.label, s.value]), [["Uncategorized", 1650]])

    assert.equal(Db.convertLatest(load, "10", "USD", "UAH"), 500)
    assert.equal(Db.convertLatest(load, "50", "UAH", "EUR"), 0.8)
    assert.equal(Db.convertLatest(load, "1", "CHF", "UAH"), null)
    assert.equal(Db.rateLatest(load, "USD", "UAH"), 50)
    assert.equal(Db.rateLatest(load, "UAH", "EUR"), 0.8 / 50)
    assert.equal(Db.rateLatest(load, "UAH", "UAH"), 1)
    assert.equal(Db.rateLatest(load, "CHF", "UAH"), -1)
  })
})

test("conversion rounds to the main currency's decimals", () => {
  withDb(({ sql }) => {
    saveRates(sql, "2026-10-03", { USD: 1, JPY: 150.123 })
    sql(Db.setSettingSql("main_currency", "JPY"))
    sql(Db.addTransactionSql("expense", "1.01", "USD", null, "", at(2026, 9, 5)))
    const load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    assert.equal(load.transactions[0].converted, 152) // 151.62 → ¥152
  })
})

test("conversion without rates falls back to main-only and the default main", () => {
  withDb(({ sql }) => {
    sql(Db.addTransactionSql("expense", "3", "EUR", null, "", at(2026, 9, 2)))
    const load = Db.parseLoad(sql(Db.loadSql(2026, 9, "PLN")))
    assert.equal(load.main, "PLN")
    assert.equal(load.ratesDate, "")
    assert.deepEqual(Db.convertedTotals(load), { income: 0, expense: 0, balance: 0, unconvertible: 1 })
    assert.deepEqual(load.missingDays, [])
  })
})

test("saveRatesSql replaces a day's snapshot", () => {
  withDb(({ sql }) => {
    saveRates(sql, "2026-10-01", { USD: 1, UAH: 40 })
    saveRates(sql, "2026-10-01", { USD: 1, UAH: 41, BTC: 5 })
    assert.equal(sql("SELECT group_concat(currency || '=' || per_usd) FROM (SELECT * FROM rates ORDER BY currency);").trim(), "UAH=41.0,USD=1.0")
    assert.throws(() => Db.saveRatesSql({ date: "bad", rates: { USD: 1 } }))
  })
})

test("every fiat code has a searchable name", () => {
  for (const c of Db.FIAT) assert.ok(Db.CURRENCY_NAMES[c], "missing name for " + c)
  assert.deepEqual(Db.currencyOption("uah"), { value: "UAH", label: "UAH", description: "Ukrainian hryvnia" })
  assert.match(Db.currencyOption("PLN").description, /zloty/)
})

// ------------------------------------------------------------------ calendar math

test("addPeriod clamps month ends and handles leap years", () => {
  assert.equal(Db.addPeriod("2026-01-31", "month", 1, 31), "2026-02-28")
  assert.equal(Db.addPeriod("2026-02-28", "month", 1, 31), "2026-03-31")
  assert.equal(Db.addPeriod("2028-01-31", "month", 1, 31), "2028-02-29")
  assert.equal(Db.addPeriod("2026-11-15", "month", 3, 15), "2027-02-15")
  assert.equal(Db.addPeriod("2028-02-29", "year", 1, 29), "2029-02-28")
  assert.equal(Db.addPeriod("2031-02-28", "year", 1, 29), "2032-02-29")
  assert.equal(Db.addPeriod("2026-12-28", "week", 1), "2027-01-04")
  assert.equal(Db.addPeriod("2026-10-01", "week", 2), "2026-10-15")
  assert.throws(() => Db.addPeriod("2026-10-01", "day", 1))
})

test("dueOccurrences catches up, respects end date and cap", () => {
  const rule = { nextDate: "2026-08-15", freq: "month", every: 1, anchorDay: 15 }
  assert.deepEqual(Db.dueOccurrences(rule, "2026-10-11"), { dates: ["2026-08-15", "2026-09-15"], next: "2026-10-15", ended: false })
  assert.deepEqual(Db.dueOccurrences({ ...rule, endDate: "2026-09-01" }, "2026-10-11"), { dates: ["2026-08-15"], next: "2026-09-15", ended: true })
  assert.equal(Db.dueOccurrences({ nextDate: "2020-01-01", freq: "week", every: 1 }, "2026-10-11", 60).dates.length, 60)
  assert.deepEqual(Db.dueOccurrences(rule, "2026-08-14").dates, [])
  assert.equal(Db.nextOnOrAfter(rule, "2026-10-11"), "2026-10-15")
  assert.equal(Db.daysBetween("2026-10-11", "2026-10-15"), 4)
  assert.equal(Db.daysBetween("2026-03-28", "2026-03-30"), 2) // across DST
  assert.equal(Db.scheduleText({ freq: "month", every: 1, anchorDay: 1, nextDate: "2026-11-01" }), "Monthly on the 1st")
  assert.equal(Db.scheduleText({ freq: "month", every: 2, anchorDay: 22, nextDate: "2026-11-22" }), "Every 2 months on the 22nd")
  assert.equal(Db.scheduleText({ freq: "week", every: 1, anchorDay: 12, nextDate: "2026-10-12" }), "Weekly on Monday")
  assert.equal(Db.scheduleText({ freq: "year", every: 1, anchorDay: 3, nextDate: "2027-03-03" }), "Yearly on Mar 3")
})

// ------------------------------------------------------------------ recurring

test("recurring rules add catch-up transactions exactly once", () => {
  withDb(({ sql }) => {
    const subs = Number(sql("SELECT id FROM categories WHERE name = 'Subscriptions';").trim())
    sql(Db.addRecurringSql({ name: "Netflix", type: "expense", amount: "15.99", currency: "USD", categoryId: subs,
      freq: "month", every: 1, nextDate: "2026-08-15", remindDays: 1 }))
    let load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    const rule = load.recurring[0]
    assert.equal(rule.anchorDay, 15)
    assert.equal(rule.amount, "15.99")
    const applySql = Db.applyRecurringSql(rule, Db.dueOccurrences(rule, "2026-10-11"))
    assert.equal(sql(applySql).trim(), "1")
    assert.equal(sql(applySql).trim(), "0") // stale guard → no-op
    assert.equal(sql("SELECT COUNT(*) || '/' || MIN(amount) FROM transactions WHERE recurring_id = " + rule.id + ";").trim(), "2/15.99")
    assert.equal(sql("SELECT next_date FROM recurring;").trim(), "2026-10-15")
    load = Db.parseLoad(sql(Db.loadSql(2026, 8, "USD")))
    assert.equal(load.transactions[0].recurringName, "Netflix")
    assert.equal(load.transactions[0].category, "Subscriptions")
    assert.equal(new Date(load.transactions[0].occurredAt * 1000).getDate(), 15)

    sql(Db.addRecurringSql({ name: "Gym", type: "expense", amount: "20", currency: "USD", freq: "week", every: 1,
      nextDate: "2026-10-01", endDate: "2026-10-09" }))
    load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    const gym = load.recurring.find(r => r.name === "Gym")
    sql(Db.applyRecurringSql(gym, Db.dueOccurrences(gym, "2026-10-11")))
    assert.equal(sql("SELECT active || ' ' || next_date FROM recurring WHERE name = 'Gym';").trim(), "0 2026-10-15")
    assert.equal(sql("SELECT COUNT(*) FROM transactions WHERE note = 'Gym';").trim(), "2")

    sql(Db.setRecurringActiveSql(rule.id, false))
    assert.equal(sql(Db.applyRecurringSql({ ...rule, nextDate: "2026-10-15" }, { dates: ["2026-10-15"], next: "2026-11-15", ended: false })).trim(), "0")
    sql(Db.setRecurringActiveSql(rule.id, true, "2026-11-15"))
    assert.equal(sql("SELECT active || ' ' || next_date FROM recurring WHERE id = " + rule.id + ";").trim(), "1 2026-11-15")

    sql(Db.deleteRecurringSql(rule.id))
    assert.equal(sql("SELECT COUNT(*) || '/' || COUNT(recurring_id) FROM transactions WHERE note = 'Netflix';").trim(), "2/0")
    assert.throws(() => Db.addRecurringSql({ name: "", type: "expense", amount: "1", currency: "USD", freq: "month", nextDate: "2026-10-01" }))
    assert.throws(() => Db.addRecurringSql({ name: "x", type: "expense", amount: "1", currency: "USD", freq: "month", nextDate: "2026-10-01", endDate: "2026-09-01" }))
  })
})

test("recurring monthly normalization and month summary", () => {
  const load = {
    latestRates: { USD: 1, UAH: 40 },
    recurring: [
      { active: 1, type: "expense", amount: "12", currency: "USD", freq: "month", every: 1, nextDate: "2099-01-05", anchorDay: 5 },
      { active: 1, type: "expense", amount: "12", currency: "USD", freq: "year", every: 1, nextDate: "2099-01-05", anchorDay: 5 },
      { active: 1, type: "income", amount: "1200", currency: "UAH", freq: "week", every: 2, nextDate: "2099-01-05", anchorDay: 5 },
      { active: 0, type: "expense", amount: "999.99", currency: "USD", freq: "month", every: 1, nextDate: "2099-01-05", anchorDay: 5 }
    ],
    transactions: [{ recurringId: 1, type: "expense", converted: 12 }, { recurringId: null, type: "expense", converted: 5 }]
  }
  const m = Db.recurringMonthly(load, "USD")
  assert.equal(m.expense, 13)
  assert.equal(m.income, 65) // 1200 × 52/12/2 = 2600 UAH ÷ 40
  assert.equal(m.activeCount, 3)
  const month = Db.recurringMonth(load, "USD", 2099, 0)
  assert.equal(month.addedExpense, 12)
  assert.equal(month.upcomingExpense, 24) // monthly + yearly on Jan 5
  assert.equal(month.upcomingIncome, 60)  // Jan 5 and 19 (Feb 2 is outside)
})

// ------------------------------------------------------------------ debts

test("debts reach transactions only through confirmed payments", () => {
  withDb(({ sql }) => {
    sql(Db.addDebtSql({ direction: "owe", person: "Oleh", amount: "3000", currency: "UAH", dueDate: "2026-10-20", note: "laptop" }))
    sql(Db.addDebtSql({ direction: "owed", person: "Anna", amount: "50", currency: "USD" }))
    assert.equal(sql("SELECT COUNT(*) FROM transactions;").trim(), "0") // creating debts records nothing
    let load = Db.parseLoad(sql(Db.loadSql(2026, 9, "UAH")))
    const oleh = load.debts.find(d => d.person === "Oleh")
    const anna = load.debts.find(d => d.person === "Anna")
    assert.equal(Db.debtRemaining(oleh), "3000")
    assert.deepEqual(load.totals, [])

    assert.equal(sql(Db.confirmDebtPaymentSql(oleh.id, "1000", "2026-10-11", "first part")).trim(), "1")
    assert.equal(sql(Db.confirmDebtPaymentSql(oleh.id, "2000.01", "2026-10-11", "")).trim(), "0") // overpayment refused
    assert.equal(sql("SELECT COUNT(*) FROM debt_payments;").trim(), "1")
    assert.equal(sql("SELECT type || '|' || amount || '|' || currency || '|' || note FROM transactions;").trim(),
      "expense|1000|UAH|Debt payment to Oleh — first part")
    assert.equal(sql("SELECT c.name FROM transactions t JOIN categories c ON c.id = t.category_id;").trim(), "Debt")

    load = Db.parseLoad(sql(Db.loadSql(2026, 9, "UAH")))
    let d = load.debts.find(x => x.id === oleh.id)
    assert.equal(d.paid, "1000")
    assert.equal(Db.debtRemaining(d), "2000")
    assert.equal(d.payments.length, 1)
    assert.ok(d.payments[0].transactionId > 0)
    assert.equal(load.transactions[0].debtPerson, "Oleh")
    assert.deepEqual(Db.totalsFor(load, "UAH"), { income: "0", expense: "1000", balance: "-1000" })

    assert.equal(sql(Db.confirmDebtPaymentSql(anna.id, "50", "2026-10-11", "")).trim(), "1")
    assert.equal(sql("SELECT type FROM transactions WHERE note = 'Debt repaid by Anna';").trim(), "income")

    sql(Db.deleteDebtPaymentSql(d.payments[0].id))
    assert.equal(sql("SELECT COUNT(*) FROM transactions WHERE type = 'expense';").trim(), "0")
    sql(Db.confirmDebtPaymentSql(oleh.id, "3000", "2026-10-12", ""))
    const txId = sql("SELECT id FROM transactions WHERE debt_payment_id IS NOT NULL AND type = 'expense';").trim()
    sql(Db.deleteTransactionSql(txId))
    assert.equal(sql("SELECT COUNT(*) FROM debt_payments WHERE debt_id = " + oleh.id + ";").trim(), "0")

    sql(Db.confirmDebtPaymentSql(oleh.id, "1000", "2026-10-12", ""))
    assert.equal(sql(Db.updateDebtSql(oleh.id, { direction: "owe", person: "Oleh", amount: "500", currency: "UAH" })).trim(), "0")
    assert.equal(sql(Db.updateDebtSql(oleh.id, { direction: "owe", person: "Oleh K.", amount: "1500", currency: "UAH", dueDate: "2026-11-01" })).trim(), "1")

    load = Db.parseLoad(sql(Db.loadSql(2026, 9, "UAH")))
    load.latestRates = { UAH: 40, USD: 1 }
    const t = Db.debtTotals(load, "UAH")
    assert.equal(t.owe, 500)
    assert.equal(t.owed, 0) // Anna fully repaid
    assert.equal(t.openCount, 1)
    assert.equal(t.nextDue.dueDate, "2026-11-01")

    sql(Db.deleteDebtSql(oleh.id))
    assert.equal(sql("SELECT COUNT(*) FROM transactions WHERE type = 'expense';").trim(), "0")
    assert.equal(sql("SELECT COUNT(*) FROM debt_payments WHERE debt_id = " + oleh.id + ";").trim(), "0")
    assert.throws(() => Db.addDebtSql({ direction: "owe", person: " ", amount: "1", currency: "USD" }))
    assert.throws(() => Db.confirmDebtPaymentSql(anna.id, "0", "2026-10-11"))
  })
})

test("debt payments are exact at 18 decimals", () => {
  withDb(({ sql }) => {
    sql(Db.addDebtSql({ direction: "owe", person: "X", amount: "1", currency: "USD" }))
    const id = Db.parseLoad(sql(Db.loadSql(2026, 9))).debts[0].id
    sql(Db.confirmDebtPaymentSql(id, "0.999999999999999999", "2026-10-11", ""))
    const d = Db.parseLoad(sql(Db.loadSql(2026, 9))).debts[0]
    assert.equal(Db.debtRemaining(d), TINY)
  })
})

// ------------------------------------------------------------------ savings

test("goals: moves are transfers, withdrawals can't exceed the balance", () => {
  withDb(({ sql }) => {
    sql(Db.addGoalSql({ name: "Vacation", target: "1000", currency: "USD", deadline: "2027-06-15" }))
    assert.throws(() => Db.addGoalSql({ name: " ", target: "1", currency: "USD" }))
    assert.throws(() => Db.addGoalSql({ name: "x", target: "0", currency: "USD" }))
    assert.throws(() => Db.addGoalSql({ name: "x", target: "1", currency: "USD", deadline: "2027-02-30" }))
    let load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    const g = load.goals[0]
    assert.equal(g.name, "Vacation")
    assert.equal(g.saved, "0")

    assert.equal(sql(Db.addGoalMoveSql(g.id, "in", "300.5", "2026-10-02", "first")).trim(), "1")
    assert.equal(sql(Db.addGoalMoveSql(g.id, "in", "100", "2026-09-20", "")).trim(), "1")
    assert.equal(sql(Db.addGoalMoveSql(g.id, "out", "400.51", "2026-10-03", "")).trim(), "0") // more than saved
    assert.equal(sql(Db.addGoalMoveSql(g.id, "out", "50", "2026-10-04", "")).trim(), "1")
    assert.equal(sql("SELECT COUNT(*) FROM transactions;").trim(), "0") // never touches transactions

    load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    const v = load.goals[0]
    assert.equal(v.saved, "350.5")
    assert.equal(v.moves.length, 3)
    assert.equal(v.moves[0].date, "2026-10-04") // newest first
    assert.deepEqual(Db.goalProgress(v), { saved: "350.5", remaining: "649.5", fraction: 0.3505, reached: false })

    // The 300.5 deposit can't go while the 50 withdrawal leaves too little behind.
    const dep = v.moves.find(m => m.amount === "300.5")
    const wd = v.moves.find(m => m.direction === "out")
    sql(Db.addGoalMoveSql(g.id, "out", "300", "2026-10-05", ""))
    assert.equal(sql(Db.deleteGoalMoveSql(dep.id)).trim(), "0")
    assert.equal(sql(Db.deleteGoalMoveSql(wd.id)).trim(), "1")

    // Currency is locked once money has moved.
    assert.equal(sql(Db.updateGoalSql(g.id, { name: "Trip", target: "2000", currency: "EUR" })).trim(), "0")
    assert.equal(sql(Db.updateGoalSql(g.id, { name: "Trip", target: "2000", currency: "USD", color: "#26a269" })).trim(), "1")
    load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    assert.equal(load.goals[0].name, "Trip")
    assert.equal(load.goals[0].deadline, null)

    sql(Db.deleteGoalSql(g.id))
    assert.equal(sql("SELECT COUNT(*) FROM goal_moves;").trim(), "0")
  })
})

test("goal opening balance: counts toward progress, not toward a month", () => {
  withDb(({ sql }) => {
    sql(Db.addGoalSql({ name: "Cushion", target: "1000", currency: "USD", opening: "400" }))
    sql(Db.addGoalSql({ name: "Bike", target: "500", currency: "USD", opening: "" }))
    assert.throws(() => Db.addGoalSql({ name: "x", target: "1", currency: "USD", opening: "-5" }))
    let load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    const [g, bike] = load.goals
    assert.equal(g.saved, "400")
    assert.equal(Db.goalOpening(g), "400")
    assert.equal(bike.moves.length, 0)
    assert.equal(sql("SELECT COUNT(*) FROM transactions;").trim(), "0")

    // The opening move lists last and isn't this month's contribution.
    sql(Db.addGoalMoveSql(g.id, "in", "100", Db.today(), ""))
    load = Db.parseLoad(sql(Db.loadSql(new Date().getFullYear(), new Date().getMonth(), "USD")))
    assert.equal(load.goals[0].moves.at(-1).opening, 1)
    const st = Db.savingsStatus(load, new Date().getFullYear(), new Date().getMonth(), "USD")
    assert.equal(st.contributed, 100)
    assert.equal(st.inGoals, 500)

    // Change, add later, remove; lowering below what was taken out is refused.
    assert.equal(sql(Db.setGoalOpeningSql(g.id, "450")).trim(), "1")
    assert.equal(sql(Db.setGoalOpeningSql(bike.id, "50")).trim(), "1")
    sql(Db.addGoalMoveSql(g.id, "out", "500", Db.today(), ""))           // balance 50
    assert.equal(sql(Db.setGoalOpeningSql(g.id, "399")).trim(), "0")
    assert.equal(sql(Db.setGoalOpeningSql(g.id, "")).trim(), "0")
    assert.equal(sql(Db.setGoalOpeningSql(g.id, "400")).trim(), "1")     // balance 0
    assert.equal(sql(Db.setGoalOpeningSql(bike.id, "")).trim(), "1")
    load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    assert.deepEqual(load.goals.map(x => [x.saved, Db.goalOpening(x)]), [["0", "400"], ["0", "0"]])

    // updateGoalSql sets it too (second line).
    assert.equal(sql(Db.updateGoalSql(bike.id, { name: "Bike", target: "500", currency: "USD", opening: "75" })).trim(), "1\n1")
    load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    assert.equal(load.goals[1].saved, "75")
  })
})

test("existing savings: amount as of a day plus what was saved since", () => {
  withDb(({ sql }) => {
    saveRates(sql, "2026-01-01", { USD: 1, UAH: 40 })
    sql(Db.setSettingSql("main_currency", "UAH"))
    sql(Db.addTransactionSql("income", "9999", "UAH", null, "", at(2026, 8, 30)))  // before: not counted
    sql(Db.addTransactionSql("income", "100", "USD", null, "", at(2026, 9, 1)))    // 4000, the day itself counts
    sql(Db.addTransactionSql("expense", "1500", "UAH", null, "", at(2026, 9, 3)))
    sql(Db.addTransactionSql("expense", "10", "EUR", null, "", at(2026, 9, 4)))    // no rate

    let load = Db.parseLoad(sql(Db.loadSql(2026, 9, "UAH")))
    assert.equal(Db.existingSavings(load), null)
    assert.equal(Db.totalSavings(load, "UAH"), null)

    assert.throws(() => Db.setExistingSavingsSql("0", "UAH", "2026-10-01"))
    assert.throws(() => Db.setExistingSavingsSql("5", "XX", "2026-10-01"))
    assert.throws(() => Db.setExistingSavingsSql("5", "UAH", "2026-02-30"))
    sql(Db.setExistingSavingsSql("1000", "USD", "2026-10-01"))
    load = Db.parseLoad(sql(Db.loadSql(2026, 8, "UAH")))                        // any viewed month
    assert.deepEqual(Db.existingSavings(load), { amount: "1000", currency: "USD", date: "2026-10-01" })
    assert.deepEqual(Db.totalSavings(load, "UAH"),
      { existing: { amount: "1000", currency: "USD", date: "2026-10-01" }, existingMain: 40000, since: 2500,
        repaid: 0, repaidCount: 0, total: 42500, unconvertible: 1 })

    sql(Db.clearExistingSavingsSql())
    load = Db.parseLoad(sql(Db.loadSql(2026, 9, "UAH")))
    assert.equal(Db.totalSavings(load, "UAH"), null)
  })
})

test("repayments owed to you can go straight to savings or a goal", () => {
  withDb(({ sql }) => {
    saveRates(sql, "2026-01-01", { USD: 1, UAH: 40 })
    sql(Db.setSettingSql("main_currency", "UAH"))
    sql(Db.addDebtSql({ direction: "owed", person: "Ira", amount: "3000", currency: "UAH", startDate: "2026-09-01" }))
    sql(Db.addDebtSql({ direction: "owe", person: "Max", amount: "100", currency: "UAH", startDate: "2026-09-01" }))
    sql(Db.addGoalSql({ name: "Car", target: "50000", currency: "UAH" }))
    sql(Db.addGoalSql({ name: "Trip", target: "500", currency: "USD" }))
    let load = Db.parseLoad(sql(Db.loadSql(2026, 9, "UAH")))
    const ira = load.debts.find(d => d.person === "Ira"), max = load.debts.find(d => d.person === "Max")
    const car = load.goals.find(g => g.name === "Car"), trip = load.goals.find(g => g.name === "Trip")
    assert.equal(Db.totalSavings(load, "UAH"), null)

    assert.throws(() => Db.confirmDebtPaymentSql(ira.id, "1", "2026-10-02", "", "goal:x"))
    assert.equal(sql(Db.confirmDebtPaymentSql(max.id, "50", "2026-10-02", "", "savings")).trim(), "0")          // only money owed to you
    assert.equal(sql(Db.confirmDebtPaymentSql(ira.id, "50", "2026-10-02", "", "goal:" + trip.id)).trim(), "0") // other currency
    assert.equal(sql(Db.confirmDebtPaymentSql(ira.id, "1000", "2026-10-02", "", "savings")).trim(), "1")
    assert.equal(sql(Db.confirmDebtPaymentSql(ira.id, "1500", "2026-10-03", "cash", "goal:" + car.id)).trim(), "1")
    assert.equal(sql(Db.confirmDebtPaymentSql(ira.id, "500", "2026-10-04", "")).trim(), "1")                   // as income
    assert.equal(sql("SELECT COUNT(*) FROM transactions;").trim(), "1")
    assert.equal(sql("SELECT COUNT(*) FROM debt_payments;").trim(), "3")

    load = Db.parseLoad(sql(Db.loadSql(2026, 9, "UAH")))
    const debt = load.debts.find(d => d.person === "Ira")
    assert.equal(Db.debtRemaining(debt), "0")
    assert.deepEqual(debt.payments.map(p => [p.amount, p.toSavings, p.goalName, p.transactionId !== null]),
      [["500", 0, null, true], ["1500", 1, "Car", false], ["1000", 1, null, false]])
    const g = load.goals.find(x => x.name === "Car")
    assert.equal(g.saved, "1500")
    assert.equal(g.moves[0].note, "Repaid by Ira — cash")
    // Not income, not this month's contribution to goals; all of it is in the total.
    const st = Db.savingsStatus(load, 2026, 9, "UAH")
    assert.deepEqual([st.income, st.saved, st.contributed, st.inGoals], [500, 500, 0, 1500])
    let t = Db.totalSavings(load, "UAH")
    assert.deepEqual([t.existing, t.since, t.repaid, t.repaidCount, t.total], [null, 0, 2500, 2, 2500])

    // With existing savings, earlier repayments are already part of it; the
    // income one counts once, through "since".
    sql(Db.setExistingSavingsSql("10000", "UAH", "2026-10-03"))
    load = Db.parseLoad(sql(Db.loadSql(2026, 9, "UAH")))
    t = Db.totalSavings(load, "UAH")
    assert.deepEqual([t.since, t.repaid, t.repaidCount, t.total], [500, 1500, 1, 12000])

    // Deleting the repayment also takes it out of the goal, unless it was spent from there.
    const goalPay = debt.payments.find(p => p.goalName === "Car")
    sql(Db.addGoalMoveSql(g.id, "out", "1000", "2026-10-05", ""))
    assert.equal(sql(Db.deleteDebtPaymentSql(goalPay.id)).trim(), "0")
    assert.equal(sql(Db.deleteDebtSql(debt.id)).trim(), "0")
    assert.equal(sql("SELECT COUNT(*) FROM debt_payments;").trim(), "3")
    assert.equal(sql("SELECT COUNT(*) FROM transactions;").trim(), "1")
    sql(Db.addGoalMoveSql(g.id, "in", "1000", "2026-10-06", ""))
    assert.equal(sql(Db.deleteDebtPaymentSql(goalPay.id)).trim(), "1")
    assert.equal(sql("SELECT COUNT(*) FROM goal_moves WHERE debt_payment_id IS NOT NULL;").trim(), "0")
    assert.equal(sql(Db.deleteDebtSql(debt.id)).trim(), "1")
    assert.equal(sql("SELECT COUNT(*) FROM debt_payments;").trim(), "0")
    assert.equal(sql("SELECT COUNT(*) FROM transactions;").trim(), "0")
  })
})

test("goalMonthlyNeeded spreads the remainder over the months left", () => {
  const goal = { target: "1200", currency: "USD", deadline: "2027-10-01", moves: [{ direction: "in", amount: "200" }] }
  assert.deepEqual(Db.goalMonthlyNeeded(goal, "2026-10-11"), { perMonth: 83.34, months: 12, overdue: false })
  assert.deepEqual(Db.goalMonthlyNeeded({ ...goal, deadline: "2026-10-31" }, "2026-10-11"), { perMonth: 1000, months: 1, overdue: false })
  assert.deepEqual(Db.goalMonthlyNeeded({ ...goal, deadline: "2026-09-01" }, "2026-10-11"), { perMonth: 1000, months: 0, overdue: true })
  assert.equal(Db.goalMonthlyNeeded({ ...goal, deadline: null }, "2026-10-11"), null)
  assert.equal(Db.goalMonthlyNeeded({ ...goal, moves: [{ direction: "in", amount: "1200" }] }, "2026-10-11"), null)
})

test("savings target: amount or percent, history and stats", () => {
  withDb(({ sql }) => {
    saveRates(sql, "2026-01-01", { USD: 1, UAH: 40 })
    sql(Db.setSettingSql("main_currency", "UAH"))
    // Aug: +40000 −30000 · Sep: +1000 USD (40000) −35000 · Oct: +40000 −10000
    sql(Db.addTransactionSql("income", "40000", "UAH", null, "", at(2026, 7, 1)))
    sql(Db.addTransactionSql("expense", "30000", "UAH", null, "", at(2026, 7, 2)))
    sql(Db.addTransactionSql("income", "1000", "USD", null, "", at(2026, 8, 1)))
    sql(Db.addTransactionSql("expense", "35000", "UAH", null, "", at(2026, 8, 2)))
    sql(Db.addTransactionSql("income", "40000", "UAH", null, "", at(2026, 9, 1)))
    sql(Db.addTransactionSql("expense", "10000", "UAH", null, "", at(2026, 9, 2)))
    sql(Db.addTransactionSql("expense", "1", "UAH", null, "", at(2025, 9, 2))) // 13 months back: outside

    let load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    assert.equal(Db.savingsTarget(load), null)
    let hist = Db.savingsHistory(load, 2026, 9)
    assert.equal(hist.length, 12)
    assert.equal(hist[0].key, "2025-11")
    assert.deepEqual(hist.slice(-3).map(h => [h.key, h.saved, h.target, h.met]),
      [["2026-08", 10000, null, false], ["2026-09", 5000, null, false], ["2026-10", 30000, null, false]])
    assert.equal(hist[0].empty, true)

    assert.throws(() => Db.setSavingsTargetSql("percent", 0))
    assert.throws(() => Db.setSavingsTargetSql("amount", "-5", "UAH"))
    sql(Db.setSavingsTargetSql("amount", "8000", "UAH"))
    load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    assert.deepEqual(Db.savingsTarget(load), { mode: "amount", value: "8000", currency: "UAH" })
    hist = Db.savingsHistory(load, 2026, 9)
    assert.deepEqual(hist.slice(-3).map(h => h.met), [true, false, true])
    let stats = Db.savingsStats(hist, "2026-10")
    assert.equal(stats.months, 3)
    assert.equal(stats.average, 15000)
    assert.equal(stats.best.key, "2026-10")
    assert.equal(stats.streak, 1)

    // An unfinished current month that hasn't hit the target yet doesn't break the streak.
    hist[11] = { ...hist[11], met: false }
    assert.equal(Db.savingsStats(hist, "2026-10").streak, 0)
    hist[10] = { ...hist[10], met: true }
    assert.equal(Db.savingsStats(hist, "2026-10").streak, 2) // Sep + Aug
    assert.equal(Db.savingsStats(hist, "2026-11").streak, 0) // a past month must count

    sql(Db.setSavingsTargetSql("percent", "20"))
    load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    hist = Db.savingsHistory(load, 2026, 9)
    assert.deepEqual(hist.slice(-3).map(h => [h.target, h.met]), [[8000, true], [8000, false], [8000, true]])

    // Goals: this month's moves count as assigned; the rest is unallocated.
    sql(Db.addGoalSql({ name: "Car", target: "5000", currency: "USD" }))
    sql(Db.addGoalMoveSql(1, "in", "250", "2026-10-05", ""))  // 10000 UAH
    sql(Db.addGoalMoveSql(1, "in", "100", "2026-09-05", ""))  // last month: not this month's contribution
    sql(Db.addGoalSql({ name: "Phone", target: "2000", currency: "UAH" }))
    sql(Db.addGoalMoveSql(2, "in", "2000", "2026-10-06", ""))
    load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    const st = Db.savingsStatus(load, 2026, 9, "UAH")
    assert.equal(st.saved, 30000)
    assert.equal(st.targetAmount, 8000)
    assert.equal(st.fraction, 1)
    assert.equal(st.leftToSpend, 22000)
    assert.equal(st.contributed, 12000)
    assert.equal(st.unallocated, 18000)
    assert.equal(st.inGoals, 16000)
    assert.equal(st.reachedCount, 1)
    assert.deepEqual(Db.goalSlices(load, "UAH").map(x => [x.label, x.value]), [["Car", 14000], ["Phone", 2000]])

    sql(Db.clearSavingsTargetSql())
    load = Db.parseLoad(sql(Db.loadSql(2026, 9, "USD")))
    assert.equal(Db.savingsStatus(load, 2026, 9, "UAH").leftToSpend, null)
  })
})

// ------------------------------------------------------------------ migrations

function migrateFixture(build, check) {
  const dir = mkdtempSync(join(tmpdir(), "omawallet-mig-"))
  const dbPath = join(dir, "omawallet.db")
  try {
    execFileSync("sqlite3", [dbPath, build])
    const [cmd, ...args] = Db.initCommand(dir, dbPath)
    execFileSync(cmd, args)
    execFileSync(cmd, args) // idempotent
    check((s) => execFileSync("sqlite3", [dbPath, s], { encoding: "utf8" }).trim(), dbPath)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
}

test("a 0.2 database (version 0) migrates in place", () => {
  migrateFixture(
    "CREATE TABLE categories (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, type TEXT NOT NULL, color TEXT NOT NULL DEFAULT '#77767b', sort INTEGER NOT NULL DEFAULT 1000, archived INTEGER NOT NULL DEFAULT 0, UNIQUE (name, type));"
    + "INSERT INTO categories (name, type) VALUES ('Food', 'expense');"
    + "CREATE TABLE transactions (id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT NOT NULL, amount_minor INTEGER NOT NULL, currency TEXT NOT NULL, category_id INTEGER, note TEXT, occurred_at INTEGER NOT NULL, created_at INTEGER NOT NULL);"
    + "INSERT INTO transactions (type, amount_minor, currency, category_id, note, occurred_at, created_at) VALUES ('expense', 725, 'USD', 1, 'old', 1760000000, 1760000000);",
    (q) => {
      assert.equal(q("PRAGMA user_version;"), String(Db.MIGRATIONS.length))
      assert.equal(q("SELECT amount || note || IFNULL(recurring_id, '-') || IFNULL(debt_payment_id, '-') FROM transactions;"), "7.25old--")
      assert.equal(q("SELECT COUNT(*) FROM categories;"), "4") // Food + Subscriptions + Debt×2 (no reseed)
    })
})

test("a 0.3 database (version 1) migrates cents to decimals with a backup", () => {
  // A version-1 database built from the original schema plus migration 1.
  const v1 = Db.SCHEMA + Db.MIGRATIONS[0]
    + "INSERT INTO transactions (type, amount_minor, currency, occurred_at, created_at) VALUES"
    + " ('expense', 725, 'USD', 1760000000, 0), ('income', 400000, 'USD', 1760000000, 0), ('expense', 1250, 'UAH', 1760000000, 0), ('expense', 5, 'UAH', 1760000000, 0);"
    + "INSERT INTO debts (direction, person, amount_minor, currency, start_date, created_at) VALUES ('owe', 'Oleh', 300000, 'UAH', '2026-10-01', 0);"
    + "INSERT INTO debt_payments (debt_id, amount_minor, paid_date, created_at) VALUES (1, 100050, '2026-10-02', 0);"
    + "INSERT INTO recurring (name, type, amount_minor, currency, freq, anchor_day, next_date, created_at) VALUES ('Netflix', 'expense', 1599, 'USD', 'month', 15, '2026-11-15', 0);"
  migrateFixture(v1, (q, dbPath) => {
    assert.equal(q("PRAGMA user_version;"), String(Db.MIGRATIONS.length))
    assert.equal(q("SELECT group_concat(amount, ' ') FROM (SELECT amount FROM transactions ORDER BY id);"), "7.25 4000 12.5 0.05")
    assert.equal(q("SELECT amount FROM debts;"), "3000")
    assert.equal(q("SELECT amount FROM debt_payments;"), "1000.5")
    assert.equal(q("SELECT amount FROM recurring;"), "15.99")
    assert.equal(q("SELECT COUNT(*) FROM pragma_table_info('transactions') WHERE name = 'amount_minor';"), "0")
    assert.ok(existsSync(dbPath + ".bak-v1"))
    assert.equal(execFileSync("sqlite3", [dbPath + ".bak-v1", "SELECT SUM(amount_minor) FROM transactions;"], { encoding: "utf8" }).trim(), "401980")
    assert.equal(q("PRAGMA foreign_key_check;"), "")
    assert.equal(q("PRAGMA integrity_check;"), "ok")
  })
})

test("a database from before the rename is copied once and left in place", () => {
  const dir = mkdtempSync(join(tmpdir(), "omawallet-rename-"))
  const legacy = join(dir, "omabudget", "omabudget.db")
  const dbPath = join(dir, "omawallet", "omawallet.db")
  const q = (db, s) => execFileSync("sqlite3", [db, s], { encoding: "utf8" }).trim()
  try {
    const [c0, ...a0] = Db.initCommand(join(dir, "omabudget"), legacy)
    execFileSync(c0, a0)
    q(legacy, Db.addTransactionSql("expense", "42", "UAH", null, "old data", 1760000000))
    const [cmd, ...args] = Db.initCommand(join(dir, "omawallet"), dbPath, legacy)
    execFileSync(cmd, args)
    assert.equal(q(dbPath, "SELECT amount || note FROM transactions;"), "42old data")
    assert.equal(q(dbPath, "PRAGMA user_version;"), String(Db.MIGRATIONS.length))
    q(dbPath, "DELETE FROM transactions;")
    execFileSync(cmd, args) // the new database exists now: no second copy
    assert.equal(q(dbPath, "SELECT COUNT(*) FROM transactions;"), "0")
    assert.equal(q(legacy, "SELECT COUNT(*) FROM transactions;"), "1") // old file untouched
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test("concurrent inits migrate exactly once", async () => {
  const { spawn } = await import("node:child_process")
  const dir = mkdtempSync(join(tmpdir(), "omawallet-race-"))
  const dbPath = join(dir, "omawallet.db")
  try {
    execFileSync("sqlite3", [dbPath, Db.SCHEMA + Db.MIGRATIONS[0]
      + "INSERT INTO transactions (type, amount_minor, currency, occurred_at, created_at) VALUES ('expense', 725, 'USD', 0, 0);"])
    const [cmd, ...args] = Db.initCommand(dir, dbPath)
    const runs = Array.from({ length: 4 }, () => new Promise((resolve) => {
      const p = spawn(cmd, args, { stdio: ["ignore", "ignore", "pipe"] })
      let err = ""
      p.stderr.on("data", (d) => { err += d })
      p.on("exit", (code) => resolve({ code, err }))
    }))
    for (const r of await Promise.all(runs)) assert.deepEqual(r, { code: 0, err: "" })
    const q = (s) => execFileSync("sqlite3", [dbPath, s], { encoding: "utf8" }).trim()
    assert.equal(q("PRAGMA user_version;"), String(Db.MIGRATIONS.length))
    assert.equal(q("SELECT amount FROM transactions;"), "7.25")
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
