# omawallet

![omawallet summary panel](preview.png)

Track expenses and income right from the Omarchy bar. The bar shows a wallet icon with this
month's balance; click it for a keyboard-first panel:

- **Add**: amount, expense/income, currency, category, note and date. Type the amount, press Enter, done.
  Amounts accept `12`, `12.5`, `12,50`, `1 234,56` or `1,234.56`, up to the currency's decimals
  (¥ and ₩ have none, KWD/BHD have three).
- **Transactions**: the month's entries grouped by day, filter by type, delete (click twice).
- **Summary**: income / expenses / balance with savings rate (per currency or "All in" your main currency), a spending-or-income donut by
  category with legend, and daily income vs. expense bars.
- **Savings**: decide how much you want to save each month (a fixed amount or a share of income) and see
  how this month is going, what's left to spend while still hitting it, and the last 12 months as a chart
  with your average, best month and target streak. **Goals** (a trip, a car, a safety cushion) have a target,
  optional deadline and color; put money in or take it out, and each goal shows its progress and
  "≈ X a month to make it". Moving money into a goal is a transfer, not spending: it never adds a transaction.
  Savings you had before omawallet go in **Already saved** (on a new goal or when editing one): they count toward
  the goal's progress but not toward any month. **Add savings** on the Overview records what you already have
  (any currency, as of a day); **Total savings** is that amount plus income minus expenses from that day on.

  ![omawallet savings overview](preview-savings.png)

- **Convert**: type an amount, pick From/To (searchable), see the result live at the latest saved rates,
  with the rate both ways. Swap with the ⇄ button or `Ctrl+S`. Nothing is recorded.
