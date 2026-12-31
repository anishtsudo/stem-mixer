"""Stem Mixer: split a song into vocals, drums, bass and everything else, locally.

Serves the page in static/ and runs Demucs in a background thread.
Only listens on this computer (127.0.0.1).

The Mac app starts this with --app. To use a normal browser instead, run it
without arguments and open the address it prints.
"""
import fcntl
import json
import os
import queue
import re
import shutil
import subprocess
import sys
import threading
import time
import traceback
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parent
DATA = Path(os.environ.get("STEM_MIXER_DATA", ROOT))
SONGS = DATA / "songs"
WORK = SONGS / ".work"
MODELS = DATA / "models"

# These must be set before Demucs is imported. Keeping the model in the data
# folder means deleting that folder removes everything.
os.environ["HF_HOME"] = str(MODELS / "hf")
os.environ["TORCH_HOME"] = str(MODELS / "torch")
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
HAS_MODEL = any(MODELS.glob("hf/hub/**/*.safetensors"))
if HAS_MODEL:
    os.environ["HF_HUB_OFFLINE"] = "1"  # already downloaded, so never go online

PORT = int(os.environ.get("PORT", "8765"))  # 0 picks any free port
STEMS = ("vocals", "drums", "bass", "other")
SAMPLE_RATE = 44100
STEM_BITRATE = 256_000
MAX_UPLOAD = 300 * 1024 * 1024
MAX_MINUTES = 15  # the browser holds all four parts in memory while playing
MIN_FREE = 1024 ** 3
ID_RE = re.compile(r"[0-9a-f]{12}")


class UserError(Exception):
    """A problem worth explaining to the person using the app."""


class Cancelled(Exception):
    pass


jobs: dict[str, dict] = {}
jobs_lock = threading.Lock()
job_queue: "queue.Queue[str]" = queue.Queue()


# ---------- audio ----------

def load_audio(path: Path, work: Path):
    """Decode any format macOS can read into a (2, samples) float tensor."""
    import soundfile
    import torch

    wav = work / "input.wav"
    converted = subprocess.run(
        ["afconvert", "-f", "WAVE", "-d", f"LEF32@{SAMPLE_RATE}", str(path), str(wav)],
        capture_output=True,
    )
    try:
        data, rate = soundfile.read(
            wav if converted.returncode == 0 else path, dtype="float32", always_2d=True
        )
    except Exception:
        raise UserError("This file couldn't be read as audio. Try an MP3, M4A, WAV or FLAC.")
    finally:
        wav.unlink(missing_ok=True)

    audio = torch.from_numpy(data.T.copy())
    if audio.shape[-1] < rate:
        raise UserError("This file has less than a second of audio in it.")
    if audio.shape[-1] > MAX_MINUTES * 60 * rate:
        raise UserError(f"This is longer than {MAX_MINUTES} minutes. Try a shorter file.")
    if rate != SAMPLE_RATE:
        import julius
        audio = julius.resample_frac(audio, rate, SAMPLE_RATE)
    return audio.repeat(2, 1) if audio.shape[0] == 1 else audio[:2]


class Separator:
    """Loads Demucs the first time it is needed, then keeps it ready."""

    def __init__(self):
        self.model = None

    def split(self, audio, on_progress):
        import torch
        from demucs.apply import apply_model
        from demucs.pretrained import get_model

        if self.model is None:
            self.model = get_model("htdemucs")
        device = "mps" if torch.backends.mps.is_available() else "cpu"

        mono = audio.mean(0)
        mean, std = mono.mean(), mono.std()
        if std < 1e-6:
            raise UserError("This file is silent.")

        def callback(info):
            if info.get("state") == "end":
                on_progress(info["segment_offset"] / audio.shape[-1])

        with torch.no_grad():
            parts = apply_model(
                self.model, ((audio - mean) / std)[None],
                device=device, shifts=0, split=True, overlap=0.25, callback=callback,
            )[0]
        if device == "mps":
            torch.mps.empty_cache()
        return dict(zip(self.model.sources, parts * std + mean))


