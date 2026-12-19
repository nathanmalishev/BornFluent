#!/usr/bin/env python3
"""Synthesize Mandarin speech with Azure AI Speech and save WordBoundary timings.

Usage:
    python3 scripts/azure_tts_timing.py \
        --text "星期三中午，在学校，小宇和同学雨涵在吃午饭。" \
        --out /tmp/timings.json \
        --audio /tmp/speech.mp3

Credentials are read from AZURE_SPEECH_KEY and AZURE_SPEECH_REGION
(never pass them on the command line; never print them).

The script prefers the official Azure Speech Python SDK if it is importable
(pip install azure-cognitiveservices-speech==1.53.1) and otherwise falls back to
a dependency-free stdlib WebSocket client for the same Azure protocol. Both
paths run the same WordBoundary request and emit the same JSON schema.
"""

from __future__ import annotations

import argparse
import base64
import datetime as _dt
import hashlib
import json
import os
import re
import shutil
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import time
import urllib.parse
import uuid
import xml.sax.saxutils as xml_escape
from pathlib import Path

DEFAULT_VOICE = "zh-CN-XiaoxiaoNeural"
DEFAULT_AUDIO_FORMAT = "audio-24khz-48kbitrate-mono-mp3"
SCHEMA_VERSION = 1
VOICE_RE = re.compile(r"^[A-Za-z0-9-]+$")


class AzureTTSError(RuntimeError):
    """User-facing error whose message never contains credentials."""


def _print_and_exit(message: str, code: int) -> "NoReturn":  # noqa: F821
    print(f"error: {message}", file=sys.stderr)
    raise SystemExit(code)


def _voice_language(voice: str) -> str:
    parts = voice.split("-")
    if len(parts) >= 2 and parts[0] and parts[1]:
        return f"{parts[0]}-{parts[1]}"
    return "zh-CN"


def _build_ssml(text: str, voice: str) -> str:
    escaped_text = xml_escape.escape(text)
    language = _voice_language(voice)
    return (
        '<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" '
        f'xml:lang="{language}">'
        f'<voice name="{voice}">{escaped_text}</voice>'
        "</speak>"
    )


def _require_sdk():
    try:
        import azure.cognitiveservices.speech as speechsdk  # type: ignore
    except ImportError:
        return None
    return speechsdk


def _read_credentials() -> tuple[str, str]:
    key = os.environ.get("AZURE_SPEECH_KEY", "").strip()
    region = os.environ.get("AZURE_SPEECH_REGION", "").strip()
    missing = [
        name
        for name, value in (("AZURE_SPEECH_KEY", key), ("AZURE_SPEECH_REGION", region))
        if not value
    ]
    if missing:
        _print_and_exit(
            "missing environment variable(s): "
            + ", ".join(missing)
            + ". Export them or run: set -a; . ./.env; set +a",
            code=2,
        )
    return key, region


def _ticks_to_ms(ticks: int):
    """Convert 100ns ticks to milliseconds.

    Returns an int when the value is a whole number of milliseconds, otherwise
    a float rounded to 4 decimals (1 tick = 0.0001 ms).
    """
    value = ticks / 10_000
    if value.is_integer():
        return int(value)
    return round(value, 4)


def _clean_ms(value: float):
    value = round(value, 3)
    if value.is_integer():
        return int(value)
    return value


def _duration_to_ticks(duration) -> int:
    """The Python SDK exposes duration as timedelta; older builds may use ticks."""
    if isinstance(duration, _dt.timedelta):
        return round(duration.total_seconds() * 10_000_000)
    if isinstance(duration, (int, float)):
        return int(duration)
    raise TypeError(f"unexpected duration type: {type(duration)!r}")


def _audio_duration_ms_ffprobe(path: Path):
    ffprobe = shutil.which("ffprobe")
    if not ffprobe:
        return None
    try:
        result = subprocess.run(
            [
                ffprobe,
                "-v",
                "error",
                "-show_entries",
                "format=duration",
                "-of",
                "default=noprint_wrappers=1:nokey=1",
                str(path),
            ],
            capture_output=True,
            text=True,
            check=True,
            timeout=15,
        )
        seconds = float(result.stdout.strip())
        if seconds <= 0:
            return None
        return _clean_ms(seconds * 1000)
    except Exception:
        return None


