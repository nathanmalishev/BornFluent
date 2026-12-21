// Pronunciation practice hooks: microphone recorder and tone chart.
//
// PitchRecorder manages MediaRecorder lifecycle, CSRF multipart upload to
// POST /practice/assess, client-side F0 extraction (practice/f0.js), and
// LiveView/custom-event bridges. PitchChart renders the expected tone bands
// and the learner's actual F0 curve in sync with recording playback.

import {extractContourFromBlob} from "./practice/f0.js"

const MIME_CANDIDATES = [
  {mime: "audio/webm;codecs=opus", ext: "webm"},
  {mime: "audio/webm", ext: "webm"},
  {mime: "audio/ogg;codecs=opus", ext: "ogg"},
  {mime: "audio/ogg", ext: "ogg"},
  {mime: "audio/mp4", ext: "m4a"},
]

function chooseMime() {
  if (typeof window === "undefined" || !window.MediaRecorder) {
    return {mime: "", ext: "webm"}
  }

  for (const candidate of MIME_CANDIDATES) {
    if (typeof MediaRecorder.isTypeSupported === "function" && MediaRecorder.isTypeSupported(candidate.mime)) {
      return candidate
    }
  }

  return {mime: "", ext: "webm"}
}

function extForMime(mime) {
  const value = (mime || "").toLowerCase()
  if (value.includes("webm")) return "webm"
  if (value.includes("ogg")) return "ogg"
  if (value.includes("mp4") || value.includes("m4a")) return "m4a"
  if (value.includes("wav")) return "wav"
  if (value.includes("mpeg") || value.includes("mp3")) return "mp3"
  return "webm"
}

function micErrorMessage(error) {
  const name = (error && error.name) || ""
  switch (name) {
    case "NotAllowedError":
    case "PermissionDeniedError":
      return "Microphone permission was denied. Allow microphone access in your browser and try again."
    case "NotFoundError":
    case "DevicesNotFoundError":
      return "No microphone was found. Connect a microphone and try again."
    case "NotReadableError":
    case "TrackStartError":
      return "The microphone is busy or unavailable. Close other recording apps and try again."
    case "OverconstrainedError":
      return "The selected microphone is not available — choose another microphone and try again."
    case "SecurityError":
      return "Microphone access is blocked in this browser context."
    default:
      return "Could not access the microphone — please try again."
  }
}

