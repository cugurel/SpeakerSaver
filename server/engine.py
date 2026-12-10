"""Konuşma -> metin + konuşmacı tanıma motoru.

- Metne çevirme: faster-whisper (CPU'da int8, GPU varsa otomatik CUDA)
- Konuşmacı parmak izi: SpeechBrain ECAPA-TDNN (192 boyutlu ses vektörü)
- Eşleştirme: her konuşma parçası, kayıtlı kişilerin ses vektörleriyle
  kosinüs benzerliğine göre karşılaştırılır. Kimseye benzemeyen parçalar
  kendi aralarında kümelenip "Bilinmeyen 1, 2..." olarak etiketlenir.
"""
from __future__ import annotations

import os
import threading
from dataclasses import dataclass
from typing import Callable, Optional

import numpy as np

SAMPLE_RATE = 16000

WHISPER_MODEL = os.environ.get("WHISPER_MODEL", "large-v3-turbo")
WHISPER_DEVICE = os.environ.get("WHISPER_DEVICE", "auto")  # auto | cpu | cuda
WHISPER_COMPUTE = os.environ.get("WHISPER_COMPUTE", "default")  # cpu: int8, cuda: float16
CPU_THREADS = int(os.environ.get("CPU_THREADS", "0"))  # 0 = tüm çekirdekler
LANGUAGE = os.environ.get("LANGUAGE", "tr")

# Kayıtlı bir kişiyle eşleşmek için gereken en düşük benzerlik (0-1).
MATCH_THRESHOLD = float(os.environ.get("MATCH_THRESHOLD", "0.40"))
# Bilinmeyen konuşmacıları kümelerken kullanılan mesafe eşiği.
UNKNOWN_CLUSTER_DISTANCE = float(os.environ.get("UNKNOWN_CLUSTER_DISTANCE", "0.65"))
# Bundan kısa parçalardan ses parmak izi çıkarılmaz (güvenilmez olur).
MIN_EMBED_SECONDS = 0.8

MODELS_DIR = os.environ.get("MODELS_DIR", os.path.join(os.path.dirname(__file__), "models"))

_whisper = None
_encoder = None
_load_lock = threading.Lock()


def _get_whisper():
    global _whisper
    with _load_lock:
        if _whisper is None:
            from faster_whisper import WhisperModel

            device = WHISPER_DEVICE
            if device == "auto":
                try:
                    import ctranslate2

                    device = "cuda" if ctranslate2.get_cuda_device_count() > 0 else "cpu"
                except Exception:
                    device = "cpu"
            compute = WHISPER_COMPUTE
            if compute == "default":
                compute = "float16" if device == "cuda" else "int8"
            print(f"[engine] Whisper yükleniyor: {WHISPER_MODEL} ({device}, {compute})", flush=True)
            _whisper = WhisperModel(
                WHISPER_MODEL,
                device=device,
                compute_type=compute,
                cpu_threads=CPU_THREADS,
                download_root=os.path.join(MODELS_DIR, "whisper"),
            )
    return _whisper


def _get_encoder():
    global _encoder
    with _load_lock:
        if _encoder is None:
            from speechbrain.inference.speaker import EncoderClassifier

            print("[engine] Konuşmacı modeli yükleniyor (ECAPA)", flush=True)
            _encoder = EncoderClassifier.from_hparams(
                source="speechbrain/spkrec-ecapa-voxceleb",
                savedir=os.path.join(MODELS_DIR, "ecapa"),
                run_opts={"device": "cpu"},
            )
    return _encoder


def warmup() -> None:
    _get_whisper()
    _get_encoder()


def load_audio(path: str) -> np.ndarray:
    """Her formatı (m4a, mp3, wav, aiff...) 16 kHz mono float32'ye çevirir."""
    from faster_whisper import decode_audio

    return decode_audio(path, sampling_rate=SAMPLE_RATE)


def _normalize(v: np.ndarray) -> np.ndarray:
    n = np.linalg.norm(v)
    return v / n if n > 0 else v


def embed(audio: np.ndarray) -> np.ndarray:
    import torch

    enc = _get_encoder()
    with torch.no_grad():
        wav = torch.from_numpy(np.ascontiguousarray(audio, dtype=np.float32)).unsqueeze(0)
        e = enc.encode_batch(wav).squeeze().cpu().numpy()
    return _normalize(e.astype(np.float32))


def _trim_silence(audio: np.ndarray, frame: int = 400, rel_db: float = -35.0) -> np.ndarray:
    """Basit enerji tabanlı sessizlik ayıklama (tanıtma kayıtları için)."""
    if len(audio) < frame * 4:
        return audio
    n = len(audio) // frame
    frames = audio[: n * frame].reshape(n, frame)
    rms = np.sqrt((frames ** 2).mean(axis=1) + 1e-12)
    db = 20 * np.log10(rms / (rms.max() + 1e-12))
    keep = frames[db > rel_db]
    return keep.reshape(-1) if keep.size else audio


MIN_CLIP_SPEECH = 1.0  # sn; bundan kısa cümle kayıtları yok sayılır
MIN_TOTAL_SPEECH = 6.0  # sn; tüm cümlelerin toplamı en az bu kadar olmalı


