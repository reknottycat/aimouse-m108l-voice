#!/bin/bash
cd "$(dirname "$0")" || exit 1
set -e
trap 'echo; echo "安装未完成，请查看上方错误；网络恢复后可以重新运行。"; read -r -p "按回车关闭…"' ERR
printf '将安装 Python 依赖并从魔搭下载本地语音模型，需要联网和数 GB 可用空间。\n'
if [ ! -x .venv/bin/python ]; then
  bundled="$HOME/.cache/codex-runtimes/codex-primary-runtime/dependencies/python/bin/python3.12"
  if [ -x "$bundled" ]; then py="$bundled"
  elif command -v python3.12 >/dev/null; then py="$(command -v python3.12)"
  else echo '请先安装 Python 3.12，然后重新运行。'; exit 1; fi
  "$py" -m venv .venv
fi
.venv/bin/python -m pip install --index-url https://mirrors.aliyun.com/pypi/simple/ 'mlx-audio==0.6.4'
.venv/bin/python download_model.py
./build.sh
echo '安装完成。请打开“轻声输入.app”。'
read -r -p '按回车关闭…'
