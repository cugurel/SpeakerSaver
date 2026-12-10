"""Konuşma Yazıcı sunucusu (FastAPI).

Çalıştırma:  uvicorn app:app --host 0.0.0.0 --port 8000
Ortam değişkenleri: README.md'ye bakın.
"""
from __future__ import annotations

import json
import os
import queue
import shutil
import threading
import time
import traceback
import uuid
from typing import Optional

import numpy as np
from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, UploadFile
from fastapi.responses import PlainTextResponse
from pydantic import BaseModel

import engine

DATA_DIR = os.environ.get("DATA_DIR", os.path.join(os.path.dirname(__file__), "data"))
API_KEY = os.environ.get("API_KEY", "")  # boşsa anahtar istenmez

SPEAKERS_DIR = os.path.join(DATA_DIR, "speakers")
JOBS_DIR = os.path.join(DATA_DIR, "jobs")
UPLOADS_DIR = os.path.join(DATA_DIR, "uploads")
for d in (SPEAKERS_DIR, JOBS_DIR, UPLOADS_DIR):
    os.makedirs(d, exist_ok=True)

_lock = threading.RLock()
_queue: "queue.Queue[str]" = queue.Queue()

app = FastAPI(title="Konuşma Yazıcı", version="1.0")


def require_key(x_api_key: Optional[str] = Header(default=None)):
    if API_KEY and x_api_key != API_KEY:
        raise HTTPException(401, "Geçersiz API anahtarı")


# ---------------------------------------------------------------- yardımcılar
def _read_json(path: str):
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def _write_json(path: str, data) -> None:
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
    os.replace(tmp, path)


def _save_upload(f: UploadFile, dest_dir: str, stem: str) -> str:
    ext = os.path.splitext(f.filename or "")[1].lower() or ".m4a"
    path = os.path.join(dest_dir, stem + ext)
    with open(path, "wb") as out:
        shutil.copyfileobj(f.file, out)
    return path


def _speaker_meta(sid: str) -> dict:
    return _read_json(os.path.join(SPEAKERS_DIR, sid + ".json"))


def _all_speakers() -> list[dict]:
    out = []
    for fn in os.listdir(SPEAKERS_DIR):
        if fn.endswith(".json"):
            out.append(_read_json(os.path.join(SPEAKERS_DIR, fn)))
    return sorted(out, key=lambda s: s["created_at"])


def _load_engine_speakers() -> list[engine.Speaker]:
    res = []
    for s in _all_speakers():
        npy = os.path.join(SPEAKERS_DIR, s["id"] + ".npy")
        if os.path.exists(npy):
            res.append(engine.Speaker(s["id"], s["name"], np.load(npy)))
    return res


def _job_path(jid: str) -> str:
    return os.path.join(JOBS_DIR, jid + ".json")


def _get_job(jid: str) -> dict:
    p = _job_path(jid)
    if not os.path.exists(p):
        raise HTTPException(404, "Kayıt bulunamadı")
    with _lock:
        return _read_json(p)


def _update_job(jid: str, **fields) -> dict:
    with _lock:
        job = _read_json(_job_path(jid))
        job.update(fields)
        _write_json(_job_path(jid), job)
        return job


def _summary(job: dict) -> dict:
    return {k: v for k, v in job.items() if k not in ("segments", "audio_path")}


# ---------------------------------------------------------------- işçi
def _worker():
    while True:
        jid = _queue.get()
        try:
            job = _get_job(jid)
            _update_job(jid, status="processing", progress=0.0, stage="Başlıyor", started_at=time.time())
            last = [0.0]

            def progress(p: float, stage: str):
                now = time.time()
                if now - last[0] > 1.0 or p >= 1.0:
                    last[0] = now
                    _update_job(jid, progress=round(p, 3), stage=stage)

            result = engine.transcribe(job["audio_path"], _load_engine_speakers(), progress)
            speakers = sorted({s["speaker"] for s in result["segments"]})
            _update_job(
                jid,
                status="done",
                progress=1.0,
                stage="Tamamlandı",
                finished_at=time.time(),
                duration=result["duration"],
                segments=result["segments"],
                speakers=speakers,
            )
        except Exception as e:  # noqa: BLE001
            traceback.print_exc()
            try:
                _update_job(jid, status="error", error=str(e), finished_at=time.time())
            except Exception:
                pass
        finally:
            _queue.task_done()


