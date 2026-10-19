.pragma library
.import "Decimal.js" as D

// omawallet SQL builders, money helpers and result parsers.
//
// Deliberately Quickshell-free (no `Quickshell.*`, no QML types) so it runs
// under Node too (see tests/db.test.mjs). It owns ALL SQL for the plugin:
// Db.qml and the views never build SQL ad hoc.
//
// Conventions:
//   - Money is an exact canonical decimal string (`amount TEXT`, up to 18
//     fractional digits; see Decimal.js), never a float. Per-currency totals
//     are exact; converted (cross-currency) values are display-only Numbers.
//   - Timestamps are unix seconds; month/day bucketing uses local time.
//   - `q()` quotes a string as a SQL literal (single quotes doubled).

// --------------------------------------------------------------------------- schema

var DEFAULT_CATEGORIES = [
  ["Food", "expense", "#e5a50a"],
  ["Transport", "expense", "#3584e4"],
  ["Housing", "expense", "#9141ac"],
  ["Utilities", "expense", "#2190a4"],
  ["Health", "expense", "#e01b24"],
  ["Entertainment", "expense", "#c061cb"],
  ["Shopping", "expense", "#ff7800"],
  ["Other", "expense", "#77767b"],
  ["Salary", "income", "#26a269"],
  ["Freelance", "income", "#33d17a"],
  ["Gifts", "income", "#f6d32d"],
  ["Other", "income", "#9a9996"]
]

// Fallback swatches offered when creating/recoloring a category.
var PALETTE = ["#e5a50a", "#3584e4", "#9141ac", "#2190a4", "#e01b24", "#c061cb",
  "#ff7800", "#26a269", "#33d17a", "#f6d32d", "#865e3c", "#77767b"]

function seedSql() {
  var rows = []
  for (var i = 0; i < DEFAULT_CATEGORIES.length; ++i) {
    var c = DEFAULT_CATEGORIES[i]
    rows.push("(" + q(c[0]) + ", " + q(c[1]) + ", " + q(c[2]) + ", " + i + ")")
  }
  return "INSERT INTO categories (name, type, color, sort)"
    + " SELECT * FROM (VALUES " + rows.join(", ") + ")"
    + " WHERE NOT EXISTS (SELECT 1 FROM categories);"
}

var SCHEMA = ""
  + "PRAGMA journal_mode=WAL;"
  + "CREATE TABLE IF NOT EXISTS categories ("
  + "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
  + "  name TEXT NOT NULL,"
  + "  type TEXT NOT NULL CHECK (type IN ('expense', 'income')),"
  + "  color TEXT NOT NULL DEFAULT '#77767b',"
  + "  sort INTEGER NOT NULL DEFAULT 1000,"
  + "  archived INTEGER NOT NULL DEFAULT 0,"
  + "  UNIQUE (name, type)"
  + ");"
  + "CREATE TABLE IF NOT EXISTS transactions ("
  + "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
  + "  type TEXT NOT NULL CHECK (type IN ('expense', 'income')),"
  + "  amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),"
  + "  currency TEXT NOT NULL,"
  + "  category_id INTEGER REFERENCES categories(id) ON DELETE SET NULL,"
  + "  note TEXT,"
  + "  occurred_at INTEGER NOT NULL,"
  + "  created_at INTEGER NOT NULL"
  + ");"
  + "CREATE INDEX IF NOT EXISTS idx_tx_occurred ON transactions(occurred_at DESC);"
  + "CREATE INDEX IF NOT EXISTS idx_tx_type_category ON transactions(type, category_id);"
  + "CREATE TABLE IF NOT EXISTS rates ("
  + "  date TEXT NOT NULL,"
  + "  currency TEXT NOT NULL,"
  + "  per_usd REAL NOT NULL CHECK (per_usd > 0),"
  + "  PRIMARY KEY (date, currency)"
  + ");"
  + "CREATE TABLE IF NOT EXISTS settings ("
  + "  key TEXT PRIMARY KEY,"
  + "  value TEXT"
  + ");"
  + "CREATE TABLE IF NOT EXISTS debts ("
  + "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
  + "  direction TEXT NOT NULL CHECK (direction IN ('owe', 'owed')),"
  + "  person TEXT NOT NULL,"
  + "  amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),"
  + "  currency TEXT NOT NULL,"
  + "  note TEXT,"
  + "  start_date TEXT NOT NULL,"
  + "  due_date TEXT,"
  + "  remind_days INTEGER NOT NULL DEFAULT 3,"
  + "  created_at INTEGER NOT NULL,"
  + "  last_notified TEXT"
  + ");"
  + "CREATE TABLE IF NOT EXISTS debt_payments ("
  + "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
  + "  debt_id INTEGER NOT NULL REFERENCES debts(id) ON DELETE CASCADE,"
  + "  amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),"
  + "  paid_date TEXT NOT NULL,"
  + "  note TEXT,"
  + "  created_at INTEGER NOT NULL"
  + ");"
  + "CREATE INDEX IF NOT EXISTS idx_debt_payments_debt ON debt_payments(debt_id);"
  + "CREATE TABLE IF NOT EXISTS recurring ("
  + "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
  + "  name TEXT NOT NULL,"
  + "  type TEXT NOT NULL CHECK (type IN ('expense', 'income')),"
  + "  amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),"
  + "  currency TEXT NOT NULL,"
  + "  category_id INTEGER REFERENCES categories(id) ON DELETE SET NULL,"
  + "  freq TEXT NOT NULL CHECK (freq IN ('week', 'month', 'year')),"
  + "  every INTEGER NOT NULL DEFAULT 1 CHECK (every >= 1),"
  + "  anchor_day INTEGER NOT NULL,"
  + "  next_date TEXT NOT NULL,"
  + "  end_date TEXT,"
  + "  remind_days INTEGER NOT NULL DEFAULT 1,"
  + "  active INTEGER NOT NULL DEFAULT 1,"
  + "  last_reminded TEXT,"
  + "  created_at INTEGER NOT NULL"
  + ");"
  + seedSql()
  // Categories used by debts/recurring; OR IGNORE also upgrades existing dbs.
  + "INSERT OR IGNORE INTO categories (name, type, color, sort) VALUES"
  + " ('Subscriptions', 'expense', '#c061cb', 850),"
  + " ('Debt', 'expense', '#865e3c', 900),"
  + " ('Debt', 'income', '#865e3c', 900);"

// Versioned migrations, applied in order by initCommand when
// `PRAGMA user_version` is below their number. SCHEMA above is the original
// (version 0) shape; every database — new or old — reaches the current one
// through the same migrations.
var MIGRATIONS = [
  // 1: link transactions to the recurring rule / debt payment that created them.
  "BEGIN;"
  + " ALTER TABLE transactions ADD COLUMN recurring_id INTEGER;"
  + " ALTER TABLE transactions ADD COLUMN debt_payment_id INTEGER;"
  + " CREATE INDEX IF NOT EXISTS idx_tx_recurring ON transactions(recurring_id);"
  + " CREATE INDEX IF NOT EXISTS idx_tx_debt_payment ON transactions(debt_payment_id);"
  + " PRAGMA user_version = 1;"
  + " COMMIT;",
  // 2: integer cents → exact decimal text (up to 18 fractional digits).
  migrateAmountsSql(),
  // 3: savings goals and the money moved into / out of them. Moves are
  // transfers: they never create transactions.
  "BEGIN;"
  + " CREATE TABLE IF NOT EXISTS goals ("
  + "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
  + "  name TEXT NOT NULL,"
  + "  target TEXT NOT NULL " + amountCheck("target") + ","
  + "  currency TEXT NOT NULL,"
  + "  deadline TEXT,"
  + "  color TEXT NOT NULL DEFAULT '#3584e4',"
  + "  created_at INTEGER NOT NULL"
  + " );"
  + " CREATE TABLE IF NOT EXISTS goal_moves ("
  + "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
  + "  goal_id INTEGER NOT NULL REFERENCES goals(id) ON DELETE CASCADE,"
  + "  direction TEXT NOT NULL CHECK (direction IN ('in', 'out')),"
  + "  amount TEXT NOT NULL " + amountCheck() + ","
  + "  moved_date TEXT NOT NULL,"
  + "  note TEXT,"
  + "  created_at INTEGER NOT NULL"
  + " );"
  + " CREATE INDEX IF NOT EXISTS idx_goal_moves_goal ON goal_moves(goal_id);"
  + " PRAGMA user_version = 3;"
  + " COMMIT;",
  // 4: a goal's opening balance (money saved before omawallet): an 'in' move
  // flagged `opening`, never counted as a month's contribution.
  "BEGIN;"
  + " ALTER TABLE goal_moves ADD COLUMN opening INTEGER NOT NULL DEFAULT 0;"
  + " PRAGMA user_version = 4;"
  + " COMMIT;",
  // 5: repayments of money owed to you can go straight to savings (no
  // transaction), optionally into a goal through a linked move.
  "BEGIN;"
  + " ALTER TABLE debt_payments ADD COLUMN to_savings INTEGER NOT NULL DEFAULT 0;"
  + " ALTER TABLE goal_moves ADD COLUMN debt_payment_id INTEGER;"
  + " CREATE INDEX IF NOT EXISTS idx_goal_moves_debt_payment ON goal_moves(debt_payment_id);"
  + " PRAGMA user_version = 5;"
  + " COMMIT;"
]

// SQL CHECK for canonical-looking positive decimal text (Decimal.js enforces
// the exact canonical form before every write).
function amountCheck(column) {
  var c = column || "amount"
  return "CHECK (" + c + " GLOB '[0-9]*' AND " + c + " NOT GLOB '*[^0-9.]*'"
    + " AND " + c + " NOT GLOB '*.*.*' AND " + c + " <> '0')"
}

