#!/usr/bin/env bash
# Windows/Git-Bash port of gemma_resume_loop_status.sh (no pgrep/ps --ppid dependency).
set -euo pipefail

OUTPUT_DIR="${OUTPUT_DIR:-artifacts/page_only_v1}"
REPORT_DIR="${OUTPUT_DIR}/reports"
PID_FILE="${REPORT_DIR}/gemma_resume_loop.pid"
LOG_FILE="${REPORT_DIR}/gemma_resume_loop.log"

if [[ -f "${PID_FILE}" ]]; then
  pid="$(cat "${PID_FILE}")"
else
  pid=""
fi

if [[ -n "${pid}" ]] && ps -p "${pid}" >/dev/null 2>&1; then
  echo "loop: running (PID ${pid})"
  ps -p "${pid}"
else
  echo "loop: stopped"
  [[ -n "${pid}" ]] && echo "last_pid: ${pid}"
fi

echo
echo "pipeline status:"
PYTHONUTF8=1 PYTHONIOENCODING=utf-8 python scripts/indic_ocr_v1_pipeline.py --output "${OUTPUT_DIR}" status --latest 20 || true

if [[ -f "${LOG_FILE}" ]]; then
  echo
  echo "recent loop log:"
  tail -n "${TAIL_LINES:-60}" "${LOG_FILE}"
fi
