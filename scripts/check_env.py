from __future__ import annotations

import argparse
import shutil
import stat
from dataclasses import dataclass
from pathlib import Path

CREDENTIAL_FILENAMES: tuple[str, ...] = ("access_token", "kaggle.json")
BYTES_PER_GIB = 1024**3


@dataclass(frozen=True)
class CredentialStatus:
    ok: bool
    kind: str | None
    mode: str | None
    size_bytes: int
    message: str


@dataclass(frozen=True)
class DiskStatus:
    ok: bool
    free_gb: float
    message: str


def default_data_root(cwd: Path | None = None) -> Path:
    resolved = (cwd or Path.cwd()).resolve()
    if resolved.parent.name == ".worktrees":
        return resolved.parent.parent / "data"
    return resolved / "data"


def validate_data_dir(target_dir: Path, data_root: Path | None = None) -> Path:
    root = (data_root or default_data_root()).resolve()
    resolved = target_dir.resolve()
    if resolved != root and root not in resolved.parents:
        raise ValueError(f"Target path {resolved} must reside inside {root}")
    return resolved


def check_kaggle_credentials(kaggle_dir: Path) -> CredentialStatus:
    if not kaggle_dir.exists() or not kaggle_dir.is_dir():
        return CredentialStatus(
            ok=False,
            kind=None,
            mode=None,
            size_bytes=0,
            message=f"Kaggle credential directory not found: {kaggle_dir}",
        )

    for filename in CREDENTIAL_FILENAMES:
        candidate = kaggle_dir / filename
        if not candidate.exists():
            continue
        meta = candidate.stat()
        if not stat.S_ISREG(meta.st_mode):
            continue
        mode_bits = stat.S_IMODE(meta.st_mode)
        mode_str = oct(mode_bits)
        size = meta.st_size
        if size <= 0:
            return CredentialStatus(
                ok=False,
                kind=filename,
                mode=mode_str,
                size_bytes=size,
                message=f"Kaggle credential file {filename} is empty (0 bytes).",
            )
        if mode_bits != 0o600:
            return CredentialStatus(
                ok=False,
                kind=filename,
                mode=mode_str,
                size_bytes=size,
                message=(
                    f"Kaggle credential file {filename} has mode {mode_str}; run chmod 0600 on it."
                ),
            )
        return CredentialStatus(
            ok=True,
            kind=filename,
            mode=mode_str,
            size_bytes=size,
            message=f"Found {filename} ({size} bytes, mode {mode_str}).",
        )

    return CredentialStatus(
        ok=False,
        kind=None,
        mode=None,
        size_bytes=0,
        message=f"No access_token or kaggle.json found in {kaggle_dir}.",
    )


def check_disk_space(target_dir: Path, min_free_gb: float = 45.0) -> DiskStatus:
    probe = target_dir.resolve()
    while not probe.exists() and probe != probe.parent:
        probe = probe.parent
    usage = shutil.disk_usage(probe)
    free_gb = usage.free / BYTES_PER_GIB
    ok = free_gb >= min_free_gb
    status = "OK" if ok else "FAIL"
    return DiskStatus(
        ok=ok,
        free_gb=free_gb,
        message=f"{status}: {free_gb:.1f} GiB free on {probe} (minimum {min_free_gb:.1f} GiB).",
    )


def find_seven_zip() -> str | None:
    return shutil.which("7z") or shutil.which("7zz")


def check_seven_zip() -> bool:
    return find_seven_zip() is not None


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Validate local environment for KKBox ingestion.")
    parser.add_argument(
        "--kaggle-dir",
        type=Path,
        default=Path.home() / ".kaggle",
        help="Directory holding Kaggle credentials (default: ~/.kaggle).",
    )
    parser.add_argument(
        "--target-dir",
        type=Path,
        default=default_data_root(),
        help="Target data directory for disk check (default: repo data/).",
    )
    parser.add_argument(
        "--min-free-gb",
        type=float,
        default=45.0,
        help="Minimum required free disk space in GiB (default: 45.0).",
    )
    args = parser.parse_args(argv)

    cred = check_kaggle_credentials(args.kaggle_dir)
    disk = check_disk_space(args.target_dir, min_free_gb=args.min_free_gb)
    seven_zip_path = find_seven_zip()
    seven_zip_ok = seven_zip_path is not None

    print(f"Credentials: {'OK' if cred.ok else 'FAIL'} - {cred.message}")
    print(f"Disk space:  {disk.message}")
    if seven_zip_ok:
        print(f"7-Zip:       OK - found {seven_zip_path}")
    else:
        print("7-Zip:       FAIL - neither 7z nor 7zz found on PATH (install sevenzip).")

    return 0 if (cred.ok and disk.ok and seven_zip_ok) else 1


if __name__ == "__main__":
    raise SystemExit(main())