@app.on_event("startup")
def _startup():
    # Yarım kalmış işleri yeniden kuyruğa al
    pending = []
    for fn in os.listdir(JOBS_DIR):
        if fn.endswith(".json"):
            j = _read_json(os.path.join(JOBS_DIR, fn))
            if j.get("status") in ("queued", "processing"):
                pending.append(j)
    for j in sorted(pending, key=lambda j: j["created_at"]):
        _update_job(j["id"], status="queued", progress=0.0, stage="Sırada")
        _queue.put(j["id"])
    threading.Thread(target=_worker, daemon=True).start()
    if os.environ.get("WARMUP", "1") == "1":
        threading.Thread(target=engine.warmup, daemon=True).start()


# ---------------------------------------------------------------- uç noktalar
@app.get("/health")
def health():
    return {
        "ok": True,
        "model": engine.WHISPER_MODEL,
        "language": engine.LANGUAGE,
        "queue": _queue.qsize(),
        "auth": bool(API_KEY),
    }


@app.get("/speakers", dependencies=[Depends(require_key)])
def list_speakers():
    return _all_speakers()


def _process_clips(sid: str, files: list[UploadFile], start_index: int):
    """Yüklenen kısa kayıtları kaydeder ve ses vektörlerini çıkarır."""
    if not files:
        raise HTTPException(400, "En az bir ses kaydı gerekli")
    paths, audios = [], []
    try:
        for i, f in enumerate(files):
            p = _save_upload(f, SPEAKERS_DIR, f"{sid}_{start_index + i:03d}")
            paths.append(p)
            audios.append(engine.load_audio(p))
        vecs, secs = engine.clip_embeddings(audios)
    except Exception as e:  # noqa: BLE001
        for p in paths:
            os.remove(p)
        raise HTTPException(400, f"Ses kaydı işlenemedi: {e}")
    if not vecs:
        for p in paths:
            os.remove(p)
        raise HTTPException(400, "Kayıtlarda konuşma algılanamadı. Mikrofona daha yakın konuşun.")
    return vecs, secs, len(paths)


def _save_vectors(sid: str, vecs) -> None:
    arr = np.asarray(vecs, dtype=np.float32)
    np.save(os.path.join(SPEAKERS_DIR, sid + "_clips.npy"), arr)
    np.save(os.path.join(SPEAKERS_DIR, sid + ".npy"), engine.mean_embedding(arr))


@app.post("/speakers", dependencies=[Depends(require_key)])
def create_speaker(name: str = Form(...), files: list[UploadFile] = File(...)):
    """Yeni kişi tanıtır. Birden fazla kısa cümle kaydı gönderilebilir ('files')."""
    name = name.strip()
    if not name:
        raise HTTPException(400, "İsim boş olamaz")
    if any(s["name"].lower() == name.lower() for s in _all_speakers()):
        raise HTTPException(409, f"'{name}' adında bir kişi zaten var")
    sid = uuid.uuid4().hex[:12]
    vecs, secs, count = _process_clips(sid, files, 0)
    if secs < engine.MIN_TOTAL_SPEECH:
        for fn in os.listdir(SPEAKERS_DIR):
            if fn.startswith(sid):
                os.remove(os.path.join(SPEAKERS_DIR, fn))
        raise HTTPException(
            400, f"Toplam konuşma çok kısa ({secs:.0f} sn). En az {engine.MIN_TOTAL_SPEECH:.0f} sn gerekli."
        )
    _save_vectors(sid, vecs)
    meta = {
        "id": sid,
        "name": name,
        "sample_seconds": round(secs, 1),
        "sample_count": count,
        "created_at": time.time(),
    }
    _write_json(os.path.join(SPEAKERS_DIR, sid + ".json"), meta)
    return meta


@app.post("/speakers/{sid}/samples", dependencies=[Depends(require_key)])
def add_samples(sid: str, files: list[UploadFile] = File(...)):
    """Var olan kişiye yeni ses örnekleri ekler; tanıma doğruluğunu artırır."""
    try:
        meta = _speaker_meta(sid)
    except FileNotFoundError:
        raise HTTPException(404, "Kişi bulunamadı")
    start = meta.get("sample_count", 1)
    vecs, secs, count = _process_clips(sid, files, start)
    clips_path = os.path.join(SPEAKERS_DIR, sid + "_clips.npy")
    old = np.load(clips_path) if os.path.exists(clips_path) else np.load(os.path.join(SPEAKERS_DIR, sid + ".npy"))[None]
    _save_vectors(sid, np.concatenate([old, np.asarray(vecs, dtype=np.float32)]))
    meta["sample_seconds"] = round(meta.get("sample_seconds", 0) + secs, 1)
    meta["sample_count"] = meta.get("sample_count", 1) + count
    _write_json(os.path.join(SPEAKERS_DIR, sid + ".json"), meta)
    return meta


