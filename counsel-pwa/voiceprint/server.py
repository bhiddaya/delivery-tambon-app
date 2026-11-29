"""บริการลายเสียงภายใน VPS ให้ NOVA บนเว็บ (counsel-pwa เรียกทางเครือข่าย docker "voice" ไม่ออกอินเทอร์เน็ต)

ทำไมแยก: counsel-pwa ใช้ node:22-alpine ซึ่งโมเดล sherpa-onnx (glibc) รันไม่ได้
โมเดลเดียวกับ NOVA บน PC (speaker_check.py): CAM++ 3D-Speaker VoxCeleb ลายเสียง 512 ค่า
POST /embed?mode=check|enroll  body = pcm16 mono 16 kHz (raw) -> {"embedding": [...], "voiced_seconds": n}
  check: ใช้เฉพาะช่วงที่มีเสียงพูด (สั้นมากใช้ทั้งท่อน)
  enroll: ช่วงที่มีเสียงพูด แบ่งท่อนละ 2 วินาที เฉลี่ยเป็นลายเสียงเดียว (น้อยกว่า 2 วินาที = embedding ว่าง)
การเทียบชื่อและเก็บลายเสียงอยู่ที่ counsel-pwa (src/voiceprints.mjs) บริการนี้ไม่เก็บอะไร
"""

import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

import numpy as np
import sherpa_onnx

RATE = 16000
SPEECH_PEAK = 0.01  # เกณฑ์เดียวกับ speech_gate.py ของ NOVA บน PC และ GATE.peak บนเว็บ
MAX_BYTES = 30 * RATE * 2  # ไม่เกิน 30 วินาทีต่อคำขอ

extractor = sherpa_onnx.SpeakerEmbeddingExtractor(
    sherpa_onnx.SpeakerEmbeddingExtractorConfig(model="/model/campplus.onnx", num_threads=1, provider="cpu")
)
lock = threading.Lock()


def voiced(pcm: bytes) -> np.ndarray:
    x = np.frombuffer(pcm[: len(pcm) // 2 * 2], np.int16).astype(np.float32) / 32768
    frame = RATE * 30 // 1000
    frames = x[: len(x) // frame * frame].reshape(-1, frame)
    return frames[np.abs(frames).max(axis=1) >= SPEECH_PEAK].reshape(-1) if len(frames) else np.zeros(0, np.float32)


def embed(x: np.ndarray) -> np.ndarray:
    with lock:
        stream = extractor.create_stream()
        stream.accept_waveform(RATE, x)
        stream.input_finished()
        e = np.array(extractor.compute(stream), dtype=np.float32)
    return e / (np.linalg.norm(e) or 1.0)


class Handler(BaseHTTPRequestHandler):
    def _reply(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self._reply(200, {"ok": True}) if self.path == "/health" else self._reply(404, {"error": "not found"})

    def do_POST(self):
        url = urlparse(self.path)
        if url.path != "/embed":
            return self._reply(404, {"error": "not found"})
        size = int(self.headers.get("content-length") or 0)
        if not 0 < size <= MAX_BYTES:
            return self._reply(400, {"error": "audio missing or longer than 30 s"})
        pcm = self.rfile.read(size)
        mode = (parse_qs(url.query).get("mode") or ["check"])[0]
        x = voiced(pcm)
        seconds = len(x) / RATE
        if mode == "enroll":
            piece = 2 * RATE
            embs = [embed(x[i:i + piece]) for i in range(0, len(x) - piece + 1, piece)]
            if not embs:
                return self._reply(200, {"embedding": [], "voiced_seconds": seconds})
            mean = np.mean(embs, axis=0)
            e = mean / np.linalg.norm(mean)
        else:
            if len(x) < 0.4 * RATE:
                x = np.frombuffer(pcm[: len(pcm) // 2 * 2], np.int16).astype(np.float32) / 32768
            e = embed(x)
        self._reply(200, {"embedding": [round(float(v), 6) for v in e], "voiced_seconds": round(seconds, 2)})

    def log_message(self, fmt, *args):  # ไม่บันทึกทุกคำขอ
        pass


if __name__ == "__main__":
    print("voiceprint service on :8000", flush=True)
    ThreadingHTTPServer(("0.0.0.0", 8000), Handler).serve_forever()
