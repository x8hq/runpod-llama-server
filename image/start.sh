#!/bin/bash
set -euo pipefail

export HF_HUB_DISABLE_PROGRESS_BARS=1
export HF_HUB_DISABLE_UPDATE_CHECK=1
export HF_XET_HIGH_PERFORMANCE="${HF_XET_HIGH_PERFORMANCE:-1}"
export NO_COLOR=1
unset LLAMA_ARG_HOST LLAMA_ARG_PORT

LOG_AWK=/log.awk
MODEL_ENV=/model.env

_00001_log() {
  printf '%-6s %-6s %s\n' "$1" pod "$2"
}

_00002_hf_download() {
  local log_pid code=0
  exec 3> >(exec mawk -W interactive -v src=hf -f "$LOG_AWK")
  log_pid=$!
  hf download "$@" 2>&3 >/dev/null 3>&- &
  download_pid=$!
  exec 3>&-
  wait "$download_pid" || code=$?
  download_pid=""
  wait "$log_pid" || true
  return "$code"
}

_00003_download_model() {
  local started include
  model_dir="${MODEL_DIR:-}"
  model_dir="${model_dir%/}"
  if [ -n "$model_dir" ] && [ "$model_dir" != . ]; then
    include="$model_dir/*"
    model_dir="/models/$model_dir"
  elif [ -n "${MODEL_FILE:-}" ]; then
    include="$(sed -E 's/-[0-9]{5}-of-/-*-of-/' <<< "$MODEL_FILE")"
    model_dir=/models
  else
    _00001_log ERROR "model: set MODEL_FILE when MODEL_DIR is empty"
    exit 1
  fi
  _00001_log INFO "model: $MODEL_REPO/$include"
  started=$(date +%s)
  _00002_hf_download "$MODEL_REPO" --revision "${MODEL_REVISION:-main}" --include "$include" --local-dir /models || {
    _00001_log ERROR "model: download failed"
    exit 1
  }
  _00005_pick_model_file
  _00001_log INFO "model: $(du -sh "$model_dir" | cut -f1) downloaded in $(( $(date +%s) - started ))s"
}

_00004_download_mmproj() {
  [ -n "${MMPROJ_REPO:-}" ] || return 0
  local file="${MMPROJ_FILE:-mmproj-BF16.gguf}"
  _00001_log INFO "vision: $MMPROJ_REPO/$file"
  _00002_hf_download "$MMPROJ_REPO" "$file" --revision "${MMPROJ_REVISION:-main}" --local-dir /models/mmproj || {
    _00001_log ERROR "vision: download failed"
    exit 1
  }
  mmproj_args=(--mmproj "/models/mmproj/$file")
}

_00005_pick_model_file() {
  local files missing="no .gguf file found"
  files=("$model_dir"/*.gguf)
  model="${files[0]}"
  if [ -n "${MODEL_FILE:-}" ]; then
    model="$model_dir/$MODEL_FILE"
    missing="$MODEL_FILE not found"
  fi
  [ -f "$model" ] || {
    _00001_log ERROR "model: $missing, check MODEL_REPO, MODEL_DIR and MODEL_FILE"
    exit 1
  }
}

_00006_require_api_key() {
  local reason=""
  case "${LLAMA_API_KEY:-}" in
    "") reason="is not set" ;;
    *[[:space:]]* | *[\"\',{}]*) reason="has a space, quote, comma or brace" ;;
    *) [ "${#LLAMA_API_KEY}" -ge 16 ] || reason="is shorter than 16 characters" ;;
  esac
  [ -n "$reason" ] || return 0
  _00001_log ERROR "server: LLAMA_API_KEY $reason, refusing to start without safe authentication"
  exit 1
}

_00007_default_listen() {
  case " $* " in
    *" --host "*) ;;
    *) listen_args+=(--host 0.0.0.0) ;;
  esac
  case " $* " in
    *" --port "*) ;;
    *) listen_args+=(--port 8080) ;;
  esac
}

_00008_run_server() {
  local log_pid server_pid signalled code
  exec 3> >(exec mawk -W interactive -v src=llama -f "$LOG_AWK")
  log_pid=$!
  /app/llama-server -m "$model" "${mmproj_args[@]}" "${listen_args[@]}" "$@" >&3 2>&1 3>&- &
  server_pid=$!
  trap 'signalled=1; kill -TERM "$server_pid" 2>/dev/null || true' TERM INT
  exec 3>&-
  while :; do
    signalled=0
    code=0
    wait "$server_pid" || code=$?
    [ "$signalled" = 1 ] || break
  done
  wait "$log_pid" || true
  exit "$code"
}

_00009_load_model_defaults() {
  local line key own_model="${MODEL_REPO+set}" own_mmproj="${MMPROJ_REPO+set}"
  while IFS= read -r line || [ -n "$line" ]; do
    key="${line%%=*}"
    case "$key" in
      "") continue ;;
      MODEL_REVISION) [ -z "$own_model" ] || continue ;;
      MMPROJ_REVISION) [ -z "$own_mmproj" ] || continue ;;
    esac
    [ -n "${!key+set}" ] || export "$key=${line#*=}"
  done < "$MODEL_ENV"
}

_00010_read_start_args() {
  local parsed
  parsed="$(xargs -r printf '%s\n' <<< "${START_ARGS:-}" 2>/dev/null)" || {
    _00001_log ERROR "server: START_ARGS has an unmatched quote"
    exit 1
  }
  [ -z "$parsed" ] || mapfile -t start_args <<< "$parsed"
}

_00011_stop_early() {
  [ -z "$download_pid" ] || kill -TERM "$download_pid" 2>/dev/null || true
  _00001_log INFO "pod: stopped before the server started"
  exit 143
}

download_pid=""
trap _00011_stop_early TERM INT
mmproj_args=()
listen_args=()
start_args=()
_00006_require_api_key
_00009_load_model_defaults
if [ "$#" -eq 0 ]; then
  _00010_read_start_args
  set -- "${start_args[@]}"
fi
_00007_default_listen "$@"
_00003_download_model
_00004_download_mmproj
_00001_log INFO "server: starting llama-server with $(basename "$model")"
_00008_run_server "$@"
