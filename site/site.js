// Theme and silent looping films.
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
