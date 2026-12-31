#!/bin/bash
# Started by the Mac app: launch.sh <code folder> <data folder>
# Installs Demucs into the data folder the first time, then becomes the server.
# The app reads output lines starting with STATUS, FAILED or READY.
code="$1"
data="$2"
log="$data/log.txt"
venv="$data/venv"

mkdir -p "$data" && cd "$data" || { echo "FAILED Can't create $data"; exit 1; }
: > "$log"

fail() { echo "FAILED $1"; exit 1; }

# Runs a slow step so that quitting the app also stops it.
run() {
  "$@" >> "$log" 2>&1 &
  local child=$!
  trap 'kill $child 2>/dev/null; exit 1' TERM
  wait $child
  local result=$?
  trap - TERM
  return $result
}

find_python() {
  local p
  for p in /opt/homebrew/bin/python3 /usr/local/bin/python3 \
           /Library/Frameworks/Python.framework/Versions/Current/bin/python3 \
           /opt/homebrew/Caskroom/miniconda/base/bin/python3 \
           "$HOME/miniconda3/bin/python3" "$HOME/anaconda3/bin/python3"; do
    if [ -x "$p" ] && "$p" -c 'import sys; sys.exit(not (3, 12) <= sys.version_info[:2] <= (3, 14))' 2>/dev/null; then
      echo "$p"
      return
    fi
  done
  return 1
}

# installed.txt is only written after a complete install, so a half-finished
# or outdated one is redone.
if ! cmp -s "$code/requirements.txt" "$venv/installed.txt" || ! "$venv/bin/python" -c "" 2>/dev/null; then
  [ "$(df -k "$data" | awk 'END {print $4}')" -gt 2500000 ] || fail "Setup needs about 2.5 GB of free space. Clear some and open Stem Mixer again."
  python="$(find_python)" || fail "Stem Mixer needs Python 3.12, 3.13 or 3.14. Install it from python.org, then open Stem Mixer again."
  echo "STATUS Setting up for the first time. This downloads about 150 MB."
  rm -rf "$venv"
  run "$python" -m venv "$venv" || fail "Setup couldn't finish. Details are in $log"
  run "$venv/bin/python" -m pip install --no-cache-dir --disable-pip-version-check -r "$code/requirements.txt" \
    || fail "Setup couldn't finish. Check your internet connection and open Stem Mixer again."
  cp "$code/requirements.txt" "$venv/installed.txt"
fi

export STEM_MIXER_DATA="$data" PORT=0 PYTHONDONTWRITEBYTECODE=1
exec "$venv/bin/python" "$code/server.py" --app 2>> "$log"
