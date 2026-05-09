import base64
import glob
import json
import os
import subprocess
import threading
import time
import uuid
from functools import wraps

from flask import Flask, jsonify, render_template, request, send_file
from werkzeug.middleware.proxy_fix import ProxyFix

app = Flask(__name__)
app.wsgi_app = ProxyFix(app.wsgi_app, x_for=1, x_proto=1, x_host=1)

DOWNLOAD_DIR = os.path.join(os.path.dirname(__file__), "downloads")
os.makedirs(DOWNLOAD_DIR, exist_ok=True)

jobs = {}
jobs_lock = threading.Lock()
max_parallel_downloads = max(int(os.environ.get("MAX_CONCURRENT_DOWNLOADS", "2")), 1)
download_slots = threading.BoundedSemaphore(max_parallel_downloads)
job_ttl_seconds = max(int(os.environ.get("JOB_TTL_SECONDS", "3600")), 60)
cleanup_interval_seconds = max(int(os.environ.get("CLEANUP_INTERVAL_SECONDS", "300")), 30)

auth_user = os.environ.get("RECLIP_USER", "").strip()
auth_password = os.environ.get("RECLIP_PASSWORD", "").strip()
auth_enabled = bool(auth_user and auth_password)
cleanup_started = False


def parse_basic_auth(header_value):
    if not header_value or not header_value.startswith("Basic "):
        return None, None
    token = header_value.split(" ", 1)[1].strip()
    try:
        decoded = base64.b64decode(token).decode("utf-8")
    except Exception:
        return None, None
    if ":" not in decoded:
        return None, None
    return decoded.split(":", 1)


def unauthorized_response():
    response = jsonify({"error": "Unauthorized"})
    response.status_code = 401
    response.headers["WWW-Authenticate"] = 'Basic realm="ReClip Pro"'
    return response


def require_api_auth(fn):
    @wraps(fn)
    def wrapped(*args, **kwargs):
        if not auth_enabled:
            return fn(*args, **kwargs)
        username, password = parse_basic_auth(request.headers.get("Authorization"))
        if username != auth_user or password != auth_password:
            return unauthorized_response()
        return fn(*args, **kwargs)

    return wrapped


def safe_job_error(stderr_text):
    line = (stderr_text or "").strip().split("\n")[-1].strip()
    if not line:
        return "Download failed"
    return line[:180]


def cleanup_jobs_forever():
    while True:
        now = time.time()
        stale_job_ids = []
        with jobs_lock:
            for job_id, job in list(jobs.items()):
                created_at = job.get("created_at", now)
                if now - created_at > job_ttl_seconds:
                    stale_job_ids.append(job_id)

            for job_id in stale_job_ids:
                job = jobs.pop(job_id, None)
                if not job:
                    continue
                file_path = job.get("file")
                if file_path and os.path.exists(file_path):
                    try:
                        os.remove(file_path)
                    except OSError:
                        pass

        for file_path in glob.glob(os.path.join(DOWNLOAD_DIR, "*")):
            try:
                if now - os.path.getmtime(file_path) > job_ttl_seconds:
                    os.remove(file_path)
            except OSError:
                pass

        time.sleep(cleanup_interval_seconds)


def ensure_cleanup_started():
    global cleanup_started
    if cleanup_started:
        return
    cleanup_thread = threading.Thread(target=cleanup_jobs_forever, daemon=True)
    cleanup_thread.start()
    cleanup_started = True