def clip_embeddings(audios: list[np.ndarray]) -> tuple[list[np.ndarray], float]:
    """Kısa cümle kayıtlarının her birinden ses vektörü çıkarır.

    Dönüş: (vektör listesi, toplam konuşma süresi sn). Uzun kayıtlar 3 sn'lik
    pencerelere de bölünür. Çok kısa veya sessiz kayıtlar atlanır.
    """
    vecs: list[np.ndarray] = []
    total = 0.0
    win, hop = 3 * SAMPLE_RATE, int(1.5 * SAMPLE_RATE)
    for audio in audios:
        speech = _trim_silence(audio)
        secs = len(speech) / SAMPLE_RATE
        if secs < MIN_CLIP_SPEECH:
            continue
        total += secs
        vecs.append(embed(speech))
        if len(speech) > win + hop:
            vecs += [embed(speech[i : i + win]) for i in range(0, len(speech) - win + 1, hop)]
    return vecs, total


def mean_embedding(vecs: list[np.ndarray] | np.ndarray) -> np.ndarray:
    return _normalize(np.mean(np.asarray(vecs), axis=0).astype(np.float32))


@dataclass
class Speaker:
    id: str
    name: str
    embedding: np.ndarray


def transcribe(
    path: str,
    speakers: list[Speaker],
    progress: Optional[Callable[[float, str], None]] = None,
    language: Optional[str] = None,
) -> dict:
    """Kaydı metne çevirir ve her parçaya konuşmacı atar."""

    def report(p: float, stage: str):
        if progress:
            progress(max(0.0, min(1.0, p)), stage)

    report(0.0, "Ses dosyası okunuyor")
    audio = load_audio(path)
    duration = len(audio) / SAMPLE_RATE

    report(0.01, "Model hazırlanıyor")
    model = _get_whisper()

    report(0.02, "Metne çevriliyor")
    seg_iter, info = model.transcribe(
        audio,
        language=language or LANGUAGE,
        vad_filter=True,
        vad_parameters={"min_silence_duration_ms": 400},
        beam_size=5,
        condition_on_previous_text=False,
    )
    segments = []
    for s in seg_iter:
        text = s.text.strip()
        if text:
            segments.append({"start": float(s.start), "end": float(s.end), "text": text})
        if duration > 0:
            report(0.02 + 0.78 * (s.end / duration), "Metne çevriliyor")

    report(0.80, "Konuşmacılar tanınıyor")
    embs: list[Optional[np.ndarray]] = []
    for i, seg in enumerate(segments):
        a = audio[int(seg["start"] * SAMPLE_RATE) : int(seg["end"] * SAMPLE_RATE)]
        embs.append(embed(a) if len(a) >= MIN_EMBED_SECONDS * SAMPLE_RATE else None)
        report(0.80 + 0.17 * (i + 1) / max(1, len(segments)), "Konuşmacılar tanınıyor")

    labels: list[Optional[str]] = [None] * len(segments)
    scores: list[Optional[float]] = [None] * len(segments)
    unknown_idx = []
    if speakers:
        mat = np.stack([sp.embedding for sp in speakers])
    for i, e in enumerate(embs):
        if e is None:
            continue
        if speakers:
            sims = mat @ e
            best = int(np.argmax(sims))
            if sims[best] >= MATCH_THRESHOLD:
                labels[i] = speakers[best].name
                scores[i] = float(sims[best])
                continue
        unknown_idx.append(i)

    # Kimseye benzemeyen parçaları kendi aralarında grupla
    if unknown_idx:
        if len(unknown_idx) == 1:
            groups = [0]
        else:
            from sklearn.cluster import AgglomerativeClustering

            X = np.stack([embs[i] for i in unknown_idx])
            groups = AgglomerativeClustering(
                n_clusters=None,
                metric="cosine",
                linkage="average",
                distance_threshold=UNKNOWN_CLUSTER_DISTANCE,
            ).fit_predict(X).tolist()
        order: dict[int, int] = {}
        for i, g in zip(unknown_idx, groups):
            order.setdefault(g, len(order) + 1)
            labels[i] = f"Bilinmeyen {order[g]}"

    # Çok kısa parçalar: komşu parçanın konuşmacısını al
    for i in range(len(labels)):
        if labels[i] is None:
            prev = next((labels[j] for j in range(i - 1, -1, -1) if labels[j]), None)
            nxt = next((labels[j] for j in range(i + 1, len(labels)) if labels[j]), None)
            labels[i] = prev or nxt or "Bilinmeyen"

    # Art arda aynı kişiye ait parçaları tek konuşma balonunda birleştir
    turns = []
    for seg, lab, sc in zip(segments, labels, scores):
        if turns and turns[-1]["speaker"] == lab and seg["start"] - turns[-1]["end"] < 2.0:
            t = turns[-1]
            t["end"] = seg["end"]
            t["text"] += " " + seg["text"]
            if sc is not None:
                t["_scores"].append(sc)
        else:
            turns.append({**seg, "speaker": lab, "_scores": [sc] if sc is not None else []})
    for t in turns:
        sc = t.pop("_scores")
        t["confidence"] = round(float(np.mean(sc)), 3) if sc else None

    report(1.0, "Tamamlandı")
    return {
        "duration": round(duration, 2),
        "language": info.language,
        "segments": turns,
    }
