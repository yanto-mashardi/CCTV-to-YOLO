"""Background CPU inference for SFTP snapshots; emits the local application's CSV schema."""
import argparse
import csv
import hashlib
import io
import json
import os
import time
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

from PIL import Image
from drive_uploader import candidates

CLASSES = {2: "mobil", 3: "motor"}
MODELS = ("yolo11n.pt", "yolo11s.pt", "yolo11m.pt", "yolov8n.pt", "yolov8s.pt", "yolov8m.pt")
FIELDS = ["waktu_proses_wib", "file", "jumlah_mobil", "jumlah_motor", "deteksi_json",
          "total_deteksi_mobil", "total_deteksi_motor", "file_hasil", "model", "device",
          "confidence", "input_size", "waktu_inferensi_ms", "nama_snapshot",
          "path_relatif_snapshot", "sha256_snapshot", "ukuran_snapshot_byte"]


def restore(csv_path):
    seen = set()
    cars = motors = 0
    if not csv_path.exists():
        return seen, cars, motors
    # Repair a partial final write after abrupt termination. Complete rows end in a newline.
    with csv_path.open("r+b") as stream:
        data = stream.read()
        if data and not data.endswith(b"\n"):
            stream.truncate(data.rfind(b"\n") + 1)
    if not csv_path.stat().st_size:
        return seen, cars, motors
    with csv_path.open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream)
        if reader.fieldnames != FIELDS:
            raise ValueError("Existing CSV has a different schema")
        for row in reader:
            seen.add((row["path_relatif_snapshot"], row["sha256_snapshot"]))
            cars = int(row["total_deteksi_mobil"])
            motors = int(row["total_deteksi_motor"])
    return seen, cars, motors


def read_image(path):
    before = path.stat()
    data = path.read_bytes()
    with Image.open(io.BytesIO(data)) as image:
        frame = image.convert("RGB")
    after = path.stat()
    if (before.st_size, before.st_mtime_ns) != (after.st_size, after.st_mtime_ns):
        raise ValueError("File still changing")
    return frame, hashlib.sha256(data).hexdigest(), (after.st_size, after.st_mtime_ns)


def run(source, csv_path, model_name, confidence, size, threads, once=False):
    import torch
    from ultralytics import YOLO
    torch.set_num_threads(threads)
    torch.set_num_interop_threads(1)
    model = YOLO(model_name)
    csv_path.parent.mkdir(parents=True, exist_ok=True)
    seen, cars, motors = restore(csv_path)
    versions = {}
    new_file = not csv_path.exists() or csv_path.stat().st_size == 0
    with csv_path.open("a", encoding="utf-8-sig", newline="") as stream:
        writer = csv.writer(stream)
        if new_file:
            writer.writerow(FIELDS)
            stream.flush()
        print(f"Ready: {model_name} CPU, {threads} thread(s); CSV {csv_path}", flush=True)
        while True:
            for path, relative, stat in candidates(source):
                version = (stat.st_size, stat.st_mtime_ns)
                if versions.get(relative) == version:
                    continue
                try:
                    frame, digest, version = read_image(path)
                except (OSError, ValueError):
                    continue
                if (relative, digest) in seen:
                    versions[relative] = version
                    continue
                started = time.perf_counter()
                result = model.predict(frame, classes=list(CLASSES), conf=confidence, imgsz=size, device="cpu", verbose=False)[0]
                elapsed_ms = (time.perf_counter() - started) * 1000
                detections = []
                counts = {"mobil": 0, "motor": 0}
                for cls, conf, xy in zip(result.boxes.cls.tolist(), result.boxes.conf.tolist(), result.boxes.xyxy.tolist()):
                    name = CLASSES[int(cls)]
                    counts[name] += 1
                    detections.append({"kelas": name, "confidence": round(conf, 4), "xyxy": [round(x, 2) for x in xy]})
                cars += counts["mobil"]
                motors += counts["motor"]
                writer.writerow([datetime.now(ZoneInfo("Asia/Jakarta")).isoformat(), str(path), counts["mobil"],
                                 counts["motor"], json.dumps(detections), cars, motors, "", model_name, "cpu",
                                 confidence, size, round(elapsed_ms, 2), path.name, relative, digest, version[0]])
                stream.flush()
                os.fsync(stream.fileno())
                seen.add((relative, digest))
                versions[relative] = version
            if once:
                return
            time.sleep(1)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--model", choices=MODELS, default="yolo11n.pt")
    parser.add_argument("--confidence", type=float, default=.35)
    parser.add_argument("--size", type=int, choices=(320,480,640,960), default=640)
    parser.add_argument("--threads", type=int, default=1)
    parser.add_argument("--once", action="store_true")
    args = parser.parse_args()
    if not args.source.is_dir() or not 0 < args.confidence <= 1 or not 1 <= args.threads <= 4:
        parser.error("Invalid source, confidence, or threads")
    name = f"snapshot_vps_{Path(args.model).stem}_conf{args.confidence}_size{args.size}_t{args.threads}.csv"
    run(args.source, args.output / name, args.model, args.confidence, args.size, args.threads, args.once)


if __name__ == "__main__":
    main()
