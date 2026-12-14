const byID = id => document.getElementById(id)

for (const button of document.querySelectorAll("[data-copy]")) {
  const target = byID(button.dataset.copy)
  const label = button.textContent
  button.hidden = false
  let reset
  button.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(target.textContent.trim())
      button.textContent = "Copied"
    } catch {
      const range = document.createRange()
      range.selectNodeContents(target)
      const selection = window.getSelection()
      selection.removeAllRanges()
      selection.addRange(range)
      button.textContent = "Text selected"
    }
    clearTimeout(reset)
    reset = setTimeout(() => { button.textContent = label }, 2200)
  })
}

const estimator = document.querySelector(".estimator")
if (estimator) {
  const sizeLabel = mb => mb < 1024 ? `${mb} MB` : `${Number((mb / 1024).toFixed(2))} GB`
  function update() {
    const ram = parseInt(byID("memory").value, 10)
    const jobs = Number(byID("jobs").value)
    const peak = Number(byID("peak").value)
    const suggested = Math.max(1, Math.min(8, Math.floor(ram / 8)))
    const capacity = suggested * 1024
    const fits = Math.min(jobs, Math.floor(capacity * .8 / peak))
    const spill = jobs - fits
    const total = sizeLabel(jobs * peak)
    byID("count").value = jobs
    byID("suggestion").textContent = `${suggested} GB`
    const first = fits === 1 ? "1 job could start in RAM" : `${fits} jobs could start in RAM`
    const second = spill ? ` and ${spill} on the SSD` : ""
    byID("allocation").textContent = `${first}${second}. Total space requested is ${total}.`
    estimator.querySelector(".matrix").style.setProperty("--used", `${100 * fits * peak / capacity}%`)
  }
  estimator.addEventListener("input", update)
  update()
}