export const PitchRecorder = {
  mounted() {
    this.isDestroyed = false
    this.recording = false
    this.uploading = false
    this.mediaRecorder = null
    this.stream = null
    this.chunks = []
    this.blobUrl = null
    this.startedAt = 0
    this.tickTimer = null
    this.maxTimer = null
    this.recordedMime = "audio/webm"
    this.recordedExt = "webm"
    this.extractionToken = 0
    this.actualContour = null
    this.starting = false
    this.processing = false
    this.selectedDeviceId = ""
    this.recordingContext = null
    this.targetKey = null
    this.detectedSound = false
    this.silenceWarned = false
    this.maxMeterRms = 0
    this.audioContext = null
    this.analyser = null
    this.meterSource = null
    this.meterData = null
    this.meterTimer = null

    this.recordButton = this.el.querySelector("#practice-record-button")
    this.cancelButton = this.el.querySelector("#practice-cancel-button")
    this.recordIdleContent = this.el.querySelector("#practice-record-idle-content")
    this.recordStopContent = this.el.querySelector("#practice-record-stop-content")
    this.statusEl = this.el.querySelector("#practice-recorder-status")
    this.errorEl = this.el.querySelector("#practice-recorder-error")
    this.micSelect = this.el.querySelector("#practice-mic-select")
    this.levelBar = this.el.querySelector("#practice-mic-level-bar")

    try {
      this.selectedDeviceId = window.localStorage.getItem("practice_mic_device_id") || ""
    } catch (_error) {
      this.selectedDeviceId = ""
    }

    this.onMicChange = () => {
      if (!this.micSelect) return
      this.selectedDeviceId = this.micSelect.value || ""
      try {
        if (this.selectedDeviceId) window.localStorage.setItem("practice_mic_device_id", this.selectedDeviceId)
        else window.localStorage.removeItem("practice_mic_device_id")
      } catch (_error) {
        // ignore storage failures
      }
    }
    if (this.micSelect) this.micSelect.addEventListener("change", this.onMicChange)
    this.refreshMicDevices()

    this.onPrimaryClick = () => {
      if (this.recording) this.stopRecording()
      else this.startRecording()
    }
    this.onCancelClick = () => this.cancelRecording()

    if (this.recordButton) this.recordButton.addEventListener("click", this.onPrimaryClick)
    if (this.cancelButton) this.cancelButton.addEventListener("click", this.onCancelClick)

    this.onPlayModel = () => {
      const audio =
        document.getElementById("practice-model-audio-sentence") ||
        document.getElementById("practice-model-audio")
      if (audio && audio.getAttribute("src")) {
        audio.currentTime = 0
        this.applyPlaybackSpeed(audio)
        const playPromise = audio.play()
        if (playPromise && typeof playPromise.catch === "function") playPromise.catch(() => {})
      }
    }
    window.addEventListener("practice:play-model", this.onPlayModel)

    this.onReset = () => {
      if (this.uploading || this.processing) return
      if (this.recording) {
        this.cancelRecording()
        return
      }
      this.extractionToken += 1
      this.actualContour = null
      this.revokeBlobUrl()
      this.clearError()
      this.setStatus("Ready")
      this.syncDisabled()
    }
    window.addEventListener("practice:reset", this.onReset)

    this.contextEl = this.getContextEl()
    this.targetKey = this.currentTargetKey()
    this.observer = null
    if (this.contextEl && typeof MutationObserver !== "undefined") {
      this.observer = new MutationObserver(() => this.handleContextChange())
      this.observer.observe(this.contextEl, {
        attributes: true,
        attributeFilter: ["data-disabled", "data-target-id", "data-kind", "data-assess-url", "data-max-duration-ms"],
      })
    }

    this.syncDisabled()
  },

  updated() {
    this.handleContextChange()
  },

  destroyed() {
    this.isDestroyed = true
    this.extractionToken += 1
    this.cleanupRecorder()
    this.revokeBlobUrl()
    this.teardownMeter()
    if (this.recordButton) this.recordButton.removeEventListener("click", this.onPrimaryClick)
    if (this.cancelButton) this.cancelButton.removeEventListener("click", this.onCancelClick)
    if (this.micSelect) this.micSelect.removeEventListener("change", this.onMicChange)
    window.removeEventListener("practice:play-model", this.onPlayModel)
    window.removeEventListener("practice:reset", this.onReset)
    if (this.observer) this.observer.disconnect()
  },

  getContextEl() {
    const id = this.el.dataset.contextId || "practice-recorder-context"
    return document.getElementById(id)
  },

  currentTargetKey() {
    const cfg = this.getConfig()
    return `${cfg.kind}:${cfg.targetId}`
  },

  handleContextChange() {
    const nextKey = this.currentTargetKey()

    if (this.targetKey && nextKey !== this.targetKey) {
      if (this.recording || this.processing || this.starting) {
        this.discardRecordingForTargetChange()
      } else {
        this.recordingContext = null
        this.extractionToken += 1
        this.actualContour = null
        this.revokeBlobUrl()
        this.clearError()
        this.setStatus("Ready")
      }
    }

    this.targetKey = nextKey
    this.syncDisabled()
  },

  discardRecordingForTargetChange() {
    this.recording = false
    this.processing = false
    this.starting = false
    this.recordingContext = null
    this.clearTimers()
    this.teardownMeter()
    this.cleanupRecorder()
    this.actualContour = null
    this.extractionToken += 1
    this.revokeBlobUrl()
    this.clearError()
    this.setStatus("Item changed — recording discarded.")
    this.updateRecorderControls()
  },

  getConfig() {
    const ctx = this.getContextEl()
    const ctxData = ctx ? ctx.dataset : {}
    const elData = this.el.dataset
    const targetId = ctxData.targetId || elData.targetId || ""
    const maxRaw = ctxData.maxDurationMs || elData.maxDurationMs || "15000"
    return {
      url: ctxData.assessUrl || elData.assessUrl || "/practice/assess",
      kind: ctxData.kind || elData.kind || "word",
      targetId,
      maxDurationMs: parseInt(maxRaw, 10) || 15000,
      disabled: (ctxData.disabled || elData.disabled) === "true" || !targetId,
    }
  },

  syncDisabled() {
    this.updateRecorderControls()
  },

  updateRecorderControls() {
    const cfg = this.getConfig()
    const recording = this.recording === true
    const busy = this.starting === true || this.processing === true || this.uploading === true

    if (this.recordButton) {
      this.recordButton.disabled = cfg.disabled || busy
      this.recordButton.setAttribute("aria-label", recording ? "Stop recording" : "Record")

      this.recordButton.dataset.state = recording
        ? "recording"
        : this.starting
          ? "starting"
          : this.processing || this.uploading
            ? "processing"
            : "idle"
    }

    if (this.recordIdleContent) this.recordIdleContent.hidden = recording
    if (this.recordStopContent) this.recordStopContent.hidden = !recording

    if (this.cancelButton) {
      this.cancelButton.hidden = !recording
      this.cancelButton.disabled = !recording
    }

    if (this.micSelect) this.micSelect.disabled = cfg.disabled || recording || busy
  },

  async refreshMicDevices() {
    if (!navigator.mediaDevices || !navigator.mediaDevices.enumerateDevices) return
    if (!this.micSelect) return

    try {
      const devices = await navigator.mediaDevices.enumerateDevices()
      const inputs = devices.filter((device) => device.kind === "audioinput")
      const previous = this.selectedDeviceId || this.micSelect.value || ""
      const persisted = (() => {
        try {
          return window.localStorage.getItem("practice_mic_device_id") || ""
        } catch (_error) {
          return ""
        }
      })()
      const preferred = previous || persisted

      this.micSelect.innerHTML =
        '<option value="">Default microphone</option>' +
        inputs
          .map((device, index) => {
            const label = device.label || `Microphone ${index + 1}`
            const value = escapeAttr(device.deviceId || "")
            return `<option value="${value}">${escapeHtml(label)}</option>`
          })
          .join("")

      if (preferred && inputs.some((device) => device.deviceId === preferred)) {
        this.micSelect.value = preferred
        this.selectedDeviceId = preferred
      } else {
        this.micSelect.value = ""
        this.selectedDeviceId = ""
      }
    } catch (_error) {
      // ignore enumerateDevices failures; default microphone remains available
    }
  },

  setupMeter(stream) {
    this.teardownMeter()
    const AudioCtx = window.AudioContext || window.webkitAudioContext
    if (!AudioCtx) return

    try {
      this.audioContext = new AudioCtx()
      this.meterSource = this.audioContext.createMediaStreamSource(stream)
      this.analyser = this.audioContext.createAnalyser()
      this.analyser.fftSize = 512
      this.meterSource.connect(this.analyser)
      this.meterData = new Float32Array(this.analyser.fftSize)
      this.detectedSound = false
      this.silenceWarned = false
      this.maxMeterRms = 0
      this.meterTimer = setInterval(() => this.sampleMeter(), 80)
      if (this.audioContext.state === "suspended") {
        const resumePromise = this.audioContext.resume()
        if (resumePromise && typeof resumePromise.catch === "function") resumePromise.catch(() => {})
      }
    } catch (_error) {
      this.teardownMeter()
    }
  },

  sampleMeter() {
    if (!this.analyser || !this.meterData) return
    this.analyser.getFloatTimeDomainData(this.meterData)
    let sum = 0
    for (let i = 0; i < this.meterData.length; i++) {
      const value = this.meterData[i]
      sum += value * value
    }
    const rms = Math.sqrt(sum / this.meterData.length)
    this.maxMeterRms = Math.max(this.maxMeterRms || 0, rms)

    if (this.levelBar) {
      const width = Math.min(100, Math.round(Math.sqrt(Math.max(rms, 0)) * 220))
      this.levelBar.style.width = `${width}%`
    }

    if (rms > 0.003) {
      this.detectedSound = true
      if (this.silenceWarned) {
        this.silenceWarned = false
        this.clearError()
      }
    } else if (
      this.recording &&
      !this.detectedSound &&
      !this.silenceWarned &&
      this.startedAt &&
      performance.now() - this.startedAt > 1200
    ) {
      this.silenceWarned = true
      this.showError("No sound detected yet — check your microphone and selected input device.")
    }
  },

  teardownMeter() {
    if (this.meterTimer) {
      clearInterval(this.meterTimer)
      this.meterTimer = null
    }
    if (this.meterSource) {
      try {
        this.meterSource.disconnect()
      } catch (_error) {
        // ignore
      }
      this.meterSource = null
    }
    this.analyser = null
    this.meterData = null
    if (this.audioContext) {
      try {
        const closePromise = this.audioContext.close()
        if (closePromise && typeof closePromise.catch === "function") closePromise.catch(() => {})
      } catch (_error) {
        // ignore
      }
      this.audioContext = null
    }
    if (this.levelBar) this.levelBar.style.width = "0%"
  },

  setStatus(text) {
    if (this.statusEl) this.statusEl.textContent = text
  },

  clearError() {
    if (!this.errorEl) return
    this.errorEl.textContent = ""
    this.errorEl.classList.add("hidden")
  },

  showError(message) {
    if (!this.errorEl) return
    this.errorEl.textContent = message
    this.errorEl.classList.remove("hidden")
  },

  setBusy(busy) {
    this.uploading = busy
    this.updateRecorderControls()
  },

  applyPlaybackSpeed(audio) {
    const speed = parseFloat((audio && audio.dataset && audio.dataset.playbackSpeed) || "1")
    if (Number.isFinite(speed) && speed >= 0.25 && speed <= 3) audio.playbackRate = speed
  },

  async startRecording() {
    if (this.recording || this.starting || this.processing || this.uploading) return

    const cfg = this.getConfig()
    if (cfg.disabled) {
      this.showError("Practice is not available right now.")
      return
    }

    this.clearError()

    if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
      this.showError("Microphone access is not available in this browser.")
      return
    }

    if (window.isSecureContext === false) {
      this.showError("Microphone access requires HTTPS or localhost.")
      return
    }

    const baseConstraints = {
      channelCount: 1,
      echoCancellation: false,
      noiseSuppression: false,
      autoGainControl: true,
    }
    const requestedDeviceId = this.selectedDeviceId || ""
    const audioConstraints = requestedDeviceId
      ? {...baseConstraints, deviceId: {exact: requestedDeviceId}}
      : baseConstraints

    this.starting = true
    this.updateRecorderControls()

    let stream
    try {
      stream = await navigator.mediaDevices.getUserMedia({audio: audioConstraints})
    } catch (error) {
      if (!this.starting || this.isDestroyed) {
        this.stopStream(stream)
        return
      }

      if (
        requestedDeviceId &&
        ["OverconstrainedError", "NotFoundError", "DevicesNotFoundError"].includes(error && error.name)
      ) {
        try {
          stream = await navigator.mediaDevices.getUserMedia({audio: baseConstraints})
          this.selectedDeviceId = ""
          try {
            window.localStorage.removeItem("practice_mic_device_id")
          } catch (_error) {
            // ignore storage failures
          }
        } catch (fallbackError) {
          this.starting = false
          this.updateRecorderControls()
          this.showError(micErrorMessage(fallbackError))
          return
        }
      } else {
        this.starting = false
        this.updateRecorderControls()
        this.showError(micErrorMessage(error))
        return
      }
    }

    if (!this.starting || this.isDestroyed) {
      this.stopStream(stream)
      return
    }

    this.recordingContext = {
      url: cfg.url,
      kind: cfg.kind,
      targetId: cfg.targetId,
    }

    this.refreshMicDevices()

    const choice = chooseMime()
    let recorder
    try {
      recorder = choice.mime ? new MediaRecorder(stream, {mimeType: choice.mime}) : new MediaRecorder(stream)
    } catch (_error) {
      try {
        recorder = new MediaRecorder(stream)
      } catch (_fallbackError) {
        this.stopStream(stream)
        this.starting = false
        this.updateRecorderControls()
        this.showError("Recording is not supported in this browser.")
        return
      }
    }

    this.extractionToken += 1
    this.actualContour = null
    this.detectedSound = false
    this.silenceWarned = false
    this.maxMeterRms = 0
    this.stream = stream
    this.mediaRecorder = recorder
    this.chunks = []
    this.recordedMime = recorder.mimeType || choice.mime || "audio/webm"
    this.recordedExt = extForMime(this.recordedMime)
    this.startedAt = performance.now()
    this.recording = true

    recorder.ondataavailable = (event) => {
      if (event.data && event.data.size > 0) this.chunks.push(event.data)
    }
    recorder.onstop = () => this.finalizeRecording()
    recorder.onerror = () => {
      this.showError("Recording failed — please try again.")
      this.cleanupRecorder()
      this.updateRecorderControls()
    }

    try {
      recorder.start()
    } catch (_error) {
      this.cleanupRecorder()
      this.showError("Could not start recording — please try again.")
      this.updateRecorderControls()
      return
    }

    this.starting = false
    this.updateRecorderControls()
    this.setupMeter(stream)
    this.setStatus("Recording… 0.0s")

    this.tickTimer = setInterval(() => {
      const elapsed = (performance.now() - this.startedAt) / 1000
      this.setStatus(`Recording… ${elapsed.toFixed(1)}s`)
    }, 100)

    const maxMs = cfg.maxDurationMs > 0 ? cfg.maxDurationMs : 15000
    this.maxTimer = setTimeout(() => {
      if (this.recording) this.stopRecording()
    }, maxMs)
  },

  stopRecording() {
    if (!this.recording || !this.mediaRecorder) return

    this.recording = false
    this.processing = true
    this.clearTimers()
    this.setStatus("Processing recording…")
    this.updateRecorderControls()

    try {
      if (this.mediaRecorder.state !== "inactive") {
        this.mediaRecorder.stop()
      } else {
        this.finalizeRecording()
      }
    } catch (_error) {
      this.cleanupRecorder()
      this.showError("Could not finish recording — please try again.")
      this.updateRecorderControls()
    }
  },

  cancelRecording() {
    if (!this.recording) return

    this.recording = false
    this.processing = false
    this.starting = false
    this.recordingContext = null
    this.clearTimers()
    this.teardownMeter()
    this.cleanupRecorder()
    this.actualContour = null
    this.extractionToken += 1
    this.clearError()
    this.setStatus("Ready")
    this.updateRecorderControls()
  },

  finalizeRecording() {
    this.clearTimers()
    this.recording = false
    if (this.isDestroyed) {
      this.stopStream(this.stream)
      this.stream = null
      this.chunks = []
      return
    }

    const durationMs = Math.max(0, Math.round(performance.now() - this.startedAt))
    this.teardownMeter()
    this.stopStream(this.stream)
    this.stream = null

    const blob = new Blob(this.chunks, {type: this.recordedMime || "audio/webm"})
    this.chunks = []
    const soundDetected = this.detectedSound || (this.maxMeterRms || 0) > 0.001

    if (blob.size === 0) {
      this.processing = false
      this.showError("Recording was empty — please try again.")
      this.updateRecorderControls()
      return
    }

    if (durationMs < 150) {
      this.processing = false
      this.showError("Recording was too short — hold for at least a moment and try again.")
      this.updateRecorderControls()
      return
    }

    if (!soundDetected) {
      this.processing = false
      this.showError(
        "No sound was detected in that recording — choose another microphone input or check system mic permissions and try again."
      )
      this.updateRecorderControls()
      return
    }

    this.revokeBlobUrl()
    this.blobUrl = URL.createObjectURL(blob)

    const detail = {blobUrl: this.blobUrl, mime: blob.type, size: blob.size, durationMs}
    this.lastRecordingDetail = detail

    window.dispatchEvent(new CustomEvent("practice:recording", {detail}))
    this.uploadRecording(blob, durationMs)
  },

  async uploadRecording(blob, durationMs) {
    const cfg = this.recordingContext || this.getConfig()
    const contextKey = `${cfg.kind}:${cfg.targetId}`
    this.processing = false

    if (!cfg.url || !cfg.targetId || !cfg.kind) {
      this.showError("Practice item is missing — please pick a word and try again.")
      this.revokeBlobUrl()
      this.updateRecorderControls()
      return
    }

    this.setBusy(true)
    this.setStatus("Checking your pronunciation…")

    const form = new FormData()
    form.append("audio", blob, `practice.${this.recordedExt}`)
    form.append("kind", cfg.kind)
    form.append("target_id", cfg.targetId)

    const csrfMeta = document.querySelector("meta[name='csrf-token']")
    const csrfToken = csrfMeta ? csrfMeta.getAttribute("content") : ""

    const controller = typeof AbortController !== "undefined" ? new AbortController() : null
    const timeoutMs = 45_000
    const timeoutId = controller ? setTimeout(() => controller.abort(), timeoutMs) : null

    try {
      const response = await fetch(cfg.url, {
        method: "POST",
        headers: {"x-csrf-token": csrfToken, "accept": "application/json"},
        body: form,
        signal: controller ? controller.signal : undefined,
      })

      let data = null
      try {
        data = await response.json()
      } catch (_error) {
        data = null
      }

      if (response.ok && data && data.attempt_id) {
        if (this.currentTargetKey() !== contextKey || this.isDestroyed) {
          this.setBusy(false)
          this.revokeBlobUrl()
          this.syncDisabled()
          return
        }

        this.setBusy(false)
        this.setStatus("Result ready — drawing pitch…")
        window.dispatchEvent(
          new CustomEvent("practice:recording", {
            detail: {attemptId: data.attempt_id},
          })
        )
        this.pushEvent("assessment_ready", {attempt_id: data.attempt_id})
        this.syncDisabled()
        this.startPitchExtraction(blob, {
          blobUrl: this.blobUrl,
          mime: blob.type,
          size: blob.size,
          durationMs,
          attemptId: data.attempt_id,
        })
      } else {
        const message = (data && data.error && data.error.message) || "Assessment failed — please try again."
        this.setBusy(false)
        this.showError(message)
        this.revokeBlobUrl()
        this.syncDisabled()
      }
    } catch (error) {
      this.setBusy(false)
      const message =
        error && error.name === "AbortError"
          ? "Scoring timed out — please try again."
          : "Could not reach practice scoring — check your connection and try again."
      this.showError(message)
      this.revokeBlobUrl()
      this.syncDisabled()
    } finally {
      if (timeoutId) clearTimeout(timeoutId)
    }
  },

  startPitchExtraction(blob, detail) {
    const token = ++this.extractionToken

    extractContourFromBlob(blob, {targetSampleRate: 16000})
      .then((result) => {
        if (this.isDestroyed || token !== this.extractionToken) return
        this.actualContour = result
        const success = result && Array.isArray(result.points) && result.points.some((p) => p.voiced) && !result.error
        this.setStatus(success ? "Result ready." : "Result ready — pitch curve unavailable.")
        window.dispatchEvent(
          new CustomEvent("practice:recording", {
            detail: {...detail, actualContour: result},
          })
        )
      })
      .catch(() => {
        if (this.isDestroyed || token !== this.extractionToken) return
        const failed = {points: [], medianHz: null, voicedRatio: 0, error: "extraction_failed"}
        this.actualContour = failed
        this.setStatus("Result ready — pitch curve unavailable.")
        window.dispatchEvent(
          new CustomEvent("practice:recording", {
            detail: {...detail, actualContour: failed},
          })
        )
      })
  },

  clearTimers() {
    if (this.tickTimer) {
      clearInterval(this.tickTimer)
      this.tickTimer = null
    }
    if (this.maxTimer) {
      clearTimeout(this.maxTimer)
      this.maxTimer = null
    }
  },

  stopStream(stream) {
    if (stream) {
      stream.getTracks().forEach((track) => {
        try {
          track.stop()
        } catch (_error) {
          // ignore
        }
      })
    }
  },

  cleanupRecorder() {
    this.clearTimers()
    this.teardownMeter()
    this.recording = false
    this.starting = false
    this.processing = false
    if (this.mediaRecorder) {
      this.mediaRecorder.onstop = null
      this.mediaRecorder.onerror = null
      try {
        if (this.mediaRecorder.state !== "inactive") this.mediaRecorder.stop()
      } catch (_error) {
        // ignore
      }
      this.mediaRecorder = null
    }
    this.stopStream(this.stream)
    this.stream = null
    this.chunks = []
  },

  revokeBlobUrl() {
    if (this.blobUrl) {
      URL.revokeObjectURL(this.blobUrl)
      this.blobUrl = null
    }
  },
}