def _audio_duration_ms_cbr(audio_bytes: bytes, audio_format: str):
    """Fallback duration estimate for Azure's CBR MP3 output: size / bitrate."""
    match = re.search(r"(\d+)\s*kbitrate", audio_format, re.IGNORECASE)
    if not match or "mp3" not in audio_format.lower():
        return None
    kbps = int(match.group(1))
    if kbps <= 0 or not audio_bytes:
        return None
    return _clean_ms(len(audio_bytes) * 8 / (kbps * 1000) * 1000)


# ---------------------------------------------------------------------------
# Backend 1: official Azure Speech SDK (if installed)
# ---------------------------------------------------------------------------


def _resolve_sdk_output_format(speechsdk, name: str):
    normalized = name.lower().replace("-", "")
    for member in speechsdk.SpeechSynthesisOutputFormat.__members__.values():
        if member.name.lower() == normalized:
            return member
    mapping = {
        "audio24khz48kbitratemonomp3": "Audio24Khz48KBitRateMonoMp3",
        "audio24khz96kbitratemonomp3": "Audio24Khz96KBitRateMonoMp3",
        "audio48khz96kbitratemonomp3": "Audio48Khz96KBitRateMonoMp3",
        "audio48khz192kbitratemonomp3": "Audio48Khz192KBitRateMonoMp3",
    }
    attr = mapping.get(normalized)
    if attr and hasattr(speechsdk.SpeechSynthesisOutputFormat, attr):
        return getattr(speechsdk.SpeechSynthesisOutputFormat, attr)
    raise AzureTTSError(
        f"unsupported audio format {name!r} for the SDK backend; use one of: "
        + ", ".join(
            [
                "audio-24khz-48kbitrate-mono-mp3",
                "audio-24khz-96kbitrate-mono-mp3",
                "audio-48khz-96kbitrate-mono-mp3",
                "audio-48khz-192kbitrate-mono-mp3",
            ]
        )
    )


def _synthesize_with_sdk(
    speechsdk, text: str, *, voice: str, audio_format: str, key: str, region: str
):
    speech_config = speechsdk.SpeechConfig(subscription=key, region=region)
    speech_config.speech_synthesis_voice_name = voice
    speech_config.speech_synthesis_language = _voice_language(voice)
    # NOTE: must call the setter method; assigning the attribute is silently
    # ignored by the Python SDK and yields RIFF WAV at 16 kHz instead of MP3.
    speech_config.set_speech_synthesis_output_format(
        _resolve_sdk_output_format(speechsdk, audio_format)
    )

    # audio_config=None -> no speaker output; audio bytes are returned in result.
    synthesizer = speechsdk.SpeechSynthesizer(speech_config=speech_config, audio_config=None)

    boundaries: list[dict] = []
    boundary_names = {}
    enum = getattr(speechsdk, "SpeechSynthesisBoundaryType", None)
    if enum is not None:
        for member in enum.__members__.values():
            boundary_names[member] = member.name.lower()

    def on_word_boundary(event) -> None:
        boundary_type = boundary_names.get(getattr(event, "boundary_type", None), "word")
        if boundary_type != "word":
            return
        boundaries.append(
            {
                "text": event.text,
                "offset_ticks": int(event.audio_offset),
                "duration_ticks": _duration_to_ticks(event.duration),
                "text_offset": int(event.text_offset),
                "text_length": int(event.word_length),
            }
        )

    synthesizer.synthesis_word_boundary.connect(on_word_boundary)
    result = synthesizer.speak_text_async(text).get()

    if result.reason == speechsdk.ResultReason.SynthesizingAudioCompleted:
        pass
    elif result.reason == speechsdk.ResultReason.Canceled:
        details = speechsdk.SpeechSynthesisCancellationDetails(result)
        raise AzureTTSError(
            f"Azure Speech synthesis canceled: {details.reason} - {details.error_details}"
        )
    else:
        raise AzureTTSError(f"unexpected synthesis result: {result.reason}")

    audio_bytes = bytes(result.audio_data)
    if not audio_bytes:
        raise AzureTTSError("Azure Speech returned no audio data")

    sdk_duration_ms = None
    duration = getattr(result, "audio_duration", None)
    if isinstance(duration, _dt.timedelta):
        sdk_duration_ms = _clean_ms(duration.total_seconds() * 1000)

    return audio_bytes, boundaries, sdk_duration_ms


