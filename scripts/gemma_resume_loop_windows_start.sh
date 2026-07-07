#!/usr/bin/env bash
# Windows/Git-Bash port of gemma_resume_loop_start.sh (no setsid dependency).
set -euo pipefail

OUTPUT_DIR="${OUTPUT_DIR:-artifacts/page_only_v1}"
REPORT_DIR="${OUTPUT_DIR}/reports"
PID_FILE="${REPORT_DIR}/gemma_resume_loop.pid"
WINPID_FILE="${REPORT_DIR}/gemma_resume_loop.winpid"
LOG_FILE="${REPORT_DIR}/gemma_resume_loop.log"

mkdir -p "${REPORT_DIR}"

if [[ -f "${PID_FILE}" ]]; then
  pid="$(cat "${PID_FILE}")"
  if [[ -n "${pid}" ]] && ps -p "${pid}" >/dev/null 2>&1; then
    echo "Gemma resume loop is already running as PID ${pid}."
    exit 0
  fi
fi

printf '\n=== launch %s ===\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "${LOG_FILE}"
OUTPUT_DIR="${OUTPUT_DIR}" \
  GEMINI_LOOP_BATCH_PAGES="${GEMINI_LOOP_BATCH_PAGES:-96}" \
  GEMINI_LOOP_PROBE_PAGES="${GEMINI_LOOP_PROBE_PAGES:-1}" \
  GEMINI_LOOP_SLEEP_SECONDS="${GEMINI_LOOP_SLEEP_SECONDS:-60}" \
  GEMINI_LOOP_NO_ACCEPT_SLEEP_SECONDS="${GEMINI_LOOP_NO_ACCEPT_SLEEP_SECONDS:-300}" \
  GEMINI_LOOP_BATCH_ON_PROBE_FAILURE="${GEMINI_LOOP_BATCH_ON_PROBE_FAILURE:-1}" \
  ./scripts/gemma_resume_loop_windows.sh >> "${LOG_FILE}" 2>&1 &

pid="$!"
echo "${pid}" > "${PID_FILE}"
sleep 2

if ps -p "${pid}" >/dev/null 2>&1; then
  winpid="$(ps -p "${pid}" | tail -n +2 | awk '{print $4}')"
  echo "${winpid}" > "${WINPID_FILE}"
  echo "Started Gemma resume loop as PID ${pid} (Windows PID ${winpid})."
  echo "Log: ${LOG_FILE}"
else
  echo "Gemma resume loop exited immediately. See ${LOG_FILE}." >&2
  exit 2
fi
