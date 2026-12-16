// Theme and film controls.
const root = document.documentElement
const themeButton = document.querySelector("#theme")
function currentTheme() {
  return root.dataset.theme || (matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light")
}
if (themeButton) {
  const label = () => themeButton.setAttribute("aria-label", currentTheme() === "dark" ? "Switch to light theme" : "Switch to dark theme")
  label()
  themeButton.addEventListener("click", () => {
    const next = currentTheme() === "dark" ? "light" : "dark"
    root.dataset.theme = next
    try { localStorage.setItem("od-theme", next) } catch (e) {}
    label()
  })
}

// Keep the anchor jump and native controls if playback is unavailable.
document.querySelector("[data-play-film]")?.addEventListener("click", event => {
  if (event.defaultPrevented || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
  document.querySelector("#film video")?.play().catch(() => {})
})

// Native controls work without JavaScript. Never restart a manually paused movie.
const reduce = matchMedia("(prefers-reduced-motion: reduce)")
for (const video of document.querySelectorAll("video[data-loop]")) {
  let inView = false, pausedByUser = false
  const sync = () => {
    if (!inView || reduce.matches) video.pause()
    else if (!pausedByUser) video.play().catch(() => {})
  }
  video.addEventListener("pause", () => {
    if (inView && !reduce.matches) pausedByUser = true
  })
  video.addEventListener("play", () => { pausedByUser = false })
  reduce.addEventListener("change", sync)
  new IntersectionObserver(([entry]) => {
    inView = entry.isIntersecting
    sync()
  }).observe(video)
}

// Each task has a URL. The static page shows the full list if scripting is off.
const cases = document.querySelector(".casebook")
if (cases) {
  const panels = [...cases.querySelectorAll("[data-case]")]
  const select = cases.querySelector("#case-select")
  const share = cases.querySelector(".case-share")
  const message = share.querySelector("[role=status]")
  const manual = share.querySelector("input")
  const featured = [...cases.querySelectorAll("[data-task]")]
  const fromURL = () => new URL(location.href).searchParams.get("task")
  function show(id, push = false) {
    const next = panels.find(p => p.dataset.case === id) || panels.find(p => p.dataset.case === "nav.search") || panels[0]
    const key = next.dataset.case
    for (const panel of panels) panel.hidden = panel !== next
    for (const link of featured) {
      if (link.dataset.task === key) link.setAttribute("aria-current", "true")
      else link.removeAttribute("aria-current")
    }
    select.value = key
    manual.hidden = true
    message.textContent = ""
    if (push && key !== fromURL()) {
      const url = new URL(location.href)
      url.searchParams.set("task", key)
      // A file URL may not allow query changes via pushState.
      try { history.pushState(null, "", url) } catch {}
    }
  }
  const advance = step => show(panels[(select.selectedIndex + step + panels.length) % panels.length].dataset.case, true)
  cases.querySelector("[data-prev]").addEventListener("click", () => advance(-1))
  cases.querySelector("[data-next]").addEventListener("click", () => advance(1))
  select.addEventListener("change", () => show(select.value, true))
  for (const link of featured) link.addEventListener("click", event => {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
    event.preventDefault()
    show(link.dataset.task, true)
  })
  window.addEventListener("popstate", () => show(fromURL()))
  share.querySelector("button").addEventListener("click", async () => {
    const id = select.value
    const url = new URL("compare.html", location.href)
    url.searchParams.set("task", id)
    try {
      await navigator.clipboard.writeText(url.href)
      if (select.value === id) message.textContent = "Link copied"
    } catch {
      if (select.value !== id) return
      manual.value = url.href
      manual.hidden = false
      manual.select()
      message.textContent = "Copy the selected URL"
    }
  })
  cases.querySelector(".case-controls").hidden = false
  // Never copy a local filesystem path as a public share link.
  share.hidden = location.protocol === "file:"
  show(fromURL())
}

// MOCK of the practice note. Only this page's DOM changes. No model or storage.
const demo = document.querySelector(".practice-demo")
if (demo) {
  const form = demo.querySelector("form")
  const draft = form.querySelector("input")
  const steps = [...form.querySelectorAll("li")]
  const run = form.querySelector("[type=submit]")
  const reset = form.querySelector("[data-reset]")
  const status = demo.querySelector("[role=status]")
  const app = demo.querySelector("[data-note-app]")
  const body = demo.querySelector("[data-note-body]")
  const hint = demo.querySelector("[data-note-placeholder]")
  let timer
  function review() {
    clearTimeout(timer)
    draft.readOnly = false
    run.disabled = draft.value.trim().length === 0
    reset.textContent = "Reset"
    app.textContent = "Finder"
    hint.textContent = "Ready when you are"
    body.textContent = ""
    status.textContent = "Review the three steps before running."
    for (const step of steps) step.classList.remove("done")
    form.querySelector("[data-note-text]").textContent = draft.value
  }
  draft.addEventListener("input", review)
  reset.addEventListener("click", () => {
    const stopped = draft.readOnly
    if (!stopped) form.reset()
    review()
    if (stopped) status.textContent = "Stopped. Run the plan to start over."
    draft.focus()
  })
  form.addEventListener("submit", event => {
    event.preventDefault()
    if (run.disabled || !draft.value.trim()) return
    review()
    const text = draft.value
    draft.readOnly = true
    run.disabled = true
    reset.textContent = "Stop"
    const delay = matchMedia("(prefers-reduced-motion: reduce)").matches ? 0 : 550
    app.textContent = "Notes"
    hint.textContent = "No note selected"
    steps[0].classList.add("done")
    status.textContent = "Notes opened."
    timer = setTimeout(() => {
      steps[1].classList.add("done")
      status.textContent = "New note created."
      hint.textContent = ""
      timer = setTimeout(() => {
        steps[2].classList.add("done")
        body.textContent = text
        status.textContent = "3 steps complete · 0 model calls"
        draft.readOnly = false
        reset.textContent = "Reset"
        run.disabled = false
      }, delay)
    }, delay)
  })
  review()
  demo.hidden = false
}

// Keep all benchmark data in the HTML so the page also works from a local checkout.
const filters = document.querySelector(".bench-filters")
if (filters) {
  const table = document.querySelector("#cases table")
  const family = filters.querySelector("[data-bench-family]")
  const route = filters.querySelector("[data-bench-route]")
  const outcome = filters.querySelector("[data-bench-outcome]")
  const status = filters.querySelector('[role="status"]')
  const update = () => {
    let count = 0
    table.querySelectorAll("[data-route]").forEach(cell => {
      cell.hidden = Boolean(route.value && route.value !== cell.dataset.route)
    })
    for (const row of table.tBodies[0].rows) {
      const match = Array.from(row.querySelectorAll("td")).some(cell => !cell.hidden && (
        !outcome.value || cell.dataset.result === outcome.value ||
        (outcome.value === "miss" && cell.dataset.result === "false")
      ))
      row.hidden = Boolean((family.value && row.dataset.family !== family.value) || !match)
      if (!row.hidden) count++
    }
    status.textContent = count + (count === 1 ? " case" : " cases")
    table.parentElement.scrollTo(0, 0)
  }
  const reset = () => {
    family.value = route.value = outcome.value = ""
    update()
  }
  filters.addEventListener("change", update)
  filters.querySelector("button").addEventListener("click", reset)
  filters.hidden = false
  update()
  function revealCase() {
    if (!location.hash.startsWith("#case-")) return
    const row = document.getElementById(location.hash.slice(1))
    if (!row || !table.contains(row)) return
    if (row.hidden) reset()
    row.scrollIntoView({ block: "center" })
  }
  addEventListener("hashchange", revealCase)
  addEventListener("load", revealCase)
}