- **Debts**: what you owe and what you're owed, with due dates, reminders, partial repayments and a
  payment history. A debt never touches Transactions or the statistics on its own: money only moves when
  you press **Pay** / **Got paid** and **confirm** the (full or partial) payment, which then adds one
  transaction in category *Debt*. Money owed to you can instead **go to savings** (or into a goal in the
  debt's currency): no transaction, this month's income stays as it is, and **Total savings** grows. Open balances show on the Summary's Debts card.
- **Recurring**: subscriptions, rent, salary… weekly / monthly / yearly (every N, optional end date). Each
  occurrence is added to Transactions automatically on its date, including days the computer was off;
  pause/resume, edit, and a "≈ X / month" total.
- **Settings**: bar, currency, notifications, and **Categories** (rename inline, click the swatch to change
  color, archive to hide from Add; history keeps them).

Multi-currency: every transaction keeps its own currency. With exchange rates saved, mixed months are also
converted into your **main currency**: Summary gets an "All in UAH" view (cards and charts), entries in other
currencies show "≈ ₴146.20", and the bar shows the combined balance. Each entry uses the rate of its own day,
so past months don't shift when rates move. The Add form remembers the last currency you used.

Controls, fonts and borders come from the shell's theme tokens, so it follows `omarchy theme set`.
Income and expense are always green and red so they stay distinguishable in monochrome themes.

## Install

```bash
omarchy plugin add https://github.com/aAquar1uSs/omawallet.git --enable
```

It lands on the right of the bar; move it with `omarchy bar move io.github.aaquar1uss.omawallet --section center`.
Update with `omarchy plugin update io.github.aaquar1uss.omawallet`; remove with
`omarchy plugin remove io.github.aaquar1uss.omawallet`.

## Keys

| Where | Key | Action |
|---|---|---|
| Panel | `Ctrl+1` … `Ctrl+8` | Add · Transactions · Summary · Debts · Recurring · Savings · Convert · Settings |
| Panel | `Ctrl+←` / `Ctrl+→` | Previous / next month |
| Panel | `Esc` | Close |
| Add | `Enter` | Save |
| Add | `Tab` | Amount → note → date |
| Bar | middle click | Hide / show the balance (saved) |

Hyprland keybinding example (`~/.config/hypr/bindings.lua`): bind a key to
`omarchy-shell omawallet openTab add` to jump straight into the Add form.

## IPC / scripting

All calls print JSON. `currency` is an ISO code (empty uses your default currency); `category` is matched by name,
case-insensitive, falling back to "Other". Amounts in the output are exact decimal **strings** (`"12.5"`), not
numbers. *(Changed in 0.4: earlier versions printed numbers.)*

```bash
omarchy-shell omawallet addExpense 12.50 USD Food "lunch"
omarchy-shell omawallet addIncome 2500 EUR Salary ""
omarchy-shell omawallet summary          # per-currency totals, plus "main": {...} converted when rates exist
omarchy-shell omawallet convert 100 USD UAH   # {"ok":true,"result":4490.61,"text":"₴4,490.61",...} at the newest rates
omarchy-shell omawallet openTab summary  # add | transactions | summary | debts | recurring | savings | convert | settings | categories
omarchy-shell omawallet debts            # open balances (main currency) and every debt
omarchy-shell omawallet upcoming         # active recurring payments with their next dates
omarchy-shell omawallet savings          # monthly target vs saved, total savings (main currency) and every goal's progress
omarchy-shell omawallet payDebt 3        # opens debt #3's confirmation card (never records by itself)
omarchy-shell omawallet checkUpdates     # opens Settings and checks for a plugin update
omarchy-shell omawallet toggle           # open | close | toggle
```

## Settings

The panel's **Settings** tab (`Ctrl+8`):

- **Show balance in the bar**: off shows only the wallet icon (the balance stays in the tooltip).
  Middle-clicking the bar icon flips the same setting.
- **Main currency**: what mixed-currency totals are converted into (default: your locale's currency).
- **Download exchange rates daily**: see Network below. **Update now** fetches immediately.
- **Notifications** (each can be turned off):
  - *Debt reminders*: from "remind N days before" the due date (per debt, default 3) and daily while overdue
    (critical urgency). Clicking opens that debt's payment confirmation.
  - *Upcoming recurring payments*: N days before (per rule; default 1 for expenses, off for income).
  - *Recurring payment added*: one notification per batch of automatic adds.

Notifications use `omarchy-notification-send` locally. With several monitors only one bar instance sends
them and adds recurring payments, and every automatic insert is guarded so nothing is added twice.

Settings are saved in the database, so they persist across restarts and apply to the bar on every monitor.

## Updating

**Settings → Plugin → Check for updates** fetches the plugin's git repository (only when you press it) and shows
the new version and what changed. **Update now** runs `omarchy plugin update io.github.aaquar1uss.omawallet`,
which validates the new version and rolls back if it's broken; then **Restart shell** loads it. The same check is
available as `omarchy-shell omawallet checkUpdates`. A copy with local changes or local commits isn't updated
automatically.

## Data & privacy

Your data stays on your machine in a SQLite database at `$XDG_DATA_HOME/omawallet/omawallet.db`
(usually `~/.local/share/omawallet/omawallet.db`). The plugin used to be called *omabudget*: on first start an existing
`~/.local/share/omabudget/omabudget.db` is copied here once, and the old folder is left as it was (delete it
whenever you like). No account. Amounts are stored as exact decimal text
with up to 18 digits after the point (ready for crypto), never as floating point. Before a database upgrade the
plugin keeps a backup next to it (`omawallet.db.bak-v<old version>`). You can query or back up the database with
`sqlite3` directly, and the panel picks up external changes.

### Network

For currency conversion the plugin downloads the public USD exchange-rate table of the
[fawazahmed0/exchange-api](https://github.com/fawazahmed0/exchange-api) (free, no API key):

- at most once per day: `https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@latest/v1/currencies/usd.json`
  (mirror: `https://latest.currency-api.pages.dev/v1/currencies/usd.json`);
- occasionally a dated table (`…@YYYY-MM-DD…`) for past days that have entries in another currency,
  so they convert at that day's rate.

The daily request is identical for every user. No amounts, categories, currencies or identifiers are ever sent;
a dated request only reveals that date (i.e. that you have a foreign-currency entry on that day).
Rates are cached in the database, so conversion works offline with the last saved rates. Turn downloads off
in **Settings → Download exchange rates daily**. The only other network access is **Check for updates**, which
runs `git fetch` against the plugin's own repository when you press it.

Requirements: `sqlite3`, `curl`, `git`, `jq` and `flock` (all shipped with Omarchy).

## Development

```bash
git clone https://github.com/aAquar1uSs/omawallet.git && cd omawallet
scripts/dev.sh link     # symlink into ~/.config/omarchy/plugins and add to the bar
scripts/dev.sh watch    # restart the shell on save (inotify-tools)
scripts/dev.sh logs     # follow the plugin's shell log lines
npm test                # node:test suites: data/Decimal.js and data/Db.js (against temp sqlite dbs)
npm run validate        # omarchy plugin validate .
```

Layout: `BarWidget.qml` (bar button, IPC) → `Panel.qml` (popup, tabs) → `ui/*.qml` (tabs, `ui/charts/` canvas
charts). `data/Db.qml` owns the sqlite3 processes and file watcher; all SQL lives in the pure, Node-tested
`data/Db.js`, with exact money math in `data/Decimal.js` (the shell's JS engine has no BigInt). `data/Updater.qml`
drives Check for updates.

## License

MIT
