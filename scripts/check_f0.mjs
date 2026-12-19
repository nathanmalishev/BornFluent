// Small Node self-check for assets/js/practice/f0.js (no browser required).
// Run: node scripts/check_f0.mjs
import {DEFAULT_F0_OPTIONS, extractContour} from "../assets/js/practice/f0.js"
import {buildActualPaths} from "../assets/js/practice.js"

const sampleRate = 16000
const durationSec = 1.2
const samples = new Float32Array(Math.round(sampleRate * durationSec))

// 0.2s silence, then 1s of 200 Hz + 400 Hz-ish harmonic signal, then fade.
for (let i = Math.round(sampleRate * 0.2); i < samples.length; i++) {
  const t = i / sampleRate
  const fade = Math.min(1, (samples.length - i) / 400)
  samples[i] = (0.25 * Math.sin(2 * Math.PI * 200 * t) + 0.08 * Math.sin(2 * Math.PI * 400 * t)) * fade
}

const result = extractContour(samples, sampleRate)
const voiced = result.points.filter((point) => point.voiced && point.semitone != null)

if (!result.medianHz || Math.abs(result.medianHz - 200) > 15) {
  console.error("Expected medianHz near 200, got:", result.medianHz)
  process.exit(1)
}

if (voiced.length === 0 || result.voicedRatio <= 0.2) {
  console.error("Expected voiced frames, got:", result.voicedRatio, result.error)
  process.exit(1)
}

if (result.points.length > DEFAULT_F0_OPTIONS.maxPoints) {
  console.error("Expected <=" + DEFAULT_F0_OPTIONS.maxPoints + " downsampled points, got:", result.points.length)
  process.exit(1)
}

const maxAbsSemitone = Math.max(...voiced.map((point) => Math.abs(point.semitone)))
if (maxAbsSemitone > 2) {
  console.error("Expected normalized semitones near 0, got max:", maxAbsSemitone)
  process.exit(1)
}

const silent = extractContour(new Float32Array(sampleRate), sampleRate)
if (silent.points.length !== 0 || silent.error !== "no_pitch") {
  console.error("Expected silent input to yield no_pitch, got:", silent.error, silent.points.length)
  process.exit(1)
}

// Short sentence-like bursts separated by unvoiced gaps must all survive
// downsampling (regression for missing word curves in long sentences).
const longDurationSec = 6
const longSamples = new Float32Array(sampleRate * longDurationSec)
for (const offsetSec of [0.4, 1.5, 2.6, 3.7, 4.8]) {
  const start = Math.round(offsetSec * sampleRate)
  const len = Math.round(0.16 * sampleRate)
  for (let i = 0; i < len; i++) {
    const t = i / sampleRate
    longSamples[start + i] = 0.2 * Math.sin(2 * Math.PI * (180 + offsetSec * 15) * t)
  }
}
const longResult = extractContour(longSamples, sampleRate)
const longRuns = []
let run = null
for (const point of longResult.points) {
  if (point.voiced) {
    if (!run) run = {start: point.t_ms, end: point.t_ms, count: 1}
    else {
      run.end = point.t_ms
      run.count++
    }
  } else if (run) {
    longRuns.push(run)
    run = null
  }
}
if (run) longRuns.push(run)
if (longRuns.length < 5 || longRuns.some((r) => r.count < 2)) {
  console.error("Expected all short voiced bursts preserved, got runs:", JSON.stringify(longRuns))
  process.exit(1)
}

// A missed middle syllable must render as a dashed bridge, while a long pause
// stays broken.
const chartPaths = buildActualPaths(
  [
    {t_ms: 100, voiced: true, semitone: 0},
    {t_ms: 180, voiced: true, semitone: 1},
    {t_ms: 300, voiced: false, semitone: null},
    {t_ms: 420, voiced: true, semitone: 2},
    {t_ms: 1800, voiced: true, semitone: 3},
  ],
  (value) => value,
  (value) => value
)
const countMoves = (path) => (path.match(/M /g) || []).length
if (countMoves(chartPaths.solid) !== 3 || countMoves(chartPaths.bridged) !== 1) {
  console.error("Expected one dashed bridge and three solid runs, got:", chartPaths)
  process.exit(1)
}

// Even a long gap inside a scored syllable gets a dashed span bridge.
const spanBridged = buildActualPaths(
  [
    {t_ms: 100, voiced: true, semitone: 0},
    {t_ms: 1200, voiced: true, semitone: 1},
  ],
  (value) => value,
  (value) => value,
  [{start_ms: 400, end_ms: 600}]
)
if (countMoves(spanBridged.bridged) !== 1) {
  console.error("Expected a span bridge for an uncovered syllable, got:", spanBridged)
  process.exit(1)
}

console.log(
  `f0 self-check passed: medianHz=${result.medianHz} voicedRatio=${result.voicedRatio} points=${result.points.length} longRuns=${longRuns.length}`
)