const TONE_LABEL_CLASSES = {
  1: "fill-sky-600 dark:fill-sky-400",
  2: "fill-emerald-600 dark:fill-emerald-400",
  3: "fill-amber-600 dark:fill-amber-400",
  4: "fill-rose-600 dark:fill-rose-400",
}

function escapeAttr(value) {
  return escapeHtml(value)
}

function escapeHtml(value) {
  return String(value == null ? "" : value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;")
}

const CHART_WIDTH = 640
const CHART_HEIGHT = 200
const CHART_MARGIN = {left: 44, right: 16, top: 36, bottom: 28}

export const PitchChart = {
  mounted() {
    this.isDestroyed = false
    this.payload = this.parseChart()
    this.attemptId = this.attemptIdFromPayload(this.payload)
    this.actualContour = null
    this.actualError = null
    this.recording = null
    this.audio = null
    this.playing = false
    this.rafId = null
    this.sliceEndMs = null
    this.revealActive = false
    this.revealMs = 0
    this.layout = null
    this.reducedMotion = false

    try {
      this.reducedMotion = Boolean(
        window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches
      )
    } catch (_error) {
      this.reducedMotion = false
    }

    this.handleEvent("pitch_chart", (payload) => {
      this.payload = payload || {}
      const incomingAttemptId = this.attemptIdFromPayload(this.payload)
      const hasSpans = this.payload.spans && this.payload.spans.length > 0

      if (!hasSpans) {
        this.clearRecording()
      } else if (
        incomingAttemptId &&
        this.recording &&
        String(this.recording.attemptId || "") !== String(incomingAttemptId)
      ) {
        this.clearRecording()
      }

      if (incomingAttemptId) this.attemptId = incomingAttemptId
      this.renderChart()
    })

    this.onRecording = (event) => {
      const detail = (event && event.detail) || {}

      if (detail.attemptId && this.recording) {
        this.recording.attemptId = detail.attemptId
      }

      if (detail.blobUrl) {
        this.recording = {
          blobUrl: detail.blobUrl,
          durationMs: detail.durationMs || (this.payload && this.payload.duration_ms) || 0,
          mime: detail.mime || "",
          size: detail.size || 0,
          attemptId: detail.attemptId || null,
        }
        this.setupAudio(detail.blobUrl)
      } else if (detail.durationMs && this.recording) {
        this.recording.durationMs = detail.durationMs
      }

      if (detail.actualContour) {
        this.actualContour = detail.actualContour
        const points = Array.isArray(detail.actualContour.points) ? detail.actualContour.points : []
        const hasVoiced = points.some((point) => point && point.voiced && point.semitone != null)
        this.actualError = detail.actualContour.error || (hasVoiced ? null : "no_pitch")
      }

      this.renderChart()
    }

    this.onReset = () => {
      this.payload = {}
      this.clearRecording()
      this.renderChart()
    }

    this.onDocClick = (event) => this.handleDocumentClick(event)

    window.addEventListener("practice:recording", this.onRecording)
    window.addEventListener("practice:reset", this.onReset)
    document.addEventListener("click", this.onDocClick)

    this.renderChart()
  },

  updated() {
    const parsed = this.parseChart()
    if (
      parsed &&
      parsed.spans &&
      parsed.spans.length > 0 &&
      (!this.payload || !this.payload.spans || this.payload.spans.length === 0)
    ) {
      this.payload = parsed
      this.renderChart()
    }
  },

  destroyed() {
    this.isDestroyed = true
    this.stopPlayback()
    this.destroyAudio()
    window.removeEventListener("practice:recording", this.onRecording)
    window.removeEventListener("practice:reset", this.onReset)
    document.removeEventListener("click", this.onDocClick)
  },

  parseChart() {
    try {
      return JSON.parse(this.el.dataset.chart || "{}")
    } catch (_error) {
      return {}
    }
  },

  attemptIdFromPayload(payload) {
    if (!payload) return null
    const value = payload.attempt_id != null ? payload.attempt_id : payload.attemptId
    return value == null ? null : String(value)
  },

  setupAudio(blobUrl) {
    if (!this.audio) {
      this.audio = new Audio()
      this.audio.preload = "auto"
      this.audio.addEventListener("ended", () => {
        this.playing = false
        this.revealActive = false
        this.sliceEndMs = null
        this.stopRaf()
        this.updatePlaybackVisuals()
      })
      this.audio.addEventListener("pause", () => {
        this.playing = false
        this.revealActive = false
        this.stopRaf()
        this.updatePlaybackVisuals()
      })
    }

    this.stopPlayback()

    if (this.audio.getAttribute("src") !== blobUrl) {
      this.audio.src = blobUrl
      try {
        this.audio.load()
      } catch (_error) {
        // ignore load errors; playback surfaces them
      }
    }
  },

  destroyAudio() {
    if (!this.audio) return
    try {
      this.audio.pause()
      this.audio.removeAttribute("src")
      this.audio.load()
    } catch (_error) {
      // ignore
    }
    this.audio = null
  },

  clearRecording() {
    this.stopPlayback()
    this.destroyAudio()
    this.recording = null
    this.actualContour = null
    this.actualError = null
    this.sliceEndMs = null
  },

  stopRaf() {
    if (this.rafId) {
      cancelAnimationFrame(this.rafId)
      this.rafId = null
    }
  },

  stopPlayback() {
    this.playing = false
    this.revealActive = false
    this.stopRaf()
    if (this.audio && !this.audio.paused) {
      try {
        this.audio.pause()
      } catch (_error) {
        // ignore
      }
    }
  },

  fullDurationMs() {
    const spans = (this.payload && this.payload.spans) || []
    const lastEnd = spans.length > 0 ? Number(spans[spans.length - 1].end_ms) || 0 : 0
    return Math.max(
      1,
      Number(this.payload && this.payload.duration_ms) || 0,
      Number(this.recording && this.recording.durationMs) || 0,
      lastEnd
    )
  },

  renderChart() {
    if (this.isDestroyed) return

    const spans = (this.payload && this.payload.spans) || []

    if (spans.length === 0) {
      this.layout = null
      this.el.innerHTML =
        '<p id="practice-chart-placeholder" class="text-xs text-base-content/50">Record to see your tone curve.</p>'
      return
    }

    const duration = this.fullDurationMs()
    const yRange =
      Array.isArray(this.payload.y_range) && this.payload.y_range.length === 2
        ? this.payload.y_range
        : [-8, 8]

    const actualPoints = (this.actualContour && this.actualContour.points) || []
    const referencePoints = extractReferencePoints(this.payload.reference)
    const observedValues = [...actualPoints, ...referencePoints]
      .filter((point) => point && point.voiced && point.semitone != null)
      .map((point) => Number(point.semitone))
      .filter((value) => Number.isFinite(value))

    const minObserved = observedValues.length
      ? Math.floor(Math.min(...observedValues)) - 1
      : yRange[0]
    const maxObserved = observedValues.length
      ? Math.ceil(Math.max(...observedValues)) + 1
      : yRange[1]
    const yMin = Math.min(yRange[0], minObserved)
    const yMax = Math.max(yRange[1], maxObserved)
    const plotWidth = CHART_WIDTH - CHART_MARGIN.left - CHART_MARGIN.right
    const plotHeight = CHART_HEIGHT - CHART_MARGIN.top - CHART_MARGIN.bottom

    // Zoom the visible timeline to the scored speech region (with a little
    // padding) so sentence syllables and short words use the full chart width.
    // Playback/seek still use absolute milliseconds on the full recording.
    const speechStart = spans.reduce((min, span) => {
      const value = Number(span.start_ms)
      return Number.isFinite(value) ? Math.min(min, value) : min
    }, Infinity)
    const speechEnd = spans.reduce((max, span) => {
      const value = Number(span.end_ms)
      return Number.isFinite(value) ? Math.max(max, value) : max
    }, 0)
    const hasSpeechBounds = Number.isFinite(speechStart) && speechEnd > speechStart
    const paddingMs = 150
    const viewStartMs = hasSpeechBounds ? Math.max(0, speechStart - paddingMs) : 0
    const viewEndMs = hasSpeechBounds ? Math.min(duration, speechEnd + paddingMs) : duration
    const viewDuration = Math.max(1, viewEndMs - viewStartMs)

    const xFor = (tMs) => {
      const clamped = Math.max(viewStartMs, Math.min(viewEndMs, Number(tMs) || 0))
      return CHART_MARGIN.left + ((clamped - viewStartMs) / viewDuration) * plotWidth
    }
    const yFor = (semitone) => {
      const clamped = Math.max(yMin, Math.min(yMax, Number(semitone) || 0))
      return CHART_MARGIN.top + ((yMax - clamped) / (yMax - yMin)) * plotHeight
    }

    this.layout = {
      width: CHART_WIDTH,
      height: CHART_HEIGHT,
      margin: CHART_MARGIN,
      plotWidth,
      plotHeight,
      duration,
      viewStartMs,
      viewEndMs,
      viewDuration,
      yMin,
      yMax,
      xFor,
      yFor,
      spans,
    }

    const gridLines = []
    const midY = yFor(0)
    gridLines.push(
      `<line x1="${CHART_MARGIN.left}" x2="${CHART_MARGIN.left + plotWidth}" y1="${midY}" y2="${midY}" class="stroke-base-300/70" stroke-width="1" stroke-dasharray="2 3"/>`
    )

    for (const tick of [yMin, 0, yMax]) {
      const y = yFor(tick)
      gridLines.push(
        `<text x="${CHART_MARGIN.left - 6}" y="${y + 3}" text-anchor="end" class="fill-base-content/50 text-[9px]">${tick > 0 ? "+" : ""}${tick}</text>`
      )
    }

    const separatorLines = []
    const activeSpans = []
    const expectedParts = []
    const labelParts = []
    let spanPosition = 0

    for (const span of spans) {
      const start = Number(span.start_ms) || 0
      const end = Number(span.end_ms) || start
      const xStart = xFor(start)
      const xEnd = xFor(end)

      separatorLines.push(
        `<line x1="${xStart}" x2="${xStart}" y1="${CHART_MARGIN.top}" y2="${CHART_MARGIN.top + plotHeight}" class="stroke-base-300/50" stroke-width="1"/>`
      )
      activeSpans.push({span, xStart, xEnd})

      const shape = expectedShapeFor(this.payload.expected, span.index)

      if (shape && Array.isArray(shape.line) && shape.line.length > 0) {
        const spanDuration = Math.max(1, end - start)
        const toPoint = ([frac, value]) => {
          const tMs = start + Number(frac) * spanDuration
          return [xFor(tMs), yFor(value)]
        }

        if (Array.isArray(shape.band) && shape.band.length > 0) {
          const bandPoints = shape.band.map(([frac, lo, hi]) => {
            const tMs = start + Number(frac) * spanDuration
            const x = xFor(tMs)
            return {x, yLo: yFor(lo), yHi: yFor(hi)}
          })

          const bandPath = [
            ...bandPoints.map((point, index) => `${index === 0 ? "M" : "L"} ${round1(point.x)} ${round1(point.yHi)}`),
            ...[...bandPoints].reverse().map((point) => `L ${round1(point.x)} ${round1(point.yLo)}`),
            "Z",
          ].join(" ")

          expectedParts.push(`<path d="${bandPath}" class="fill-teal-500/15"/>`)
        }

        const linePoints = shape.line.map(toPoint)
        const linePath = linePoints
          .map(([x, y], index) => `${index === 0 ? "M" : "L"} ${round1(x)} ${round1(y)}`)
          .join(" ")

        expectedParts.push(
          `<path d="${linePath}" fill="none" class="stroke-teal-600 dark:stroke-teal-300" stroke-width="2" stroke-dasharray="5 4" stroke-linecap="round"/>`
        )

        const [endX, endY] = linePoints[linePoints.length - 1]
        expectedParts.push(
          `<circle cx="${round1(endX)}" cy="${round1(endY)}" r="3.5" class="fill-teal-600 dark:fill-teal-300"/>`
        )
      }

      const heard = span.heard_tone == null ? "?" : span.heard_tone
      const label = `${span.hanzi} T${span.surface_tone}→${heard}`
      const toneColors = !this.payload || this.payload.tone_colors !== false
      const labelClass =
        toneColors && TONE_LABEL_CLASSES[span.surface_tone]
          ? TONE_LABEL_CLASSES[span.surface_tone]
          : "fill-base-content/70"
      const labelRow = spans.length > 4 ? spanPosition % 2 : 0
      const labelY = CHART_MARGIN.top - (labelRow === 0 ? 8 : 22)
      labelParts.push(
        `<text x="${Math.max(CHART_MARGIN.left + 2, xEnd - 2)}" y="${labelY}" text-anchor="end" class="${labelClass} text-[10px]">${escapeHtml(label)}</text>`
      )
      spanPosition += 1
    }

    separatorLines.push(
      `<line x1="${xFor(spans[spans.length - 1].end_ms)}" x2="${xFor(spans[spans.length - 1].end_ms)}" y1="${CHART_MARGIN.top}" y2="${CHART_MARGIN.top + plotHeight}" class="stroke-base-300/50" stroke-width="1"/>`
    )

    const actualPaths = buildActualPaths(actualPoints, xFor, yFor, spans)
    const referencePath = buildActualPaths(referencePoints, xFor, yFor).solid

    const referenceSvg =
      referencePath !== ""
        ? `<path id="practice-reference-curve" d="${referencePath}" fill="none" class="stroke-violet-500/70 dark:stroke-violet-300/70" stroke-width="1.5" stroke-dasharray="3 3" stroke-linecap="round"/>`
        : ""

    const actualSvg =
      actualPaths.solid !== "" || actualPaths.bridged !== ""
        ? `<g clip-path="url(#practice-actual-clip)">
            ${actualPaths.bridged !== "" ? `<path id="practice-actual-bridge" d="${actualPaths.bridged}" fill="none" class="stroke-amber-500/60 dark:stroke-amber-400/60" stroke-width="1.8" stroke-dasharray="3 4" stroke-linecap="round"/>` : ""}
            ${actualPaths.solid !== "" ? `<path id="practice-actual-curve" d="${actualPaths.solid}" fill="none" class="stroke-amber-500 dark:stroke-amber-400" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"/>` : ""}
          </g>`
        : ""

    const summary =
      spans
        .map((span) => `${span.hanzi} T${span.surface_tone} → heard ${span.heard_tone == null ? "?" : span.heard_tone}`)
        .join(", ") || "Tone chart"

    const srTable = buildSrTable(spans)

    this.el.innerHTML = `
      <div class="flex flex-wrap items-center gap-2">
        <button
          id="practice-play-recording"
          type="button"
          class="inline-flex min-h-9 items-center gap-1.5 rounded-full bg-primary px-3 py-1.5 text-xs font-semibold text-primary-content transition-opacity hover:opacity-90 disabled:cursor-not-allowed disabled:opacity-40 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
        >
          <span data-play-label>Play recording</span>
        </button>
        <button
          id="practice-play-model"
          type="button"
          class="inline-flex min-h-9 items-center gap-1.5 rounded-full border border-base-300 bg-base-100 px-3 py-1.5 text-xs font-semibold text-base-content transition-colors hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
        >
          Play model
        </button>
        <span class="inline-flex items-center gap-1 text-xs text-base-content/55">
          <span class="inline-block h-0.5 w-4 rounded bg-teal-600 dark:bg-teal-300"></span>
          Target
        </span>
        <span class="inline-flex items-center gap-1 text-xs text-base-content/55">
          <span class="inline-block h-0.5 w-4 rounded bg-amber-500 dark:bg-amber-400"></span>
          You
        </span>
        <span id="practice-chart-status" class="text-xs text-base-content/55" aria-live="polite"></span>
      </div>
      <div class="relative mt-2">
        <svg
          id="practice-chart-svg"
          viewBox="0 0 ${CHART_WIDTH} ${CHART_HEIGHT}"
          role="img"
          aria-label="${escapeHtml(summary)}"
          class="h-auto w-full touch-manipulation select-none"
        >
          <defs>
            <clipPath id="practice-actual-clip">
              <rect id="practice-actual-clip-rect" x="${CHART_MARGIN.left}" y="${CHART_MARGIN.top}" width="${plotWidth}" height="${plotHeight}"/>
            </clipPath>
          </defs>
          ${gridLines.join("")}
          ${separatorLines.join("")}
          ${referenceSvg}
          <rect id="practice-active-span" x="${CHART_MARGIN.left}" y="${CHART_MARGIN.top}" width="0" height="${plotHeight}" class="fill-primary/10 stroke-primary/40" stroke-width="1" rx="4"/>
          ${expectedParts.join("")}
          ${actualSvg}
          ${labelParts.join("")}
          <line id="practice-playhead" x1="${CHART_MARGIN.left}" x2="${CHART_MARGIN.left}" y1="${CHART_MARGIN.top}" y2="${CHART_MARGIN.top + plotHeight}" class="stroke-primary" stroke-width="1.5"/>
        </svg>
      </div>
      <p id="practice-chart-fallback" class="mt-2 hidden rounded-lg border border-amber-500/30 bg-amber-500/10 px-2.5 py-2 text-xs text-amber-800 dark:text-amber-200"></p>
      <div id="practice-chart-sr" class="sr-only">${srTable}</div>
    `

    this.svg = this.el.querySelector("#practice-chart-svg")
    this.playButton = this.el.querySelector("#practice-play-recording")
    this.modelButton = this.el.querySelector("#practice-play-model")
    this.statusEl = this.el.querySelector("#practice-chart-status")
    this.fallbackEl = this.el.querySelector("#practice-chart-fallback")

    if (this.playButton) {
      this.playButton.addEventListener("click", () => this.togglePlay())
    }
    if (this.modelButton) {
      this.modelButton.addEventListener("click", () => this.playModelAudio())
    }
    if (this.svg) {
      this.svg.addEventListener("click", (event) => this.handleChartClick(event))
    }

    this.updatePlaybackVisuals()
  },

  playModelAudio() {
    const audio =
      document.getElementById("practice-model-audio-sentence") ||
      document.getElementById("practice-model-audio")
    if (audio && audio.getAttribute("src")) {
      audio.currentTime = 0
      const speed = parseFloat((audio.dataset && audio.dataset.playbackSpeed) || "1")
      if (Number.isFinite(speed) && speed >= 0.25 && speed <= 3) audio.playbackRate = speed
      const promise = audio.play()
      if (promise && typeof promise.catch === "function") promise.catch(() => {})
    }
  },

  hasAudio() {
    return Boolean(this.audio && this.audio.getAttribute("src") && this.recording)
  },

  togglePlay() {
    if (!this.hasAudio()) return

    if (this.playing) {
      try {
        this.audio.pause()
      } catch (_error) {
        // ignore
      }
      this.playing = false
      this.revealActive = false
      this.stopRaf()
      this.updatePlaybackVisuals()
      return
    }

    this.sliceEndMs = null
    const startMs = Math.max(0, this.audio.currentTime * 1000)
    this.revealMs = startMs
    this.revealActive = !this.reducedMotion
    this.playing = true
    this.updatePlaybackVisuals()

    const promise = this.audio.play()
    if (promise && typeof promise.catch === "function") {
      promise.catch(() => {
        this.playing = false
        this.revealActive = false
        this.stopRaf()
        this.updatePlaybackVisuals()
      })
    }

    this.startRaf()
  },

  startRaf() {
    this.stopRaf()

    const tick = () => {
      if (this.isDestroyed || !this.audio) return

      const tMs = this.audio.currentTime * 1000

      if (this.sliceEndMs != null && tMs >= this.sliceEndMs) {
        this.sliceEndMs = null
        try {
          this.audio.pause()
        } catch (_error) {
          // ignore
        }
        this.playing = false
        this.revealActive = false
        this.stopRaf()
        this.updatePlaybackVisuals()
        return
      }

      if (!this.playing) return
      this.revealMs = tMs
      this.updatePlaybackVisuals()
      this.rafId = requestAnimationFrame(tick)
    }

    this.rafId = requestAnimationFrame(tick)
  },

  updatePlaybackVisuals() {
    if (!this.svg || !this.layout) return

    const audioReady = this.hasAudio()
    const duration = this.layout.duration
    const currentMs = audioReady && this.audio ? this.audio.currentTime * 1000 : 0
    const clampedMs = Math.max(0, Math.min(duration, this.revealActive ? currentMs : duration))

    if (this.playButton) {
      this.playButton.disabled = !audioReady
      const labelEl = this.playButton.querySelector("[data-play-label]")
      if (labelEl) labelEl.textContent = this.playing ? "Pause recording" : "Play recording"
    }

    const playhead = this.el.querySelector("#practice-playhead")
    const x = this.layout.xFor(Math.max(0, Math.min(duration, currentMs)))

    if (playhead) {
      playhead.setAttribute("x1", round1(x))
      playhead.setAttribute("x2", round1(x))
    }

    const clipRect = this.el.querySelector("#practice-actual-clip-rect")
    if (clipRect) {
      const revealMs = this.reducedMotion || !this.revealActive ? duration : Math.max(0, Math.min(duration, this.revealMs))
      const revealX = this.layout.xFor(revealMs)
      clipRect.setAttribute(
        "width",
        round1(this.reducedMotion || !this.revealActive ? this.layout.plotWidth : Math.max(0, revealX - CHART_MARGIN.left))
      )
    }

    const activeRect = this.el.querySelector("#practice-active-span")
    const active = this.spanAt(clampedMs)

    if (activeRect) {
      if (active) {
        activeRect.setAttribute("x", round1(active.xStart))
        activeRect.setAttribute("width", round1(Math.max(2, active.xEnd - active.xStart)))
      } else {
        activeRect.setAttribute("width", "0")
      }
    }

    if (this.statusEl) {
      if (this.recording && !this.actualContour) {
        this.statusEl.textContent = "Drawing pitch…"
      } else if (this.actualError) {
        this.statusEl.textContent = ""
      } else {
        this.statusEl.textContent = ""
      }
    }

    if (this.fallbackEl) {
      if (this.actualError) {
        this.fallbackEl.textContent =
          "Pitch curve unavailable for this recording — showing text feedback only."
        this.fallbackEl.classList.remove("hidden")
      } else {
        this.fallbackEl.textContent = ""
        this.fallbackEl.classList.add("hidden")
      }
    }
  },

  spanAt(tMs) {
    if (!this.layout) return null
    const spans = this.layout.spans

    for (const span of spans) {
      const start = Number(span.start_ms) || 0
      const end = Number(span.end_ms) || start
      if (tMs >= start && tMs < end) {
        return {span, xStart: this.layout.xFor(start), xEnd: this.layout.xFor(end)}
      }
    }

    const last = spans[spans.length - 1]
    if (!last) return null
    const start = Number(last.start_ms) || 0
    const end = Number(last.end_ms) || start
    if (tMs >= end) {
      return {span: last, xStart: this.layout.xFor(start), xEnd: this.layout.xFor(end)}
    }

    return null
  },

  handleChartClick(event) {
    if (!this.layout || !this.svg) return
    const rect = this.svg.getBoundingClientRect()
    if (!rect || rect.width === 0) return

    const viewX = ((event.clientX - rect.left) / rect.width) * this.layout.width
    const frac = (viewX - CHART_MARGIN.left) / this.layout.plotWidth
    const viewSpan = this.layout.viewEndMs - this.layout.viewStartMs
    const tMs = Math.max(
      0,
      Math.min(
        this.layout.duration,
        this.layout.viewStartMs + Math.max(0, Math.min(1, frac)) * viewSpan
      )
    )

    this.seekToMs(tMs, false)
  },

  handleDocumentClick(event) {
    const target = event.target
    if (!target || typeof target.closest !== "function") return
    const el = target.closest("[id^='practice-syllable-'], [id^='practice-char-']")
    if (!el) return
    const match = /^practice-(?:syllable|char)-(\d+)$/.exec(el.id)
    if (!match) return
    const index = Number(match[1])
    if (!this.layout) return
    const span = this.layout.spans.find((candidate) => Number(candidate.index) === index)
    if (!span) return
    this.seekToSpan(span, true)
  },

  seekToMs(tMs, play) {
    if (!this.hasAudio()) return
    const clamped = Math.max(0, Math.min(this.layout ? this.layout.duration : this.fullDurationMs(), tMs))

    try {
      this.audio.currentTime = clamped / 1000
    } catch (_error) {
      // ignore seek errors before metadata loaded
    }

    this.revealMs = clamped

    if (play) {
      this.sliceEndMs = null
      this.revealActive = !this.reducedMotion
      this.playing = true
      const promise = this.audio.play()
      if (promise && typeof promise.catch === "function") {
        promise.catch(() => {
          this.playing = false
          this.revealActive = false
          this.stopRaf()
          this.updatePlaybackVisuals()
        })
      }
      this.startRaf()
    } else {
      this.revealActive = false
      this.updatePlaybackVisuals()
    }
  },

  seekToSpan(span, play) {
    if (!this.hasAudio()) return
    const startMs = Number(span.start_ms) || 0
    const endMs = Number(span.end_ms) || startMs

    if (this.playing) {
      try {
        this.audio.pause()
      } catch (_error) {
        // ignore
      }
      this.stopRaf()
      this.playing = false
    }

    try {
      this.audio.currentTime = startMs / 1000
    } catch (_error) {
      // ignore
    }

    this.revealMs = startMs

    if (play) {
      this.sliceEndMs = endMs
      this.revealActive = !this.reducedMotion
      this.playing = true
      const promise = this.audio.play()
      if (promise && typeof promise.catch === "function") {
        promise.catch(() => {
          this.playing = false
          this.revealActive = false
          this.sliceEndMs = null
          this.stopRaf()
          this.updatePlaybackVisuals()
        })
      }
      this.startRaf()
    } else {
      this.revealActive = false
      this.updatePlaybackVisuals()
    }
  },
}

function expectedShapeFor(expected, index) {
  if (!expected) return null
  return expected[String(index)] || expected[index] || null
}

function round1(value) {
  return Math.round(Number(value) * 10) / 10
}

function extractReferencePoints(reference) {
  if (!reference) return []
  if (Array.isArray(reference)) return reference
  if (Array.isArray(reference.points)) return reference.points
  if (Array.isArray(reference.contour)) return reference.contour
  return []
}

const ACTUAL_SOLID_GAP_MS = 220
const ACTUAL_BRIDGED_GAP_MS = 600

export function buildActualPaths(points, xFor, yFor, spans = []) {
  if (!Array.isArray(points) || points.length === 0) return {solid: "", bridged: ""}

  const solidCommands = []
  const bridgeCommands = new Set()
  const voiced = []
  let currentRun = []
  let lastVoiced = null

  const addBridge = (from, to) => {
    bridgeCommands.add(
      `M ${round1(from.x)} ${round1(from.y)} L ${round1(to.x)} ${round1(to.y)}`
    )
  }

  const flushSolid = () => {
    if (currentRun.length === 0) return
    const path = currentRun
      .map(([x, y], index) => `${index === 0 ? "M" : "L"} ${round1(x)} ${round1(y)}`)
      .join(" ")
    solidCommands.push(path)
    currentRun = []
  }

  for (const point of points) {
    if (point && point.voiced && point.semitone != null && Number.isFinite(Number(point.semitone))) {
      const tMs = Number(point.t_ms) || 0
      const x = xFor(tMs)
      const y = yFor(Number(point.semitone))
      const current = {tMs, x, y}
      voiced.push(current)

      if (!lastVoiced) {
        currentRun.push([x, y])
        lastVoiced = current
        continue
      }

      const gapMs = tMs - lastVoiced.tMs

      if (gapMs <= ACTUAL_SOLID_GAP_MS) {
        currentRun.push([x, y])
      } else {
        // Short consonants are bridged solid; a single missed/quiet syllable
        // gets a dashed bridge so the word doesn't disappear, while real
        // pauses (>600 ms) stay broken.
        if (gapMs <= ACTUAL_BRIDGED_GAP_MS) {
          addBridge(lastVoiced, current)
        }
        flushSolid()
        currentRun.push([x, y])
      }

      lastVoiced = current
    }
  }

  flushSolid()

  // Guarantee every scored syllable has some amber ink: if F0 tracking
  // produced no voiced point inside a span, bridge across it with a dashed
  // line when there is pitch on both sides.
  if (Array.isArray(spans) && spans.length > 0 && voiced.length > 1) {
    for (const span of spans) {
      const startMs = Number(span.start_ms)
      const endMs = Number(span.end_ms)
      if (!Number.isFinite(startMs) || !Number.isFinite(endMs) || endMs <= startMs) continue

      const covered = voiced.some((point) => point.tMs >= startMs && point.tMs <= endMs)
      if (covered) continue

      let before = null
      let after = null

      for (const point of voiced) {
        if (point.tMs < startMs) before = point
        if (point.tMs > endMs && !after) after = point
      }

      if (before && after && after.tMs - before.tMs <= 1800) {
        addBridge(before, after)
      }
    }
  }

  return {solid: solidCommands.join(" "), bridged: [...bridgeCommands].join(" ")}
}

function buildSrTable(spans) {
  const rows = spans
    .map((span) => {
      const heard = span.heard_tone == null ? "unclear" : `tone ${span.heard_tone}`
      return `<tr><td>${escapeHtml(span.hanzi)}</td><td>T${span.surface_tone}</td><td>${escapeHtml(heard)}</td><td>${escapeHtml(span.policy_outcome || "")}</td></tr>`
    })
    .join("")

  return `<table><caption>Tone targets and heard tones</caption><thead><tr><th>Syllable</th><th>Target</th><th>Heard</th><th>Outcome</th></tr></thead><tbody>${rows}</tbody></table>`
}
