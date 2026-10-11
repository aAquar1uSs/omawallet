.pragma library

// Exact decimal arithmetic for money amounts with up to 18 fractional digits.
//
// Qt's JS engine has no BigInt and SQLite integers stop at ~9.2e18, so
// amounts are canonical decimal strings ("12.5", "0.000000000000000001",
// "-3000") and math runs on the scaled integer value × 10^18 as a plain digit
// string with schoolbook add/subtract/small multiply/small divide. Pure and
// Quickshell-free so it runs under Node (tests/decimal.test.mjs).
//
// Canonical form: optional "-", integer digits without leading zeros (at
// least "0"), optional "." + 1–18 digits without trailing zeros. Zero is "0".

var SCALE = 18

// ------------------------------------------------------------------ unsigned digit strings

function stripZeros(d) {
  var i = 0
  while (i < d.length - 1 && d.charAt(i) === "0") i++
  return d.substring(i)
}

function cmpU(a, b) {
  a = stripZeros(a); b = stripZeros(b)
  if (a.length !== b.length) return a.length < b.length ? -1 : 1
  return a < b ? -1 : (a > b ? 1 : 0)
}

function addU(a, b) {
  var out = "", carry = 0
  var i = a.length - 1, j = b.length - 1
  while (i >= 0 || j >= 0 || carry) {
    var s = carry + (i >= 0 ? a.charCodeAt(i--) - 48 : 0) + (j >= 0 ? b.charCodeAt(j--) - 48 : 0)
    out = String(s % 10) + out
    carry = s >= 10 ? 1 : 0
  }
  return stripZeros(out || "0")
}

// a - b, requires a >= b
function subU(a, b) {
  var out = "", borrow = 0
  var i = a.length - 1, j = b.length - 1
  while (i >= 0) {
    var s = (a.charCodeAt(i--) - 48) - borrow - (j >= 0 ? b.charCodeAt(j--) - 48 : 0)
    borrow = s < 0 ? 1 : 0
    out = String(s < 0 ? s + 10 : s) + out
  }
  return stripZeros(out || "0")
}

// a × n for a small non-negative integer n (< 1e7)
function mulSmallU(a, n) {
  if (n === 0) return "0"
  var out = "", carry = 0
  for (var i = a.length - 1; i >= 0; --i) {
    var p = (a.charCodeAt(i) - 48) * n + carry
    out = String(p % 10) + out
    carry = Math.floor(p / 10)
  }
  while (carry > 0) { out = String(carry % 10) + out; carry = Math.floor(carry / 10) }
  return stripZeros(out)
}

// a ÷ n (truncating) for a small positive integer n (< 1e7) → { q, r }
function divSmallU(a, n) {
  var out = "", r = 0
  for (var i = 0; i < a.length; ++i) {
    var cur = r * 10 + (a.charCodeAt(i) - 48)
    out += String(Math.floor(cur / n))
    r = cur % n
  }
  return { q: stripZeros(out || "0"), r: r }
}

// ------------------------------------------------------------------ scaled form

var CANONICAL = /^-?(0|[1-9][0-9]*)(\.[0-9]{0,17}[1-9])?$/

function isCanonical(text) {
  return typeof text === "string" && CANONICAL.test(text) && text !== "-0"
}

// Canonical string → { neg, d } with d = |value| × 10^18 as digits.
function toScaled(text) {
  var s = String(text)
  if (!isCanonical(s)) throw new Error("not a canonical decimal: " + text)
  var neg = s.charAt(0) === "-"
  if (neg) s = s.substring(1)
  var dot = s.indexOf(".")
  var ip = dot < 0 ? s : s.substring(0, dot)
  var fp = dot < 0 ? "" : s.substring(dot + 1)
  while (fp.length < SCALE) fp += "0"
  var d = stripZeros(ip + fp)
  return { neg: neg && d !== "0", d: d }
}

function fromScaled(neg, d) {
  d = stripZeros(d)
  while (d.length <= SCALE) d = "0" + d
  var ip = stripZeros(d.substring(0, d.length - SCALE))
  var fp = d.substring(d.length - SCALE).replace(/0+$/, "")
  var s = ip + (fp ? "." + fp : "")
  return neg && s !== "0" ? "-" + s : s
}

// ------------------------------------------------------------------ arithmetic

function add(a, b) {
  var x = toScaled(a), y = toScaled(b)
  if (x.neg === y.neg) return fromScaled(x.neg, addU(x.d, y.d))
  var c = cmpU(x.d, y.d)
  if (c === 0) return "0"
  return c > 0 ? fromScaled(x.neg, subU(x.d, y.d)) : fromScaled(y.neg, subU(y.d, x.d))
}

function neg(a) {
  var x = toScaled(a)
  return fromScaled(!x.neg, x.d)
}

function sub(a, b) {
  return add(a, neg(b))
}

function cmp(a, b) {
  var x = toScaled(a), y = toScaled(b)
  if (x.neg !== y.neg) return x.neg ? -1 : 1
  var c = cmpU(x.d, y.d)
  return x.neg ? -c : c
}

function isZero(a) { return toScaled(a).d === "0" }
function isPositive(a) { var x = toScaled(a); return !x.neg && x.d !== "0" }
function abs(a) { var x = toScaled(a); return fromScaled(false, x.d) }

function sum(list) {
  var t = "0"
  for (var i = 0; i < list.length; ++i) t = add(t, list[i])
  return t
}

function mulInt(a, n) {
  var k = Math.trunc(Number(n))
  if (!isFinite(k) || Math.abs(k) >= 1e7) throw new Error("mulInt factor out of range: " + n)
  var x = toScaled(a)
  return fromScaled(x.neg !== (k < 0), mulSmallU(x.d, Math.abs(k)))
}

