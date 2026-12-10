const test = require("node:test")
const assert = require("node:assert/strict")
const {fromUtc, toUtc, LocalAirTime, formatTimeElements} = require("./airtime")

test("local times round-trip as UTC in winter and summer", () => {
    process.env.TZ = "America/Toronto"
    assert.equal(toUtc("2027-01-15T20:00"), "2027-01-16T01:00")
    assert.equal(fromUtc("2027-01-16T01:00"), "2027-01-15T20:00")
    assert.equal(toUtc("2027-07-15T20:00"), "2027-07-16T00:00")
    assert.equal(fromUtc("2027-07-16T00:00"), "2027-07-15T20:00")
})

test("clock changes reject nonexistent times and choose the earlier repeated time", () => {
    process.env.TZ = "America/Toronto"
    assert.equal(toUtc("2027-03-14T02:30"), null)
    assert.equal(toUtc("2027-11-07T01:30"), "2027-11-07T05:30")
    assert.equal(toUtc(""), "")
})

test("different browser time zones represent the same UTC instant", () => {
    process.env.TZ = "Asia/Kolkata"
    assert.equal(fromUtc("2027-01-16T01:00"), "2027-01-16T06:30")
    assert.equal(toUtc("2027-01-16T06:30"), "2027-01-16T01:00")
})

test("the form hook submits UTC, preserves unchanged repeated times, and handles resets", () => {
    process.env.TZ = "America/Toronto"
    const form = new EventTarget()
    const input = new EventTarget()
    input.form = form
    input.setCustomValidity = value => { input.error = value }
    const hidden = {value: "2027-11-07T06:30"}
    const zone = {}
    const el = {dataset: {utc: hidden.value}, querySelector: selector => ({
        "input[type=datetime-local]": input,
        "input[type=hidden]": hidden,
        "[data-time-zone]": zone
    })[selector]}
    const hook = Object.assign({el}, LocalAirTime)
    hook.mounted()
    assert.equal(input.value, "2027-11-07T01:30")
    assert.equal(hidden.value, "2027-11-07T06:30")
    input.value = "2027-07-15T20:00"
    input.dispatchEvent(new Event("input"))
    assert.equal(hidden.value, "2027-07-16T00:00")
    input.value = "2027-03-14T02:30"
    input.dispatchEvent(new Event("input"))
    assert.match(input.error, /does not exist/)
    assert.equal(hidden.value, "2027-07-16T00:00")
    el.dataset.utc = "2027-01-16T01:00"
    input.disabled = true
    hook.updated()
    assert.equal(input.disabled, false)
    assert.equal(input.value, "2027-01-15T20:00")
    assert.equal(hidden.value, el.dataset.utc)
    global.requestAnimationFrame = callback => callback()
    hidden.value = "2027-11-07T06:30"
    form.dispatchEvent(new Event("reset"))
    assert.equal(input.value, "2027-11-07T01:30")
    hook.destroyed()
    delete global.requestAnimationFrame
})

test("display includes the browser time zone and converts the UTC instant", () => {
    process.env.TZ = "Asia/Kolkata"
    const element = {dateTime: "2027-01-16T01:00:00Z", textContent: "UTC fallback"}
    formatTimeElements({querySelectorAll: () => [element]})
    assert.match(element.textContent, /6:30/)
    assert.match(element.textContent, /Asia\/(Calcutta|Kolkata)/)
})
