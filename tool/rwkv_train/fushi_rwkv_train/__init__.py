"""Fushi RWKV retraining toolkit (see tool/rwkv_train/README.md).

Security boundary in one line: donation *content* (card words + lookup events) is only ever held in
memory of a process running as the dedicated ``fushitrain`` Windows account. Ciphertext on disk, plaintext
in RAM, metrics-only logs. ``secure_log.install`` must be the first thing a job does.
"""

__all__ = ["__version__"]
__version__ = "1"
