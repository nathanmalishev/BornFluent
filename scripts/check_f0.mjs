// Small Node self-check for assets/js/practice/f0.js (no browser required).
// Run: node scripts/check_f0.mjs
import {extractContour} from "../assets/js/practice/f0.js"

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

if (result.points.length > 200) {
  console.error("Expected <=200 downsampled points, got:", result.points.length)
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

console.log(
  `f0 self-check passed: medianHz=${result.medianHz} voicedRatio=${result.voicedRatio} points=${result.points.length}`
)