// Rebuilds the four money tables with `amount TEXT` in place of
// `amount_minor` (SQLite can't change a column's type in place).
function migrateAmountsSql() {
  var cents = "CASE WHEN amount_minor % 100 = 0 THEN CAST(amount_minor / 100 AS TEXT)"
    + " WHEN amount_minor % 10 = 0 THEN printf('%d.%d', amount_minor / 100, (amount_minor % 100) / 10)"
    + " ELSE printf('%d.%02d', amount_minor / 100, amount_minor % 100) END"
  function rebuild(table, columnsSql, copyCols) {
    var cols = copyCols.join(", ")
    return " CREATE TABLE " + table + "_v2 (" + columnsSql + ");"
      + " INSERT INTO " + table + "_v2 (" + cols.replace("amount_minor", "amount") + ")"
      + " SELECT " + cols.replace("amount_minor", cents) + " FROM " + table + ";"
      + " DROP TABLE " + table + ";"
      + " ALTER TABLE " + table + "_v2 RENAME TO " + table + ";"
  }
  return "BEGIN;"
    + rebuild("transactions",
        "id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT NOT NULL CHECK (type IN ('expense', 'income')),"
        + " amount TEXT NOT NULL " + amountCheck() + ", currency TEXT NOT NULL,"
        + " category_id INTEGER REFERENCES categories(id) ON DELETE SET NULL, note TEXT,"
        + " occurred_at INTEGER NOT NULL, created_at INTEGER NOT NULL, recurring_id INTEGER, debt_payment_id INTEGER",
        ["id", "type", "amount_minor", "currency", "category_id", "note", "occurred_at", "created_at", "recurring_id", "debt_payment_id"])
    + rebuild("debts",
        "id INTEGER PRIMARY KEY AUTOINCREMENT, direction TEXT NOT NULL CHECK (direction IN ('owe', 'owed')),"
        + " person TEXT NOT NULL, amount TEXT NOT NULL " + amountCheck() + ", currency TEXT NOT NULL, note TEXT,"
        + " start_date TEXT NOT NULL, due_date TEXT, remind_days INTEGER NOT NULL DEFAULT 3,"
        + " created_at INTEGER NOT NULL, last_notified TEXT",
        ["id", "direction", "person", "amount_minor", "currency", "note", "start_date", "due_date", "remind_days", "created_at", "last_notified"])
    + rebuild("debt_payments",
        "id INTEGER PRIMARY KEY AUTOINCREMENT, debt_id INTEGER NOT NULL REFERENCES debts(id) ON DELETE CASCADE,"
        + " amount TEXT NOT NULL " + amountCheck() + ", paid_date TEXT NOT NULL, note TEXT, created_at INTEGER NOT NULL",
        ["id", "debt_id", "amount_minor", "paid_date", "note", "created_at"])
    + rebuild("recurring",
        "id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, type TEXT NOT NULL CHECK (type IN ('expense', 'income')),"
        + " amount TEXT NOT NULL " + amountCheck() + ", currency TEXT NOT NULL,"
        + " category_id INTEGER REFERENCES categories(id) ON DELETE SET NULL,"
        + " freq TEXT NOT NULL CHECK (freq IN ('week', 'month', 'year')), every INTEGER NOT NULL DEFAULT 1 CHECK (every >= 1),"
        + " anchor_day INTEGER NOT NULL, next_date TEXT NOT NULL, end_date TEXT, remind_days INTEGER NOT NULL DEFAULT 1,"
        + " active INTEGER NOT NULL DEFAULT 1, last_reminded TEXT, created_at INTEGER NOT NULL",
        ["id", "name", "type", "amount_minor", "currency", "category_id", "freq", "every", "anchor_day", "next_date", "end_date", "remind_days", "active", "last_reminded", "created_at"])
    + " CREATE INDEX IF NOT EXISTS idx_tx_occurred ON transactions(occurred_at DESC);"
    + " CREATE INDEX IF NOT EXISTS idx_tx_type_category ON transactions(type, category_id);"
    + " CREATE INDEX IF NOT EXISTS idx_tx_recurring ON transactions(recurring_id);"
    + " CREATE INDEX IF NOT EXISTS idx_tx_debt_payment ON transactions(debt_payment_id);"
    + " CREATE INDEX IF NOT EXISTS idx_debt_payments_debt ON debt_payments(debt_id);"
    + " PRAGMA user_version = 2;"
    + " COMMIT;"
}

// Months covered by the savings history (the viewed month and the ones before).
var HISTORY_MONTHS = 12

// --------------------------------------------------------------------------- escaping / validation

function q(value) {
  return "'" + String(value).replace(/'/g, "''") + "'"
}

function int(value) {
  var n = Math.trunc(Number(value))
  if (!isFinite(n)) throw new Error("not a number: " + value)
  return n
}

function txType(type) {
  return type === "income" ? "income" : "expense"
}

function normCurrency(code) {
  var c = String(code || "").trim().toUpperCase()
  return /^[A-Z]{3}$/.test(c) ? c : ""
}

function nullable(text) {
  var t = String(text === null || text === undefined ? "" : text).trim()
  return t === "" ? "NULL" : q(t)
}

// --------------------------------------------------------------------------- money

// User input ("12", "12,50", "1 234,56", …) → canonical decimal string with at
// most the currency's decimals, or null when it isn't a positive amount.
function parseAmount(input, currency) {
  return D.parse(input, currencyDecimals(currency))
}

var SYMBOLS = {
  USD: "$", EUR: "€", GBP: "£", UAH: "₴", PLN: "zł", JPY: "¥", CNY: "¥",
  INR: "₹", TRY: "₺", KRW: "₩", ILS: "₪", CAD: "C$", AUD: "A$"
}
var SUFFIX_SYMBOLS = { PLN: true }

// ISO 4217 minor units (2 unless listed). Future crypto codes get 8 / 18 here.
var DECIMALS = {
  JPY: 0, KRW: 0, VND: 0, CLP: 0, ISK: 0, UGX: 0, XAF: 0, XOF: 0, XPF: 0, PYG: 0,
  RWF: 0, KMF: 0, GNF: 0, VUV: 0, DJF: 0, BIF: 0,
  BHD: 3, IQD: 3, JOD: 3, KWD: 3, LYD: 3, OMR: 3, TND: 3
}
var MAX_DECIMALS = 18

function currencyDecimals(code) {
  var c = normCurrency(code)
  return DECIMALS[c] !== undefined ? DECIMALS[c] : 2
}

// Canonical positive amount (any precision up to 18) for writes; throws otherwise.
function canonicalAmount(amount) {
  var a = String(amount === null || amount === undefined ? "" : amount)
  if (!D.isCanonical(a) || !D.isPositive(a) || D.scale(a) > MAX_DECIMALS) throw new Error("invalid amount: " + amount)
  return a
}

// Canonical amount → plain text for edit fields ("1234.5" stays as stored).
function amountText(amount) {
  return amount === null || amount === undefined ? "" : String(amount)
}

// "1234.5"/1234.5 → "$1,234.50"; negatives get "−" before the symbol.
// Rounds to the currency's decimals. `opts.sign` forces "+" on positives,
// `opts.compact` drops the fraction from 100 whole units up.
function formatMoney(amount, currency, opts) {
  opts = opts || {}
  var negative = typeof amount === "number" ? amount < 0 : String(amount).charAt(0) === "-"
  var magnitude = typeof amount === "number" ? Math.abs(amount)
    : (negative ? String(amount).substring(1) : String(amount || "0"))
  var num = D.format(magnitude, currencyDecimals(currency), { compact: opts.compact })
  var zero = !/[1-9]/.test(num)
  var code = normCurrency(currency)
  var sym = SYMBOLS[code]
  var body
  if (!code) body = num
  else if (!sym) body = num + " " + code
  else if (SUFFIX_SYMBOLS[code]) body = num + " " + sym
  else body = sym + num
  return (negative && !zero ? "\u2212" : (opts.sign && !zero ? "+" : "")) + body
}

// --------------------------------------------------------------------------- time

function now() {
  return Math.floor(Date.now() / 1000)
}

// [start, end) unix seconds for a local calendar month (month is 0-based).
function monthRange(year, month) {
  return {
    start: Math.floor(new Date(year, month, 1).getTime() / 1000),
    end: Math.floor(new Date(year, month + 1, 1).getTime() / 1000)
  }
}

function daysInMonth(year, month) {
  return new Date(year, month + 1, 0).getDate()
}

function pad2(n) {
  return (n < 10 ? "0" : "") + n
}

function isoDate(date) {
  return date.getFullYear() + "-" + pad2(date.getMonth() + 1) + "-" + pad2(date.getDate())
}

// "YYYY-MM-DD" → unix seconds. Today keeps the current time (so same-day
// entries stay ordered); other days land at local noon. -1 if invalid.
function parseDate(text) {
  var m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(text || "").trim())
  if (!m) return -1
  var y = Number(m[1]), mo = Number(m[2]) - 1, d = Number(m[3])
  var date = new Date(y, mo, d, 12, 0, 0)
  if (date.getFullYear() !== y || date.getMonth() !== mo || date.getDate() !== d) return -1
  if (isoDate(new Date()) === isoDate(date)) return now()
  return Math.floor(date.getTime() / 1000)
}

// --------------------------------------------------------------------------- exchange rates

// Active ISO 4217 currency codes. The rate feed mixes in crypto and metals
// (BTC, ETH, XAU, …); only these codes are stored or offered in pickers.
var FIAT = ("AED AFN ALL AMD ANG AOA ARS AUD AWG AZN BAM BBD BDT BGN BHD BIF BMD BND BOB BRL "
  + "BSD BTN BWP BYN BZD CAD CDF CHF CLP CNY COP CRC CUP CVE CZK DJF DKK DOP DZD EGP ERN ETB "
  + "EUR FJD FKP GBP GEL GHS GIP GMD GNF GTQ GYD HKD HNL HTG HUF IDR ILS INR IQD IRR ISK JMD "
  + "JOD JPY KES KGS KHR KMF KPW KRW KWD KYD KZT LAK LBP LKR LRD LSL LYD MAD MDL MGA MKD MMK "
  + "MNT MOP MRU MUR MVR MWK MXN MYR MZN NAD NGN NIO NOK NPR NZD OMR PAB PEN PGK PHP PKR PLN "
  + "PYG QAR RON RSD RUB RWF SAR SBD SCR SDG SEK SGD SHP SLE SOS SRD SSP STN SVC SYP SZL THB "
  + "TJS TMT TND TOP TRY TTD TWD TZS UAH UGX USD UYU UZS VES VND VUV WST XAF XCD XOF XPF YER "
  + "ZAR ZMW ZWL").split(" ")

var FIAT_SET = (function() {
  var m = {}
  for (var i = 0; i < FIAT.length; ++i) m[FIAT[i]] = true
  return m
})()

function isFiat(code) {
  return FIAT_SET[String(code || "").toUpperCase()] === true
}

