"""Shamir algebra + identity backup / restore through the real job path (throwaway identities, scratch dirs)."""

from __future__ import annotations

import itertools
import json
import sys
import tempfile
import unittest
from pathlib import Path

import pyrage

from fushi_rwkv_train import identity, keybackup, secure_log, shamir
from fushi_rwkv_train.jobs import read_job, run_job
from fushi_rwkv_train.paths import TrainPaths

HERE = Path(__file__).resolve().parent.parent


class ShamirTest(unittest.TestCase):
    def test_field(self) -> None:
        self.assertEqual(shamir.gf_mul(0x57, 0x83), 0xC1)  # FIPS-197 section 4.2 example
        for a in range(1, 256):
            self.assertEqual(shamir.gf_mul(a, shamir.gf_inv(a)), 1)

    def test_every_k_subset_reconstructs(self) -> None:
        secret = bytes(range(256)) + b"AGE-SECRET-KEY-1"
        for n, k in ((3, 2), (5, 3), (4, 4)):
            shares = shamir.split(secret, n, k)
            self.assertEqual(len({s.set_id for s in shares}), 1)
            for combo in itertools.combinations(shares, k):
                self.assertEqual(shamir.combine(combo), secret)
                self.assertEqual(shamir.combine([s.to_text() for s in reversed(combo)]), secret)
            self.assertEqual(shamir.combine(shares), secret)  # extras must be consistent and are checked

    def test_single_share_is_consistent_with_every_secret(self) -> None:
        # k=2: share x holds y = s + a*x. For any observed (x, y), every secret byte s has exactly one
        # coefficient a explaining it, so with a uniform a the share says nothing about s.
        for x in (1, 2, 3, 200):
            for y in (0, 0x5A, 0xFF):
                coeffs = [next(a for a in range(256) if shamir.gf_eval([s, a], x) == y) for s in range(256)]
                self.assertEqual(sorted(coeffs), list(range(256)))

    def test_rejections(self) -> None:
        a = shamir.split(b"secret", 3, 2)
        b = shamir.split(b"secret", 3, 2)
        with self.assertRaises(shamir.ShareError):
            shamir.combine([a[0]])  # fewer than k
        with self.assertRaises(shamir.ShareError):
            shamir.combine([a[0], b[1]])  # mixed sets
        with self.assertRaises(shamir.ShareError):
            shamir.combine([a[0], a[0]])  # duplicate x
        bad = shamir.Share(a[2].set_id, 2, 3, 3, bytes(c ^ 1 for c in a[2].y))
        with self.assertRaises(shamir.ShareError):
            shamir.combine([a[0], a[1], bad])  # inconsistent extra
        for text in ("", "fushi-shamir-v1:zz:2:3:1:00", a[0].to_text().replace(":2:3:", ":4:3:"),
                     a[0].to_text().replace(":1:", ":9:", 1), a[0].to_text() + "0"):
            with self.assertRaises(shamir.ShareError):
                shamir.Share.parse(text)
        self.assertNotIn(a[0].y.hex(), repr(a[0]))


def _write_job(paths: TrainPaths, name: str, doc: dict) -> Path:
    pending = paths.jobs / "pending"
    pending.mkdir(parents=True, exist_ok=True)
    p = pending / name
    p.write_text(json.dumps(doc), encoding="utf-8")
    return p


def _bech32(hrp: str, data: bytes) -> str:
    """BIP-173 bech32 encoding (to build a syntactically valid plugin recipient for the refusal test)."""
    charset = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
    words, acc, bits = [], 0, 0
    for b in data:
        acc, bits = (acc << 8) | b, bits + 8
        while bits >= 5:
            bits -= 5
            words.append((acc >> bits) & 31)
    if bits:
        words.append((acc << (5 - bits)) & 31)

    def polymod(values: list[int]) -> int:
        chk = 1
        for v in values:
            top = chk >> 25
            chk = (chk & 0x1FFFFFF) << 5 ^ v
            for i, g in enumerate((0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD, 0x2A1462B3)):
                chk ^= g if (top >> i) & 1 else 0
        return chk

    expanded = [ord(c) >> 5 for c in hrp] + [0] + [ord(c) & 31 for c in hrp]
    pm = polymod(expanded + words + [0] * 6) ^ 1
    return hrp + "1" + "".join(charset[w] for w in words + [(pm >> 5 * (5 - i)) & 31 for i in range(6)])


