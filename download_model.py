"""Download a pinned MLX model snapshot from ModelScope, validating SHA-256."""
import hashlib
import json
import os
from pathlib import Path
import urllib.parse
import urllib.request

ROOT = Path(__file__).resolve().parent
MODEL = ROOT / "models" / "Qwen3-ASR-0.6B-8bit"
BASE = "https://modelscope.cn/api/v1/models/mlx-community/Qwen3-ASR-0.6B-8bit/repo?"
manifest = json.loads((ROOT / "model-manifest.json").read_text())
MODEL.mkdir(parents=True, exist_ok=True)

def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(8 * 1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()

for item in manifest["files"]:
    dest = MODEL / item["Path"]
    if dest.is_file() and dest.stat().st_size == item["Size"] and digest(dest) == item["Sha256"]:
        print(f"已校验: {dest.name}", flush=True)
        continue
    params = urllib.parse.urlencode({"Revision": manifest["revision"], "FilePath": item["Path"]})
    tmp = dest.with_suffix(dest.suffix + ".part")
    print(f"从魔搭下载: {dest.name} ({item['Size'] / 1024 / 1024:.1f} MiB)", flush=True)
    dest.parent.mkdir(parents=True, exist_ok=True)
    with urllib.request.urlopen(BASE + params, timeout=60) as response, tmp.open("wb") as output:
        while True:
            block = response.read(1024 * 1024)
            if not block: break
            output.write(block)
    if tmp.stat().st_size != item["Size"] or digest(tmp) != item["Sha256"]:
        raise RuntimeError(f"文件校验失败: {tmp}")
    os.replace(tmp, dest)
print("模型已准备好。", flush=True)