// English names for search and picker descriptions.
var CURRENCY_NAMES = {
  AED: "UAE dirham", AFN: "Afghan afghani", ALL: "Albanian lek", AMD: "Armenian dram",
  ANG: "Netherlands Antillean guilder", AOA: "Angolan kwanza", ARS: "Argentine peso", AUD: "Australian dollar",
  AWG: "Aruban florin", AZN: "Azerbaijani manat", BAM: "Bosnia-Herzegovina convertible mark", BBD: "Barbadian dollar",
  BDT: "Bangladeshi taka", BGN: "Bulgarian lev", BHD: "Bahraini dinar", BIF: "Burundian franc",
  BMD: "Bermudian dollar", BND: "Brunei dollar", BOB: "Bolivian boliviano", BRL: "Brazilian real",
  BSD: "Bahamian dollar", BTN: "Bhutanese ngultrum", BWP: "Botswana pula", BYN: "Belarusian ruble",
  BZD: "Belize dollar", CAD: "Canadian dollar", CDF: "Congolese franc", CHF: "Swiss franc",
  CLP: "Chilean peso", CNY: "Chinese yuan", COP: "Colombian peso", CRC: "Costa Rican colón",
  CUP: "Cuban peso", CVE: "Cape Verdean escudo", CZK: "Czech koruna", DJF: "Djiboutian franc",
  DKK: "Danish krone", DOP: "Dominican peso", DZD: "Algerian dinar", EGP: "Egyptian pound",
  ERN: "Eritrean nakfa", ETB: "Ethiopian birr", EUR: "Euro", FJD: "Fijian dollar",
  FKP: "Falkland Islands pound", GBP: "British pound", GEL: "Georgian lari", GHS: "Ghanaian cedi",
  GIP: "Gibraltar pound", GMD: "Gambian dalasi", GNF: "Guinean franc", GTQ: "Guatemalan quetzal",
  GYD: "Guyanese dollar", HKD: "Hong Kong dollar", HNL: "Honduran lempira", HTG: "Haitian gourde",
  HUF: "Hungarian forint", IDR: "Indonesian rupiah", ILS: "Israeli new shekel", INR: "Indian rupee",
  IQD: "Iraqi dinar", IRR: "Iranian rial", ISK: "Icelandic króna", JMD: "Jamaican dollar",
  JOD: "Jordanian dinar", JPY: "Japanese yen", KES: "Kenyan shilling", KGS: "Kyrgyzstani som",
  KHR: "Cambodian riel", KMF: "Comorian franc", KPW: "North Korean won", KRW: "South Korean won",
  KWD: "Kuwaiti dinar", KYD: "Cayman Islands dollar", KZT: "Kazakhstani tenge", LAK: "Lao kip",
  LBP: "Lebanese pound", LKR: "Sri Lankan rupee", LRD: "Liberian dollar", LSL: "Lesotho loti",
  LYD: "Libyan dinar", MAD: "Moroccan dirham", MDL: "Moldovan leu", MGA: "Malagasy ariary",
  MKD: "Macedonian denar", MMK: "Myanmar kyat", MNT: "Mongolian tögrög", MOP: "Macanese pataca",
  MRU: "Mauritanian ouguiya", MUR: "Mauritian rupee", MVR: "Maldivian rufiyaa", MWK: "Malawian kwacha",
  MXN: "Mexican peso", MYR: "Malaysian ringgit", MZN: "Mozambican metical", NAD: "Namibian dollar",
  NGN: "Nigerian naira", NIO: "Nicaraguan córdoba", NOK: "Norwegian krone", NPR: "Nepalese rupee",
  NZD: "New Zealand dollar", OMR: "Omani rial", PAB: "Panamanian balboa", PEN: "Peruvian sol",
  PGK: "Papua New Guinean kina", PHP: "Philippine peso", PKR: "Pakistani rupee", PLN: "Polish złoty",
  PYG: "Paraguayan guaraní", QAR: "Qatari riyal", RON: "Romanian leu", RSD: "Serbian dinar",
  RUB: "Russian ruble", RWF: "Rwandan franc", SAR: "Saudi riyal", SBD: "Solomon Islands dollar",
  SCR: "Seychellois rupee", SDG: "Sudanese pound", SEK: "Swedish krona", SGD: "Singapore dollar",
  SHP: "Saint Helena pound", SLE: "Sierra Leonean leone", SOS: "Somali shilling", SRD: "Surinamese dollar",
  SSP: "South Sudanese pound", STN: "São Tomé and Príncipe dobra", SVC: "Salvadoran colón", SYP: "Syrian pound",
  SZL: "Eswatini lilangeni", THB: "Thai baht", TJS: "Tajikistani somoni", TMT: "Turkmenistani manat",
  TND: "Tunisian dinar", TOP: "Tongan paʻanga", TRY: "Turkish lira", TTD: "Trinidad and Tobago dollar",
  TWD: "New Taiwan dollar", TZS: "Tanzanian shilling", UAH: "Ukrainian hryvnia", UGX: "Ugandan shilling",
  USD: "US dollar", UYU: "Uruguayan peso", UZS: "Uzbekistani som", VES: "Venezuelan bolívar",
  VND: "Vietnamese đồng", VUV: "Vanuatu vatu", WST: "Samoan tālā", XAF: "Central African CFA franc",
  XCD: "East Caribbean dollar", XOF: "West African CFA franc", XPF: "CFP franc", YER: "Yemeni rial",
  ZAR: "South African rand", ZMW: "Zambian kwacha", ZWL: "Zimbabwean dollar"
}
// Extra ASCII search terms for names with diacritics.
var CURRENCY_ALIASES = { PLN: "zloty", VND: "dong" }

// Picker option: code as the label, name (+ aliases) as the searchable description.
function currencyOption(code) {
  var c = String(code || "").toUpperCase()
  var name = CURRENCY_NAMES[c] || ""
  var desc = name + (CURRENCY_ALIASES[c] ? " (" + CURRENCY_ALIASES[c] + ")" : "")
  return { value: c, label: c, description: desc }
}

// Oldest dated snapshot the feed publishes.
var RATES_FIRST_DATE = "2024-03-02"

// [primary, fallback] URLs for a snapshot; `date` is "latest" or "YYYY-MM-DD".
function ratesUrls(date) {
  var d = String(date || "latest")
  if (d !== "latest" && !/^\d{4}-\d{2}-\d{2}$/.test(d)) throw new Error("invalid rates date: " + date)
  return [
    "https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@" + d + "/v1/currencies/usd.json",
    "https://" + d + ".currency-api.pages.dev/v1/currencies/usd.json"
  ]
}

// Feed JSON → { date, rates: { UAH: 44.9, … } } (units per 1 USD), fiat only.
// Returns null when the payload is unusable.
function parseRates(text) {
  var v
  try { v = JSON.parse(String(text || "")) } catch (e) { return null }
  if (!v || !/^\d{4}-\d{2}-\d{2}$/.test(String(v.date)) || !v.usd || typeof v.usd !== "object") return null
  var rates = {}
  var n = 0
  for (var k in v.usd) {
    var code = String(k).toUpperCase()
    var rate = Number(v.usd[k])
    if (!FIAT_SET[code] || !isFinite(rate) || rate <= 0) continue
    rates[code] = rate
    n++
  }
  rates.USD = 1
  return n > 0 ? { date: String(v.date), rates: rates } : null
}

function saveRatesSql(snapshot) {
  if (!snapshot || !/^\d{4}-\d{2}-\d{2}$/.test(String(snapshot.date))) throw new Error("invalid rates snapshot")
  var rows = []
  for (var code in snapshot.rates) {
    var rate = Number(snapshot.rates[code])
    if (!FIAT_SET[code] || !isFinite(rate) || rate <= 0) continue
    rows.push("(" + q(snapshot.date) + ", " + q(code) + ", " + rate + ")")
  }
  if (rows.length === 0) throw new Error("empty rates snapshot")
  return "BEGIN; INSERT OR REPLACE INTO rates (date, currency, per_usd) VALUES " + rows.join(", ") + "; COMMIT;"
}

// --------------------------------------------------------------------------- reads

// One round-trip that returns everything a month view needs as a single JSON
// object. Subquery results lose their JSON subtype, hence the json() wrappers.
//
// Conversion: each transaction uses the newest rate snapshot on or before its
// local day (or the oldest snapshot for days before any), and
// conv = amount × main.per_usd / currency.per_usd (computed in aggregate()).
// `conv` is NULL when either rate is missing. Converted values are display-only.
// The main currency is the `main_currency` setting, else `fallbackMain`.
function loadSql(year, month, fallbackMain) {
  var r = monthRange(year, month)
  var inRange = "occurred_at >= " + r.start + " AND occurred_at < " + r.end
  var h = monthRange(year, month - (HISTORY_MONTHS - 1))
  var fb = normCurrency(fallbackMain) || "USD"
  return "WITH"
    + " m AS (SELECT COALESCE((SELECT value FROM settings WHERE key = 'main_currency'), " + q(fb) + ") AS main),"
    + " tx AS (SELECT t.*, date(t.occurred_at, 'unixepoch', 'localtime') AS day FROM transactions t WHERE t." + inRange + "),"
    + " rd AS (SELECT tx.id, COALESCE((SELECT max(date) FROM rates WHERE date <= tx.day),"
    + "   (SELECT min(date) FROM rates)) AS rate_date FROM tx),"
    + " txr AS (SELECT tx.id, mr.per_usd AS main_rate, cr.per_usd AS cur_rate"
    + "   FROM tx CROSS JOIN m JOIN rd ON rd.id = tx.id"
    + "   LEFT JOIN rates mr ON mr.date = rd.rate_date AND mr.currency = m.main"
    + "   LEFT JOIN rates cr ON cr.date = rd.rate_date AND cr.currency = tx.currency),"
    // History: every entry of the last HISTORY_MONTHS months converted at its
    // day's rate (display-only REAL math, like `converted`).
    + " hx AS (SELECT t.type, t.amount, t.currency, strftime('%Y-%m', t.occurred_at, 'unixepoch', 'localtime') AS ym,"
    + "   COALESCE((SELECT max(date) FROM rates WHERE date <= date(t.occurred_at, 'unixepoch', 'localtime')),"
    + "   (SELECT min(date) FROM rates)) AS rate_date"
    + "   FROM transactions t WHERE t.occurred_at >= " + h.start + " AND t.occurred_at < " + r.end + "),"
    + " hc AS (SELECT hx.ym, hx.type, CASE WHEN hx.currency = m.main THEN CAST(hx.amount AS REAL)"
    + "   WHEN cr.per_usd > 0 AND mr.per_usd > 0 THEN CAST(hx.amount AS REAL) * mr.per_usd / cr.per_usd END AS conv"
    + "   FROM hx CROSS JOIN m"
    + "   LEFT JOIN rates mr ON mr.date = hx.rate_date AND mr.currency = m.main"
    + "   LEFT JOIN rates cr ON cr.date = hx.rate_date AND cr.currency = hx.currency),"
    // Existing savings: every entry on or after its "as of" day, converted
    // like the history (no rows while the setting is unset).
    + " sx AS (SELECT t.type, t.amount, t.currency,"
    + "   COALESCE((SELECT max(date) FROM rates WHERE date <= date(t.occurred_at, 'unixepoch', 'localtime')),"
    + "   (SELECT min(date) FROM rates)) AS rate_date"
    + "   FROM transactions t WHERE date(t.occurred_at, 'unixepoch', 'localtime')"
    + "   >= (SELECT value FROM settings WHERE key = 'savings_existing_date')),"
    + " sc AS (SELECT sx.type, CASE WHEN sx.currency = m.main THEN CAST(sx.amount AS REAL)"
    + "   WHEN cr.per_usd > 0 AND mr.per_usd > 0 THEN CAST(sx.amount AS REAL) * mr.per_usd / cr.per_usd END AS conv"
    + "   FROM sx CROSS JOIN m"
    + "   LEFT JOIN rates mr ON mr.date = sx.rate_date AND mr.currency = m.main"
    + "   LEFT JOIN rates cr ON cr.date = sx.rate_date AND cr.currency = sx.currency)"
    + " SELECT json_object("
    + "'main', (SELECT main FROM m),"
    + "'sinceSavings', json((SELECT json_object("
    + "  'income', COALESCE(SUM(CASE WHEN type = 'income' THEN conv END), 0),"
    + "  'expense', COALESCE(SUM(CASE WHEN type = 'expense' THEN conv END), 0),"
    + "  'unconvertible', COALESCE(SUM(conv IS NULL), 0)) FROM sc)),"
    + "'history', json((SELECT json_group_array(json_object("
    + "  'month', ym, 'type', type, 'total', total, 'unconvertible', unconv)) FROM"
    + "  (SELECT ym, type, COALESCE(SUM(conv), 0) AS total, SUM(conv IS NULL) AS unconv FROM hc GROUP BY ym, type))),"
    + "'goals', json((SELECT json_group_array(json_object("
    + "  'id', g.id, 'name', g.name, 'target', g.target, 'currency', g.currency, 'deadline', g.deadline,"
    + "  'color', g.color, 'createdAt', g.created_at,"
    + "  'moves', json((SELECT json_group_array(json_object("
    + "    'id', v.id, 'direction', v.direction, 'amount', v.amount, 'date', v.moved_date, 'note', v.note,"
    + "    'opening', v.opening, 'debtPaymentId', v.debt_payment_id))"
    + "    FROM (SELECT * FROM goal_moves WHERE goal_id = g.id ORDER BY opening, moved_date DESC, id DESC) v))))"
    + "  FROM (SELECT * FROM goals ORDER BY deadline IS NULL, deadline, id) g)),"
    + "'debts', json((SELECT json_group_array(json_object("
    + "  'id', d.id, 'direction', d.direction, 'person', d.person, 'amount', d.amount,"
    + "  'currency', d.currency, 'note', d.note, 'startDate', d.start_date, 'dueDate', d.due_date,"
    + "  'remindDays', d.remind_days, 'lastNotified', d.last_notified,"
    + "  'payments', json((SELECT json_group_array(json_object("
    + "    'id', p.id, 'amount', p.amount, 'date', p.paid_date, 'note', p.note, 'toSavings', p.to_savings,"
    + "    'transactionId', (SELECT id FROM transactions WHERE debt_payment_id = p.id),"
    + "    'goalName', (SELECT g.name FROM goal_moves gm JOIN goals g ON g.id = gm.goal_id WHERE gm.debt_payment_id = p.id)))"
    + "    FROM (SELECT * FROM debt_payments WHERE debt_id = d.id ORDER BY paid_date DESC, id DESC) p))))"
    + "  FROM (SELECT * FROM debts ORDER BY due_date IS NULL, due_date, id) d)),"
    + "'recurring', json((SELECT json_group_array(json_object("
    + "  'id', r.id, 'name', r.name, 'type', r.type, 'amount', r.amount, 'currency', r.currency,"
    + "  'categoryId', r.category_id, 'category', c.name, 'color', c.color, 'freq', r.freq,"
    + "  'every', r.every, 'anchorDay', r.anchor_day, 'nextDate', r.next_date, 'endDate', r.end_date,"
    + "  'remindDays', r.remind_days, 'active', r.active, 'lastReminded', r.last_reminded))"
    + "  FROM (SELECT * FROM recurring ORDER BY active DESC, next_date, id) r"
    + "  LEFT JOIN categories c ON c.id = r.category_id)),"
    + "'savingsDeposits', json((SELECT json_group_array(json_object("
    + "  'amount', p.amount, 'currency', d.currency, 'date', p.paid_date))"
    + "  FROM debt_payments p JOIN debts d ON d.id = p.debt_id WHERE p.to_savings = 1)),"
    + "'ratesDate', (SELECT max(date) FROM rates),"
    + "'latestRates', json((SELECT json_group_object(currency, per_usd) FROM rates"
    + "  WHERE date = (SELECT max(date) FROM rates))),"
    + "'missingDays', json((SELECT json_group_array(day) FROM"
    + "  (SELECT DISTINCT tx.day FROM tx CROSS JOIN m WHERE tx.currency <> m.main"
    + "   AND tx.day >= " + q(RATES_FIRST_DATE)
    + "   AND tx.day < (SELECT max(date) FROM rates)"
    + "   AND NOT EXISTS (SELECT 1 FROM rates WHERE date = tx.day) ORDER BY tx.day DESC))),"
    + "'settings', json((SELECT json_group_object(key, value) FROM settings)),"
    + "'categories', json((SELECT json_group_array(json_object("
    + "  'id', id, 'name', name, 'type', type, 'color', color, 'archived', archived))"
    + "  FROM (SELECT * FROM categories ORDER BY type, archived, sort, name))),"
    + "'currencies', json((SELECT json_group_array(currency) FROM"
    + "  (SELECT currency FROM transactions GROUP BY currency ORDER BY COUNT(*) DESC))),"
    + "'transactions', json((SELECT json_group_array(json_object("
    + "  'id', id, 'type', type, 'amount', amount, 'currency', currency,"
    + "  'categoryId', category_id, 'category', category, 'color', color,"
    + "  'note', note, 'occurredAt', occurred_at, 'day', CAST(substr(day, 9, 2) AS INTEGER),"
    + "  'curRate', cur_rate, 'mainRate', main_rate,"
    + "  'recurringId', recurring_id, 'recurringName', recurring_name,"
    + "  'debtPaymentId', debt_payment_id, 'debtPerson', debt_person)) FROM"
    + "  (SELECT t.*, c.name AS category, c.color AS color, x.cur_rate, x.main_rate,"
    + "   r.name AS recurring_name, d.person AS debt_person FROM tx t"
    + "   LEFT JOIN categories c ON c.id = t.category_id"
    + "   LEFT JOIN txr x ON x.id = t.id"
    + "   LEFT JOIN recurring r ON r.id = t.recurring_id"
    + "   LEFT JOIN debt_payments dp ON dp.id = t.debt_payment_id"
    + "   LEFT JOIN debts d ON d.id = dp.debt_id"
    + "   ORDER BY t.occurred_at DESC, t.id DESC)))"
    + ") AS data;"
}

