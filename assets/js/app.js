// We need to import the CSS so that webpack will load it.
// The MiniCssExtractPlugin is used to separate it out into
// its own CSS file.
import "../css/app.css"

// webpack automatically bundles all modules in your
// entry points. Those entry points can be configured
// in "webpack.config.js".
//
// Import deps with the dep name or local files with a relative path, for example:
//
//     import {Socket} from "phoenix"
//     import socket from "./socket"
//
import "phoenix_html"
import {Socket} from "phoenix"
import NProgress from "nprogress"
import {LiveSocket} from "phoenix_live_view"
import {signInWithEmailPassword} from "./firebase"
import {LocalAirTime, formatTimeElements} from "./airtime"

let Hooks = {}
Hooks.LocalAirTime = LocalAirTime

formatTimeElements(document)
new MutationObserver(() => formatTimeElements(document)).observe(document.body, {childList: true, subtree: true})

Hooks.EnrichmentFetchGuard = {
    mounted() {
        this.beforeUnload = event => {
            if (this.el.dataset.fetching === "true") {
                event.preventDefault()
                event.returnValue = ""
            }
        }
        window.addEventListener("beforeunload", this.beforeUnload)
    },
    destroyed() {
        window.removeEventListener("beforeunload", this.beforeUnload)
    }
}

function filterCategories(root) {
    const search = root.querySelector("[data-category-search]")
    if (!search) return
    const query = search.value.trim().toLocaleLowerCase()
    root.querySelectorAll("[data-category-name]").forEach(item => {
        item.hidden = !item.dataset.categoryName.toLocaleLowerCase().includes(query)
    })
}

Hooks.CategorySearch = {
    mounted() {
        this.search = event => {
            if (event.target.matches("[data-category-search]")) filterCategories(this.el)
        }
        this.openAnchor = () => {
            if (!window.location.hash) return
            let id
            try {
                id = decodeURIComponent(window.location.hash.slice(1))
            } catch (_) {
                return
            }
            const target = document.getElementById(id)
            const details = target && (target.matches("details") ? target : target.closest("details"))
            if (details && this.el.contains(details)) details.open = true
        }
        this.el.addEventListener("input", this.search)
        window.addEventListener("hashchange", this.openAnchor)
        this.openAnchor()
    },
    updated() { filterCategories(this.el) },
    destroyed() {
        this.el.removeEventListener("input", this.search)
        window.removeEventListener("hashchange", this.openAnchor)
    }
}

Hooks.AdminShowEditor = {
    mounted() {
        this.input = event => {
            if (event.target.matches("[data-category-search]")) filterCategories(this.el)
            const form = event.target.closest("form[data-editor-form]")
            if (form) form.dataset.dirty = "true"
        }
        this.submit = event => {
            if (!event.target.matches("form[data-editor-form]")) return
            const otherDirty = Array.from(this.el.querySelectorAll("form[data-dirty]"))
                .some(form => form !== event.target)
            if (otherDirty && !window.confirm("Apply this form? Unapplied changes in other forms may be lost.")) {
                event.preventDefault()
                event.stopImmediatePropagation()
                return
            }
            delete event.target.dataset.dirty
        }
        this.reset = event => {
            if (event.target.matches("form[data-editor-form]")) delete event.target.dataset.dirty
        }
        this.beforeUnload = event => {
            if (!this.leaving && (this.el.dataset.staged === "true" || this.el.querySelector("form[data-dirty]"))) {
                event.preventDefault()
                event.returnValue = ""
            }
        }
        this.click = event => {
            const button = event.target.closest("[data-editor-switch], [data-editor-save], [data-editor-navigation]")
            if (!button) return
            const dirty = this.el.querySelector("form[data-dirty]")
            if (button.hasAttribute("data-editor-save") && dirty) {
                event.preventDefault()
                event.stopImmediatePropagation()
                window.alert("Apply or discard the changes in the open form before saving the show.")
            } else if (button.hasAttribute("data-editor-navigation")) {
                if ((dirty || this.el.dataset.staged === "true") && !window.confirm("Leave without saving your changes?")) {
                    event.preventDefault()
                    event.stopImmediatePropagation()
                } else {
                    this.leaving = true
                }
            } else if (button.hasAttribute("data-editor-switch") && dirty &&
                       !window.confirm("Switch sections? Unapplied form changes may be lost.")) {
                event.preventDefault()
                event.stopImmediatePropagation()
            } else if (button.hasAttribute("data-editor-save")) {
                this.leaving = true
            }
        }
        this.el.addEventListener("input", this.input)
        this.el.addEventListener("change", this.input)
        this.el.addEventListener("submit", this.submit, true)
        this.el.addEventListener("reset", this.reset, true)
        this.el.addEventListener("click", this.click, true)
        window.addEventListener("beforeunload", this.beforeUnload)
    },
    updated() { filterCategories(this.el) },
    destroyed() {
        this.el.removeEventListener("input", this.input)
        this.el.removeEventListener("change", this.input)
        this.el.removeEventListener("submit", this.submit, true)
        this.el.removeEventListener("reset", this.reset, true)
        this.el.removeEventListener("click", this.click, true)
        window.removeEventListener("beforeunload", this.beforeUnload)
    }
}

Hooks.newBallotForm = {
    mounted() {
        this.el.addEventListener("submit", e => {
            e.preventDefault()
            const ballot_voter = e.target.querySelector("#ballot_voter").value
            const email = e.target.querySelector("#email").value
            const password = e.target.querySelector("#password").value

            signInWithEmailPassword(email, password)
                .then(userCredentials => {
                    this.pushEvent("submit_new_ballot", {ballot_voter, email, userId: userCredentials.user.uid, go_to_view: false})
                })
                .catch(err => {
                    this.pushEvent("submit_new_ballot", {errorCode: err.code, errorMessage: err.message})
                })
        }, false)

        this.el.addEventListener("reset", e => {
            e.preventDefault()
            const ballot_voter = e.target.querySelector("#ballot_voter").value
            const email = e.target.querySelector("#email").value
            const password = e.target.querySelector("#password").value

            signInWithEmailPassword(email, password)
                .then(userCredentials => {
                    this.pushEvent("submit_new_ballot", {ballot_voter, email, userId: userCredentials.user.uid, go_to_view: true})
                })
                .catch(err => {
                    this.pushEvent("submit_new_ballot", {errorCode: err.code, errorMessage: err.message})
                })
        }, false)
    }
}

let csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
let liveSocket = new LiveSocket("/live", Socket, {params: {_csrf_token: csrfToken}, hooks: Hooks})

// Show progress bar on live navigation and form submits
window.addEventListener("phx:page-loading-start", info => NProgress.start())
window.addEventListener("phx:page-loading-stop", info => NProgress.done())

// Dismiss alert bars by clicking on the close button
let dismissButton = document.querySelector('.alert [data-dismiss="alert"]')
if (dismissButton) {
    dismissButton.addEventListener("click", e => {
        const alertDiv = e.path[1]
        alertDiv.style.display = "none"
    })
}

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

