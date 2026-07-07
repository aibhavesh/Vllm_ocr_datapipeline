# Windows Setup And Run Guide

This is a from-scratch, explained walkthrough of getting this repository
running on a Windows machine, written after actually doing it end-to-end
(Conda env, real 4000-PDF corpus, live Gemini App smoke test). Use
`docs/STUDENT_ONBOARDING.md` as the canonical Linux runbook; use this file
when your dev machine is Windows and you hit the same platform gaps we did.

## 1. What This Project Actually Is

This is **not** a web app or server. It is a batch command-line data
pipeline (`scripts/indic_ocr_v1_pipeline.py`) that:

1. Reads local FIR (First Information Report), Gita, and Supreme Court (SC)
   Hindi/English PDFs.
2. Renders each PDF page to a full-page JPEG image (`pdftoppm`).
3. For FIR/Gita pages: sends the rendered image to Gemini (either the free
   web-session "App" transport or the paid official API) to generate
   synthetic OCR JSON gold labels.
4. For SC pages: skips Gemini entirely and instead deterministically aligns
   each Hindi page to text extracted from the *paired native English PDF*
   (`pdftotext`), because a real human-translated English judgment already
   exists for every Hindi one.
5. Validates everything (JSON well-formedness, Gemma chat-template
   compatibility via `transformers.AutoProcessor`, document-level
   train/val/test split leakage checks) and writes fine-tuning-ready JSONL
   exports plus a machine-readable completion audit.

Nothing here trains a model. The end product is `exports/ft_examples_*.jsonl`
files meant to be fed into a separate Gemma fine-tuning job later.

## 2. Why Windows Needs Extra Steps

The repo's docs (`README.md`, `docs/STUDENT_ONBOARDING.md`, `inference.md`)
are written for Linux: `sudo apt-get install poppler-utils`, `.venv/bin/python`,
`/opt/brave.com/brave/brave`, `~/.cache/...`. None of that exists on Windows.
Three concrete gaps had to be solved, in the order you'll hit them:

| Gap | Symptom | Fix |
| --- | --- | --- |
| No `poppler-utils`/`file` | `RuntimeError: Missing required system tools: file, pdfinfo, pdftoppm, pdftotext` | Install via `conda-forge` into a dedicated env (Section 3) |
| No unprivileged symlinks | `organize` crashes: `OSError: [WinError 1314] A required privilege is not held by the client` | Enable Windows Developer Mode (Section 5) |
| Wrong subprocess text codec | `all`/`run-fir-gita` crashes deep inside `extract_pdf_text_pages` with `UnicodeDecodeError: 'charmap' codec can't decode byte ...` on SC Hindi PDFs | Set `PYTHONUTF8`/`PYTHONIOENCODING` once per terminal session, with the syntax for your actual shell — cmd.exe/PowerShell/Git Bash all differ (Section 6) |

There's also a `.env`-parsing footgun (Section 7) that isn't Windows-specific
but is very easy to hit the first time you hand-edit `.env`, and an
automation gap around Gemini cookie extraction (Section 8).

## 3. Environment Setup (Conda)

Requires Anaconda/Miniconda already installed. `poppler` and `file` are both
published on `conda-forge` for `win-64`, so a dedicated env avoids hunting for
Windows poppler zips or MSYS binaries:

```bash
conda create -y -n vllm_ocr python=3.11 poppler -c conda-forge
conda install -y -n vllm_ocr -c conda-forge file
conda activate vllm_ocr
```

Verify the four required tools resolve:

```bash
which file pdfinfo pdftoppm pdftotext
```

Install Python dependencies. Do CPU-only `torch`/`torchvision` first from the
PyTorch CPU wheel index (the default PyPI `torch` pulls a multi-GB CUDA
build you don't need — the pipeline only calls
`AutoProcessor.from_pretrained(...).apply_chat_template(...)` for a
lightweight chat-template compatibility check, never for training or
inference):