function emptyLoad() {
  return {
    settings: {}, categories: [], currencies: [], transactions: [], totals: [], byCategory: [], daily: [],
    main: "", ratesDate: "", latestRates: {}, totalsMain: { income: 0, expense: 0, unconvertible: 0 },
    byCategoryMain: [], dailyMain: [], missingDays: [], debts: [], recurring: [], goals: [], history: [],
    sinceSavings: { income: 0, expense: 0, unconvertible: 0 }, savingsDeposits: []
  }
}

function parseLoad(text) {
  var t = String(text || "").trim()
  if (t === "") return emptyLoad()
  try {
    var v = JSON.parse(t)
    var out = emptyLoad()
    for (var k in out) if (v && v[k] !== undefined && v[k] !== null) out[k] = v[k]
    aggregate(out)
    return out
  } catch (e) {
    return emptyLoad()
  }
}

// Month aggregates, computed once per load. Per-currency sums are exact
// decimal strings; converted values (into the main currency, at each entry's
// day rate) are Numbers rounded to the main currency's decimals.
function aggregate(load) {
  var main = load.main
  var mainDec = currencyDecimals(main)
  function roundMain(n) { return Number(D.fromNumber(n, mainDec)) }

  var totals = {}, order = [], cats = {}, catOrder = [], daily = {}
  var tm = { income: 0, expense: 0, unconvertible: 0 }, catsMain = {}, catMainOrder = [], dailyMain = {}
  var txs = load.transactions || []
  for (var i = 0; i < txs.length; ++i) {
    var tx = txs[i]
    var amt = String(tx.amount)
    var type = tx.type === "income" ? "income" : "expense"
    // Converted value (display-only).
    var conv = null
    if (tx.currency === main) conv = Number(amt)
    else if (Number(tx.curRate) > 0 && Number(tx.mainRate) > 0) conv = Number(amt) * Number(tx.mainRate) / Number(tx.curRate)
    tx.converted = conv === null ? null : roundMain(conv)

    var tot = totals[tx.currency]
    if (!tot) { tot = totals[tx.currency] = { currency: tx.currency, income: "0", expense: "0", count: 0 }; order.push(tx.currency) }
    tot[type] = D.add(tot[type], amt)
    tot.count++

    var ck = tx.currency + "|" + type + "|" + tx.categoryId
    var c = cats[ck]
    if (!c) {
      c = cats[ck] = { currency: tx.currency, type: type, categoryId: tx.categoryId,
        category: tx.category || "Uncategorized", color: tx.color || "#77767b", total: "0" }
      catOrder.push(ck)
    }
    c.total = D.add(c.total, amt)

    var dk = tx.currency + "|" + type + "|" + tx.day
    daily[dk] = { currency: tx.currency, type: type, day: tx.day, total: D.add(daily[dk] ? daily[dk].total : "0", amt) }

    if (tx.converted === null) { tm.unconvertible++; continue }
    tm[type] += tx.converted
    var mk = type + "|" + tx.categoryId
    var cm = catsMain[mk]
    if (!cm) {
      cm = catsMain[mk] = { type: type, categoryId: tx.categoryId, category: tx.category || "Uncategorized",
        color: tx.color || "#77767b", total: 0 }
      catMainOrder.push(mk)
    }
    cm.total += tx.converted
    var dmk = type + "|" + tx.day
    dailyMain[dmk] = { type: type, day: tx.day, total: (dailyMain[dmk] ? dailyMain[dmk].total : 0) + tx.converted }
  }
  load.totals = order.map(function(c) { return totals[c] })
    .sort(function(a, b) { return b.count - a.count })
  load.byCategory = catOrder.map(function(k) { return cats[k] })
    .sort(function(a, b) { return D.cmp(b.total, a.total) })
  load.daily = Object.keys(daily).map(function(k) { return daily[k] })
  load.totalsMain = { income: roundMain(tm.income), expense: roundMain(tm.expense), unconvertible: tm.unconvertible }
  load.byCategoryMain = catMainOrder.map(function(k) { var x = catsMain[k]; x.total = roundMain(x.total); return x })
    .sort(function(a, b) { return b.total - a.total })
  load.dailyMain = Object.keys(dailyMain).map(function(k) { var x = dailyMain[k]; x.total = roundMain(x.total); return x })

  var debts = load.debts || []
  for (var j = 0; j < debts.length; ++j)
    debts[j].paid = D.sum((debts[j].payments || []).map(function(p) { return String(p.amount) }))

  var goals = load.goals || []
  for (var g = 0; g < goals.length; ++g) goals[g].saved = goalBalance(goals[g])
}

// --------------------------------------------------------------------------- writes

// Shared INSERT; `categoryExpr` is a trusted SQL expression built by callers.
// Also remembers the currency as the default for the next entry.
function insertTransactionSql(type, amount, currency, categoryExpr, note, occurredAt) {
  var cur = normCurrency(currency)
  if (!cur) throw new Error("invalid currency: " + currency)
  var amt = canonicalAmount(amount)
  var at = occurredAt ? int(occurredAt) : now()
  return "INSERT INTO transactions (type, amount, currency, category_id, note, occurred_at, created_at)"
    + " VALUES (" + q(txType(type)) + ", " + q(amt) + ", " + q(cur) + ", " + categoryExpr + ", "
    + nullable(note) + ", " + at + ", " + now() + ");"
    + " SELECT last_insert_rowid();"
    + " " + setSettingSql("currency", cur)
}

function addTransactionSql(type, amount, currency, categoryId, note, occurredAt) {
  var cat = (categoryId === null || categoryId === undefined || Number(categoryId) < 0)
    ? "NULL" : String(int(categoryId))
  return insertTransactionSql(type, amount, currency, cat, note, occurredAt)
}

// IPC variant: resolves the category by (case-insensitive) name, falling back
// to the type's "Other" category, then to uncategorized.
function addTransactionByNameSql(type, amount, currency, categoryName, note, occurredAt) {
  var t = txType(type)
  var cat = "COALESCE("
    + "(SELECT id FROM categories WHERE type = " + q(t) + " AND archived = 0 AND lower(name) = lower("
    + q(String(categoryName || "").trim()) + ") LIMIT 1),"
    + "(SELECT id FROM categories WHERE type = " + q(t) + " AND name = 'Other' LIMIT 1))"
  return insertTransactionSql(t, amount, currency, cat, note, occurredAt)
}

// Deleting a debt-payment transaction also removes the payment, so the
// debt's remaining balance and the statistics never disagree.
function deleteTransactionSql(id) {
  var i = int(id)
  return "BEGIN;"
    + " DELETE FROM debt_payments WHERE id = (SELECT debt_payment_id FROM transactions WHERE id = " + i + ");"
    + " DELETE FROM transactions WHERE id = " + i + ";"
    + " COMMIT;"
}

function addCategorySql(name, type, color) {
  var n = String(name || "").trim()
  if (n === "") throw new Error("category name is required")
  return "INSERT INTO categories (name, type, color) VALUES ("
    + q(n) + ", " + q(txType(type)) + ", " + q(color || PALETTE[0]) + ");"
}