def save_stem(audio, path: Path):
    import soundfile

    wav = path.with_suffix(".wav")
    soundfile.write(wav, audio.T.numpy(), SAMPLE_RATE, subtype="FLOAT")
    try:
        subprocess.run(
            ["afconvert", "-f", "m4af", "-d", "aac", "-b", str(STEM_BITRATE), str(wav), str(path)],
            check=True, capture_output=True,
        )
    finally:
        wav.unlink(missing_ok=True)


# ---------- background worker ----------

def set_job(job_id, **changes):
    with jobs_lock:
        job = jobs.get(job_id)
        if job is None:
            raise Cancelled
        job.update(changes)


def process(job_id, separator):
    work = WORK / job_id
    with jobs_lock:
        job = jobs.get(job_id)
        upload = work / job["upload"] if job else None
    if job is None:
        raise Cancelled

    started = time.time()
    set_job(job_id, status="working", stage="Reading the file", progress=0.0)
    audio = load_audio(upload, work)
    upload.unlink()

    first_time = separator.model is None and not HAS_MODEL
    set_job(job_id, progress=0.02,
            stage="Downloading the model, first time only" if first_time else "Separating")
    parts = separator.split(
        audio, lambda p: set_job(job_id, stage="Separating", progress=round(0.02 + 0.9 * p, 3))
    )

    set_job(job_id, stage="Saving", progress=0.94)
    for name in STEMS:
        save_stem(parts[name], work / f"{name}.m4a")

    meta = {
        "id": job_id,
        "title": job["title"],
        "seconds": round(audio.shape[-1] / SAMPLE_RATE, 2),
        "added": time.time(),
    }
    (work / "meta.json").write_text(json.dumps(meta))
    with jobs_lock:
        if jobs.pop(job_id, None) is None:
            raise Cancelled
        work.rename(SONGS / job_id)
    print(f"Split {meta['seconds']:.0f}s of audio in {time.time() - started:.1f}s", file=sys.stderr, flush=True)


def worker():
    separator = Separator()
    while True:
        job_id = job_queue.get()
        try:
            process(job_id, separator)
        except Cancelled:
            shutil.rmtree(WORK / job_id, ignore_errors=True)
        except Exception as exc:
            shutil.rmtree(WORK / job_id, ignore_errors=True)
            if isinstance(exc, UserError):
                message = str(exc)
            else:
                traceback.print_exc()
                message = "Something went wrong while splitting this song. Try adding it again."
            with jobs_lock:
                if job_id in jobs:
                    jobs[job_id].update(status="error", error=message)


# ---------- library ----------

def folder_size(path: Path) -> int:
    return sum(f.stat().st_size for f in path.iterdir() if f.is_file())


def library():
    songs = []
    for meta_file in SONGS.glob("*/meta.json"):
        try:
            songs.append({**json.loads(meta_file.read_text()), "bytes": folder_size(meta_file.parent)})
        except (OSError, ValueError):
            continue
    songs.sort(key=lambda s: s["added"], reverse=True)
    with jobs_lock:
        active = [{k: v for k, v in j.items() if k != "upload"} for j in jobs.values()]
    return {
        "songs": songs,
        "jobs": active,
        "usedBytes": sum(s["bytes"] for s in songs),
        "freeBytes": shutil.disk_usage(SONGS).free,
        "maxUpload": MAX_UPLOAD,
        "minFree": MIN_FREE,
    }