def _grep_tree(root: Path, needles: list[bytes]) -> list[str]:
    return [str(p.relative_to(root)) for p in root.rglob("*") if p.is_file() and any(n in p.read_bytes() for n in needles)]


@unittest.skipUnless(sys.platform == "win32", "DPAPI: windows only")
class BackupRestoreTest(unittest.TestCase):
    def setUp(self) -> None:
        secure_log.install(None, None)
        self._tmp = tempfile.TemporaryDirectory()
        self.scratch = Path(self._tmp.name)
        self.src = TrainPaths(self.scratch / "machine-a")
        self.recipient = identity.keygen(self.src.secrets, self.src.public)  # throwaway, current user's DPAPI
        self.plain_identity = str(identity.load_identity(self.src.secrets / identity.IDENTITY_FILE))
        self.holders = {n: pyrage.x25519.Identity.generate() for n in ("alice", "bob", "carol")}

    def tearDown(self) -> None:
        secure_log.install(None, None)  # closes the job.log handler so the scratch dir can be removed
        self._tmp.cleanup()

    def _backup(self, paths: TrainPaths | None = None) -> dict:
        paths = paths or self.src
        cfg = {"holders": [{"name": n, "recipient": str(i.to_public())} for n, i in self.holders.items()], "threshold": 2}
        backup_root = paths.public / "backup"
        before = set(backup_root.iterdir()) if backup_root.exists() else set()
        job = _write_job(paths, "backup.json", {"kind": "backup_identity", "config": cfg})
        self.assertEqual(run_job(paths, job), 0)
        self.assertIn("recipient", job.read_text(encoding="utf-8"))  # share-free job file is kept as is
        job.unlink()
        (new_set,) = set(backup_root.iterdir()) - before
        return json.loads((new_set / "manifest.json").read_text(encoding="ascii"))

    def _share_texts(self, manifest: dict) -> dict[str, str]:
        set_dir = self.src.public / "backup" / manifest["setId"]
        out = {}
        for h in manifest["holders"]:
            ct = (set_dir / h["file"]).read_bytes()
            self.assertTrue(ct.startswith(b"age-encryption.org/v1\n"))
            out[h["name"]] = pyrage.decrypt(ct, [self.holders[h["name"]]]).decode("ascii")
        return out

    def _restore(self, target: TrainPaths, manifest: dict, shares: list[str], name: str = "restore.json") -> tuple[int, Path]:
        job = _write_job(target, name, {"kind": "restore_identity", "config": {"manifest": manifest, "shares": shares}})
        return run_job(target, job), job

    def test_backup_restore_every_pair(self) -> None:
        manifest = self._backup()
        self.assertEqual(manifest["identityRecipient"], self.recipient)
        self.assertEqual((manifest["format"], manifest["threshold"], len(manifest["holders"])), (keybackup.BACKUP_FORMAT, 2, 3))
        self.assertEqual(sorted(p.name for p in (self.src.public / "backup").iterdir()), [manifest["setId"]])  # no staging left
        texts = self._share_texts(manifest)
        for i, pair in enumerate(itertools.combinations(texts, 2)):
            target = TrainPaths(self.scratch / f"machine-b{i}")
            rc, job = self._restore(target, manifest, [texts[n] for n in pair])
            self.assertEqual(rc, 0, pair)
            self.assertEqual((target.public / identity.RECIPIENT_FILE).read_text(encoding="ascii").strip(), self.recipient)
            self.assertEqual(str(identity.load_identity(target.secrets / identity.IDENTITY_FILE)), self.plain_identity)
            self.assertNotIn(b"fushi-shamir-v1", job.read_bytes())
            self.assertEqual(json.loads(job.read_bytes()), {"kind": "restore_identity", "scrubbed": True})
        self._assert_no_plaintext(list(texts.values()))

    def test_encrypted_transport_path(self) -> None:
        manifest = self._backup()
        texts = self._share_texts(manifest)
        target = TrainPaths(self.scratch / "machine-c")
        self.assertEqual(run_job(target, _write_job(target, "prep.json", {"kind": "restore_prepare"})), 0)
        restore_rec = pyrage.x25519.Recipient.from_str(
            (target.public / keybackup.RESTORE_DIR / identity.RECIPIENT_FILE).read_text(encoding="ascii").strip())
        armored = [pyrage.encrypt(texts[n].encode("ascii"), [restore_rec], armored=True).decode("ascii") for n in ("bob", "carol")]
        rc, _ = self._restore(target, manifest, armored)
        self.assertEqual(rc, 0)
        self.assertEqual(str(identity.load_identity(target.secrets / identity.IDENTITY_FILE)), self.plain_identity)
        self.assertFalse((target.secrets / keybackup.TRANSPORT_FILE).exists())
        self.assertFalse((target.public / keybackup.RESTORE_DIR / identity.RECIPIENT_FILE).exists())
        # armored shares without a transport key on the machine are refused
        other = TrainPaths(self.scratch / "machine-d")
        rc, _ = self._restore(other, manifest, armored)
        self.assertEqual(rc, 1)
        self.assertFalse((other.secrets / identity.IDENTITY_FILE).exists())

    def test_refusals(self) -> None:
        manifest = self._backup()
        texts = self._share_texts(manifest)
        manifest2 = self._backup()
        texts2 = self._share_texts(manifest2)
        self.assertNotEqual(manifest["setId"], manifest2["setId"])
        cases = {
            "one_share": (manifest, [texts["alice"]]),
            "mixed_sets": (manifest, [texts["alice"], texts2["bob"]]),
            "duplicate": (manifest, [texts["alice"], texts["alice"]]),
            "wrong_manifest": (manifest2, [texts["alice"], texts["bob"]]),
            "forged_recipient": ({**manifest, "identityRecipient": str(pyrage.x25519.Identity.generate().to_public())},
                                 [texts["alice"], texts["bob"]]),
        }
        for i, (label, (man, shares)) in enumerate(cases.items()):
            target = TrainPaths(self.scratch / f"refuse-{i}")
            rc, job = self._restore(target, man, shares)
            self.assertEqual(rc, 1, label)
            self.assertFalse((target.secrets / identity.IDENTITY_FILE).exists(), label)
            self.assertNotIn(b"fushi-shamir-v1", job.read_bytes(), label)
            log = "".join(p.read_text(encoding="ascii") for p in target.runs.glob("restore_identity-*/metrics.jsonl"))
            self.assertIn('"event":"job.rejected"', log, label)

        # never overwrites an existing identity
        blob = (self.src.secrets / identity.IDENTITY_FILE).read_bytes()
        rc, job = self._restore(self.src, manifest, [texts["alice"], texts["bob"]], "restore-over.json")
        self.assertEqual(rc, 1)
        self.assertEqual((self.src.secrets / identity.IDENTITY_FILE).read_bytes(), blob)
        self.assertNotIn(b"fushi-shamir-v1", job.read_bytes())
        # a published recipient.txt that differs from the manifest blocks the restore too
        target = TrainPaths(self.scratch / "conflict")
        target.public.mkdir(parents=True)
        (target.public / identity.RECIPIENT_FILE).write_text(str(pyrage.x25519.Identity.generate().to_public()), encoding="ascii")
        self.assertEqual(self._restore(target, manifest, [texts["alice"], texts["bob"]])[0], 1)
        self.assertFalse((target.secrets / identity.IDENTITY_FILE).exists())
        self._assert_no_plaintext(list(texts.values()) + list(texts2.values()))

    def test_unparseable_job_is_scrubbed(self) -> None:
        job = _write_job(self.src, "garbled.json", {"kind": "restore_identity", "config": {}, "extra": "fushi-shamir-v1:x"})
        with self.assertRaises(ValueError):
            run_job(self.src, job)
        self.assertEqual(json.loads(job.read_bytes()), {"kind": "unknown", "scrubbed": True})

    def test_backup_config_validation(self) -> None:
        ok = [{"name": n, "recipient": str(i.to_public())} for n, i in self.holders.items()]
        plugin = _bech32("age1yubikey", bytes(range(33)))
        pyrage.plugin.Recipient.from_str(plugin)  # valid plugin recipient syntax
        bad = {
            "config_keys": {"holders": ok},
            "threshold": {"holders": ok, "threshold": 4},
            "holder_name": {"holders": [{**ok[0], "name": "../x"}, *ok[1:]], "threshold": 2},
            "holder_name_duplicate": {"holders": [ok[0], {**ok[1], "name": "ALICE"}, ok[2]], "threshold": 2},
            "recipient_invalid": {"holders": [{**ok[0], "recipient": "age1nope"}, *ok[1:]], "threshold": 2},
            "recipient_duplicate": {"holders": [ok[0], {**ok[1], "recipient": ok[0]["recipient"]}, ok[2]], "threshold": 2},
        }
        for reason, cfg in bad.items():
            with self.assertRaises(keybackup.BackupRejected) as cm:
                keybackup.parse_backup_config(cfg)
            self.assertEqual(cm.exception.reason, reason)
        with self.assertRaises(keybackup.BackupRejected) as cm:
            keybackup.parse_recipient(plugin)
        self.assertEqual(cm.exception.reason, "recipient_plugin_unsupported")
        with self.assertRaises(keybackup.BackupRejected) as cm:
            keybackup.parse_recipient("age1pq1" + "q" * 1950)
        self.assertEqual(cm.exception.reason, "recipient_pq_unsupported")
        with self.assertRaises(keybackup.BackupRejected):
            keybackup.parse_backup_config({"holders": [{**ok[0], "name": "con"}, *ok[1:]], "threshold": 2})
        self.assertEqual(read_job(_write_job(self.src, "b.json", {"kind": "backup_identity", "config": {}}))["kind"], "backup_identity")

    def test_recover_share_cli(self) -> None:
        import contextlib
        import io

        sys.path.insert(0, str(HERE))
        import recover_share

        manifest = self._backup()
        set_dir = self.src.public / "backup" / manifest["setId"]
        id_file = self.scratch / "alice.key"
        id_file.write_text(f"# created: test\n{self.holders['alice']}\n", encoding="ascii")
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            rc = recover_share.main(["decrypt", str(set_dir / "alice.share.age"), "-i", str(id_file),
                                     "--manifest", str(set_dir / "manifest.json")])
        self.assertEqual(rc, 0)
        self.assertEqual(shamir.Share.parse(out.getvalue().strip()).set_id, manifest["setId"])
        plugin_file = self.scratch / "yk.key"
        plugin_file.write_text("AGE-PLUGIN-YUBIKEY-1QQQQQQ\n", encoding="ascii")
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(recover_share.main(["decrypt", str(set_dir / "bob.share.age"), "-i", str(plugin_file)]), 2)
        self.assertIn("age --decrypt", out.getvalue())

        # full holder -> operator flow: restore_prepare, two holders re-encrypt to the restore key, make-job, run
        target = TrainPaths(self.scratch / "machine-e")
        self.assertEqual(run_job(target, _write_job(target, "prep.json", {"kind": "restore_prepare"})), 0)
        to = (target.public / keybackup.RESTORE_DIR / identity.RECIPIENT_FILE).read_text(encoding="ascii").strip()
        share_files = []
        for name in ("alice", "carol"):
            key = self.scratch / f"{name}.key"
            key.write_text(f"{self.holders[name]}\n", encoding="ascii")
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(recover_share.main(["decrypt", str(set_dir / f"{name}.share.age"), "-i", str(key), "--to", to]), 0)
            self.assertTrue(out.getvalue().startswith(keybackup.ARMOR_BEGIN))
            share_files.append(self.scratch / f"{name}.armored.txt")
            share_files[-1].write_text(out.getvalue(), encoding="ascii")
        job = target.jobs / "pending" / "restore-identity.json"
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(recover_share.main(["make-job", "--manifest", str(set_dir / "manifest.json"), "--out", str(job),
                                                 *map(str, share_files)]), 0)
        self.assertNotIn(b"fushi-shamir-v1", job.read_bytes())
        self.assertEqual(run_job(target, job), 0)
        self.assertEqual((target.public / identity.RECIPIENT_FILE).read_text(encoding="ascii").strip(), self.recipient)

    def _assert_no_plaintext(self, share_texts: list[str]) -> None:
        ident = self.plain_identity.encode("ascii")
        needles = [ident, ident.lower(), ident[len("AGE-SECRET-KEY-1"):], b"fushi-shamir-v1"]
        needles += [s.encode("ascii").split(b":")[-1] for s in share_texts]  # share bytes, hex
        self.assertEqual(_grep_tree(self.scratch, needles), [])