function renameCategorySql(id, name) {
  var n = String(name || "").trim()
  if (n === "") throw new Error("category name is required")
  return "UPDATE categories SET name = " + q(n) + " WHERE id = " + int(id) + ";"
}

function setCategoryColorSql(id, color) {
  if (!/^#[0-9a-fA-F]{6}$/.test(String(color))) throw new Error("invalid color: " + color)
  return "UPDATE categories SET color = " + q(color) + " WHERE id = " + int(id) + ";"
}

function setCategoryArchivedSql(id, archived) {
  return "UPDATE categories SET archived = " + (archived ? 1 : 0) + " WHERE id = " + int(id) + ";"
}

function setSettingSql(key, value) {
  return "INSERT INTO settings (key, value) VALUES (" + q(key) + ", " + q(value) + ")"
    + " ON CONFLICT(key) DO UPDATE SET value = excluded.value;"
}

// --------------------------------------------------------------------------- calendar dates
// Debts and recurring rules work on local calendar dates ("YYYY-MM-DD").

function isIsoDate(text) {
  var m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(text || ""))
  if (!m) return false
  var d = new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]))
  return d.getFullYear() === Number(m[1]) && d.getMonth() === Number(m[2]) - 1 && d.getDate() === Number(m[3])
}

function isoParts(text) {
  if (!isIsoDate(text)) throw new Error("invalid date: " + text)
  var p = String(text).split("-")
  return { y: Number(p[0]), m: Number(p[1]) - 1, d: Number(p[2]) }
}

function today() {
  return isoDate(new Date())
}

// Local noon of a calendar date, as unix seconds (stable across DST).
function dateNoonTs(text) {
  var p = isoParts(text)
  return Math.floor(new Date(p.y, p.m, p.d, 12, 0, 0).getTime() / 1000)
}

// Whole days from `a` to `b` (positive when b is later).
function daysBetween(a, b) {
  var pa = isoParts(a), pb = isoParts(b)
  return Math.round((Date.UTC(pb.y, pb.m, pb.d) - Date.UTC(pa.y, pa.m, pa.d)) / 86400000)
}

function addDays(text, n) {
  var p = isoParts(text)
  return isoDate(new Date(p.y, p.m, p.d + n))
}

// Next occurrence after `text`. Months/years keep `anchorDay` (e.g. the 31st),
// clamped to the month's last day, so Jan 31 → Feb 28/29 → Mar 31.
function addPeriod(text, freq, every, anchorDay) {
  var n = Math.max(1, Math.trunc(Number(every) || 1))
  var p = isoParts(text)
  if (freq === "week") return isoDate(new Date(p.y, p.m, p.d + 7 * n))
  var anchor = Math.trunc(Number(anchorDay) || p.d)
  var y = p.y, m = p.m
  if (freq === "month") { m += n; y += Math.floor(m / 12); m = ((m % 12) + 12) % 12 }
  else if (freq === "year") { y += n }
  else throw new Error("invalid frequency: " + freq)
  return isoDate(new Date(y, m, Math.min(anchor, daysInMonth(y, m))))
}

// Occurrences of `rule` due on or before `todayIso` (catch-up), capped.
// → { dates: [...], next: "YYYY-MM-DD", ended: bool }
function dueOccurrences(rule, todayIso, cap) {
  var limit = cap || 60
  var dates = []
  var d = String(rule.nextDate)
  var end = rule.endDate ? String(rule.endDate) : ""
  while (d <= todayIso && (!end || d <= end) && dates.length < limit) {
    dates.push(d)
    d = addPeriod(d, rule.freq, rule.every, rule.anchorDay)
  }
  return { dates: dates, next: d, ended: end !== "" && d > end }
}

// First occurrence on or after `fromIso` (used when resuming a paused rule).
function nextOnOrAfter(rule, fromIso) {
  var d = String(rule.nextDate)
  for (var i = 0; d < fromIso && i < 1000; ++i) d = addPeriod(d, rule.freq, rule.every, rule.anchorDay)
  return d
}

function scheduleText(rule) {
  var n = Math.max(1, Number(rule.every) || 1)
  var p = isIsoDate(rule.nextDate) ? isoParts(rule.nextDate) : null
  var anchor = Number(rule.anchorDay) || (p ? p.d : 1)
  var months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
  function ord(k) {
    var s = ["th", "st", "nd", "rd"], v = k % 100
    return k + (s[(v - 20) % 10] || s[v] || s[0])
  }
  if (rule.freq === "week") {
    var days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    var wd = p ? days[new Date(p.y, p.m, p.d).getDay()] : ""
    return (n === 1 ? "Weekly" : "Every " + n + " weeks") + (wd ? " on " + wd : "")
  }
  if (rule.freq === "month") return (n === 1 ? "Monthly" : "Every " + n + " months") + " on the " + ord(anchor)
  return (n === 1 ? "Yearly" : "Every " + n + " years") + (p ? " on " + months[p.m] + " " + anchor : "")
}

// --------------------------------------------------------------------------- debts
// A debt only reaches transactions/statistics through confirmDebtPaymentSql,
// which the UI calls from the explicit confirmation card.

function debtFields(f) {
  var person = String(f.person || "").trim()
  if (person === "") throw new Error("person is required")
  var amt = canonicalAmount(f.amount)
  var cur = normCurrency(f.currency)
  if (!cur) throw new Error("invalid currency: " + f.currency)
  var start = f.startDate || today()
  if (!isIsoDate(start)) throw new Error("invalid start date: " + start)
  var due = f.dueDate ? String(f.dueDate) : ""
  if (due && !isIsoDate(due)) throw new Error("invalid due date: " + due)
  return {
    direction: f.direction === "owed" ? "owed" : "owe", person: person, amount: amt, currency: cur,
    note: nullable(f.note), start: start, due: due ? q(due) : "NULL",
    remind: Math.max(0, int(f.remindDays === undefined ? 3 : f.remindDays))
  }
}

function addDebtSql(f) {
  var v = debtFields(f)
  return "INSERT INTO debts (direction, person, amount, currency, note, start_date, due_date, remind_days, created_at)"
    + " VALUES (" + q(v.direction) + ", " + q(v.person) + ", " + q(v.amount) + ", " + q(v.currency) + ", "
    + v.note + ", " + q(v.start) + ", " + v.due + ", " + v.remind + ", " + now() + ");"
}

// The amount can't drop below what's already been repaid (checked exactly in
// JS before writing; this REAL comparison is only a safety net). Prints 1 on
// success, 0 when refused. Changing the due date re-arms reminders.
function updateDebtSql(id, f) {
  var i = int(id)
  var v = debtFields(f)
  return "UPDATE debts SET direction = " + q(v.direction) + ", person = " + q(v.person)
    + ", amount = " + q(v.amount) + ", currency = " + q(v.currency) + ", note = " + v.note
    + ", start_date = " + q(v.start) + ", due_date = " + v.due + ", remind_days = " + v.remind
    + ", last_notified = NULL"
    + " WHERE id = " + i
    + " AND CAST(" + q(v.amount) + " AS REAL) + 1e-9 >= COALESCE((SELECT SUM(CAST(amount AS REAL)) FROM debt_payments WHERE debt_id = " + i + "), 0);"
    + " SELECT changes();"
}

// Repayments the debt put into goals are removed with it, unless a goal's
// later withdrawals rely on them. Prints 1 when deleted, 0 when refused.
function deleteDebtSql(id) {
  var i = int(id)
  var payments = "(SELECT id FROM debt_payments WHERE debt_id = " + i + ")"
  var fromDebt = "(SELECT SUM(CAST(x.amount AS REAL)) FROM goal_moves x WHERE x.goal_id = gm.goal_id AND x.debt_payment_id IN " + payments + ")"
  var ok = "NOT EXISTS (SELECT 1 FROM goal_moves gm WHERE gm.debt_payment_id IN " + payments
    + " AND " + goalBalanceExpr("gm.goal_id") + " - " + fromDebt + " < -1e-9)"
  var movesLeft = "EXISTS (SELECT 1 FROM goal_moves WHERE debt_payment_id IN " + payments + ")"
  // Payments cascade with their debt, so everything keyed on them goes first.
  return "BEGIN;"
    + " DELETE FROM transactions WHERE debt_payment_id IN " + payments + " AND " + ok + ";"
    + " DELETE FROM goal_moves WHERE debt_payment_id IN " + payments + " AND " + ok + ";"
    + " DELETE FROM debt_payments WHERE debt_id = " + i + " AND NOT " + movesLeft + ";"
    + " DELETE FROM debts WHERE id = " + i + " AND NOT " + movesLeft + ";"
    + " SELECT NOT EXISTS (SELECT 1 FROM debts WHERE id = " + i + ");"
    + " COMMIT;"
}

// Records a confirmed (partial) payment AND its transaction atomically.
// Overpayment is checked exactly in JS first; the REAL guard here is a safety
// net. Prints 1 when recorded, 0 when not.
//
// `dest` (money owed to you only): "income" / empty adds the transaction;
// "savings" records the payment straight to savings with no transaction;
// "goal:<id>" does the same and puts it into that goal (same currency only).
function confirmDebtPaymentSql(debtId, amount, dateIso, note, dest) {
  var i = int(debtId)
  var amt = canonicalAmount(amount)
  var date = dateIso || today()
  if (!isIsoDate(date)) throw new Error("invalid date: " + date)
  var n = nullable(note)
  var to = paymentDestination(dest)
  var remaining = "(CAST(d.amount AS REAL) - COALESCE((SELECT SUM(CAST(amount AS REAL)) FROM debt_payments WHERE debt_id = d.id), 0))"
  var txType = "CASE d.direction WHEN 'owe' THEN 'expense' ELSE 'income' END"
  var insert = "BEGIN;"
    + " INSERT INTO debt_payments (debt_id, amount, paid_date, note, created_at, to_savings)"
    + " SELECT d.id, " + q(amt) + ", " + q(date) + ", " + n + ", " + now() + ", " + (to ? 1 : 0)
    + " FROM debts d WHERE d.id = " + i + " AND CAST(" + q(amt) + " AS REAL) <= " + remaining + " + 1e-9"
  if (to) {
    insert += " AND d.direction = 'owed'"
    if (to.goalId === null) return insert + "; SELECT changes(); COMMIT;"
    return insert + " AND EXISTS (SELECT 1 FROM goals g WHERE g.id = " + to.goalId + " AND g.currency = d.currency);"
      + " INSERT INTO goal_moves (goal_id, direction, amount, moved_date, note, created_at, debt_payment_id)"
      + " SELECT " + to.goalId + ", 'in', " + q(amt) + ", " + q(date) + ", 'Repaid by ' || d.person || COALESCE(' — ' || " + n + ", ''),"
      + " " + now() + ", last_insert_rowid() FROM debts d WHERE d.id = " + i + " AND changes() = 1;"
      + " SELECT changes();"
      + " COMMIT;"
  }
  return insert + ";"
    + " INSERT INTO transactions (type, amount, currency, category_id, note, occurred_at, created_at, debt_payment_id)"
    + " SELECT " + txType + ", " + q(amt) + ", d.currency,"
    + " (SELECT id FROM categories WHERE name = 'Debt' AND type = " + txType + "),"
    + " CASE d.direction WHEN 'owe' THEN 'Debt payment to ' ELSE 'Debt repaid by ' END || d.person"
    + "   || COALESCE(' — ' || " + n + ", ''),"
    + " " + dateNoonTs(date) + ", " + now() + ", last_insert_rowid()"
    + " FROM debts d WHERE d.id = " + i + " AND changes() = 1;"
    + " SELECT changes();"
    + " COMMIT;"
}

