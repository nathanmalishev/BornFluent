# Android Background Audio Research

## Sources

- Chrome for Developers — Heavy throttling of chained JS timers (Chrome 88): https://developer.chrome.com/blog/timer-throttling-in-chrome-88
- Chrome for Developers — Media Session / customize media notifications: https://developer.chrome.com/blog/media-session
- web.dev — Media Session API: https://web.dev/articles/media-session
- MDN — Screen Wake Lock API: https://developer.mozilla.org/en-US/docs/Web/API/Screen_Wake_Lock_API
- Chrome for Developers — Wake Lock API: https://developer.chrome.com/docs/capabilities/web-apis/wake-lock
- Chrome for Developers — Autoplay policy: https://developer.chrome.com/blog/autoplay
- Community corroboration for background `speechSynthesis` issues: https://github.com/heysamtexas/ttyd-ify/issues/119 , https://github.com/Itzzavdhesh/VoiceForge/issues/838

## Findings

1. **`<audio>` background/lock playback**
   - Once an unmuted `<audio>` element starts from a user gesture, Chrome for Android keeps it playing when backgrounded or screen locked; media element holds audio focus and gets a media notification.
   - Autoplay policy still applies to initial unmuted `play()`.
   - Short clips (<5s) or Web-Audio-only output may not earn full Android audio focus/media notification.
   - OEM battery optimizations (Xiaomi/Samsung/Huawei) can still kill long background sessions.

2. **Media Session API**
   - Used for notification/lock-screen metadata and controls; no service worker or manifest required.
   - Set `navigator.mediaSession.metadata`, `playbackState`, `setPositionState`, and action handlers (`play`, `pause`, `seekbackward`, `seekforward`, `seekto`, `previoustrack`, `nexttrack`, etc.).
   - Action handlers fire while tab is backgrounded; play/pause should reconcile with LiveView state.

3. **`speechSynthesis` in background**
   - Not part of the media pipeline; no Android audio focus/media notification.
   - Background/screen-lock behavior is unreliable: utterances can stall/stop, `onend` may never fire, long utterances truncate.
   - Chrome 71+ requires user activation for `speechSynthesis.speak()`.
   - Conclusion for this app: cannot rely on it for background shadow English; generate/cache real English audio and play through media element.

4. **Timers/rAF in hidden tabs**
   - `requestAnimationFrame` does not run in hidden tabs.
   - Chrome timer throttling: hidden <5 min or chain count <5 → ~1/sec; intensive tier (hidden >5 min AND chained timers ≥5 AND page silent ≥30s AND no WebRTC) → ~1/min.
   - Audible pages (produced sound in last 30s) are exempt from throttling. Silent audio does not count.
   - Implication: while chapter audio is playing, JS timers stay relatively timely; while paused in shadow pause/English or long silence, timers can throttle to 1/sec or 1/min. Correctness should be time-based (`Date.now()`, `audio.currentTime`) and resynced on visibility change, with timers only as wakeups.

5. **Wake Lock**
   - `navigator.wakeLock.request('screen')` only works while document is visible; auto-released when hidden; can be refused in battery saver/low battery.
   - Useful for keeping screen on for reading, not a background audio substitute.

6. **PWA vs tab**
   - Web platform behavior identical for background audio; installed PWAs use manifest/notification attribution. Service workers cannot play audio.

## Manual verification requirements

- Play chapter audio, lock screen, confirm audio continues and notification controls work.
- Background Chrome (switch app/home) and confirm playback + position sync continue.
- Toggle shadow mode with English audio; confirm Chinese → English → Chinese cycle survives lock/background without stalling.
- Trigger phone call / another audio app and confirm pause/audio-focus behavior is reasonable; resume after.
- Simulate socket disconnect (network toggle) and reload/reconnect; confirm URL restores spot.
- Test at least one aggressive OEM device if possible (Samsung/Xiaomi) for long-session background kill behavior.
