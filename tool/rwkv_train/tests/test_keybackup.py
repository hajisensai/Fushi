"""Shamir algebra + identity backup / restore through the real job path (throwaway identities, scratch dirs)."""

from __future__ import annotations

import itertools
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from fushi_rwkv_train import agecli, identity, keybackup, secure_log, shamir
from fushi_rwkv_train.jobs import read_job, run_job
from fushi_rwkv_train.paths import TrainPaths

from . import _agetool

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



def _gen_p256_point() -> tuple[bytes, bytes]:
    """The P-256 generator, compressed and uncompressed (a valid point for tag / tagpq recipient syntax)."""
    gx = 0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296
    gy = 0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5
    return bytes([2 + (gy & 1)]) + gx.to_bytes(32, "big"), b"\x04" + gx.to_bytes(32, "big") + gy.to_bytes(32, "big")


class RecipientKindTest(unittest.TestCase):
    """In-process recipient classification (no age process involved)."""

    def test_kinds(self) -> None:
        comp, unc = _gen_p256_point()
        self.assertEqual(agecli.recipient_kind(_bech32("age", bytes(32))), "x25519")
        self.assertEqual(agecli.recipient_kind(_bech32("age1pq", bytes(1216))), "pq")
        self.assertEqual(agecli.recipient_kind(_bech32("age1tag", comp)), "tag")
        self.assertEqual(agecli.recipient_kind(_bech32("age1tagpq", bytes(1184) + unc)), "tagpq")
        for bad in ("", "age1nope", "age1pq1" + "q" * 1950, _bech32("age", bytes(31)), _bech32("age1pq", bytes(1184)),
                    _bech32("age", bytes(32)).upper(), "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI", _bech32("x", bytes(32))):
            with self.assertRaises(agecli.AgeToolError) as cm:
                agecli.recipient_kind(bad)
            self.assertEqual(cm.exception.reason, "recipient_invalid", bad[:20])
        for plugin in (_bech32("age1yubikey", bytes(range(33))), _bech32("age1batchpass", bytes(8)), _bech32("age1se", bytes(33))):
            with self.assertRaises(agecli.AgeToolError) as cm:
                agecli.recipient_kind(plugin)
            self.assertEqual(cm.exception.reason, "recipient_plugin_unsupported")

    def test_secret_shape(self) -> None:
        for bad in ("", "AGE-PLUGIN-YUBIKEY-1QQQQQQQQQQQQQQQQQQQQQQQQQQQ", "AGE-SECRET-KEY-1ABC\nAGE-PLUGIN-X-1QQQQQQQQQQQQQQQQQQQQQQQQQ",
                    "age-secret-key-1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq"):
            with self.assertRaises(agecli.AgeToolError):
                agecli.check_secret(bad)