// "income" | "savings" | "goal:<id>" → null (income) or { goalId: id|null }.
function paymentDestination(dest) {
  var s = String(dest || "income")
  if (s === "income") return null
  if (s === "savings") return { goalId: null }
  var m = /^goal:(\d+)$/.exec(s)
  if (!m) throw new Error("invalid destination: " + dest)
  return { goalId: Number(m[1]) }
}

// Also removes its transaction or its goal move; refused (prints 0) when the
// goal's later withdrawals rely on that move. Prints 1 when deleted.
function deleteDebtPaymentSql(paymentId) {
  var i = int(paymentId)
  var ok = "NOT EXISTS (SELECT 1 FROM goal_moves gm WHERE gm.debt_payment_id = " + i
    + " AND " + goalBalanceExpr("gm.goal_id") + " - CAST(gm.amount AS REAL) < -1e-9)"
  var gone = "NOT EXISTS (SELECT 1 FROM debt_payments WHERE id = " + i + ")"
  return "BEGIN;"
    + " DELETE FROM debt_payments WHERE id = " + i + " AND " + ok + ";"
    + " DELETE FROM transactions WHERE debt_payment_id = " + i + " AND " + gone + ";"
    + " DELETE FROM goal_moves WHERE debt_payment_id = " + i + " AND " + gone + ";"
    + " SELECT " + gone + ";"
    + " COMMIT;"
}

function markDebtNotifiedSql(id, dateIso) {
  return "UPDATE debts SET last_notified = " + q(dateIso) + " WHERE id = " + int(id) + ";"
}

// --------------------------------------------------------------------------- recurring

function recurringFields(f) {
  var name = String(f.name || "").trim()
  if (name === "") throw new Error("name is required")
  var amt = canonicalAmount(f.amount)
  var cur = normCurrency(f.currency)
  if (!cur) throw new Error("invalid currency: " + f.currency)
  if (["week", "month", "year"].indexOf(f.freq) < 0) throw new Error("invalid frequency: " + f.freq)
  var every = Math.max(1, int(f.every || 1))
  if (!isIsoDate(f.nextDate)) throw new Error("invalid date: " + f.nextDate)
  var end = f.endDate ? String(f.endDate) : ""
  if (end && !isIsoDate(end)) throw new Error("invalid end date: " + end)
  if (end && end < f.nextDate) throw new Error("end date is before the first payment")
  var cat = (f.categoryId === null || f.categoryId === undefined || Number(f.categoryId) < 0) ? "NULL" : String(int(f.categoryId))
  return {
    name: name, type: txType(f.type), amount: amt, currency: cur, cat: cat, freq: f.freq, every: every,
    anchor: isoParts(f.nextDate).d, next: String(f.nextDate), end: end ? q(end) : "NULL",
    remind: Math.max(0, int(f.remindDays === undefined ? 1 : f.remindDays))
  }
}

function addRecurringSql(f) {
  var v = recurringFields(f)
  return "INSERT INTO recurring (name, type, amount, currency, category_id, freq, every, anchor_day,"
    + " next_date, end_date, remind_days, created_at) VALUES (" + q(v.name) + ", " + q(v.type) + ", "
    + q(v.amount) + ", " + q(v.currency) + ", " + v.cat + ", " + q(v.freq) + ", " + v.every + ", " + v.anchor + ", "
    + q(v.next) + ", " + v.end + ", " + v.remind + ", " + now() + ");"
}

function updateRecurringSql(id, f) {
  var v = recurringFields(f)
  return "UPDATE recurring SET name = " + q(v.name) + ", type = " + q(v.type) + ", amount = " + q(v.amount)
    + ", currency = " + q(v.currency) + ", category_id = " + v.cat + ", freq = " + q(v.freq)
    + ", every = " + v.every + ", anchor_day = " + v.anchor + ", next_date = " + q(v.next)
    + ", end_date = " + v.end + ", remind_days = " + v.remind + ", last_reminded = NULL"
    + " WHERE id = " + int(id) + ";"
}

// Resuming moves next_date to `nextDate` (first occurrence ≥ today) so a pause
// doesn't trigger a burst of catch-up transactions.
function setRecurringActiveSql(id, active, nextDate) {
  var set = "active = " + (active ? 1 : 0)
  if (active && nextDate) {
    if (!isIsoDate(nextDate)) throw new Error("invalid date: " + nextDate)
    set += ", next_date = " + q(nextDate)
  }
  return "UPDATE recurring SET " + set + " WHERE id = " + int(id) + ";"
}

// Past transactions stay; they just lose the link.
function deleteRecurringSql(id) {
  var i = int(id)
  return "BEGIN;"
    + " UPDATE transactions SET recurring_id = NULL WHERE recurring_id = " + i + ";"
    + " DELETE FROM recurring WHERE id = " + i + ";"
    + " COMMIT;"
}

// Adds the due occurrences and advances next_date in one transaction. Every
// statement is guarded by the rule still being at `rule.nextDate`, so running
// it twice (or from two shell instances) adds nothing the second time.
// Prints 1 when applied, 0 when it was a no-op.
function applyRecurringSql(rule, due) {
  var i = int(rule.id)
  var guard = " WHERE r.id = " + i + " AND r.next_date = " + q(rule.nextDate) + " AND r.active = 1"
  var sql = "BEGIN;"
  for (var k = 0; k < due.dates.length; ++k) {
    sql += " INSERT INTO transactions (type, amount, currency, category_id, note, occurred_at, created_at, recurring_id)"
      + " SELECT r.type, r.amount, r.currency, r.category_id, r.name, " + dateNoonTs(due.dates[k]) + ", " + now() + ", r.id"
      + " FROM recurring r" + guard + ";"
  }
  sql += " UPDATE recurring SET next_date = " + q(due.next)
    + (due.ended ? ", active = 0" : "")
    + " WHERE id = " + i + " AND next_date = " + q(rule.nextDate) + " AND active = 1;"
    + " SELECT changes();"
    + " COMMIT;"
  return sql
}

function markRecurringRemindedSql(id, dateIso) {
  return "UPDATE recurring SET last_reminded = " + q(dateIso) + " WHERE id = " + int(id) + ";"
}

// --------------------------------------------------------------------------- savings goals
// Money put into a goal is set aside, not spent: moves never create
// transactions, so spending statistics stay as they are.

