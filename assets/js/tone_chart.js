// Pitch contour graphs for the tone guesser word comparison.
//
// Each `.ToneGuessChart` hook element owns one word's chart. On mount it fetches
// the word's audio clip, extracts its F0 contour client-side with `practice/f0.js`,
// and renders an inline SVG curve. When the shared word player starts that side
// (`tone-guess:word-play`), the curve is revealed in sync with the playhead.

import {extractContourFromBlob} from "./practice/f0.js"

const CHART_WIDTH = 280
const CHART_HEIGHT = 132
const CHART_MARGIN = {left: 10, right: 10, top: 12, bottom: 18}
const CONTOUR_CACHE = new Map()
const MAX_CACHE_ENTRIES = 80
const SOLID_GAP_MS = 220
const BRIDGED_GAP_MS = 600

function round1(value) {
  return Math.round(Number(value) * 10) / 10
}

function escapeHtml(value) {
  return String(value == null ? "" : value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;")
}

function clamp(value, min, max) {
  return Math.max(min, Math.min(max, value))
}

function contourForUrl(url) {
  if (!url) return Promise.resolve({points: [], error: "no_audio"})
  if (CONTOUR_CACHE.has(url)) return CONTOUR_CACHE.get(url)

  const promise = (async () => {
    try {
      const response = await fetch(url, {credentials: "same-origin"})
      if (!response || !response.ok) return {points: [], error: "fetch_failed"}
      const blob = await response.blob()
      return await extractContourFromBlob(blob)
    } catch (_error) {
      return {points: [], error: "fetch_failed"}
    }
  })().then((result) => {
    if ((!result || result.error) && CONTOUR_CACHE.get(url) === promise) {
      CONTOUR_CACHE.delete(url)
    }
    return result
  })

  CONTOUR_CACHE.set(url, promise)

  if (CONTOUR_CACHE.size > MAX_CACHE_ENTRIES) {
    const oldest = CONTOUR_CACHE.keys().next().value
    if (oldest !== undefined) CONTOUR_CACHE.delete(oldest)
  }

  return promise
}

function buildPaths(points, xFor, yFor) {
  if (!Array.isArray(points) || points.length === 0) return {solid: "", bridged: ""}

  const solidCommands = []
  const bridgeCommands = []
  let currentRun = []
  let lastVoiced = null

  const flushSolid = () => {
    if (currentRun.length === 0) return
    const path = currentRun
      .map(([x, y], index) => `${index === 0 ? "M" : "L"} ${round1(x)} ${round1(y)}`)
      .join(" ")
    solidCommands.push(path)
    currentRun = []
  }

  const addBridge = (from, to) => {
    bridgeCommands.push(
      `M ${round1(from.x)} ${round1(from.y)} L ${round1(to.x)} ${round1(to.y)}`
    )
  }

  for (const point of points) {
    if (!point || !point.voiced || point.semitone == null) continue
    const semitone = Number(point.semitone)
    if (!Number.isFinite(semitone)) continue

    const tMs = Number(point.t_ms) || 0
    const current = {tMs, x: xFor(tMs), y: yFor(semitone)}

    if (!lastVoiced) {
      currentRun.push([current.x, current.y])
      lastVoiced = current
      continue
    }

    const gapMs = tMs - lastVoiced.tMs

    if (gapMs <= SOLID_GAP_MS) {
      currentRun.push([current.x, current.y])
    } else {
      if (gapMs <= BRIDGED_GAP_MS) addBridge(lastVoiced, current)
      flushSolid()
      currentRun.push([current.x, current.y])
    }

    lastVoiced = current
  }

  flushSolid()

  return {solid: solidCommands.join(" "), bridged: bridgeCommands.join(" ")}
}

export const ToneGuessChart = {
  mounted() {
    this.isDestroyed = false
    this.side = this.el.dataset.wordSide || ""
    this.word = this.el.dataset.wordText || ""
    this.pinyin = this.el.dataset.pinyin || ""
    this.audioUrl = this.el.dataset.audioUrl || ""
    this.points = null
    this.error = null
    this.loading = false
    this.token = 0
    this.playing = false
    this.revealActive = false
    this.lastMs = 0
    this.rafId = null
    this.layout = null
    this.svg = null
    this.playhead = null
    this.clipRect = null

    try {
      this.reducedMotion = Boolean(
        window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches
      )
    } catch (_error) {
      this.reducedMotion = false
    }

    this.onWordPlay = (event) => {
      const detail = (event && event.detail) || {}
      const matches = Boolean(this.side) && detail.side === this.side

      if (matches) {
        this.playing = true
        this.revealActive = !this.reducedMotion
        this.lastMs = 0
        this.updateVisuals()
        this.startRaf()
      } else if (this.playing || this.revealActive || this.lastMs > 0) {
        this.playing = false
        this.revealActive = false
        this.lastMs = 0
        this.stopRaf()
        this.updateVisuals()
      }
    }

    this.onAudioStop = () => {
      if (!this.playing && !this.revealActive) return
      this.playing = false
      this.revealActive = false
      this.stopRaf()
      const audio = this.audioElement()
      if (audio) this.lastMs = (audio.currentTime || 0) * 1000
      this.updateVisuals()
    }

    window.addEventListener("tone-guess:word-play", this.onWordPlay)

    const audio = this.audioElement()
    if (audio) {
      audio.addEventListener("pause", this.onAudioStop)
      audio.addEventListener("ended", this.onAudioStop)
    }

    this.render()
    this.loadContour()
  },

  updated() {
    const url = this.el.dataset.audioUrl || ""
    const word = this.el.dataset.wordText || this.word
    const pinyin = this.el.dataset.pinyin || this.pinyin

    if (url !== this.audioUrl || word !== this.word || pinyin !== this.pinyin) {
      this.audioUrl = url
      this.word = word
      this.pinyin = pinyin
      this.points = null
      this.error = null
      this.loading = false
      this.playing = false
      this.revealActive = false
      this.lastMs = 0
      this.stopRaf()
      this.render()
      this.loadContour()
    }
  },

  destroyed() {
    this.isDestroyed = true
    this.stopRaf()
    window.removeEventListener("tone-guess:word-play", this.onWordPlay)
    const audio = this.audioElement()
    if (audio) {
      audio.removeEventListener("pause", this.onAudioStop)
      audio.removeEventListener("ended", this.onAudioStop)
    }
  },

  audioElement() {
    return document.getElementById("tone-guess-audio")
  },

  async loadContour() {
    const url = this.audioUrl
    const token = (this.token = this.token + 1)

    if (!url) {
      this.loading = false
      this.points = null
      this.error = "no_audio"
      this.render()
      return
    }

    this.loading = true
    this.points = null
    this.error = null
    this.render()

    const result = await contourForUrl(url)

    if (this.isDestroyed || token !== this.token) return

    if (!result || result.error || !Array.isArray(result.points) || result.points.length === 0) {
      this.loading = false
      this.points = null
      this.error = (result && result.error) || "no_pitch"
      this.render()
      return
    }

    this.loading = false
    this.error = null
    this.points = result.points
    this.render()

    if (this.playing) this.startRaf()
  },

  startRaf() {
    this.stopRaf()
    if (!this.playing || !this.points) return

    const tick = () => {
      if (this.isDestroyed || !this.playing) return
      const audio = this.audioElement()
      if (audio) {
        this.lastMs = (audio.currentTime || 0) * 1000
        this.updateVisuals()
        if (audio.ended) {
          this.playing = false
          this.revealActive = false
          this.stopRaf()
          this.updateVisuals()
          return
        }
      }
      this.rafId = requestAnimationFrame(tick)
    }

    this.rafId = requestAnimationFrame(tick)
  },

  stopRaf() {
    if (this.rafId) {
      cancelAnimationFrame(this.rafId)
      this.rafId = null
    }
  },

  render() {
    if (this.isDestroyed) return

    const side = this.side || "word"
    const statusId = `tone-guess-chart-${side}-status`

    if (this.loading) {
      this.layout = null
      this.svg = null
      this.playhead = null
      this.clipRect = null
      this.el.innerHTML = `<p id="${statusId}" class="px-1 py-2 text-[0.68rem] leading-snug text-base-content/45">Loading pitch graph…</p>`
      return
    }

    if (this.error || !this.points) {
      this.layout = null
      this.svg = null
      this.playhead = null
      this.clipRect = null
      const message =
        this.error === "no_audio"
          ? "Pitch graph needs a stored audio clip."
          : "Pitch graph unavailable for this audio."
      this.el.innerHTML = `<p id="${statusId}" class="px-1 py-2 text-[0.68rem] leading-snug text-base-content/45">${message}</p>`
      return
    }

    const duration = Math.max(
      1,
      ...this.points.map((point) => Number(point && point.t_ms) || 0)
    )
    const values = this.points
      .filter((point) => point && point.voiced && point.semitone != null)
      .map((point) => Number(point.semitone))
      .filter((value) => Number.isFinite(value))

    const minObserved = values.length > 0 ? Math.min(...values) : -3
    const maxObserved = values.length > 0 ? Math.max(...values) : 3
    const yMin = Math.min(-4, Math.floor(minObserved - 1))
    const yMax = Math.max(4, Math.ceil(maxObserved + 1))

    const plotWidth = CHART_WIDTH - CHART_MARGIN.left - CHART_MARGIN.right
    const plotHeight = CHART_HEIGHT - CHART_MARGIN.top - CHART_MARGIN.bottom

    const xFor = (tMs) => {
      const clamped = clamp(Number(tMs) || 0, 0, duration)
      return CHART_MARGIN.left + (clamped / duration) * plotWidth
    }

    const yFor = (semitone) => {
      const clamped = clamp(Number(semitone) || 0, yMin, yMax)
      return CHART_MARGIN.top + ((yMax - clamped) / (yMax - yMin)) * plotHeight
    }

    this.layout = {
      width: CHART_WIDTH,
      height: CHART_HEIGHT,
      margin: CHART_MARGIN,
      plotWidth,
      plotHeight,
      duration,
      yMin,
      yMax,
      xFor,
      yFor,
    }

    const midY = yFor(0)
    const gridLines = [
      `<line x1="${CHART_MARGIN.left}" x2="${CHART_MARGIN.left + plotWidth}" y1="${round1(midY)}" y2="${round1(midY)}" class="stroke-base-300/70" stroke-width="1" stroke-dasharray="2 3"/>`,
    ]

    for (const tick of [yMin, 0, yMax]) {
      const y = yFor(tick)
      gridLines.push(
        `<text x="${CHART_MARGIN.left - 2}" y="${round1(y + 3)}" text-anchor="end" class="fill-base-content/45 text-[8px]">${tick > 0 ? "+" : ""}${tick}</text>`
      )
    }

    const paths = buildPaths(this.points, xFor, yFor)
    const clipId = `tone-guess-chart-${side}-clip`
    const clipRectId = `tone-guess-chart-${side}-clip-rect`
    const curveId = `tone-guess-chart-${side}-curve`
    const bridgeId = `tone-guess-chart-${side}-bridge`
    const playheadId = `tone-guess-chart-${side}-playhead`
    const svgId = `tone-guess-chart-${side}-svg`
    const label = `Pitch contour for ${this.word} ${this.pinyin}`.trim()

    const bridgedPath =
      paths.bridged !== ""
        ? `<path id="${bridgeId}" d="${paths.bridged}" fill="none" class="stroke-amber-500/60 dark:stroke-amber-400/60" stroke-width="1.6" stroke-dasharray="3 4" stroke-linecap="round"/>`
        : ""

    const solidPath =
      paths.solid !== ""
        ? `<path id="${curveId}" d="${paths.solid}" fill="none" class="stroke-amber-500 dark:stroke-amber-400" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"/>`
        : ""

    this.el.innerHTML = `
      <svg
        id="${svgId}"
        viewBox="0 0 ${CHART_WIDTH} ${CHART_HEIGHT}"
        role="img"
        aria-label="${escapeHtml(label)}"
        class="h-auto w-full select-none"
      >
        <defs>
          <clipPath id="${clipId}">
            <rect id="${clipRectId}" x="${CHART_MARGIN.left}" y="${CHART_MARGIN.top}" width="${plotWidth}" height="${plotHeight}"/>
          </clipPath>
        </defs>
        ${gridLines.join("")}
        <g clip-path="url(#${clipId})">
          ${bridgedPath}
          ${solidPath}
        </g>
        <line
          id="${playheadId}"
          x1="${CHART_MARGIN.left}"
          x2="${CHART_MARGIN.left}"
          y1="${CHART_MARGIN.top}"
          y2="${CHART_MARGIN.top + plotHeight}"
          class="stroke-primary"
          stroke-width="1.5"
        />
      </svg>
    `

    this.svg = this.el.querySelector(`#${svgId}`)
    this.playhead = this.el.querySelector(`#${playheadId}`)
    this.clipRect = this.el.querySelector(`#${clipRectId}`)
    this.updateVisuals()
  },

  updateVisuals() {
    if (!this.layout || !this.clipRect || !this.playhead) return

    const duration = this.layout.duration
    const currentMs = clamp(this.lastMs, 0, duration)
    const x = this.layout.xFor(currentMs)

    this.playhead.setAttribute("x1", round1(x))
    this.playhead.setAttribute("x2", round1(x))

    const width = this.revealActive
      ? Math.max(0, x - CHART_MARGIN.left)
      : this.layout.plotWidth
    this.clipRect.setAttribute("width", round1(width))
  },
}