@unittest.skipUnless(sys.platform == "win32", "DPAPI: windows only")
class BackupRestoreTest(unittest.TestCase):
    """Real pinned age CLI, three post-quantum holder keys made by ``age-keygen`` (its default)."""

    def setUp(self) -> None:
        secure_log.install(None, None)
        self._tmp = tempfile.TemporaryDirectory()
        self.scratch = Path(self._tmp.name)
        self.src = self._machine("machine-a")
        self.tool = self.src.age_tool
        self.recipient = identity.keygen(self.tool, self.src.secrets, self.src.public)  # throwaway, current user's DPAPI
        self.assertTrue(self.recipient.startswith("age1pq1"))
        self.plain_identity = identity.load_identity(self.tool, self.src.secrets / identity.IDENTITY_FILE).secret
        self.assertTrue(self.plain_identity.startswith("AGE-SECRET-KEY-PQ-1"))
        keys = self.scratch / "holders"
        keys.mkdir()
        self.holder_keys = {n: keys / f"{n}.key" for n in ("alice", "bob", "carol")}
        self.holders = {n: _agetool.keygen_file(p) for n, p in self.holder_keys.items()}
        self.assertTrue(all(r.startswith("age1pq1") for r in self.holders.values()))

    def tearDown(self) -> None:
        secure_log.install(None, None)  # closes the job.log handler so the scratch dir can be removed
        self._tmp.cleanup()

    def _machine(self, name: str) -> TrainPaths:
        paths = TrainPaths(self.scratch / name)
        _agetool.install(paths.root)
        return paths

    def _backup_job(self, paths: TrainPaths, holders: dict[str, str]) -> tuple[int, Path]:
        cfg = {"holders": [{"name": n, "recipient": r} for n, r in holders.items()], "threshold": 2}
        job = _write_job(paths, "backup.json", {"kind": "backup_identity", "config": cfg})
        return run_job(paths, job), job

    def _backup(self, paths: TrainPaths | None = None, holders: dict[str, str] | None = None) -> dict:
        paths = paths or self.src
        backup_root = paths.public / "backup"
        before = set(backup_root.iterdir()) if backup_root.exists() else set()
        rc, job = self._backup_job(paths, holders or self.holders)
        self.assertEqual(rc, 0)
        self.assertIn("recipient", job.read_text(encoding="utf-8"))  # share-free job file is kept as is
        job.unlink()
        (new_set,) = set(backup_root.iterdir()) - before
        return json.loads((new_set / "manifest.json").read_text(encoding="ascii"))

    def _rejection(self, paths: TrainPaths, kind: str) -> str:
        log = "".join(p.read_text(encoding="ascii") for p in paths.runs.glob(f"{kind}-*/metrics.jsonl"))
        rejected = [json.loads(line) for line in log.splitlines() if '"event":"job.rejected"' in line]
        self.assertEqual(len(rejected), 1, log)
        return rejected[0]["reason"]

    def _share_texts(self, manifest: dict) -> dict[str, str]:
        set_dir = self.src.public / "backup" / manifest["setId"]
        out = {}
        for h in manifest["holders"]:
            ct = set_dir / h["file"]
            self.assertTrue(ct.read_bytes().startswith(b"age-encryption.org/v1\n"))
            self.assertIn(b"mlkem768x25519", ct.read_bytes())  # the post-quantum stanza
            out[h["name"]] = _agetool.decrypt_with_file(self.holder_keys[h["name"]], ct).decode("ascii")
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
            target = self._machine(f"machine-b{i}")
            rc, job = self._restore(target, manifest, [texts[n] for n in pair])
            self.assertEqual(rc, 0, pair)
            self.assertEqual((target.public / identity.RECIPIENT_FILE).read_text(encoding="ascii").strip(), self.recipient)
            self.assertEqual(identity.load_identity(target.age_tool, target.secrets / identity.IDENTITY_FILE).secret,
                             self.plain_identity)
            self.assertNotIn(b"fushi-shamir-v1", job.read_bytes())
            self.assertEqual(json.loads(job.read_bytes()), {"kind": "restore_identity", "scrubbed": True})
        self._assert_no_plaintext(list(texts.values()))

    def test_x25519_and_mixed_holders(self) -> None:
        x_key = self.scratch / "holders" / "dave.key"
        holders = {**self.holders, "dave": _agetool.keygen_file(x_key, pq=False)}
        manifest = self._backup(holders=holders)
        dave = next(h for h in manifest["holders"] if h["name"] == "dave")
        ct = self.src.public / "backup" / manifest["setId"] / dave["file"]
        text = _agetool.decrypt_with_file(x_key, ct).decode("ascii")
        self.assertEqual(shamir.Share.parse(text).set_id, manifest["setId"])

    def test_encrypted_transport_path(self) -> None:
        manifest = self._backup()
        texts = self._share_texts(manifest)
        target = self._machine("machine-c")
        self.assertEqual(run_job(target, _write_job(target, "prep.json", {"kind": "restore_prepare"})), 0)
        restore_rec = (target.public / keybackup.RESTORE_DIR / identity.RECIPIENT_FILE).read_text(encoding="ascii").strip()
        self.assertTrue(restore_rec.startswith("age1pq1"))
        armored = [self.tool.encrypt(restore_rec, texts[n].encode("ascii"), armor=True).decode("ascii") for n in ("bob", "carol")]
        rc, _ = self._restore(target, manifest, armored)
        self.assertEqual(rc, 0)
        self.assertEqual(identity.load_identity(target.age_tool, target.secrets / identity.IDENTITY_FILE).secret, self.plain_identity)
        self.assertFalse((target.secrets / keybackup.TRANSPORT_FILE).exists())
        self.assertFalse((target.public / keybackup.RESTORE_DIR / identity.RECIPIENT_FILE).exists())
        self.assertEqual([p.name for p in target.secrets.iterdir()], [identity.IDENTITY_FILE])  # no ciphertext temp left
        # armored shares without a transport key on the machine are refused
        other = self._machine("machine-d")
        rc, _ = self._restore(other, manifest, armored)
        self.assertEqual(rc, 1)
        self.assertFalse((other.secrets / identity.IDENTITY_FILE).exists())
        self._assert_no_plaintext(list(texts.values()))

    def test_refusals(self) -> None:
        manifest = self._backup()
        texts = self._share_texts(manifest)
        manifest2 = self._backup()
        texts2 = self._share_texts(manifest2)
        self.assertNotEqual(manifest["setId"], manifest2["setId"])
        other_rec = self.tool.recipient_of(self.tool.keygen())
        cases = {
            "one_share": (manifest, [texts["alice"]]),
            "mixed_sets": (manifest, [texts["alice"], texts2["bob"]]),
            "duplicate": (manifest, [texts["alice"], texts["alice"]]),
            "wrong_manifest": (manifest2, [texts["alice"], texts["bob"]]),
            "forged_recipient": ({**manifest, "identityRecipient": other_rec}, [texts["alice"], texts["bob"]]),
        }
        for i, (label, (man, shares)) in enumerate(cases.items()):
            target = self._machine(f"refuse-{i}")
            rc, job = self._restore(target, man, shares)
            self.assertEqual(rc, 1, label)
            self.assertFalse((target.secrets / identity.IDENTITY_FILE).exists(), label)
            self.assertNotIn(b"fushi-shamir-v1", job.read_bytes(), label)
            self._rejection(target, "restore_identity")

        # never overwrites an existing identity
        blob = (self.src.secrets / identity.IDENTITY_FILE).read_bytes()
        rc, job = self._restore(self.src, manifest, [texts["alice"], texts["bob"]], "restore-over.json")
        self.assertEqual(rc, 1)
        self.assertEqual((self.src.secrets / identity.IDENTITY_FILE).read_bytes(), blob)
        self.assertNotIn(b"fushi-shamir-v1", job.read_bytes())
        # a published recipient.txt that differs from the manifest blocks the restore too
        target = self._machine("conflict")
        target.public.mkdir(parents=True)
        (target.public / identity.RECIPIENT_FILE).write_text(other_rec, encoding="ascii")
        self.assertEqual(self._restore(target, manifest, [texts["alice"], texts["bob"]])[0], 1)
        self.assertFalse((target.secrets / identity.IDENTITY_FILE).exists())
        self._assert_no_plaintext(list(texts.values()) + list(texts2.values()))

    def test_unparseable_job_is_scrubbed(self) -> None:
        job = _write_job(self.src, "garbled.json", {"kind": "restore_identity", "config": {}, "extra": "fushi-shamir-v1:x"})
        with self.assertRaises(ValueError):
            run_job(self.src, job)
        self.assertEqual(json.loads(job.read_bytes()), {"kind": "unknown", "scrubbed": True})

    def test_backup_config_validation(self) -> None:
        ok = [{"name": n, "recipient": r} for n, r in self.holders.items()]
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
        holders, k = keybackup.parse_backup_config({"holders": ok, "threshold": 2})
        self.assertEqual(([h.kind for h in holders], k), (["pq", "pq", "pq"], 2))
        with self.assertRaises(keybackup.BackupRejected):
            keybackup.parse_backup_config({"holders": [{**ok[0], "name": "con"}, *ok[1:]], "threshold": 2})
        self.assertEqual(read_job(_write_job(self.src, "b.json", {"kind": "backup_identity", "config": {}}))["kind"], "backup_identity")

    def test_plugin_recipient_refused_without_spawning(self) -> None:
        plugin = _bech32("age1yubikey", bytes(range(33)))
        holders = {**self.holders, "carol": plugin}
        with mock.patch("subprocess.Popen", side_effect=AssertionError("no process may start")) as popen:
            rc, _ = self._backup_job(self.src, holders)
        self.assertEqual(rc, 1)
        popen.assert_not_called()
        self.assertEqual(self._rejection(self.src, "backup_identity"), "recipient_plugin_unsupported")
        self.assertFalse((self.src.public / "backup").exists())
        # the tool refuses on its own too, before starting age.exe
        with mock.patch("subprocess.Popen", side_effect=AssertionError("no process may start")) as popen:
            with self.assertRaises(agecli.AgeToolError) as cm:
                self.tool.encrypt(plugin, b"x")
        self.assertEqual(cm.exception.reason, "recipient_plugin_unsupported")
        popen.assert_not_called()

    def test_tampered_or_missing_tool_refused(self) -> None:
        exe = self.tool.directory / agecli.AGE_EXE
        exe.write_bytes(exe.read_bytes() + b"\0")
        rc, _ = self._backup_job(self.src, self.holders)
        self.assertEqual(rc, 1)
        self.assertEqual(self._rejection(self.src, "backup_identity"), "age_tool_hash_mismatch")
        self.assertFalse((self.src.public / "backup").exists())
        # a check before *each* use: the CLI swapped after the up-front verify is still caught
        with self.assertRaises(agecli.AgeToolBroken):
            self.tool.encrypt(self.recipient, b"x")
        exe.unlink()
        with self.assertRaises(agecli.AgeToolBroken) as cm:
            self.tool.verify()
        self.assertEqual(cm.exception.reason, "age_tool_missing")

    def test_tool_swapped_between_checks(self) -> None:
        exe = self.tool.directory / agecli.AGE_EXE
        good = exe.read_bytes()
        real_verify = agecli.AgeTool.verify

        def verify_then_tamper(tool: agecli.AgeTool) -> None:
            real_verify(tool)
            exe.write_bytes(good + b"\0")  # swapped after the job's up-front check

        with mock.patch.object(agecli.AgeTool, "verify", verify_then_tamper):
            rc, _ = self._backup_job(self.src, self.holders)
        self.assertEqual(rc, 1)
        self.assertEqual(self._rejection(self.src, "backup_identity"), "age_tool_hash_mismatch")
        self.assertEqual([p.name for p in (self.src.public / "backup").iterdir()], [])  # staging removed

    def test_retire_then_keygen(self) -> None:
        blob = (self.src.secrets / identity.IDENTITY_FILE).read_bytes()
        for cfg in ({"confirm": "age1nope"}, {"confirm": self.tool.recipient_of(self.tool.keygen())}, {}):
            rc = run_job(self.src, _write_job(self.src, "retire.json", {"kind": "retire_identity", "config": cfg}))
            self.assertEqual(rc, 1)
            self.assertEqual((self.src.secrets / identity.IDENTITY_FILE).read_bytes(), blob)
        rc = run_job(self.src, _write_job(self.src, "retire.json", {"kind": "retire_identity", "config": {"confirm": self.recipient}}))
        self.assertEqual(rc, 0)
        self.assertFalse((self.src.secrets / identity.IDENTITY_FILE).exists())
        self.assertFalse((self.src.public / identity.RECIPIENT_FILE).exists())
        (retired,) = (self.src.secrets / identity.RETIRED_DIR).iterdir()
        self.assertEqual(retired.read_bytes(), blob)  # moved, never deleted
        self.assertEqual(run_job(self.src, _write_job(self.src, "keygen.json", {"kind": "keygen"})), 0)
        new = (self.src.public / identity.RECIPIENT_FILE).read_text(encoding="ascii").strip()
        self.assertTrue(new.startswith("age1pq1"))
        self.assertNotEqual(new, self.recipient)
        # retiring with recipient.txt missing (but an identity present) is refused
        (self.src.public / identity.RECIPIENT_FILE).unlink()
        rc = run_job(self.src, _write_job(self.src, "retire.json", {"kind": "retire_identity", "config": {"confirm": new}}))
        self.assertEqual(rc, 1)
        self.assertTrue((self.src.secrets / identity.IDENTITY_FILE).exists())

    def test_recover_share_cli_every_pair(self) -> None:
        import contextlib
        import io

        sys.path.insert(0, str(HERE))
        import recover_share

        age = str(_agetool.cached_tool().directory / agecli.AGE_EXE)
        manifest = self._backup()
        set_dir = self.src.public / "backup" / manifest["setId"]
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            rc = recover_share.main(["decrypt", str(set_dir / "alice.share.age"), "-i", str(self.holder_keys["alice"]),
                                     "--manifest", str(set_dir / "manifest.json"), "--age", age])
        self.assertEqual(rc, 0)
        self.assertEqual(shamir.Share.parse(out.getvalue().strip()).set_id, manifest["setId"])
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit):  # bob's share is not encrypted to alice's key
                recover_share.main(["decrypt", str(set_dir / "bob.share.age"), "-i", str(self.holder_keys["alice"]), "--age", age])

        # full holder -> operator flow for every pair: restore_prepare, two holders re-encrypt to the restore key
        # (decrypt and re-encrypt piped through this process only), make-job, run
        for i, pair in enumerate(itertools.combinations(self.holders, 2)):
            target = self._machine(f"machine-e{i}")
            self.assertEqual(run_job(target, _write_job(target, "prep.json", {"kind": "restore_prepare"})), 0)
            to = (target.public / keybackup.RESTORE_DIR / identity.RECIPIENT_FILE).read_text(encoding="ascii").strip()
            share_files = []
            for name in pair:
                out = io.StringIO()
                with contextlib.redirect_stdout(out):
                    self.assertEqual(recover_share.main(["decrypt", str(set_dir / f"{name}.share.age"), "-i",
                                                         str(self.holder_keys[name]), "--to", to, "--age", age]), 0)
                self.assertTrue(out.getvalue().startswith(keybackup.ARMOR_BEGIN))
                share_files.append(self.scratch / f"{name}-{i}.armored.txt")
                share_files[-1].write_text(out.getvalue(), encoding="ascii")
            job = target.jobs / "pending" / "restore-identity.json"
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(recover_share.main(["make-job", "--manifest", str(set_dir / "manifest.json"), "--out", str(job),
                                                     *map(str, share_files)]), 0)
            self.assertNotIn(b"fushi-shamir-v1", job.read_bytes())
            self.assertEqual(run_job(target, job), 0, pair)
            self.assertEqual((target.public / identity.RECIPIENT_FILE).read_text(encoding="ascii").strip(), self.recipient)
        self._assert_no_plaintext(list(self._share_texts(manifest).values()))

    def _assert_no_plaintext(self, share_texts: list[str]) -> None:
        ident = self.plain_identity.encode("ascii")
        needles = [ident, ident.lower(), ident.split(b"-")[-1], b"fushi-shamir-v1"]
        needles += [s.encode("ascii").split(b":")[-1] for s in share_texts]  # share bytes, hex
        self.assertEqual(_grep_tree(self.scratch, needles), [])
