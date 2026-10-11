import { test } from "node:test"
import assert from "node:assert/strict"
import { Decimal as D } from "./load.mjs"

const TINY = "0.000000000000000001"

test("canonical form", () => {
  for (const ok of ["0", "1", "12.5", "-3", TINY, "123456789012345678901234567890.123456789012345678"])
    assert.ok(D.isCanonical(ok), ok)
  for (const bad of ["01", "1.50", "1.", ".5", "-0", "1e5", "", "1.0000000000000000001", " 1"])
    assert.ok(!D.isCanonical(bad), bad)
})

test("add / sub with 18-digit carries and signs", () => {
  assert.equal(D.add("0.999999999999999999", TINY), "1")
  assert.equal(D.add("0.1", "0.2"), "0.3") // no float drift
  assert.equal(D.sub("1", TINY), "0.999999999999999999")
  assert.equal(D.sub("5", "7.25"), "-2.25")
  assert.equal(D.add("-2.25", "2.25"), "0")
  assert.equal(D.add("-1.5", "-1.5"), "-3")
  assert.equal(D.add("1000000000000000", TINY), "1000000000000000.000000000000000001")
  assert.equal(D.sum([TINY, TINY, TINY]), "0.000000000000000003")
  assert.equal(D.sum([]), "0")
  assert.equal(D.neg("0"), "0")
})

test("cmp, predicates, abs", () => {
  assert.equal(D.cmp("10", "9.999999999999999999"), 1)
  assert.equal(D.cmp("-1", "0.5"), -1)
  assert.equal(D.cmp("-2", "-1"), -1)
  assert.ok(D.isPositive(TINY) && !D.isPositive("0") && !D.isPositive("-1"))
  assert.ok(D.isZero("0"))
  assert.equal(D.abs("-7.1"), "7.1")
  assert.throws(() => D.add("1.50", "1"))
})

test("mulInt / divInt / round / trunc", () => {
  assert.equal(D.mulInt("0.333333333333333333", 3), "0.999999999999999999")
  assert.equal(D.mulInt("-2.5", 4), "-10")
  assert.equal(D.divInt("1", 3), "0.333333333333333333")
  assert.equal(D.divInt("3000", 2), "1500")
  assert.equal(D.divInt("0.01", 2), "0.005")
  assert.equal(D.round("2.345", 2), "2.35")
  assert.equal(D.round("-2.345", 2), "-2.35")
  assert.equal(D.round("2.344999", 2), "2.34")
  assert.equal(D.round("999.995", 2), "1000")
  assert.equal(D.round("1500.4", 0), "1500")
  assert.equal(D.round("1.2345", 3), "1.235")
  assert.equal(D.trunc("0.005", 2), "0")
  assert.equal(D.trunc("-1.999", 1), "-1.9")
  assert.equal(D.scale("1.25"), 2)
})

test("parse generalizes the amount input rules", () => {
  assert.equal(D.parse("12", 2), "12")
  assert.equal(D.parse("12,50", 2), "12.5")
  assert.equal(D.parse("1 234,56", 2), "1234.56")
  assert.equal(D.parse("1,234.56", 2), "1234.56")
  assert.equal(D.parse("1.234,56", 2), "1234.56")
  assert.equal(D.parse("1,234", 2), "1234")
  assert.equal(D.parse("0.29", 2), "0.29")
  assert.equal(D.parse(".5", 2), "0.5")
  assert.equal(D.parse("12.345", 2), null)
  assert.equal(D.parse("12.345", 3), "12.345")
  assert.equal(D.parse("0,001", 3), "0.001")
  assert.equal(D.parse("1500", 0), "1500")
  assert.equal(D.parse("1500.5", 0), null)
  assert.equal(D.parse("0.000000000000000001", 18), TINY)
  assert.equal(D.parse("0.0000000000000000001", 18), null)
  for (const bad of ["", "abc", "-5", "0", "0.00", ".", "1.2.3x", null, undefined]) assert.equal(D.parse(bad, 2), null, String(bad))
})

test("format", () => {
  assert.equal(D.format("1234.5", 2), "1,234.50")
  assert.equal(D.format("-5", 2), "−5.00")
  assert.equal(D.format("1240", 2, { sign: true, compact: true }), "+1,240")
  assert.equal(D.format("99.5", 2, { compact: true }), "99.50")
  assert.equal(D.format("0", 2, { sign: true }), "0.00")
  assert.equal(D.format("1500.4", 0), "1,500")
  assert.equal(D.format("12.3456", 3), "12.346")
  assert.equal(D.format(22.274999, 2), "22.27")
  assert.equal(D.format(-0.001, 2), "0.00")
  assert.equal(D.format(TINY, 18), "0.000000000000000001")
})

test("fromNumber", () => {
  assert.equal(D.fromNumber(22.27, 2), "22.27")
  assert.equal(D.fromNumber(-3.5, 2), "-3.5")
  assert.equal(D.fromNumber(0.1 + 0.2, 2), "0.3")
  assert.equal(D.fromNumber(1e15, 0), "1000000000000000")
  assert.equal(D.fromNumber(-0.0001, 2), "0")
})
