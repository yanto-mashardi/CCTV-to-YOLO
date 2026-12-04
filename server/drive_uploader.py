"""Upload stable SFTP JPEG/PNG files without repeatedly listing Drive."""
import sqlite3
import subprocess
import sys
import time
from pathlib import Path

EXTENSIONS = {".jpg", ".jpeg", ".png"}
STATE = Path("/var/lib/cctv-drive/uploaded.sqlite3")


def candidates(root):
    for path in sorted(root.rglob("*")):
        relative = path.relative_to(root)
        if relative.parts[0] == "alarm" or path.is_symlink() or path.suffix.lower() not in EXTENSIONS:
            continue
        try:
            stat = path.stat()
            if not path.is_file() or time.time() - stat.st_mtime < 2:
                continue
            if path.suffix.lower() in (".jpg", ".jpeg"):
                with path.open("rb") as stream:
                    if stat.st_size < 4 or stream.read(2) != b"\xff\xd8":
                        continue
                    stream.seek(-2, 2)
                    if stream.read() != b"\xff\xd9":
                        continue
            yield path, relative.as_posix(), stat
        except OSError:
            continue


def run(root, folder_id, state=STATE):
    with sqlite3.connect(state) as conn:
        conn.execute("CREATE TABLE IF NOT EXISTS uploaded (path TEXT PRIMARY KEY, size INTEGER, mtime INTEGER)")
        retry_after = {}
        while True:
            for path, relative, stat in candidates(root):
                version = (stat.st_size, stat.st_mtime_ns)
                if conn.execute("SELECT size, mtime FROM uploaded WHERE path=?", (relative,)).fetchone() == version:
                    continue
                if time.monotonic() < retry_after.get(relative, 0):
                    continue
                try:
                    subprocess.run(
                        ["/usr/bin/rclone", "copyto", str(path), "aisdrive:BENGKALIS/" + relative,
                         "--drive-root-folder-id", folder_id, "--retries", "1", "--low-level-retries", "2"],
                        check=True, timeout=120,
                    )
                    current = path.stat()
                except (OSError, subprocess.SubprocessError) as exc:
                    print(f"Retry {relative}: {type(exc).__name__}", flush=True)
                    retry_after[relative] = time.monotonic() + 10
                    continue
                if version == (current.st_size, current.st_mtime_ns):
                    conn.execute("INSERT OR REPLACE INTO uploaded VALUES (?, ?, ?)", (relative, *version))
                    conn.commit()
                    retry_after.pop(relative, None)
                    print(f"Uploaded: {relative}", flush=True)
            time.sleep(1)


if __name__ == "__main__":
    run(Path(sys.argv[1]), sys.argv[2])