function goalFields(f) {
  var name = String(f.name || "").trim()
  if (name === "") throw new Error("name is required")
  var target = canonicalAmount(f.target)
  var cur = normCurrency(f.currency)
  if (!cur) throw new Error("invalid currency: " + f.currency)
  var deadline = f.deadline ? String(f.deadline) : ""
  if (deadline && !isIsoDate(deadline)) throw new Error("invalid deadline: " + deadline)
  var color = f.color ? String(f.color) : PALETTE[1]
  if (!/^#[0-9a-fA-F]{6}$/.test(color)) throw new Error("invalid color: " + color)
  return { name: name, target: target, currency: cur, deadline: deadline ? q(deadline) : "NULL", color: color }
}

// `f.opening` (optional): what was already saved before the goal was added.
function addGoalSql(f) {
  var v = goalFields(f)
  var opening = openingAmount(f.opening)
  var insert = "INSERT INTO goals (name, target, currency, deadline, color, created_at) VALUES ("
    + q(v.name) + ", " + q(v.target) + ", " + q(v.currency) + ", " + v.deadline + ", " + q(v.color) + ", " + now() + ");"
  if (!opening) return insert
  return "BEGIN; " + insert
    + " INSERT INTO goal_moves (goal_id, direction, amount, moved_date, note, created_at, opening)"
    + " VALUES (last_insert_rowid(), 'in', " + q(opening) + ", " + q(today()) + ", NULL, " + now() + ", 1);"
    + " COMMIT;"
}

// The currency can't change once money has moved (the balance would change
// meaning); prints 1 on success, 0 when refused. With `f.opening` defined it
// also sets the opening balance and prints a second line (see setGoalOpeningSql).
function updateGoalSql(id, f) {
  var i = int(id)
  var v = goalFields(f)
  return "UPDATE goals SET name = " + q(v.name) + ", target = " + q(v.target) + ", currency = " + q(v.currency)
    + ", deadline = " + v.deadline + ", color = " + q(v.color)
    + " WHERE id = " + i + " AND (currency = " + q(v.currency) + " OR NOT EXISTS (SELECT 1 FROM goal_moves WHERE goal_id = " + i + "));"
    + " SELECT changes();"
    + (f.opening === undefined ? "" : " " + setGoalOpeningSql(i, f.opening))
}

// "" / null / "0" → null (no opening balance), else a canonical amount.
function openingAmount(amount) {
  var a = String(amount === null || amount === undefined ? "" : amount).trim()
  return a === "" || a === "0" ? null : canonicalAmount(a)
}

// Sets (or with an empty amount removes) a goal's opening balance. Lowering
// it below what later withdrawals took out is refused. Prints 1 when the
// opening balance is now `amount`, 0 when not.
function setGoalOpeningSql(goalId, amount) {
  var i = int(goalId)
  var amt = openingAmount(amount)
  var mine = "goal_id = " + i + " AND opening = 1"
  var fits = goalBalanceExpr(i) + " - CAST(amount AS REAL) + " + (amt ? "CAST(" + q(amt) + " AS REAL)" : "0") + " >= -1e-9"
  var sql = "BEGIN;"
  if (amt) {
    sql += " UPDATE goal_moves SET amount = " + q(amt) + " WHERE " + mine + " AND " + fits + ";"
      + " INSERT INTO goal_moves (goal_id, direction, amount, moved_date, note, created_at, opening)"
      + " SELECT id, 'in', " + q(amt) + ", " + q(today()) + ", NULL, " + now() + ", 1 FROM goals WHERE id = " + i
      + " AND NOT EXISTS (SELECT 1 FROM goal_moves WHERE " + mine + ");"
  } else {
    sql += " DELETE FROM goal_moves WHERE " + mine + " AND " + fits + ";"
  }
  return sql + " COMMIT;"
    + " SELECT " + (amt ? "EXISTS (SELECT 1 FROM goal_moves WHERE " + mine + " AND amount = " + q(amt) + ")"
                        : "NOT EXISTS (SELECT 1 FROM goal_moves WHERE " + mine + ")") + ";"
}

function deleteGoalSql(id) {
  var i = int(id)
  return "BEGIN;"
    + " DELETE FROM goal_moves WHERE goal_id = " + i + ";"
    + " DELETE FROM goals WHERE id = " + i + ";"
    + " COMMIT;"
}

// A goal's balance as REAL, a safety net for the exact checks done in JS
// first. `goalIdSql` is a trusted SQL expression.
function goalBalanceExpr(goalIdSql) {
  return "COALESCE((SELECT SUM(CASE gm.direction WHEN 'in' THEN CAST(gm.amount AS REAL) ELSE -CAST(gm.amount AS REAL) END)"
    + " FROM goal_moves gm WHERE gm.goal_id = " + goalIdSql + "), 0)"
}

// Puts money in or takes it out. Taking out more than the balance is refused.
// Prints 1 when recorded, 0 when not.
function addGoalMoveSql(goalId, direction, amount, dateIso, note) {
  var i = int(goalId)
  var dir = direction === "out" ? "out" : "in"
  var amt = canonicalAmount(amount)
  var date = dateIso || today()
  if (!isIsoDate(date)) throw new Error("invalid date: " + date)
  var guard = dir === "out" ? " AND CAST(" + q(amt) + " AS REAL) <= " + goalBalanceExpr(i) + " + 1e-9" : ""
  return "INSERT INTO goal_moves (goal_id, direction, amount, moved_date, note, created_at)"
    + " SELECT id, " + q(dir) + ", " + q(amt) + ", " + q(date) + ", " + nullable(note) + ", " + now()
    + " FROM goals WHERE id = " + i + guard + ";"
    + " SELECT changes();"
}

// Removing a deposit that later withdrawals relied on would leave a negative
// balance, so it's refused. Prints 1 when deleted, 0 when not.
function deleteGoalMoveSql(moveId) {
  var i = int(moveId)
  return "DELETE FROM goal_moves WHERE id = " + i
    + " AND (direction = 'out' OR " + goalBalanceExpr("(SELECT goal_id FROM goal_moves WHERE id = " + i + ")")
    + " - CAST(amount AS REAL) >= -1e-9);"
    + " SELECT changes();"
}

// Monthly target: a fixed amount (in `currency`) or a percentage of income.
function setSavingsTargetSql(mode, value, currency) {
  if (mode === "percent") {
    var pct = int(value)
    if (pct < 1 || pct > 100) throw new Error("percent must be 1–100: " + value)
    return setSettingSql("savings_target_mode", "percent") + " " + setSettingSql("savings_target", String(pct))
  }
  var cur = normCurrency(currency)
  if (!cur) throw new Error("invalid currency: " + currency)
  return setSettingSql("savings_target_mode", "amount") + " " + setSettingSql("savings_target", canonicalAmount(value))
    + " " + setSettingSql("savings_target_currency", cur)
}

function clearSavingsTargetSql() {
  return "DELETE FROM settings WHERE key IN ('savings_target_mode', 'savings_target', 'savings_target_currency');"
}

// Savings the user already had on `dateIso` (in `currency`); entries from that
// day on are added to it for the total.
function setExistingSavingsSql(amount, currency, dateIso) {
  var cur = normCurrency(currency)
  if (!cur) throw new Error("invalid currency: " + currency)
  var date = dateIso || today()
  if (!isIsoDate(date)) throw new Error("invalid date: " + date)
  return setSettingSql("savings_existing", canonicalAmount(amount)) + " " + setSettingSql("savings_existing_currency", cur)
    + " " + setSettingSql("savings_existing_date", date)
}

function clearExistingSavingsSql() {
  return "DELETE FROM settings WHERE key IN ('savings_existing', 'savings_existing_currency', 'savings_existing_date');"
}

// --------------------------------------------------------------------------- commands

// argv for the sqlite3 CLI. `.timeout` waits on a locked db instead of failing
// and prints nothing; foreign keys are per-connection so they are enabled on
// every call.
function sqliteCommand(dbPath, sql) {
  return ["sqlite3", "-batch", "-noheader", String(dbPath), ".timeout 5000",
    "PRAGMA foreign_keys=ON;" + String(sql)]
}

// mkdir + schema, then each migration whose number is above user_version.
// An existing database is backed up once per version (omawallet.db.bak-vN,
// via sqlite's online .backup) before it's migrated.
// `legacyDbPath` (optional): a database from before the plugin was renamed.
// When the new one doesn't exist yet it's copied over (online .backup, so a
// WAL is included); the old file is left untouched.
// SQL travels as argv (quoted), so the shell never interprets it.
function initCommand(dataDir, dbPath, legacyDbPath) {
  // flock serializes concurrent inits (the bar and the panel each start a Db),
  // so a migration never runs twice.
  var script = 'set -e; mkdir -p -- "$0"; db="$1"; legacy="$2"; exec 9>"$db.lock"; flock -w 30 9;'
    + ' if [ -n "$legacy" ] && [ ! -e "$db" ] && [ -f "$legacy" ]; then'
    + '   sqlite3 -batch "$legacy" ".timeout 5000" ".backup \'$db\'";'
    + ' fi;'
    + ' sqlite3 -batch "$db" ".timeout 5000" "$3" >/dev/null; shift 3;'
    + ' n=1; for m in "$@"; do'
    + '   v=$(sqlite3 -batch "$db" ".timeout 5000" "PRAGMA user_version;");'
    + '   if [ "$v" -lt "$n" ]; then'
    + '     if [ "$v" -gt 0 ] && [ ! -e "$db.bak-v$v" ]; then sqlite3 -batch "$db" ".timeout 5000" ".backup \'$db.bak-v$v\'"; fi;'
    + '     sqlite3 -batch "$db" ".timeout 5000" "$m" >/dev/null;'
    + '   fi;'
    + '   n=$((n + 1));'
    + ' done'
  return ["bash", "-c", script, String(dataDir), String(dbPath), String(legacyDbPath || ""), SCHEMA].concat(MIGRATIONS)
}

// --------------------------------------------------------------------------- view helpers

// Totals for one currency out of a parsed load ({income, expense, balance}).
// Exact per-currency totals: { income, expense, balance } as decimal strings.
function totalsFor(load, currency) {
  var list = (load && load.totals) || []
  for (var i = 0; i < list.length; ++i) {
    if (list[i].currency === currency) {
      var inc = String(list[i].income), exp = String(list[i].expense)
      return { income: inc, expense: exp, balance: D.sub(inc, exp) }
    }
  }
  return { income: "0", expense: "0", balance: "0" }
}

// Per-day income/expense arrays (index 0 = day 1) for one currency.
// Per-day income/expense Numbers (index 0 = day 1) for one currency (charts).
function dailySeries(load, currency, year, month) {
  var n = daysInMonth(year, month)
  var income = [], expense = []
  for (var i = 0; i < n; ++i) { income.push(0); expense.push(0) }
  var list = (load && load.daily) || []
  for (var j = 0; j < list.length; ++j) {
    var row = list[j]
    if (row.currency !== currency) continue
    var idx = Number(row.day) - 1
    if (idx < 0 || idx >= n) continue
    if (row.type === "income") income[idx] += Number(row.total)
    else expense[idx] += Number(row.total)
  }
  return { income: income, expense: expense }
}

// Donut slices for one currency + type, largest first.
// Donut slices for one currency + type, largest first. `value` is a Number
// for drawing; `amount` the exact total for labels.
function categorySlices(load, currency, type) {
  var out = []
  var list = (load && load.byCategory) || []
  for (var i = 0; i < list.length; ++i) {
    var row = list[i]
    if (row.currency !== currency || row.type !== type) continue
    out.push({ label: String(row.category), value: Number(row.total), amount: String(row.total), color: String(row.color) })
  }
  out.sort(function(a, b) { return D.cmp(b.amount, a.amount) })
  return out
}

// --------------------------------------------------------------------------- converted view helpers

function convertedTotals(load) {
  var t = (load && load.totalsMain) || {}
  var inc = Number(t.income) || 0
  var exp = Number(t.expense) || 0
  return { income: inc, expense: exp, balance: inc - exp, unconvertible: Number(t.unconvertible) || 0 }
}

function convertedSlices(load, type) {
  var out = []
  var list = (load && load.byCategoryMain) || []
  for (var i = 0; i < list.length; ++i) {
    if (list[i].type !== type) continue
    out.push({ label: String(list[i].category), value: Number(list[i].total) || 0, amount: Number(list[i].total) || 0,
      color: String(list[i].color) })
  }
  out.sort(function(a, b) { return b.value - a.value })
  return out
}

function convertedDaily(load, year, month) {
  var n = daysInMonth(year, month)
  var income = [], expense = []
  for (var i = 0; i < n; ++i) { income.push(0); expense.push(0) }
  var list = (load && load.dailyMain) || []
  for (var j = 0; j < list.length; ++j) {
    var idx = Number(list[j].day) - 1
    if (idx < 0 || idx >= n) continue
    if (list[j].type === "income") income[idx] += Number(list[j].total) || 0
    else expense[idx] += Number(list[j].total) || 0
  }
  return { income: income, expense: expense }
}

// Units of `to` per 1 `from` at the newest snapshot (unrounded); -1 if unknown.
function rateLatest(load, from, to) {
  var f = normCurrency(from), t = normCurrency(to)
  if (!f || !t) return -1
  if (f === t) return 1
  var rates = (load && load.latestRates) || {}
  var rf = Number(rates[f]), rt = Number(rates[t])
  return rf > 0 && rt > 0 ? rt / rf : -1
}

// Convert an amount (decimal string or Number) at the newest snapshot →
// Number rounded to `to`'s decimals, or null when a rate is missing.
function convertLatest(load, amount, from, to) {
  var f = normCurrency(from), t = normCurrency(to)
  if (!f || !t) return null
  var a = Number(amount)
  if (!isFinite(a)) return null
  if (f === t) return Number(D.fromNumber(a, currencyDecimals(t)))
  var rates = (load && load.latestRates) || {}
  var rf = Number(rates[f]), rt = Number(rates[t])
  if (!(rf > 0) || !(rt > 0)) return null
  return Number(D.fromNumber(a * rt / rf, currencyDecimals(t)))
}

// --------------------------------------------------------------------------- debt / recurring view helpers

// Exact remaining balance (decimal string, never negative).
function debtRemaining(debt) {
  var paid = debt.paid !== undefined ? String(debt.paid)
    : D.sum((debt.payments || []).map(function(p) { return String(p.amount) }))
  var rem = D.sub(String(debt.amount), paid)
  return D.isPositive(rem) ? rem : "0"
}

// Open balances per direction in `main` (latest rates), plus the next due debt.
function debtTotals(load, main) {
  var out = { owe: 0, owed: 0, openCount: 0, overdue: 0, unconvertible: 0, nextDue: null }
  var list = (load && load.debts) || []
  var t = today()
  for (var i = 0; i < list.length; ++i) {
    var d = list[i]
    var rem = debtRemaining(d)
    if (!D.isPositive(rem)) continue
    out.openCount++
    var conv = convertLatest(load, rem, d.currency, main)
    if (conv === null) out.unconvertible++
    else if (d.direction === "owed") out.owed += conv
    else out.owe += conv
    if (d.dueDate) {
      if (d.dueDate < t) out.overdue++
      if (!out.nextDue || d.dueDate < out.nextDue.dueDate) out.nextDue = d
    }
  }
  return out
}

// Active rules normalized to a monthly amount in `main` (latest rates).
function recurringMonthly(load, main) {
  var out = { expense: 0, income: 0, unconvertible: 0, activeCount: 0 }
  var list = (load && load.recurring) || []
  for (var i = 0; i < list.length; ++i) {
    var r = list[i]
    if (Number(r.active) !== 1) continue
    out.activeCount++
    var every = Math.max(1, Number(r.every) || 1)
    var factor = r.freq === "week" ? 52 / 12 / every : (r.freq === "month" ? 1 / every : 1 / (12 * every))
    var conv = convertLatest(load, Number(r.amount) * factor, r.currency, main)
    if (conv === null) { out.unconvertible++; continue }
    if (r.type === "income") out.income += conv
    else out.expense += conv
  }
  return out
}

// Recurring activity in a month, in `main`: already added (from transactions,
// at their day's rate) and still upcoming (from the rules, latest rates).
function recurringMonth(load, main, year, month) {
  var out = { addedExpense: 0, addedIncome: 0, addedCount: 0, upcomingExpense: 0, upcomingIncome: 0, upcomingCount: 0 }
  var txs = (load && load.transactions) || []
  for (var i = 0; i < txs.length; ++i) {
    var tx = txs[i]
    if (tx.recurringId === null || tx.recurringId === undefined) continue
    if (tx.converted === null || tx.converted === undefined) continue
    out.addedCount++
    if (tx.type === "income") out.addedIncome += Number(tx.converted)
    else out.addedExpense += Number(tx.converted)
  }
  var first = isoDate(new Date(year, month, 1))
  var last = isoDate(new Date(year, month + 1, 0))
  var t = today()
  var from = t > first ? addDays(t, 1) : first
  var rules = (load && load.recurring) || []
  for (var j = 0; j < rules.length; ++j) {
    var r = rules[j]
    if (Number(r.active) !== 1) continue
    var d = String(r.nextDate)
    for (var k = 0; d <= last && k < 100; ++k) {
      if (r.endDate && d > r.endDate) break
      if (d >= from) {
        var conv = convertLatest(load, r.amount, r.currency, main)
        if (conv !== null) {
          out.upcomingCount++
          if (r.type === "income") out.upcomingIncome += conv
          else out.upcomingExpense += conv
        }
      }
      d = addPeriod(d, r.freq, r.every, r.anchorDay)
    }
  }
  return out
}

// --------------------------------------------------------------------------- savings view helpers

// Exact balance (decimal string): put in minus taken out.
function goalBalance(goal) {
  var moves = goal.moves || []
  var ins = [], outs = []
  for (var i = 0; i < moves.length; ++i) (moves[i].direction === "out" ? outs : ins).push(String(moves[i].amount))
  return D.sub(D.sum(ins), D.sum(outs))
}

// The goal's opening balance (decimal string), "0" without one.
function goalOpening(goal) {
  var moves = goal.moves || []
  for (var i = 0; i < moves.length; ++i) if (Number(moves[i].opening) === 1) return String(moves[i].amount)
  return "0"
}

// { saved, remaining, fraction (0..1), reached } for a goal.
function goalProgress(goal) {
  var saved = goal.saved !== undefined ? String(goal.saved) : goalBalance(goal)
  var rem = D.sub(String(goal.target), saved)
  var target = Number(goal.target)
  return {
    saved: saved, remaining: D.isPositive(rem) ? rem : "0",
    fraction: target > 0 ? Math.max(0, Math.min(1, Number(saved) / target)) : 0,
    reached: !D.isPositive(rem)
  }
}

// How much to put in per month to reach the target by the deadline, rounded
// up to the goal currency's decimals. null without a deadline or once reached.
// → { perMonth: Number, months, overdue }
function goalMonthlyNeeded(goal, todayIso) {
  if (!goal.deadline || !isIsoDate(goal.deadline)) return null
  var p = goalProgress(goal)
  if (p.reached) return null
  var t = isoParts(todayIso), d = isoParts(goal.deadline)
  var overdue = String(goal.deadline) < String(todayIso)
  // Paydays left: the current month counts, the deadline's month counts when
  // it isn't the 1st (money put in that month still arrives in time).
  var months = (d.y - t.y) * 12 + (d.m - t.m) + (d.d > 1 ? 1 : 0)
  months = Math.max(1, months)
  var scale = Math.pow(10, currencyDecimals(goal.currency))
  var per = overdue ? Number(p.remaining) : Math.ceil(Number(p.remaining) / months * scale - 1e-9) / scale
  return { perMonth: per, months: overdue ? 0 : months, overdue: overdue }
}

// Monthly target from settings → { mode, value, currency } or null.
function savingsTarget(load) {
  var s = (load && load.settings) || {}
  var mode = s.savings_target_mode
  var value = s.savings_target
  if (mode === "percent") {
    var pct = Number(value)
    return pct >= 1 && pct <= 100 ? { mode: "percent", value: pct, currency: "" } : null
  }
  if (mode === "amount" && D.isCanonical(String(value)) && D.isPositive(String(value)) && normCurrency(s.savings_target_currency))
    return { mode: "amount", value: String(value), currency: normCurrency(s.savings_target_currency) }
  return null
}

// Target for a month with `income` (main currency Number) → Number in `main`,
// or null (no target, or no rate for the target's currency).
function savingsTargetAmount(load, target, income, main) {
  if (!target) return null
  if (target.mode === "percent") return Number(D.fromNumber(Math.max(0, income) * target.value / 100, currencyDecimals(main)))
  return convertLatest(load, target.value, target.currency, main)
}

function monthKey(year, month) {
  var d = new Date(year, month, 1)
  return d.getFullYear() + "-" + pad2(d.getMonth() + 1)
}

// HISTORY_MONTHS entries, oldest first, ending at the viewed month:
// { key: "YYYY-MM", year, month, income, expense, saved, target, met, unconvertible }.
// The viewed month uses the per-entry rounded totals so it matches Summary.
function savingsHistory(load, year, month) {
  var main = load.main
  var dec = currencyDecimals(main)
  function round(n) { return Number(D.fromNumber(n, dec)) }
  var target = savingsTarget(load)
  var byKey = {}
  var rows = (load && load.history) || []
  for (var i = 0; i < rows.length; ++i) {
    var r = rows[i]
    var e = byKey[r.month] || (byKey[r.month] = { income: 0, expense: 0, unconvertible: 0 })
    e[r.type === "income" ? "income" : "expense"] += Number(r.total) || 0
    e.unconvertible += Number(r.unconvertible) || 0
  }
  var out = []
  for (var k = HISTORY_MONTHS - 1; k >= 0; --k) {
    var d = new Date(year, month - k, 1)
    var key = monthKey(d.getFullYear(), d.getMonth())
    var v = byKey[key] || { income: 0, expense: 0, unconvertible: 0 }
    if (k === 0) {
      var tm = convertedTotals(load)
      v = { income: tm.income, expense: tm.expense, unconvertible: tm.unconvertible }
    }
    var inc = round(v.income), exp = round(v.expense)
    var tgt = savingsTargetAmount(load, target, inc, main)
    out.push({
      key: key, year: d.getFullYear(), month: d.getMonth(), income: inc, expense: exp, saved: round(inc - exp),
      target: tgt, met: tgt !== null && (inc > 0 || exp > 0) && inc - exp >= tgt, unconvertible: v.unconvertible,
      empty: inc === 0 && exp === 0
    })
  }
  return out
}

// Averages over months that have entries. The streak counts back from the
// newest month, skipping a current month that hasn't reached the target yet
// (it's still in progress).
// → { average, best: entry|null, months, streak, hasTarget }
function savingsStats(history, currentKey) {
  var sum = 0, n = 0, best = null
  for (var i = 0; i < history.length; ++i) {
    var h = history[i]
    if (h.empty) continue
    sum += h.saved
    n++
    if (!best || h.saved > best.saved) best = h
  }
  var streak = 0
  var hasTarget = history.length > 0 && history[history.length - 1].target !== null
  for (var j = history.length - 1; j >= 0 && hasTarget; --j) {
    var e = history[j]
    if (e.met) { streak++; continue }
    if (j === history.length - 1 && e.key === currentKey) continue
    break
  }
  return { average: n > 0 ? sum / n : 0, best: best, months: n, streak: streak, hasTarget: hasTarget }
}

// The viewed month in `main`: saved so far vs the target, what's left to
// spend while still hitting it, money moved into goals (latest rates) and the
// part of the month's savings not assigned to any goal yet.
function savingsStatus(load, year, month, main) {
  var t = convertedTotals(load)
  var target = savingsTarget(load)
  var tgt = savingsTargetAmount(load, target, t.income, main)
  var first = monthKey(year, month) + "-01", next = monthKey(year, month + 1) + "-01"
  var contributed = 0, inGoals = 0, unconvertible = 0, reached = 0
  var goals = (load && load.goals) || []
  for (var i = 0; i < goals.length; ++i) {
    var g = goals[i]
    var bal = convertLatest(load, goalBalance(g), g.currency, main)
    if (bal === null) { unconvertible++; continue }
    inGoals += bal
    if (goalProgress(g).reached) reached++
    var moves = g.moves || []
    for (var k = 0; k < moves.length; ++k) {
      var mv = moves[k]
      if (Number(mv.opening) === 1 || mv.debtPaymentId || mv.date < first || mv.date >= next) continue
      var c = convertLatest(load, mv.amount, g.currency, main) || 0
      contributed += mv.direction === "out" ? -c : c
    }
  }
  var dec = currencyDecimals(main)
  function round(n) { return Number(D.fromNumber(n, dec)) }
  var saved = round(t.income - t.expense)
  return {
    income: t.income, expense: t.expense, saved: saved, target: target, targetAmount: tgt,
    fraction: tgt !== null && tgt > 0 ? Math.max(0, Math.min(1, saved / tgt)) : 0,
    leftToSpend: tgt === null ? null : round(t.income - tgt - t.expense),
    contributed: round(contributed), unallocated: round(saved - contributed),
    inGoals: round(inGoals), goalCount: goals.length, reachedCount: reached, unconvertible: unconvertible + t.unconvertible
  }
}

// Existing savings from settings → { amount, currency, date } or null.
function existingSavings(load) {
  var s = (load && load.settings) || {}
  var a = String(s.savings_existing || "")
  var cur = normCurrency(s.savings_existing_currency)
  if (!D.isCanonical(a) || !D.isPositive(a) || !cur || !isIsoDate(s.savings_existing_date)) return null
  return { amount: a, currency: cur, date: String(s.savings_existing_date) }
}

// Everything saved in `main`: the existing savings (latest rates), income
// minus expenses since their "as of" day (each entry at its day's rate), and
// debt repayments sent to savings (on or after that day; latest rates).
// → { existing, existingMain, since, repaid, repaidCount, total, unconvertible },
// or null with neither existing savings nor such repayments. existingMain and
// total are null when there's no rate for the existing savings.
function totalSavings(load, main) {
  var ex = existingSavings(load)
  var dec = currencyDecimals(main)
  function round(n) { return Number(D.fromNumber(n, dec)) }
  var byCur = {}, count = 0
  var deps = (load && load.savingsDeposits) || []
  for (var i = 0; i < deps.length; ++i) {
    if (ex && String(deps[i].date) < ex.date) continue           // already in the existing savings
    var cur = String(deps[i].currency)
    byCur[cur] = D.add(byCur[cur] || "0", String(deps[i].amount))
    count++
  }
  if (!ex && count === 0) return null
  var repaid = 0, unconvertible = 0
  for (var c in byCur) {
    var v = convertLatest(load, byCur[c], c, main)
    if (v === null) unconvertible++
    else repaid += v
  }
  var s = (ex && load.sinceSavings) || {}
  var since = round((Number(s.income) || 0) - (Number(s.expense) || 0))
  var base = ex ? convertLatest(load, ex.amount, ex.currency, main) : 0
  return { existing: ex, existingMain: base, since: since, repaid: round(repaid), repaidCount: count,
    total: base === null ? null : round(base + since + repaid), unconvertible: unconvertible + (Number(s.unconvertible) || 0) }
}

// Donut slices: each goal's balance in `main` (latest rates), largest first.
function goalSlices(load, main) {
  var out = []
  var goals = (load && load.goals) || []
  for (var i = 0; i < goals.length; ++i) {
    var v = convertLatest(load, goalBalance(goals[i]), goals[i].currency, main)
    if (v === null || v <= 0) continue
    out.push({ label: String(goals[i].name), value: v, amount: v, color: String(goals[i].color) })
  }
  out.sort(function(a, b) { return b.value - a.value })
  return out
}