# ---------------------------------------------------------------------------
# Backend 2: dependency-free stdlib WebSocket client for Azure Speech v1
# ---------------------------------------------------------------------------


class _WsConnection:
    def __init__(self, sock: ssl.SSLSocket, initial: bytes = b""):
        self.sock = sock
        self.buffer = bytearray(initial)

    def _read_exact(self, n: int) -> bytes:
        while len(self.buffer) < n:
            try:
                chunk = self.sock.recv(max(4096, n - len(self.buffer)))
            except socket.timeout as exc:
                raise AzureTTSError("timed out waiting for Azure Speech WebSocket") from exc
            if not chunk:
                raise AzureTTSError("Azure Speech WebSocket closed unexpectedly")
            self.buffer.extend(chunk)
        data = bytes(self.buffer[:n])
        del self.buffer[:n]
        return data

    def send_frame(self, opcode: int, payload: bytes = b"") -> None:
        header = bytearray([0x80 | opcode])
        length = len(payload)
        if length < 126:
            header.append(0x80 | length)
        elif length < 65536:
            header.append(0x80 | 126)
            header.extend(struct.pack(">H", length))
        else:
            header.append(0x80 | 127)
            header.extend(struct.pack(">Q", length))
        mask = os.urandom(4)
        header.extend(mask)
        masked = bytes(byte ^ mask[i % 4] for i, byte in enumerate(payload))
        self.sock.sendall(bytes(header) + masked)

    def send_text(self, text: str) -> None:
        self.send_frame(0x1, text.encode("utf-8"))

    def recv_message(self) -> tuple[int, bytes]:
        fragments: list[bytes] = []
        message_opcode: int | None = None
        while True:
            b0, b1 = self._read_exact(2)
            fin = bool(b0 & 0x80)
            opcode = b0 & 0x0F
            masked = bool(b1 & 0x80)
            length = b1 & 0x7F
            if length == 126:
                length = struct.unpack(">H", self._read_exact(2))[0]
            elif length == 127:
                length = struct.unpack(">Q", self._read_exact(8))[0]
            mask = self._read_exact(4) if masked else None
            payload = self._read_exact(length) if length else b""
            if mask is not None:
                payload = bytes(byte ^ mask[i % 4] for i, byte in enumerate(payload))

            if opcode == 0x9:  # ping -> pong
                self.send_frame(0xA, payload)
                continue
            if opcode == 0xA:  # pong
                continue
            if opcode == 0x8:  # close
                code = struct.unpack(">H", payload[:2])[0] if len(payload) >= 2 else None
                raise AzureTTSError(f"Azure Speech WebSocket closed (code={code})")
            if opcode == 0x0:  # continuation
                if message_opcode is None:
                    raise AzureTTSError("unexpected WebSocket continuation frame")
                fragments.append(payload)
                if fin:
                    return message_opcode, b"".join(fragments)
                continue
            if opcode in (0x1, 0x2):
                if fin:
                    return opcode, payload
                message_opcode = opcode
                fragments = [payload]
                continue
            # Unknown opcode: ignore.

    def close(self) -> None:
        try:
            self.send_frame(0x8, b"")
        except OSError:
            pass
        try:
            self.sock.close()
        except OSError:
            pass


def _parse_headers(raw_headers: bytes) -> dict[str, str]:
    headers: dict[str, str] = {}
    for line in raw_headers.decode("utf-8", "replace").split("\r\n"):
        if ":" in line:
            key, value = line.split(":", 1)
            headers[key.strip().lower()] = value.strip()
    return headers


