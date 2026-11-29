// Pure helpers. No IO, no globals: the QML panel owns all state.

function clean(value, max) {
  var text = String(value === undefined || value === null ? "" : value)
  text = text.replace(/[\x00-\x1f\x7f]/g, " ").replace(/\s+/g, " ").trim()
  return max > 0 ? text.slice(0, max) : text
}

function parseObject(text) {
  try {
    var value = JSON.parse(String(text || ""))
    return value && typeof value === "object" && !Array.isArray(value) ? value : null
  } catch (error) {
    return null
  }
}

function parseLines(text, alreadySeen) {
  var lines = String(text || "").split("\n")
  var events = []
  for (var i = alreadySeen; i < lines.length; i++) {
    var line = lines[i].trim()
    if (line === "") continue
    try {
      var value = JSON.parse(line)
      if (value && typeof value === "object") events.push(value)
    } catch (error) {
      events.push({ event: "progress", id: "", status: "failed", reason: "Bad response from helper" })
    }
  }
  return { events: events, seen: lines.length }
}

function shortCommit(commit) {
  var value = clean(commit, 40)
  return value.length > 7 ? value.slice(0, 7) : value
}

function shortUrl(url) {
  var value = clean(url, 512)
  value = value.replace(/^https?:\/\//, "").replace(/^www\./, "")
  return value.length > 46 ? value.slice(0, 45) + "…" : value
}

function statusText(status) {
  switch (status) {
    case "installing": return "import.status.installing"
    case "installed": return "import.status.installed"
    case "skipped": return "import.status.skipped"
    case "failed": return "import.status.failed"
    case "pinned": return "import.status.pinned"
    default: return "import.status.warning"
  }
}

function actionKey(action) {
  switch (action) {
    case "skip": return "import.skip"
    case "conflict": return "import.conflict"
    default: return "import.install"
  }
}

function clampIndex(index, length) {
  if (length <= 0) return 0
  return Math.max(0, Math.min(length - 1, Number(index) || 0))
}