class RenameBody(BaseModel):
    name: str


@app.patch("/speakers/{sid}", dependencies=[Depends(require_key)])
def rename_speaker(sid: str, body: RenameBody):
    try:
        meta = _speaker_meta(sid)
    except FileNotFoundError:
        raise HTTPException(404, "Kişi bulunamadı")
    meta["name"] = body.name.strip() or meta["name"]
    _write_json(os.path.join(SPEAKERS_DIR, sid + ".json"), meta)
    return meta


@app.delete("/speakers/{sid}", dependencies=[Depends(require_key)])
def delete_speaker(sid: str):
    found = False
    for fn in os.listdir(SPEAKERS_DIR):
        if fn.startswith(sid + ".") or fn.startswith(sid + "_"):
            os.remove(os.path.join(SPEAKERS_DIR, fn))
            found = True
    if not found:
        raise HTTPException(404, "Kişi bulunamadı")
    return {"ok": True}


@app.post("/transcriptions", dependencies=[Depends(require_key)])
def create_transcription(file: UploadFile = File(...), title: str = Form("")):
    jid = uuid.uuid4().hex[:12]
    path = _save_upload(file, UPLOADS_DIR, jid)
    job = {
        "id": jid,
        "title": title.strip() or time.strftime("Kayıt %d.%m.%Y %H:%M"),
        "status": "queued",
        "progress": 0.0,
        "stage": "Sırada",
        "created_at": time.time(),
        "audio_path": path,
        "segments": [],
        "speakers": [],
    }
    with _lock:
        _write_json(_job_path(jid), job)
    _queue.put(jid)
    return _summary(job)


@app.get("/transcriptions", dependencies=[Depends(require_key)])
def list_transcriptions():
    jobs = []
    with _lock:
        for fn in os.listdir(JOBS_DIR):
            if fn.endswith(".json"):
                jobs.append(_summary(_read_json(os.path.join(JOBS_DIR, fn))))
    return sorted(jobs, key=lambda j: j["created_at"], reverse=True)


@app.get("/transcriptions/{jid}", dependencies=[Depends(require_key)])
def get_transcription(jid: str):
    job = dict(_get_job(jid))
    job.pop("audio_path", None)
    return job


class RenameLabelBody(BaseModel):
    old: str
    new: str


@app.post("/transcriptions/{jid}/rename", dependencies=[Depends(require_key)])
def rename_label(jid: str, body: RenameLabelBody):
    """Bir kayıttaki konuşmacı etiketini değiştirir (ör. 'Bilinmeyen 1' -> 'Mehmet')."""
    new = body.new.strip()
    if not new:
        raise HTTPException(400, "İsim boş olamaz")
    with _lock:
        job = _get_job(jid)
        for s in job["segments"]:
            if s["speaker"] == body.old:
                s["speaker"] = new
        job["speakers"] = sorted({s["speaker"] for s in job["segments"]})
        _write_json(_job_path(jid), job)
    job = dict(job)
    job.pop("audio_path", None)
    return job


@app.get("/transcriptions/{jid}/text", response_class=PlainTextResponse, dependencies=[Depends(require_key)])
def transcription_text(jid: str):
    job = _get_job(jid)

    def ts(t: float) -> str:
        t = int(t)
        return f"{t // 3600:02d}:{t % 3600 // 60:02d}:{t % 60:02d}"

    lines = [job["title"], ""]
    lines += [f"[{ts(s['start'])}] {s['speaker']}: {s['text']}" for s in job["segments"]]
    return "\n".join(lines)


@app.delete("/transcriptions/{jid}", dependencies=[Depends(require_key)])
def delete_transcription(jid: str):
    job = _get_job(jid)
    if job["status"] == "processing":
        raise HTTPException(409, "İşlenmekte olan kayıt silinemez")
    with _lock:
        try:
            os.remove(job["audio_path"])
        except OSError:
            pass
        os.remove(_job_path(jid))
    return {"ok": True}