def _ws_connect(region: str, key: str, audio_format: str, timeout: float = 30.0) -> _WsConnection:
    host = f"{region}.tts.speech.microsoft.com"
    path = (
        "/cognitiveservices/websocket/v1?Ocp-Apim-Subscription-Key="
        + urllib.parse.quote(key, safe="")
    )
    context = ssl.create_default_context()
    try:
        raw_sock = socket.create_connection((host, 443), timeout=timeout)
        sock = context.wrap_socket(raw_sock, server_hostname=host)
    except OSError as exc:
        raise AzureTTSError(f"could not connect to Azure Speech in region {region!r}: {exc}") from exc
    sock.settimeout(timeout)

    ws_key = base64.b64encode(os.urandom(16)).decode("ascii")
    request = (
        f"GET {path} HTTP/1.1\r\n"
        f"Host: {host}\r\n"
        "Upgrade: websocket\r\n"
        "Connection: Upgrade\r\n"
        f"Sec-WebSocket-Key: {ws_key}\r\n"
        "Sec-WebSocket-Version: 13\r\n"
        f"X-Microsoft-OutputFormat: {audio_format}\r\n"
        "User-Agent: language-app-azure-tts-timing/1\r\n"
        "\r\n"
    )
    sock.sendall(request.encode("ascii"))

    buffer = b""
    while b"\r\n\r\n" not in buffer:
        try:
            chunk = sock.recv(4096)
        except socket.timeout as exc:
            sock.close()
            raise AzureTTSError("timed out during Azure Speech WebSocket handshake") from exc
        if not chunk:
            sock.close()
            raise AzureTTSError("Azure Speech closed the connection during WebSocket handshake")
        buffer += chunk
        if len(buffer) > 65536:
            sock.close()
            raise AzureTTSError("oversized WebSocket handshake response")

    header_bytes, extra = buffer.split(b"\r\n\r\n", 1)
    lines = header_bytes.decode("latin1").split("\r\n")
    status = lines[0] if lines else ""
    if " 101 " not in f" {status} ":
        sock.close()
        raise AzureTTSError(f"Azure Speech WebSocket handshake failed: {status}")
    headers = _parse_headers("\r\n".join(lines[1:]).encode("latin1"))
    expected_accept = base64.b64encode(
        hashlib.sha1(
            (ws_key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode("ascii")
        ).digest()
    ).decode("ascii")
    if headers.get("sec-websocket-accept") != expected_accept:
        sock.close()
        raise AzureTTSError("Azure Speech WebSocket handshake had an invalid Sec-WebSocket-Accept")
    return _WsConnection(sock, extra)


def _synthesize_with_websocket(
    text: str, *, voice: str, audio_format: str, key: str, region: str
):
    if not VOICE_RE.match(voice):
        raise AzureTTSError(f"invalid voice name {voice!r}")
    conn = _ws_connect(region, key, audio_format)
    try:
        timestamp = str(time.time())
        config = {
            "context": {
                "synthesis": {
                    "audio": {
                        "metadataoptions": {
                            "sentenceBoundaryEnabled": "false",
                            "wordBoundaryEnabled": "true",
                        },
                        "outputFormat": audio_format,
                    }
                }
            }
        }
        conn.send_text(
            "Path: speech.config\r\n"
            f"X-Timestamp: {timestamp}\r\n"
            "Content-Type: application/json; charset=utf-8\r\n"
            "\r\n"
            + json.dumps(config)
        )

        ssml = _build_ssml(text, voice)
        conn.send_text(
            "Path: ssml\r\n"
            f"X-RequestId: {uuid.uuid4().hex}\r\n"
            "Content-Type: application/ssml+xml\r\n"
            f"X-Timestamp: {timestamp}\r\n"
            "\r\n"
            + ssml
        )

        audio_chunks: list[bytes] = []
        words: list[dict] = []
        saw_turn_end = False

        while not saw_turn_end:
            opcode, payload = conn.recv_message()
            if opcode == 0x2:  # binary: 2-byte big-endian header length + headers + body
                if len(payload) < 2:
                    continue
                header_len = int.from_bytes(payload[:2], "big")
                headers = _parse_headers(payload[2 : 2 + header_len])
                body = payload[2 + header_len :]
                if headers.get("path") == "audio" and body:
                    audio_chunks.append(body)
                continue

            head_bytes, _, body_bytes = payload.partition(b"\r\n\r\n")
            headers = _parse_headers(head_bytes)
            msg_path = headers.get("path")
            if msg_path == "audio.metadata":
                try:
                    doc = json.loads(body_bytes.decode("utf-8"))
                except (UnicodeDecodeError, json.JSONDecodeError) as exc:
                    raise AzureTTSError(f"invalid audio.metadata payload: {exc}") from exc
                for item in doc.get("Metadata", []):
                    if item.get("Type") != "WordBoundary":
                        continue
                    data = item.get("Data") or {}
                    text_info = data.get("text") or data.get("Text") or {}
                    boundary_type = text_info.get("BoundaryType", "WordBoundary")
                    if boundary_type not in ("WordBoundary", "Word"):
                        continue
                    word_text = text_info.get("Text")
                    if not word_text:
                        continue
                    words.append(
                        {
                            "text": word_text,
                            "offset_ticks": int(data.get("Offset", 0)),
                            "duration_ticks": int(data.get("Duration", 0)),
                            "length": int(text_info.get("Length", len(word_text))),
                        }
                    )
            elif msg_path == "turn.end":
                saw_turn_end = True

        audio_bytes = b"".join(audio_chunks)
        if not audio_bytes:
            raise AzureTTSError("Azure Speech returned no audio data")

        # Raw metadata has no TextOffset field; recover character offsets by
        # matching each boundary in order against the input text.
        cursor = 0
        boundaries: list[dict] = []
        for word in words:
            needle = word["text"]
            found = text.find(needle, cursor)
            if found < 0:
                print(
                    f"warning: WordBoundary text {needle!r} not found in input text; "
                    "text_offset is unknown for this word",
                    file=sys.stderr,
                )
                text_offset = None
                text_length = word["length"]
            else:
                text_offset = found
                text_length = len(needle)
                cursor = found + len(needle)
            boundaries.append(
                {
                    "text": needle,
                    "offset_ticks": word["offset_ticks"],
                    "duration_ticks": word["duration_ticks"],
                    "text_offset": text_offset,
                    "text_length": text_length,
                }
            )
        return audio_bytes, boundaries, None
    finally:
        conn.close()


# ---------------------------------------------------------------------------
# Shared output + CLI
# ---------------------------------------------------------------------------


def _build_payload(
    *,
    text: str,
    voice: str,
    audio_format: str,
    audio_path: Path,
    audio_bytes: bytes,
    boundaries: list[dict],
    sdk_duration_ms,
) -> dict:
    audio_duration_ms = sdk_duration_ms
    audio_path.parent.mkdir(parents=True, exist_ok=True)
    audio_path.write_bytes(audio_bytes)
    probed = _audio_duration_ms_ffprobe(audio_path)
    if probed is not None:
        audio_duration_ms = probed
    if audio_duration_ms is None:
        audio_duration_ms = _audio_duration_ms_cbr(audio_bytes, audio_format)

    for b in boundaries:
        if b["text_offset"] is None:
            continue
        start = b["text_offset"]
        end = start + b["text_length"]
        expected = text[start:end]
        if expected != b["text"]:
            print(
                "warning: boundary text does not match text slice "
                f"({b['text']!r} vs {expected!r} at {start}..{end})",
                file=sys.stderr,
            )

    return {
        "schema_version": SCHEMA_VERSION,
        "provider": "azure",
        "voice": voice,
        "audio_format": audio_format,
        "text": text,
        "audio_file": audio_path.name,
        "audio_duration_ms": audio_duration_ms,
        "words": [
            {
                "text": b["text"],
                "offset_ms": _ticks_to_ms(b["offset_ticks"]),
                "duration_ms": _ticks_to_ms(b["duration_ticks"]),
                "text_offset": b["text_offset"],
                "text_length": b["text_length"],
                "offset_ticks": b["offset_ticks"],
                "duration_ticks": b["duration_ticks"],
            }
            for b in boundaries
        ],
    }


def _write_json_atomic(path: Path, payload: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=path.name + ".", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(payload, fh, ensure_ascii=False, indent=2)
            fh.write("\n")
        os.replace(tmp_name, path)
    finally:
        if os.path.exists(tmp_name):
            os.unlink(tmp_name)


def synthesize(
    text: str,
    *,
    voice: str,
    audio_format: str,
    audio_path: Path,
    timings_path: Path,
    key: str,
    region: str,
    backend: str = "auto",
) -> dict:
    if not VOICE_RE.match(voice):
        raise AzureTTSError(f"invalid voice name {voice!r}")

    speechsdk = _require_sdk() if backend in ("auto", "sdk") else None
    if backend == "sdk" and speechsdk is None:
        raise AzureTTSError(
            "the Azure Speech SDK is not installed; run: "
            "pip install azure-cognitiveservices-speech==1.53.1 (or use --backend websocket)"
        )

    if speechsdk is not None:
        audio_bytes, boundaries, sdk_duration_ms = _synthesize_with_sdk(
            speechsdk, text, voice=voice, audio_format=audio_format, key=key, region=region
        )
    else:
        audio_bytes, boundaries, sdk_duration_ms = _synthesize_with_websocket(
            text, voice=voice, audio_format=audio_format, key=key, region=region
        )

    payload = _build_payload(
        text=text,
        voice=voice,
        audio_format=audio_format,
        audio_path=audio_path,
        audio_bytes=audio_bytes,
        boundaries=boundaries,
        sdk_duration_ms=sdk_duration_ms,
    )
    _write_json_atomic(timings_path, payload)
    return payload


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Synthesize speech with Azure AI Speech and save WordBoundary timings as JSON."
    )
    text_group = parser.add_mutually_exclusive_group(required=True)
    text_group.add_argument("--text", help="Text to synthesize")
    text_group.add_argument("--text-file", help="Read text from a UTF-8 file")
    parser.add_argument("--out", required=True, help="Output JSON timings path")
    parser.add_argument(
        "--audio",
        help="Output MP3 path (default: same path as --out with .mp3 suffix)",
    )
    parser.add_argument("--voice", default=DEFAULT_VOICE, help=f"Voice name (default: {DEFAULT_VOICE})")
    parser.add_argument(
        "--audio-format",
        default=DEFAULT_AUDIO_FORMAT,
        help=f"Azure MP3 output format (default: {DEFAULT_AUDIO_FORMAT})",
    )
    parser.add_argument(
        "--backend",
        choices=("auto", "sdk", "websocket"),
        default="auto",
        help="auto uses the SDK when importable, else the stdlib WebSocket client (default: auto)",
    )
    args = parser.parse_args(argv)

    text = args.text
    if args.text_file is not None:
        try:
            text = Path(args.text_file).read_text(encoding="utf-8")
        except OSError as exc:
            _print_and_exit(f"cannot read --text-file {args.text_file!r}: {exc}", code=2)
    if text is None or not text.strip():
        _print_and_exit("text must not be empty", code=2)

    key, region = _read_credentials()

    timings_path = Path(args.out).expanduser()
    audio_path = (
        Path(args.audio).expanduser()
        if args.audio
        else timings_path.with_suffix(".mp3")
    )

    try:
        payload = synthesize(
            text,
            voice=args.voice,
            audio_format=args.audio_format,
            audio_path=audio_path,
            timings_path=timings_path,
            key=key,
            region=region,
            backend=args.backend,
        )
    except AzureTTSError as exc:
        _print_and_exit(str(exc), code=1)

    print(
        f"synthesized {len(payload['words'])} words, audio duration "
        f"{payload['audio_duration_ms']} ms -> {audio_path}, {timings_path}",
        file=sys.stderr,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