```bash
pip install --index-url https://download.pytorch.org/whl/cpu torch torchvision
pip install Pillow python-dotenv "transformers>=5.5.0" accelerate "gemini_webapi>=2.0.0"
```

(These are the same packages in `requirements.txt`; installing them in two
steps like this is what keeps the download to CPU-only torch instead of the
CUDA build that plain `pip install -r requirements.txt` would fetch.)

## 4. Data Placement

The pipeline looks for input PDFs in `data/raw/vllm_fine_tune_pdfs/{fir,sc_english,sc_hindi}/`.
Rather than copying data in by hand, drop (or extract) a folder matching
`Vllm_fine_tune_pdfs*` **next to the repository root** (i.e. as a sibling
directory, not inside it), containing `fir/`, `sc_english/`, `sc_hindi/`
subfolders of PDFs:

```text
A:\
|-- vllm_ocr_translation-gemini-app-api-working\   <- repo root
`-- Vllm_fine_tune_pdfs\                            <- sibling, matches Vllm_fine_tune_pdfs*
    `-- Vllm_fine_tune_pdfs\                         <- one more nesting level is fine
        |-- fir\*.pdf
        |-- sc_english\*.pdf
        `-- sc_hindi\*.pdf
```

Then, from the repo root:

```bash
python scripts/indic_ocr_v1_pipeline.py organize
```

This prints a JSON summary with per-corpus counts and creates symlinks under
`data/raw/vllm_fine_tune_pdfs/`. A verified real run looked like this:

```json
{
  "counts": {"fir": 2000, "sc_english": 999, "sc_hindi": 1000},
  "manifest_rows": 3999,
  "symlink_policy": "link external PDFs into data/raw/vllm_fine_tune_pdfs without copying bytes"
}
```

If `gita20/*.jpg` isn't present, that's fine — the pipeline just produces
zero Gita examples; FIR and SC are the bulk of the corpus.

## 5. Fix: Enable Developer Mode For Symlinks

`organize_external_sources()` calls `Path.symlink_to()` per file (not once
per directory), and Windows refuses `os.symlink()` for a normal (non-admin)
process unless Developer Mode is on. You'll see:

```text
OSError: [WinError 1314] A required privilege is not held by the client: '...pdf' -> '...pdf'
```

Fix: **Settings -> Privacy & security -> For developers -> Developer Mode ->
On.** No reboot needed — it takes effect immediately for new processes.
Rerun `organize` afterward.

(Alternative if you can't change that setting: run the command from an
Administrator shell, or patch `organize_external_sources` to copy bytes
instead of symlinking — but that duplicates the entire corpus on disk and
diverges from the script's documented "no copying bytes" behavior.)

## 6. Fix: Force UTF-8 For Subprocess Text Decoding

`run_cmd()` in the pipeline does:

```python
subprocess.run(args, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, ...)
```

With `text=True` and no explicit `encoding=`, Python decodes the child
process's stdout/stderr using `locale.getpreferredencoding(False)`, which on
a default Windows install is the console codepage (commonly `cp1252`), not
UTF-8. `pdftotext -layout` on a Hindi-language SC PDF emits UTF-8 bytes with
Devanagari characters, and `cp1252` cannot represent them, so the reader
thread throws and `cp.stdout` ends up `None`:

```text
UnicodeDecodeError: 'charmap' codec can't decode byte 0x8f in position 3: character maps to <undefined>
...
AttributeError: 'NoneType' object has no attribute 'split'
```

Fix: put Python into UTF-8 mode, which changes the default text encoding
used everywhere including subprocess pipes. Set it **once per terminal
session** (right after activating the conda env), and it applies to every
command you run afterward in that same window — you do not need to repeat
it before each command. The syntax depends on which shell you're using, and
using the wrong one is an easy mistake (an inline `VAR=value command` prefix
is Bash-only; it silently does nothing in cmd.exe or PowerShell and you'll
hit this exact crash):

**cmd.exe** (prompt looks like `(vllm_ocr) A:\...>`):
```bat
set PYTHONUTF8=1
set PYTHONIOENCODING=utf-8
```

**PowerShell** (prompt looks like `(vllm_ocr) PS A:\...>`):
```powershell
$env:PYTHONUTF8="1"
$env:PYTHONIOENCODING="utf-8"
```

**Git Bash** (prompt looks like `user@host MINGW64 /a/...`):
```bash
export PYTHONUTF8=1
export PYTHONIOENCODING=utf-8
```

After that, every command example in this guide and in `README.md` — written
as plain `python scripts/indic_ocr_v1_pipeline.py ...` — will decode
subprocess output correctly, for every subcommand (`organize`, `all`,
`run-fir-gita`, `status`, `resume-gemini`, etc.), not just the first one
that touches SC PDFs. If you open a new terminal window, set the two
variables again first.

## 7. Gotcha: Duplicate Keys In `.env` Silently Lose Your Cookies

`load_dotenv()` in the pipeline parses `.env` and calls:

```python
os.environ.setdefault(key.strip(), value.strip().strip('"').strip("'"))
```

`setdefault` only sets a value if the key **isn't already set**. If you
start from `.env.example` (which ships `GEMINI_WEBAPI_SECURE_1PSID=` and
`GEMINI_WEBAPI_SECURE_1PSIDTS=` as empty placeholders) and then paste your
real cookie values in as *new lines further down the file* instead of
editing the existing empty lines in place, both keys now appear twice. The
loader processes the file top-to-bottom, locks in the first (empty) value,
and silently ignores your real one further down — no error, just
`not_attempted_missing_app_credentials` in `reports/gemini_teacher_runs.jsonl`
even though `.env` "looks" populated.

Fix: make sure each `GEMINI_*` key appears **exactly once** in `.env`, with
the real value. If you appended new lines, delete the original empty
placeholder lines above them.

Quick check without printing the secret values themselves:

```bash
python -c "
from pathlib import Path
for i, line in enumerate(Path('.env').read_text(encoding='utf-8-sig').splitlines()):
    if line.startswith('GEMINI_WEBAPI_SECURE_1PSID') or line.startswith('GEMINI_WEBAPI_SECURE_1PSIDTS'):
        k, _, v = line.partition('=')
        print(i, k, 'len=', len(v))
"
```

If either key appears more than once in the output, you have this bug.

## 8. Gemini App Authentication Without `agent-browser`

`inference.md` describes an automated cookie-refresh workflow
(`--browser-extract-cookies`) that shells out to an `agent-browser` CLI
driving a dedicated Brave profile over Chrome DevTools Protocol
(`/opt/brave.com/brave/brave --remote-debugging-port=9222 ...`). That's
Linux-specific infrastructure (a specific binary path, a specific hardcoded
Google account) that most Windows dev boxes won't have installed.

Skip `--browser-extract-cookies` and use the manual method instead
(`docs/STUDENT_ONBOARDING.md` calls this "Option B"):

1. Sign in to your Google account in Chrome, open `https://gemini.google.com/app`.
2. Open DevTools (F12) -> **Application** tab -> **Cookies** ->
   `https://gemini.google.com`.
3. Copy the values of `__Secure-1PSID` and `__Secure-1PSIDTS`.
4. Paste them into `.env` as the *only* occurrence of each key (see Section 7
   for why duplicates break this):
   ```text
   GEMINI_WEBAPI_SECURE_1PSID=<value>
   GEMINI_WEBAPI_SECURE_1PSIDTS=<value>
   ```

These two cookies behave differently over time:

- `__Secure-1PSID` is your primary Google account session ID. It's long-lived
  and doesn't rotate on its own as long as you stay signed in.
- `__Secure-1PSIDTS` is a short-lived rotating security/timestamp token. In a
  live browser Google refreshes it on nearly every request; as a static
  value pasted into `.env` (no live browser refreshing it), expect it to go
  stale within hours to a few days. This is exactly why `inference.md` calls
  `--browser-extract-cookies` the "preferred" method — it re-reads fresh
  cookies from a live signed-in browser at the start of every run instead of
  relying on a frozen snapshot. We use the manual method here because the
  browser-extraction path needs the Linux-only `agent-browser`/CDP tooling
  (Section 8 above), so our cookies **will** go stale eventually.

**This matters for the resume loop in Section 11.3.** The loop script
distinguishes "keep waiting" only by quota-cooldown status; it does not
detect an expired `1PSIDTS` separately. If a long-running loop stops making
progress, check `status`'s `recent_statuses` field:

- Quota-style entries (`quota_exceeded`, rate/usage-limit wording) -> normal,
  the loop is correctly waiting out a cooldown.
- Auth-style entries, `not_attempted_missing_app_credentials` reappearing, or
  repeated 401/403-style errors -> cookies went stale. Stop the loop, refresh
  both values from DevTools (Section 7 for the duplicate-key gotcha still
  applies), and restart it.

Never commit `.env` or paste these values anywhere outside your local file —
`.gitignore` already excludes `.env`.

## 9. Verified Run Sequence

This exact sequence was run successfully on Windows:

```bash
conda activate vllm_ocr
cd /path/to/vllm_ocr_translation-gemini-app-api-working

# 1. Symlink the external PDF corpus into data/raw/
python scripts/indic_ocr_v1_pipeline.py organize

# 2. Small smoke test — cheap, exercises every stage incl. one real Gemini call
python scripts/indic_ocr_v1_pipeline.py \
  --output artifacts/page_only_v1_smoke all --smoke --gemini-transport app

# 3. Inspect the completion audit printed to stdout, or read it back later:
cat artifacts/page_only_v1_smoke/reports/completion_audit.json
```

A healthy smoke run looks like this (the only expected `false` is the
256-example calibration pack check, which a smoke-scale run can't satisfy —
that's expected and not a bug):

```json
{
  "all_complete": false,
  "checks": {
    "calibration_pack_256_train_only_full_page_examples": false,
    "every_accepted_fir_gita_record_has_valid_json": true,
    "every_valid_fir_gita_page_attempted_through_gemini": true,
    "fir_gita_acceptance_rate_at_least_95_percent": true,
    "gemma4_chat_template_validation_passes": true,
    "every_sc_hindi_pdf_has_paired_english_pdf": true,
    "...": "..."
  }
}
```

If `fir_gita_acceptance_rate_at_least_95_percent` or
`every_accepted_fir_gita_record_has_valid_json` is `false`, check
`reports/gemini_teacher_runs.jsonl` and `reports/gemini_failures.jsonl`
inside the output directory for the `status` field per page — a repeated
`not_attempted_missing_app_credentials` means Section 7's `.env` bug (or
simply missing cookies); auth/quota-style statuses map to the troubleshooting
table in `docs/STUDENT_ONBOARDING.md`.

## 10. Scaling Up To The Full Run

Only FIR/Gita pages consume Gemini calls (SC targets are extracted
deterministically from the paired English PDF, no Gemini involved). With a
corpus of ~2000 FIR PDFs, expect several thousand page-level Gemini calls at
minimum, each throttled by `GEMINI_MIN_REQUEST_INTERVAL_SECONDS` (default
3.2s) plus real generation latency — realistically **hours, possibly a day+**
for a full run, run against your personal Google account's Gemini web
session.

Because of the scale and quota risk, don't fire off the unbounded `all`
command as a first move. Options, cheapest first:

```bash
# A. One bounded batch, see quality/cost before committing further
python scripts/indic_ocr_v1_pipeline.py \
  --output artifacts/page_only_v1 resume-gemini --gemini-max-pages 96 --gemini-transport app

# B. Full run in one shot (expect multi-hour runtime; safe to Ctrl-C and resume)
python scripts/indic_ocr_v1_pipeline.py \
  --output artifacts/page_only_v1 all --gemini-transport app

# Check progress at any time
python scripts/indic_ocr_v1_pipeline.py \
  --output artifacts/page_only_v1 status --gemini-transport app
```

The pipeline stops automatically after `GEMINI_STOP_ON_QUOTA_COUNT` (default
3) quota-limited responses and waits at least
`GEMINI_MIN_QUOTA_COOLDOWN_SECONDS` (default 3600s) before it's safe to
resume. Resume with the same `--output` directory using `resume-gemini`
(smaller `--gemini-max-pages` if quota errors are frequent) — never switch
output directories mid-run or you'll lose the resume state.

`scripts/gemma_resume_loop_start.sh` automates the wait-and-resume cycle for
long unattended runs; it's a plain Bash script so it runs fine under Git Bash
on Windows too, just export `OUTPUT_DIR` first as shown in the main
`README.md`.

## 11. Resuming After A Quota Stop

Gemini enforces per-account/model/IP usage limits. The pipeline detects
quota-style errors and stops early on purpose
(`GEMINI_STOP_ON_QUOTA_COUNT`, default 3 consecutive quota hits) rather than
hammering a rate-limited endpoint. This is expected during a full run, not a
failure — resume from the same `--output` directory once the cooldown
passes.

### 11.1 How To Tell You're Quota-Stopped

Run `status` and look at three fields:

```bash
python scripts/indic_ocr_v1_pipeline.py \
  --output artifacts/page_only_v1 status --gemini-transport app
```

```jsonc
{
  "recent_statuses": {"quota_exceeded": 3, "accepted": 17},  // quota-style statuses in the recent window
  "quota_cooldown_remaining_seconds": 2143.0,                // > 0 means still cooling down; wait this long
  "latest_quota_wait_recommended_seconds": 2143.0,           // pipeline's own recommended wait
  "unattempted_fir_gita_pages": 5820                         // pages still left to do
}
```

- `quota_cooldown_remaining_seconds > 0` -> **wait**, don't resume yet (resuming
  immediately just burns another attempt into the same cooldown).
- `quota_cooldown_remaining_seconds == 0` and `unattempted_fir_gita_pages > 0`
  -> safe to resume now.
- `recent_statuses` containing things like `quota_exceeded`, `rate_limited`,
  or `UsageLimitExceeded`-style entries confirms it was a quota stop and not
  an auth/credential problem (which would instead show
  `not_attempted_missing_app_credentials` — see Section 7 for that specific
  cause, or refresh cookies per Section 8).

### 11.2 Manual Resume (One Batch At A Time)

The simplest and safest way to resume — you stay in control of when each
batch runs:

```bash
conda activate vllm_ocr
cd /path/to/vllm_ocr_translation-gemini-app-api-working

# 1. Check whether the cooldown has cleared and how many pages are left
python scripts/indic_ocr_v1_pipeline.py \
  --output artifacts/page_only_v1 status --gemini-transport app

# 2. Once quota_cooldown_remaining_seconds is 0, resume a bounded batch
#    (use the SAME --output directory as the original run - never switch)
python scripts/indic_ocr_v1_pipeline.py \
  --output artifacts/page_only_v1 resume-gemini --gemini-max-pages 96 --gemini-transport app

# 3. Repeat step 1-2 until unattempted_fir_gita_pages reaches 0
```

If quota errors keep recurring quickly, shrink the batch:

```bash
python scripts/indic_ocr_v1_pipeline.py \
  --output artifacts/page_only_v1 resume-gemini --gemini-max-pages 24 --gemini-transport app
```

For the FIR/Gita-only output tree, use `resume-fir-gita` instead:

```bash
python scripts/indic_ocr_v1_pipeline.py \
  --output artifacts/fir_gita_ocr_v1 resume-fir-gita --gemini-max-pages 96 --gemini-transport app
```

Once done, rebuild exports/audit without spending more Gemini calls:

```bash
python scripts/indic_ocr_v1_pipeline.py \
  --output artifacts/page_only_v1 finalize-existing --gemini-transport app

python scripts/indic_ocr_v1_pipeline.py \
  --output artifacts/page_only_v1 verify --gemini-transport app
```

### 11.3 Automated Resume Loop (Windows Version)

The repo's `scripts/gemma_resume_loop*.sh` scripts automate the
wait-then-resume cycle, but they depend on `setsid` and `pgrep`/`ps --ppid`,
none of which ship with Git Bash, and they hardcode `.venv/bin/python`. Use
the Windows-adapted versions instead, which use the active `python` on
`PATH` (activate the `vllm_ocr` conda env first) and force UTF-8 mode:

```text
scripts/gemma_resume_loop_windows.sh          # the loop itself
scripts/gemma_resume_loop_windows_start.sh    # background-launch + PID tracking
scripts/gemma_resume_loop_windows_status.sh   # check loop + pipeline status
scripts/gemma_resume_loop_windows_stop.sh     # stop it (taskkill tree-kill)
```

Start it:

```bash
conda activate vllm_ocr
cd /path/to/vllm_ocr_translation-gemini-app-api-working
OUTPUT_DIR=artifacts/page_only_v1 ./scripts/gemma_resume_loop_windows_start.sh
```

This backgrounds the loop (redirecting output to
`artifacts/page_only_v1/reports/gemma_resume_loop.log`) and prints the PID.
The loop repeatedly: checks the completion audit, checks quota cooldown,
probes with 1 page, and if the probe is accepted runs a full batch
(`GEMINI_LOOP_BATCH_PAGES`, default 96) — otherwise it sleeps until the
cooldown clears or a fallback interval passes, then tries again. It exits on
its own once `completion_audit.json -> all_complete` is `true`.

Check on it any time:

```bash
OUTPUT_DIR=artifacts/page_only_v1 ./scripts/gemma_resume_loop_windows_status.sh
```

Stop it (uses `taskkill //T` to kill the whole process tree, since a plain
`kill` on the Git-Bash-side PID doesn't reliably reach the child
`python.exe` process actually talking to Gemini):

```bash
OUTPUT_DIR=artifacts/page_only_v1 ./scripts/gemma_resume_loop_windows_stop.sh
```

Useful tuning variables (same names as the original Linux scripts):

```text
GEMINI_LOOP_BATCH_PAGES=96          # pages per accepted batch
GEMINI_LOOP_PROBE_PAGES=1           # pages per quota probe
GEMINI_LOOP_SLEEP_SECONDS=60        # sleep between rounds when things are flowing
GEMINI_LOOP_NO_ACCEPT_SLEEP_SECONDS=300   # sleep when a probe/batch accepts nothing
GEMINI_LOOP_MAX_ROUNDS=0            # 0 = unlimited rounds
```

Because this keeps a terminal-less background process alive across quota
cooldowns (which can be an hour or more each), it's meant for a machine you
can leave running (no sleep/hibernate) rather than a laptop you're about to
close.

## 12. Reading The Result

The authoritative signal that a run is fully done is:

```text
artifacts/<output>/reports/completion_audit.json -> all_complete: true
```

The generated fine-tuning data lands in:

```text
artifacts/<output>/exports/ft_examples_all.jsonl
artifacts/<output>/exports/ft_examples_fir_gita_ocr.jsonl
artifacts/<output>/exports/ft_examples_sc_hi_to_en.jsonl
```

See the "Generated Output Tree" and "Completion Criteria" sections of the
main `README.md` for what every file and check means. None of this is
committed to Git — everything under `artifacts/` and `data/raw/` is
reproducible run output, not source.
