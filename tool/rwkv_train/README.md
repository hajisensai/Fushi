# tool/rwkv_train — isolated RWKV training on this machine

Design and contract: [docs/specs/2026-12-11-srs-rwkv-content-lookup.md](../../docs/specs/2026-12-11-srs-rwkv-content-lookup.md)
(section C defines the plaintext content payload, section D this environment).

What it does: decrypts donated card words + lookup events **in memory** inside a process that runs as a
dedicated Windows account, turns them (plus the `.revlog` / extras files and optionally srs-benchmark's
anki-revlogs-10k) into training rows, trains a pluggable model on the GPU, and writes only metrics and weights.

## Layout

| Path | Contents | Who can write | Who can read |
|---|---|---|---|
| `D:\fushi-train\python`, `venv` | base CPython 3.12 copy, venv (torch 2.14.1+cu130, numpy, protobuf, pyarrow) | Administrators | operator, fushitrain |
| `D:\fushi-train\tools\age` | pinned official age v1.4.0 CLI: `age.exe`, `age-keygen.exe` only (see "age CLI") | Administrators | operator, fushitrain |
| `D:\fushi-train\code` | deployed copy of this directory + `DEPLOYED.txt` (commit) | Administrators | operator, fushitrain |
| `D:\fushi-train\secrets` | `age-identity.dpapi` (DPAPI blob, fushitrain CurrentUser scope); `retired\<timestamp>.dpapi` (retired identities, never deleted); `restore-transport.dpapi` during a restore | fushitrain | fushitrain, SYSTEM |
| `D:\fushi-train\public\recipient.txt` | the age recipient `age1pq1…` (post-quantum; the app's content-encryption constant) | fushitrain | operator |
| `D:\fushi-train\public\backup\<setId>` | identity backup set: `<holder>.share.age` (one Shamir share each, age-encrypted to that holder) + `manifest.json` | fushitrain | operator |
| `D:\fushi-train\public\restore\recipient.txt` | restore transport recipient (only between `restore_prepare` and a successful restore) | fushitrain | operator |
| `D:\fushi-train\data\donations` | `<donorId>.content.age` (ciphertext; `services/leaderboard/scripts/srs_content_pull.mjs`), `<donorId>.revlog` / `.extras.json.gz` (the anki-rwkv feed files) | operator | fushitrain |
| `D:\fushi-train\data\tables` | optional public attribute tables (`word<TAB>rank`, `kanji<TAB>grade`, and the JMdict word keys built by `build_jmdict_table.py`) | operator | fushitrain |
| `D:\fushi-train\data\anki-revlogs-10k` | srs-benchmark dataset (optional, gated) | operator | fushitrain |
| `D:\fushi-train\jobs\pending` | job files | operator | fushitrain |
| `D:\fushi-train\runs\<run>` | `job.log`, `metrics.jsonl`, `summary.json`, `config.json`, `model.pt` | fushitrain | operator |

"operator" = the account that ran the setup (`-Operator`, default: the current user).

## One-time setup (elevated)

The venv on this machine was created and verified on 2026-12-11 (RTX 5090, compute capability 12.0,
`torch.cuda.get_arch_list()` includes `sm_120`, 8192² fp32 matmul ≈ 44 TFLOPS). The account / ACL / task part
has to be run once by the owner from an **elevated** PowerShell (agents are not elevated and must not trigger UAC):

```powershell
powershell -ExecutionPolicy Bypass -File <repo>\tool\rwkv_train\setup_train_account.ps1
```

It is idempotent. In order: base Python copy + venv + pip install (`requirements-torch.txt` from
`https://download.pytorch.org/whl/cu130`, then `requirements.txt`) → local account `fushitrain` with a random
password that is only handed to Task Scheduler (never printed or stored) → logon rights (batch allowed;
interactive, RDP and network logon denied; hidden from the sign-in screen) → deploy reviewed code to `code\`
(refuses if `tool/rwkv_train` has uncommitted changes) → pinned age CLI into `tools\age` → ACLs above → scheduled task `FushiRwkvTrain` (runs
`code\run_task.ps1` as fushitrain, every 5 minutes and on demand) → a keygen job as fushitrain. It prints the
recipient at the end; that string is the public key the app embeds (contract C).

After a reviewed change to this directory, redeploy with `setup_train_account.ps1 -DeployOnly` (elevated);
that also installs the age CLI if it is missing or differs from the pin.

### age CLI

Every age operation (keygen, recipient derivation, encrypting shares / synthetic content, decrypting content
and shares) runs the official age v1.4.0 release, pinned in [`age_pin.json`](age_pin.json) — the single source
for `setup_train_account.ps1` and `fushi_rwkv_train/agecli.py`:

If github.com cannot be reached from the elevated session (seen: `curl: (35) schannel: failed to receive handshake`), download the zip any other way and pass `-AgeZip <path>`; it is verified against the same pinned SHA-256.

| File | SHA-256 |
|---|---|
| `age-v1.4.0-windows-amd64.zip` (`https://github.com/FiloSottile/age/releases/download/v1.4.0/…`) | `127128b0b996b289f83515cf623665c720260cbfbb3546fbf5954e5f50b7b45f` |
| `age/age.exe` | `9524968f96e3295ff5366c722aa60270e6833f3e4f6886660558fba34fc377a7` |
| `age/age-keygen.exe` | `79a2c0a7be8146525a883ce1e2614289f158bc33607e4d5d7f9b4cad6056ef43` |

The setup script verifies the zip, extracts only these two binaries (not the zip's `age-plugin-*`), verifies
them and installs them Administrators-owned into `tools\age` (read + execute for fushitrain and the operator).
Jobs find them only there (never on PATH), re-hash the binary before every call (`job.rejected
reason=age_tool_hash_mismatch` / `age_tool_missing`), run it with `PATH` = that directory, and move key
material and plaintext only through pipes: the identity goes in on stdin (`-i -`), share / content plaintext
on stdin / stdout. Plugin recipients are refused in-process before any process starts, and identities must be
native `AGE-SECRET-KEY-…` lines, so no `age-plugin-*` ever runs. The one file the CLI path adds: decrypting an
armored share held in memory passes the *ciphertext* through a short-lived file in `secrets\` (stdin is taken
by the identity). Upgrading age = new `age_pin.json` (+ README table) in a reviewed change, then `-DeployOnly`.

**Never reset fushitrain's password.** An administrator password reset makes the account's DPAPI master keys
— and with them the identity — unrecoverable. The script refuses to re-register the task once `secrets\`
exists for this reason.

**Retiring / rotating the identity.** `{"kind": "retire_identity", "config": {"confirm": "<the recipient in
public\recipient.txt>"}}` moves the DPAPI blob to `secrets\retired\<timestamp>-<random>.dpapi` (never deleted)
and removes `public\recipient.txt`; it refuses (`job.rejected reason=confirm_mismatch` / `no_identity` /
`config_keys`) unless `confirm` equals both `recipient.txt` and the recipient derived from the stored identity.
A following `{"kind": "keygen"}` creates the new post-quantum identity. Then: new app constant, new backup
(`backup_identity`), and every `.content.age` encrypted to the old recipient is unreadable by jobs (the loader
only uses the current identity) and must be re-uploaded by the clients. The X25519 identity made before
2026-12-11 is retired this way (nothing was ever encrypted to it by clients).

## Running a job

Drop a JSON file (name `[A-Za-z0-9_.-]+.json`) into `D:\fushi-train\jobs\pending`; the task picks it up within
5 minutes (an elevated session can start it at once with `Start-ScheduledTask FushiRwkvTrain`; the operator
account has no extra rights on the task object). Job files carry no paths: inputs are fixed under `data\`,
outputs go to `runs\<run>` (which must not exist yet).

```json
{"kind": "gpu_check"}
{"kind": "keygen"}
{"kind": "train", "config": {
  "run": "2027-01-ablate-all", "model": "mlp", "steps": 20000, "batch_size": 8192, "lr": 0.002,
  "use_fushi": true, "use_benchmark": false, "benchmark_limit": 0,
  "ablation": {"content": true, "bucket": true, "lookups": true},
  "test_frac": 0.2, "val_frac": 0.1, "bootstrap": 1000,
  "word_freq_table": null, "kanji_grade_table": null, "jmdict_table": null
}}
```

`keygen` creates a native post-quantum identity (`AGE-SECRET-KEY-PQ-1…` / `age1pq1…`, ML-KEM-768 + X25519) with
the pinned `age-keygen.exe`, read from its stdout straight into the DPAPI blob; an existing identity (also an
older X25519 one) is kept and only its `recipient.txt` re-derived.
Identity backup / restore jobs (`backup_identity`, `restore_prepare`, `restore_identity`) are described in
"Backing up and recovering the identity" below. Non-train jobs write to `runs\<kind>-<timestamp>-<random>`.

Unknown keys and wrong types are rejected (`TrainConfig.from_json`). Results: `runs\<run>\summary.json` has,
for `val` and `test`, the log loss, its 95 % user-bootstrap interval, and the log loss + row count per review
index (`r0` = first review of a card, `r1`…`r4`, `r5_9`, `r10_19`, `r20p`). The spec's comparison is:
baseline = same Fushi data with `ablation` all `false`; then switch content / bucket / lookups on one at a time.

Models (`fushi_rwkv_train/models.py`): `mlp` (numeric channels + char encoder + bucket embedding) and `logreg`
(the logistic residual probe). New models subclass `ReviewModel`, `@register("name")`, and return logits from
`forward(batch)`; ablations work by zero-filling channels and clearing the two flag bits, so models stay
switch-agnostic.

## Backing up and recovering the identity

The identity exists only as a DPAPI blob of fushitrain on this machine; losing the machine (or fushitrain's
DPAPI master keys) loses it, and every donor's `.content.age` with it. The backup splits it with Shamir
2-of-3 (`fushi_rwkv_train/shamir.py`, byte-wise over GF(256)): any two of three holders can rebuild it, one
alone learns nothing. Each share is age-encrypted to its holder inside a fushitrain job; what leaves the job
is ciphertext and public keys only. The plaintext identity exists only in the memory of fushitrain job
processes (backup / restore), never in a file or a log.

**Holder keys.** Each holder makes a key with plain `age-keygen -o fushi-backup-key.txt` (age >= 1.4; its
default is a native post-quantum `age1pq1…` key), keeps that file offline, and sends only the public key line
(`age-keygen -y fushi-backup-key.txt`). The job also accepts X25519 `age1…` keys and native hardware recipients
`age1tag1…` / `age1tagpq1…`; all of them go through the same pinned CLI call. Plugin recipients
(`age1yubikey1…`, any `age1<plugin>1…`) are refused (`job.rejected reason=recipient_plugin_unsupported`),
before any process starts: encrypting to them would execute an `age-plugin-*` binary inside the account that
holds the identity. A YubiKey holder therefore uses a plain age key (e.g. on an encrypted USB stick) or a tag
recipient.

**Back up (operator, this machine).**

1. Drop into `D:\fushi-train\jobs\pending\backup-identity.json`:
   ```json
   {"kind": "backup_identity", "config": {"threshold": 2, "holders": [
     {"name": "holder-a", "recipient": "age1..."},
     {"name": "holder-b", "recipient": "age1..."},
     {"name": "holder-c", "recipient": "age1..."}]}}
   ```
   Names: `[A-Za-z0-9][A-Za-z0-9_-]{0,31}`, unique ignoring case, no Windows device names. Everything is
   validated before the identity is loaded; a refusal is one `job.rejected` metric with a `reason` code and
   the holder `index` in `runs\backup_identity-*\metrics.jsonl`.
2. Result: `D:\fushi-train\public\backup\<setId>\` with `<name>.share.age` per holder and `manifest.json`
   `{format, setId, threshold, holders[{name, recipient, x, file}], identityRecipient, createdAt}`.
   `identityRecipient` must equal `public\recipient.txt` (and the app's embedded constant).
3. Upload (non-elevated, as the operator; needs `gh auth login`):
   `powershell -ExecutionPolicy Bypass -File tool\rwkv_train\backup_upload.ps1 -Repo <owner>/<private-repo> [-SetId <setId>]`
   (`-Repo` is required: the private key-backup repository is separate from this one and is not named here).
   It refuses a set whose files do not match its manifest or are not age files, creates the repository as
   private if missing, refuses a repository that is not private (checked again right before the push),
   commits the set under `<setId>/` in a working copy at `%LOCALAPPDATA%\fushi-train-backup\`, and pushes. The
   local copy stays in `public\backup`.
4. Tell each holder their file name and the setId; they should check once that they can decrypt it (step 2
   of the recovery below, without `--to`, then discard the output).

A new backup (new holders, a lost holder key) is simply another `backup_identity` job: it makes a new setId
whose shares cannot be mixed with older sets. Shares of an old set stay valid for the same identity, so
deleting an old set from the repository does not revoke shares a holder already decrypted.

**Recover (new machine: run `setup_train_account.ps1 -NoKeygen` elevated first, so no new identity is
generated; or any machine whose `secrets\` is empty).** The restore refuses if an identity already exists and never overwrites one.

1. Operator: drop `{"kind": "restore_prepare"}` into `jobs\pending`. fushitrain creates a one-off post-quantum
   restore transport key (DPAPI, its own entropy) and publishes its recipient in `public\restore\recipient.txt`.
   Fetch the backup set (`manifest.json`) from the private repository.
2. Each of two holders, on their own machine (age >= 1.4 on PATH or `--age <path>`, Python 3.10+ with no extra
   packages, and this directory or just `recover_share.py` + `fushi_rwkv_train\`):
   ```
   python -I recover_share.py decrypt <name>.share.age -i fushi-backup-key.txt --manifest manifest.json --to <restore recipient>
   ```
   It runs `age --decrypt -i fushi-backup-key.txt` and pipes the share straight into `age --encrypt --armor -r
   <restore recipient>` (no file in between) and prints the armored age text; send that to the operator.
3. Operator: save each holder's text as a file, then
   ```
   python -I tool\rwkv_train\recover_share.py make-job --manifest manifest.json --out D:\fushi-train\jobs\pending\restore-identity.json share-a.txt share-b.txt
   ```
4. fushitrain decrypts the shares with the transport key, combines them, checks the rebuilt identity's
   recipient against `manifest.identityRecipient` (and against an existing `public\recipient.txt`, if any),
   stores it DPAPI-protected, re-exports `public\recipient.txt`, and deletes the transport key. Compare
   `public\recipient.txt` with the app constant.

Only a claimed JSON file directly under `jobs\running` can be executed. The runner rejects redirected
directories, reparse points and files with more than one hard link. It parses and scrubs the same open
file, exclusively held on Windows. A rejected path is never itself a cleanup target.

The job file of a `restore_identity` job (and of any job file that does not parse) is overwritten in place
by the job before it does anything else, so the copy the runner moves to `jobs\done` / `jobs\failed` holds
only `{"kind": ..., "scrubbed": true}`. Plain share lines (`fushi-shamir-v1:…`, from `decrypt` without
`--to`) are accepted too, but then the operator account handles two shares in plaintext, i.e. the identity:
use that only when the transport path is impossible.

Refusal reasons (`job.rejected`): `identity_exists`, `config_keys`, `manifest_invalid`, `recipient_conflict`,
`shares_count`, `share_invalid`, `share_wrong_set`, `share_decrypt_failed`, `no_restore_key`,
`shares_insufficient`, `shares_inconsistent`, `reconstruct_failed`, `recipient_mismatch`; for backups
`holders_count`, `threshold`, `holder_keys`, `holder_name`, `holder_name_duplicate`, `recipient_invalid`,
`recipient_plugin_unsupported`, `recipient_duplicate`, `no_identity`; for any age call `age_tool_missing`,
`age_tool_hash_mismatch`.

## Tests (run as any account)

```bash
D:/fushi-train/venv/Scripts/python.exe -I tool/rwkv_train/run_tests.py
D:/fushi-train/venv/Scripts/python.exe -I tool/rwkv_train/run_job.py smoke <empty scratch dir> --steps 50
```

Tests that need age download the pinned zip once into `%TEMP%\fushi-rwkv-age-cache\v1.4.0` (checked against
`age_pin.json`) and run the real CLI; they are skipped only when that download fails (offline, said in the
skip message). The smoke test copies the installed `D:\fushi-train\tools\age` into its scratch root.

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

What this protects against: an AI agent or any process running as the operator (non-elevated) that reads files,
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
- **Backup holders**: any two holders (or one holder plus whoever steals another's key) can rebuild the
  identity. Scrubbing a restore job file overwrites the file's own bytes; NTFS journal / shadow copies / SSD
  remapping are out of reach of a process.
- `.revlog` / extras files are plaintext on purpose: they are the same files the anki-rwkv feed already shares.

Not verified on this machine yet (needs the elevated run): CUDA from the task's non-interactive session and
the logon-right grants.
