"""Local inference for a regular audio file or AiMouse HID packet stream."""
import json
import os
import sys
from pathlib import Path

# Prefer interactive pointer/UI work over this short-lived inference process.
if sys.platform == "darwin":
    try:
        os.nice(5)
    except OSError:
        pass

import numpy as np
from mlx_audio.stt import load
from mouse_audio import decode_packets


def load_input(path: Path):
    if path.suffix.lower() != ".hid":
        return str(path)
    data = path.read_bytes()
    if not data or len(data) % 121:
        raise ValueError("Invalid AiMouse packet stream")
    packets = [data[i:i + 121] for i in range(0, len(data), 121)]
    pcm = decode_packets(packets)
    return np.frombuffer(pcm, dtype="<i2").astype(np.float32) / 32768.0


def main():
    audio = load_input(Path(sys.argv[1]))
    model_dir = Path(__file__).resolve().parent / "models" / "Qwen3-ASR-0.6B-8bit"
    model = load(str(model_dir))
    result = model.generate(audio, language="Chinese")
    fd = os.open(sys.argv[2], os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as output:
            output.write(json.dumps({"text": result.text}, ensure_ascii=False))
    except BaseException:
        try:
            os.close(fd)
        except OSError:
            pass
        raise


if __name__ == "__main__":
    main()
