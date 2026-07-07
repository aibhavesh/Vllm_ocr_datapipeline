#!/usr/bin/env bash
# Windows/Git-Bash port of gemma_resume_loop_stop.sh.
# Uses taskkill //T (tree-kill) on the native Windows PID because a plain
# `kill` on the MSYS-side PID does not reliably reach child python.exe
# processes launched from the loop.
set -euo pipefail

OUTPUT_DIR="${OUTPUT_DIR:-artifacts/page_only_v1}"
REPORT_DIR="${OUTPUT_DIR}/reports"
PID_FILE="${REPORT_DIR}/gemma_resume_loop.pid"
WINPID_FILE="${REPORT_DIR}/gemma_resume_loop.winpid"

if [[ ! -f "${PID_FILE}" ]]; then
  echo "No PID file found at ${PID_FILE}."
  exit 0
fi

pid="$(cat "${PID_FILE}")"
if [[ -z "${pid}" ]] || ! ps -p "${pid}" >/dev/null 2>&1; then
  echo "Loop is not running."
  rm -f "${PID_FILE}" "${WINPID_FILE}"
  exit 0
fi

winpid=""
[[ -f "${WINPID_FILE}" ]] && winpid="$(cat "${WINPID_FILE}")"

if [[ -n "${winpid}" ]]; then
  taskkill //F //T //PID "${winpid}" || true
else
  kill "${pid}" || true
fi

sleep 2
if ps -p "${pid}" >/dev/null 2>&1; then
  echo "Loop did not stop; check Task Manager for a stray python.exe under PID ${winpid:-unknown}."
else
  echo "Stopped Gemma resume loop (PID ${pid}, Windows PID ${winpid:-unknown})."
fi

rm -f "${PID_FILE}" "${WINPID_FILE}"