// Truncating exact division by a small integer (at 18 decimals).
function divInt(a, n) {
  var k = Math.trunc(Number(n))
  if (!isFinite(k) || k === 0 || Math.abs(k) >= 1e7) throw new Error("divInt divisor out of range: " + n)
  var x = toScaled(a)
  return fromScaled(x.neg !== (k < 0), divSmallU(x.d, Math.abs(k)).q)
}

// Round half away from zero to `decimals` (0–18) fractional digits.
function round(a, decimals) {
  var dec = Math.max(0, Math.min(SCALE, Math.trunc(Number(decimals) || 0)))
  var x = toScaled(a)
  if (dec === SCALE) return fromScaled(x.neg, x.d)
  var unit = "1" + new Array(SCALE - dec + 1).join("0")     // 10^(18-dec)
  var half = "5" + new Array(SCALE - dec).join("0")          // unit / 2
  var d = x.d
  while (d.length < unit.length) d = "0" + d
  var keep = d.substring(0, d.length - (SCALE - dec)) || "0"
  var rest = d.substring(d.length - (SCALE - dec))
  if (cmpU(rest, half) >= 0) keep = addU(keep, "1")
  return fromScaled(x.neg, stripZeros(keep) + new Array(SCALE - dec + 1).join("0"))
}

// Truncate toward zero to `decimals` fractional digits.
function trunc(a, decimals) {
  var dec = Math.max(0, Math.min(SCALE, Math.trunc(Number(decimals) || 0)))
  var x = toScaled(a)
  var d = x.d
  while (d.length < SCALE - dec + 1) d = "0" + d
  var keep = d.substring(0, d.length - (SCALE - dec))
  return fromScaled(x.neg, stripZeros(keep || "0") + new Array(SCALE - dec + 1).join("0"))
}

// Number of fractional digits a canonical value uses.
function scale(a) {
  var s = String(a)
  var dot = s.indexOf(".")
  return dot < 0 ? 0 : s.length - dot - 1
}

// ------------------------------------------------------------------ conversion

// Approximate, for charts and currency conversion only.
function toNumber(a) {
  return Number(a)
}

// Finite Number → canonical string rounded to `decimals`.
function fromNumber(n, decimals) {
  var v = Number(n)
  if (!isFinite(v)) throw new Error("not a finite number: " + n)
  var dec = Math.max(0, Math.min(SCALE, Math.trunc(Number(decimals) || 0)))
  // toFixed stays exact for |v| < 1e21 up to 100 digits, which covers money.
  var s = Math.abs(v).toFixed(Math.min(dec, 20))
  var negative = v < 0
  if (s.indexOf(".") >= 0) s = s.replace(/0+$/, "").replace(/\.$/, "")
  s = stripZeros(s.split(".")[0]) + (s.indexOf(".") >= 0 ? "." + s.split(".")[1] : "")
  return negative && s !== "0" ? "-" + s : s
}

// User input → canonical positive amount with at most `maxDecimals`
// fractional digits, or null. Accepts "12", "12.5", "12,50", "1 234,56",
// "1,234.56", "1.234,56", "1,234" (thousands when maxDecimals < 3).
function parse(input, maxDecimals) {
  var maxDec = maxDecimals === undefined ? 2 : Math.max(0, Math.min(SCALE, Math.trunc(Number(maxDecimals))))
  var s = String(input === null || input === undefined ? "" : input).replace(/[\s ']/g, "")
  if (s === "") return null
  var lastComma = s.lastIndexOf(",")
  var lastDot = s.lastIndexOf(".")
  if (lastComma >= 0 && lastDot >= 0) {
    var dec = lastComma > lastDot ? "," : "."
    var thou = dec === "," ? "." : ","
    s = s.split(thou).join("").replace(dec, ".")
  } else if (lastComma >= 0) {
    var tail = s.length - lastComma - 1
    var commas = s.split(",").length - 1
    var asDecimal = commas === 1 && (tail <= 2 || (tail !== 3 && tail <= maxDec) || (tail === 3 && maxDec >= 3))
    s = asDecimal ? s.replace(",", ".") : s.split(",").join("")
  }
  if (!/^[0-9]*(\.[0-9]*)?$/.test(s) || s === "." || s === "") return null
  var parts = s.split(".")
  var ip = stripZeros(parts[0] === "" ? "0" : parts[0])
  var fp = parts.length > 1 ? parts[1].replace(/0+$/, "") : ""
  if (fp.length > maxDec) return null
  var out = ip + (fp ? "." + fp : "")
  return isPositive(out) ? out : null
}

function groupThousands(digits) {
  return String(digits).replace(/\B(?=(\d{3})+(?!\d))/g, ",")
}

// Canonical (or Number) → "1,234.50" with exactly `decimals` digits.
// opts.compact drops the fraction once |value| ≥ 100; opts.sign adds "+".
// Negative values use U+2212 MINUS SIGN.
function format(a, decimals, opts) {
  opts = opts || {}
  var dec = Math.max(0, Math.min(SCALE, Math.trunc(Number(decimals) || 0)))
  var v = typeof a === "number" ? fromNumber(a, SCALE) : String(a)
  var negative = v.charAt(0) === "-"
  var mag = negative ? v.substring(1) : v
  if (opts.compact && cmp(mag, "100") >= 0) dec = 0
  var r = round(mag, dec)
  var parts = r.split(".")
  var fp = parts.length > 1 ? parts[1] : ""
  while (fp.length < dec) fp += "0"
  var body = groupThousands(parts[0]) + (dec > 0 ? "." + fp : "")
  var isZeroOut = r === "0"
  return (negative && !isZeroOut ? "−" : (opts.sign && !isZeroOut ? "+" : "")) + body
}