# ---------- web server ----------

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass

    def reply(self, status, body: bytes = b"", kind="application/json", cache="no-store"):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", cache)
        self.send_header("X-Content-Type-Options", "nosniff")
        if status >= 400:
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()
        self.wfile.write(body)

    def reply_json(self, data, status=200):
        self.reply(status, json.dumps(data).encode())

    def fail(self, status, message):
        self.reply_json({"error": message}, status)

    def is_local(self):
        """Stop other websites from reaching this server through the browser."""
        hosts = {f"localhost:{PORT}", f"127.0.0.1:{PORT}"}
        origin = self.headers.get("Origin")
        if self.headers.get("Host") in hosts and (
            origin is None or origin in {f"http://{h}" for h in hosts}
        ):
            return True
        self.fail(403, "Not allowed")
        return False

    def do_GET(self):
        if not self.is_local():
            return
        path = self.path.split("?")[0]
        if path == "/":
            return self.reply(200, (ROOT / "static/index.html").read_bytes(), "text/html; charset=utf-8")
        if path == "/api/songs":
            return self.reply_json(library())
        match = re.fullmatch(r"/songs/([0-9a-f]{12})/(vocals|drums|bass|other)\.m4a", path)
        if match:
            file = SONGS / match[1] / f"{match[2]}.m4a"
            if file.is_file():
                return self.reply(200, file.read_bytes(), "audio/mp4")
        self.fail(404, "Not found")

    def do_POST(self):
        if not self.is_local():
            return
        if self.path != "/api/songs":
            return self.fail(404, "Not found")
        try:
            length = int(self.headers.get("Content-Length", ""))
        except ValueError:
            return self.fail(411, "Missing file size")
        if length <= 0:
            return self.fail(400, "That file is empty.")
        if length > MAX_UPLOAD:
            return self.fail(413, "That file is over 300 MB.")
        if shutil.disk_usage(SONGS).free < MIN_FREE + length:
            return self.fail(507, "Your Mac has less than 1 GB free. Clear some space first.")

        name = Path(unquote(self.headers.get("X-Filename", ""))).name or "Untitled"
        suffix = re.sub(r"[^a-z0-9.]", "", Path(name).suffix.lower())[:8]
        job_id = uuid.uuid4().hex[:12]
        work = WORK / job_id
        work.mkdir(parents=True)
        upload = work / f"upload{suffix}"
        remaining = length
        try:
            with upload.open("wb") as out:
                while remaining:
                    chunk = self.rfile.read(min(remaining, 1 << 20))
                    if not chunk:
                        raise ConnectionError("upload stopped early")
                    out.write(chunk)
                    remaining -= len(chunk)
        except OSError:
            shutil.rmtree(work, ignore_errors=True)
            self.close_connection = True
            return
        with jobs_lock:
            jobs[job_id] = {
                "id": job_id, "title": Path(name).stem[:200], "status": "queued",
                "stage": "Waiting", "progress": 0.0, "error": None, "upload": upload.name,
            }
        job_queue.put(job_id)
        self.reply_json({"id": job_id}, 201)

    def do_DELETE(self):
        if not self.is_local():
            return
        song_id = self.path.removeprefix("/api/songs/")
        if not ID_RE.fullmatch(song_id):
            return self.fail(404, "Not found")
        with jobs_lock:
            was_job = jobs.pop(song_id, None) is not None  # the worker notices and cleans up
        folder = SONGS / song_id
        if folder.is_dir():
            shutil.rmtree(folder)
        elif not was_job:
            return self.fail(404, "Not found")
        self.reply_json({"ok": True})


def lock_data_folder():
    """Two copies sharing one folder would delete each other's unfinished work."""
    lock = (DATA / ".lock").open("w")
    for _ in range(20):  # a copy that is still quitting gets a few seconds
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return lock
        except OSError:
            time.sleep(0.25)
    return None


def quit_with_app():
    """The app holds our input open, so it ending means the app is gone."""
    sys.stdin.buffer.read()
    os._exit(0)


def main():
    global PORT
    in_app = "--app" in sys.argv
    DATA.mkdir(parents=True, exist_ok=True)
    lock = lock_data_folder()
    if lock is None:
        print("FAILED Stem Mixer is already open.", flush=True)
        sys.exit(1)
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    PORT = server.server_port
    SONGS.mkdir(exist_ok=True)
    shutil.rmtree(WORK, ignore_errors=True)  # half-finished work from a previous run
    WORK.mkdir()
    threading.Thread(target=worker, daemon=True).start()
    if in_app:
        threading.Thread(target=quit_with_app, daemon=True).start()
        print(f"READY {PORT}", flush=True)
    else:
        print(f"Stem Mixer is running at http://localhost:{PORT}  (press Control-C to stop)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")


if __name__ == "__main__":
    main()
