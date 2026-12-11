# tool/rwkv_train — isolated RWKV training on this machine

Design and contract: [docs/specs/2026-12-11-srs-rwkv-content-lookup.md](../../docs/specs/2026-12-11-srs-rwkv-content-lookup.md)
(section C defines the plaintext content payload, section D this environment).

What it does: decrypts donated card words + lookup events **in memory** inside a process that runs as a
dedicated Windows account, turns them (plus the `.revlog` / extras files and optionally srs-benchmark's
anki-revlogs-10k) into training rows, trains a pluggable model on the GPU, and writes only metrics and weights.

## Layout

| Path | Contents | Who can write | Who can read |
|---|---|---|---|
| `D:\fushi-train\python`, `venv` | base CPython 3.12 copy, venv (torch 2.14.1+cu130, pyrage, numpy, protobuf, pyarrow) | Administrators | operator, fushitrain |
| `D:\fushi-train\code` | deployed copy of this directory + `DEPLOYED.txt` (commit) | Administrators | operator, fushitrain |
| `D:\fushi-train\secrets` | `age-identity.dpapi` (DPAPI blob, fushitrain CurrentUser scope) | fushitrain | fushitrain, SYSTEM |
| `D:\fushi-train\public\recipient.txt` | the age recipient `age1…` (the app's content-encryption constant) | fushitrain | operator |
| `D:\fushi-train\data\donations` | `<donorId>.content.age` (ciphertext; `services/leaderboard/scripts/srs_content_pull.mjs`), `<donorId>.revlog` / `.extras.json.gz` (the anki-rwkv feed files) | operator | fushitrain |
| `D:\fushi-train\data\tables` | optional public attribute tables (`word<TAB>rank`, `kanji<TAB>grade`) | operator | fushitrain |
| `D:\fushi-train\data\anki-revlogs-10k` | srs-benchmark dataset (optional, gated) | operator | fushitrain |
| `D:\fushi-train\jobs\pending` | job files | operator | fushitrain |
| `D:\fushi-train\runs\<run>` | `job.log`, `metrics.jsonl`, `summary.json`, `config.json`, `model.pt` | fushitrain | operator |

"operator" = the account that ran the setup (`wrds`).

## One-time setup (elevated)

The venv on this machine was created and verified on 2026-12-11 (RTX 5090, compute capability 12.0,
`torch.cuda.get_arch_list()` includes `sm_120`, 8192² fp32 matmul ≈ 44 TFLOPS). The account / ACL / task part
has to be run once by the owner from an **elevated** PowerShell (agents are not elevated and must not trigger UAC):

```powershell
powershell -ExecutionPolicy Bypass -File D:\APP\vs_claude_code\fushi\tool\rwkv_train\setup_train_account.ps1
```

It is idempotent. In order: base Python copy + venv + pip install (`requirements-torch.txt` from
`https://download.pytorch.org/whl/cu130`, then `requirements.txt`) → local account `fushitrain` with a random
password that is only handed to Task Scheduler (never printed or stored) → logon rights (batch allowed;
interactive, RDP and network logon denied; hidden from the sign-in screen) → deploy reviewed code to `code\`
(refuses if `tool/rwkv_train` has uncommitted changes) → ACLs above → scheduled task `FushiRwkvTrain` (runs
`code\run_task.ps1` as fushitrain, every 5 minutes and on demand) → a keygen job as fushitrain. It prints the
recipient at the end; that string is the public key the app embeds (contract C).

After a reviewed change to this directory, redeploy with `setup_train_account.ps1 -DeployOnly` (elevated).

**Never reset fushitrain's password.** An administrator password reset makes the account's DPAPI master keys
— and with them the identity — unrecoverable. The script refuses to re-register the task once `secrets\`
exists for this reason. Rotating the identity = new account or `secrets\` moved aside by an admin, new
keygen, new app constant, and every existing `.content.age` must be re-uploaded by the clients.

## Running a job

Drop a JSON file (name `[A-Za-z0-9_.-]+.json`) into `D:\fushi-train\jobs\pending`; the task picks it up within
5 minutes (or `schtasks /run /tn FushiRwkvTrain`). Job files carry no paths: inputs are fixed under `data\`,
outputs go to `runs\<run>` (which must not exist yet).

```json
{"kind": "gpu_check"}
{"kind": "keygen"}
{"kind": "train", "config": {
  "run": "2027-01-ablate-all", "model": "mlp", "steps": 20000, "batch_size": 8192, "lr": 0.002,
  "use_fushi": true, "use_benchmark": false, "benchmark_limit": 0,
  "ablation": {"content": true, "bucket": true, "lookups": true},
  "test_frac": 0.2, "val_frac": 0.1, "bootstrap": 1000,
  "word_freq_table": null, "kanji_grade_table": null
}}
```

Unknown keys and wrong types are rejected (`TrainConfig.from_json`). Results: `runs\<run>\summary.json` has,
for `val` and `test`, the log loss, its 95 % user-bootstrap interval, and the log loss + row count per review
index (`r0` = first review of a card, `r1`…`r4`, `r5_9`, `r10_19`, `r20p`). The spec's comparison is:
baseline = same Fushi data with `ablation` all `false`; then switch content / bucket / lookups on one at a time.

Models (`fushi_rwkv_train/models.py`): `mlp` (numeric channels + char encoder + bucket embedding) and `logreg`
(the logistic residual probe). New models subclass `ReviewModel`, `@register("name")`, and return logits from
`forward(batch)`; ablations work by zero-filling channels and clearing the two flag bits, so models stay
switch-agnostic.

## Tests (run as any account)

```bash
D:/fushi-train/venv/Scripts/python.exe -I tool/rwkv_train/run_tests.py
D:/fushi-train/venv/Scripts/python.exe -I tool/rwkv_train/run_job.py smoke <empty scratch dir> --steps 50
```

The smoke test generates a **throwaway** identity under the current account's DPAPI in the scratch dir (never
`D:\fushi-train\secrets`), synthesizes 40 donors (`.revlog` + extras + content with a planted difficulty
signal), age-encrypts the content before it touches disk, runs two train jobs through the real job path
(all channels on / all off, 50 GPU steps each), and then greps every file under the scratch root for the
generated headwords (must be zero hits). The runner script can be exercised the same way:
`run_task.ps1 -Root <scratch root>` with a `venv` junction to the real venv.

## Data sources

- Fushi: `<donorId>.revlog` (anki `Dataset` protobuf, decoded with a runtime-built descriptor —
  `revlog.py`), `<donorId>.extras.json.gz` (`docs/srs-donation-data-format.md` §5, checked against the revlog),
  `<donorId>.content.age` (age → gzip JSON, spec C). Content whose `nextDayAt` differs from the `.revlog`'s
  belongs to another upload and is ignored for that donor. Finer check: the pull writes
  `<donorId>.content.meta.json` `{"updatedAt","revlogUpdatedAt"}`; the loader compares `revlogUpdatedAt` with
  `<donorId>.revlog.meta.json` `{"updatedAt": <feed manifest updatedAt>}` (written by whoever downloads the
  feed). If either sidecar is missing it falls back to `nextDayAt` and emits `load.content_version_unknown`.
  Any failure parsing one donor's content (garbage, gzip bomb, bad indexes) only skips that donor's content.
- srs-benchmark `open-spaced-repetition/anki-revlogs-10k` (gated on Hugging Face; accept its terms first, and
  check them before shipping weights trained on it — spec 拍板结论 1):
  `python -I run_job.py download-benchmark --dest D:\fushi-train\data\anki-revlogs-10k` with `HF_TOKEN` set,
  after `pip install huggingface_hub` into the venv (elevated, since the venv is write-protected).
  These users have no content / lookups; their flag bits are 0.

## Security boundary (honest version)

What this protects against: an AI agent or any process running as `wrds` (non-elevated) that reads files,
greps the disk or the logs. It finds only age ciphertext in `data\`, a DPAPI blob it cannot open in
`secrets\` (cannot even list the folder; DPAPI CurrentUser keys of fushitrain are derived from fushitrain's
password, which nobody knows), and metric lines in `runs\`. It also cannot modify the code or the venv that
the task executes, nor the task itself, without elevation.

What it does **not** protect against:

- **Code changes.** Whoever can get a change into `tool/rwkv_train` deployed (`-DeployOnly`, elevated) can make
  a job print or exfiltrate data. Deploying is the review gate: review the diff before running it.
- **Elevated processes / administrators**: they can take ownership of `secrets\`, debug the training process,
  or reset policy. Anything that runs elevated is trusted.
- **Job outputs**: `model.pt` weights are derived from the data (an embedding table can memorize per-word
  statistics). Treat runs as private; only metrics are designed to be shareable.
- **Memory**: plaintext lives in process RAM (Python cannot reliably zero it) and can reach the page file or a
  crash dump. Turn off crash dumps for the account if that matters.
- **The guard in `secure_log.py`** stops accidents (a stray `print`, a library logging an array, an exception
  message quoting a row), not intent.
- `.revlog` / extras files are plaintext on purpose: they are the same files the anki-rwkv feed already shares.

Not verified on this machine yet (needs the elevated run): CUDA from the task's non-interactive session,
the task security descriptor that lets the operator start it on demand (if it fails the 5-minute poll
still runs jobs), and the logon-right grants.