def run_download(job_id, url, format_choice, format_id):
    with download_slots:
        out_template = os.path.join(DOWNLOAD_DIR, f"{job_id}.%(ext)s")
        cmd = ["yt-dlp", "--no-playlist", "-o", out_template]

        if format_choice == "audio":
            cmd += ["-x", "--audio-format", "mp3"]
        elif format_id:
            cmd += ["-f", f"{format_id}+bestaudio/best", "--merge-output-format", "mp4"]
        else:
            cmd += ["-f", "bestvideo+bestaudio/best", "--merge-output-format", "mp4"]

        cmd.append(url)

        try:
            result = subprocess.run(cmd, capture_output=True, text=True, timeout=300)
            if result.returncode != 0:
                with jobs_lock:
                    job = jobs.get(job_id)
                    if job:
                        job["status"] = "error"
                        job["error"] = safe_job_error(result.stderr)
                return

            files = glob.glob(os.path.join(DOWNLOAD_DIR, f"{job_id}.*"))
            if not files:
                with jobs_lock:
                    job = jobs.get(job_id)
                    if job:
                        job["status"] = "error"
                        job["error"] = "Download completed but no file was found"
                return

            if format_choice == "audio":
                target = [f for f in files if f.endswith(".mp3")]
                chosen = target[0] if target else files[0]
            else:
                target = [f for f in files if f.endswith(".mp4")]
                chosen = target[0] if target else files[0]

            for file_path in files:
                if file_path != chosen:
                    try:
                        os.remove(file_path)
                    except OSError:
                        pass

            with jobs_lock:
                job = jobs.get(job_id)
                if not job:
                    return
                job["status"] = "done"
                job["file"] = chosen
                ext = os.path.splitext(chosen)[1]
                title = job.get("title", "").strip()
                if title:
                    safe_title = "".join(c for c in title if c not in r'\/:*?"<>|').strip()[:80].strip()
                    job["filename"] = f"{safe_title}{ext}" if safe_title else os.path.basename(chosen)
                else:
                    job["filename"] = os.path.basename(chosen)
        except subprocess.TimeoutExpired:
            with jobs_lock:
                job = jobs.get(job_id)
                if job:
                    job["status"] = "error"
                    job["error"] = "Download timed out (5 min limit)"
        except Exception:
            with jobs_lock:
                job = jobs.get(job_id)
                if job:
                    job["status"] = "error"
                    job["error"] = "Unexpected server error during download"


@app.route("/")
def index():
    return render_template("index.html")


@app.route("/api/info", methods=["POST"])
@require_api_auth
def get_info():
    data = request.get_json(silent=True) or {}
    url = data.get("url", "").strip()
    if not url:
        return jsonify({"error": "No URL provided"}), 400

    cmd = ["yt-dlp", "--no-playlist", "-j", url]
    try:
        result = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
        if result.returncode != 0:
            return jsonify({"error": safe_job_error(result.stderr)}), 400

        info = json.loads(result.stdout)

        # Build quality options — keep best format per resolution
        best_by_height = {}
        for f in info.get("formats", []):
            height = f.get("height")
            if height and f.get("vcodec", "none") != "none":
                tbr = f.get("tbr") or 0
                if height not in best_by_height or tbr > (best_by_height[height].get("tbr") or 0):
                    best_by_height[height] = f

        formats = []
        for height, f in best_by_height.items():
            formats.append({
                "id": f["format_id"],
                "label": f"{height}p",
                "height": height,
            })
        formats.sort(key=lambda x: x["height"], reverse=True)

        return jsonify({
            "title": info.get("title", ""),
            "thumbnail": info.get("thumbnail", ""),
            "duration": info.get("duration"),
            "uploader": info.get("uploader", ""),
            "formats": formats,
        })
    except subprocess.TimeoutExpired:
        return jsonify({"error": "Timed out fetching video info"}), 400
    except Exception:
        return jsonify({"error": "Failed to fetch video info"}), 400


@app.route("/api/download", methods=["POST"])
@require_api_auth
def start_download():
    data = request.get_json(silent=True) or {}
    url = data.get("url", "").strip()
    format_choice = data.get("format", "video")
    format_id = data.get("format_id") or None
    title = data.get("title", "")

    if not url:
        return jsonify({"error": "No URL provided"}), 400
    if format_choice not in {"video", "audio"}:
        return jsonify({"error": "Invalid format"}), 400

    job_id = uuid.uuid4().hex[:10]
    with jobs_lock:
        jobs[job_id] = {
            "status": "downloading",
            "url": url,
            "title": title,
            "created_at": time.time(),
        }

    thread = threading.Thread(target=run_download, args=(job_id, url, format_choice, format_id))
    thread.daemon = True
    thread.start()

    return jsonify({"job_id": job_id})


@app.route("/api/status/<job_id>")
@require_api_auth
def check_status(job_id):
    with jobs_lock:
        job = jobs.get(job_id)
    if not job:
        return jsonify({"error": "Job not found"}), 404
    return jsonify({
        "status": job["status"],
        "error": job.get("error"),
        "filename": job.get("filename"),
    })


@app.route("/api/file/<job_id>")
@require_api_auth
def download_file(job_id):
    with jobs_lock:
        job = jobs.get(job_id)
    if not job or job["status"] != "done":
        return jsonify({"error": "File not ready"}), 404
    if not os.path.exists(job["file"]):
        return jsonify({"error": "File expired or missing"}), 404
    return send_file(job["file"], as_attachment=True, download_name=job.get("filename", "download.bin"))


if __name__ == "__main__":
    ensure_cleanup_started()
    port = int(os.environ.get("PORT", 8899))
    host = os.environ.get("HOST", "127.0.0.1")
    app.run(host=host, port=port)
else:
    ensure_cleanup_started()
