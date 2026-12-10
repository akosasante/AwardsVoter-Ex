function localValue(date) {
    const pad = number => String(number).padStart(2, "0")
    return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}`
}

function fromUtc(value) {
    return value ? localValue(new Date(`${value}:00Z`)) : ""
}

function toUtc(value) {
    if (!value) return ""
    const date = new Date(value)
    if (Number.isNaN(date.getTime()) || localValue(date) !== value) return null
    return date.toISOString().slice(0, 16)
}

function formatTimeElements(root) {
    root.querySelectorAll("time[data-local-time]").forEach(element => {
        const date = new Date(element.dateTime)
        if (Number.isNaN(date.getTime())) return
        const text = new Intl.DateTimeFormat(undefined, {
            dateStyle: "medium", timeStyle: "short"
        }).format(date)
        const zone = Intl.DateTimeFormat().resolvedOptions().timeZone
        const label = `${text} (${zone})`
        if (element.textContent !== label) element.textContent = label
    })
}

const LocalAirTime = {
    mounted() {
        this.input = this.el.querySelector("input[type=datetime-local]")
        this.hidden = this.el.querySelector("input[type=hidden]")
        this.zone = this.el.querySelector("[data-time-zone]")
        this.serverValue = this.el.dataset.utc
        this.input.value = fromUtc(this.serverValue)
        this.input.disabled = false
        this.zone.textContent = `Time zone: ${Intl.DateTimeFormat().resolvedOptions().timeZone}. Repeated daylight-saving times use the earlier occurrence.`
        this.changed = () => {
            const utc = toUtc(this.input.value)
            this.input.setCustomValidity(utc === null ? "This local time does not exist due to a clock change." : "")
            if (utc !== null) this.hidden.value = utc
        }
        this.form = this.input.form
        this.reset = () => requestAnimationFrame(() => {
            this.input.value = fromUtc(this.hidden.value)
            this.input.setCustomValidity("")
        })
        this.input.addEventListener("input", this.changed)
        this.input.addEventListener("change", this.changed)
        this.form.addEventListener("reset", this.reset)
    },
    updated() {
        this.input.disabled = false
        const value = this.el.dataset.utc
        if (value !== this.serverValue) {
            this.serverValue = value
            this.hidden.value = value
            this.input.value = fromUtc(value)
            this.input.setCustomValidity("")
        }
    },
    destroyed() {
        this.input.removeEventListener("input", this.changed)
        this.input.removeEventListener("change", this.changed)
        this.form.removeEventListener("reset", this.reset)
    }
}

module.exports = {fromUtc, toUtc, formatTimeElements, LocalAirTime}
