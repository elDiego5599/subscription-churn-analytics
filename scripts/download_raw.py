from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
import zipfile
from collections.abc import Callable
from pathlib import Path

from scripts.check_env import (
    check_disk_space,
    check_kaggle_credentials,
    check_seven_zip,
    default_data_root,
    find_seven_zip,
    validate_data_dir,
)

EXPECTED_FILES: tuple[str, ...] = (
    "members_v3.csv",
    "transactions.csv",
    "transactions_v2.csv",
    "train.csv",
    "train_v2.csv",
    "user_logs.csv",
    "user_logs_v2.csv",
)

DEFAULT_COMPETITION = "kkbox-churn-prediction-challenge"


def validate_raw_dir(raw_dir: Path, data_root: Path | None = None) -> Path:
    return validate_data_dir(raw_dir, data_root=data_root)


def _find_kaggle_bin() -> str:
    sibling = Path(sys.executable).parent / "kaggle"
    if sibling.exists():
        return str(sibling)
    return shutil.which("kaggle") or "kaggle"


def download_competition_files(
    raw_dir: Path,
    competition: str = DEFAULT_COMPETITION,
    skip_existing: bool = True,
    runner: Callable[..., object] = subprocess.run,
    data_root: Path | None = None,
) -> bool:
    resolved = validate_raw_dir(raw_dir, data_root=data_root)
    resolved.mkdir(parents=True, exist_ok=True)

    all_csvs_present = all((resolved / name).exists() for name in EXPECTED_FILES)
    zip_present = (resolved / f"{competition}.zip").exists()
    if skip_existing and (all_csvs_present or zip_present):
        return False

    cmd = [
        _find_kaggle_bin(),
        "competitions",
        "download",
        "-c",
        competition,
        "-p",
        str(resolved),
    ]
    runner(cmd, check=True)
    return True


def _extract_zip_file(zip_path: Path, raw_dir: Path) -> list[Path]:
    extracted: list[Path] = []
    with zipfile.ZipFile(zip_path, "r") as zf:
        for member in zf.infolist():
            if member.is_dir():
                continue
            target = (raw_dir / member.filename).resolve()
            if raw_dir not in target.parents:
                raise ValueError(f"Zip member {member.filename!r} resolves outside {raw_dir}")
            if target.exists():
                continue
            if target.name.endswith(".csv.7z"):
                csv_name = target.name.removesuffix(".7z")
                if target.with_name(csv_name).exists() or (raw_dir / csv_name).exists():
                    continue
            target.parent.mkdir(parents=True, exist_ok=True)
            tmp_target = target.with_name(f".{target.name}.tmp")
            try:
                with zf.open(member, "r") as src, tmp_target.open("wb") as dst:
                    shutil.copyfileobj(src, dst)
                tmp_target.replace(target)
            except Exception:
                if tmp_target.exists():
                    tmp_target.unlink()
                raise
            extracted.append(target)
    return extracted


def extract_archives(
    raw_dir: Path,
    runner: Callable[..., object] = subprocess.run,
    seven_zip_bin: str | None = None,
    data_root: Path | None = None,
) -> list[Path]:
    resolved = validate_raw_dir(raw_dir, data_root=data_root)
    extracted: list[Path] = []

    for zip_path in sorted(resolved.glob("*.zip")):
        extracted.extend(_extract_zip_file(zip_path, resolved))

    seven_zip_archives = sorted(resolved.rglob("*.7z"))
    if not seven_zip_archives:
        return extracted

    bin_path: str | None = None
    for archive in seven_zip_archives:
        target_name = archive.name.removesuffix(".7z")
        target_path = resolved / target_name
        if target_path.exists():
            continue
        if bin_path is None:
            bin_path = seven_zip_bin or find_seven_zip()
            if bin_path is None:
                raise RuntimeError("Neither 7z nor 7zz found on PATH; install sevenzip.")
        cmd = [bin_path, "e", "-y", f"-o{resolved}", str(archive)]
        runner(cmd, check=True)
        extracted.append(target_path)

    return extracted


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Download and extract KKBox raw files.")
    parser.add_argument(
        "--raw-dir",
        type=Path,
        default=default_data_root() / "raw",
        help="Target raw data directory inside data/ (default: data/raw).",
    )
    parser.add_argument(
        "--competition",
        default=DEFAULT_COMPETITION,
        help=f"Kaggle competition slug (default: {DEFAULT_COMPETITION}).",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Re-download even if raw archives or CSVs already exist.",
    )
    parser.add_argument(
        "--min-free-gb",
        type=float,
        default=45.0,
        help="Minimum free disk space in GiB before downloading (default: 45.0).",
    )
    args = parser.parse_args(argv)

    cred = check_kaggle_credentials(Path.home() / ".kaggle")
    disk = check_disk_space(args.raw_dir, min_free_gb=args.min_free_gb)
    seven_zip_ok = check_seven_zip()

    if not cred.ok:
        print(f"FAIL: {cred.message}")
        return 1
    if not disk.ok:
        print(disk.message)
        return 1
    if not seven_zip_ok:
        print("FAIL: neither 7z nor 7zz found on PATH (install sevenzip).")
        return 1

    downloaded = download_competition_files(
        args.raw_dir,
        competition=args.competition,
        skip_existing=not args.force,
    )
    print("Downloaded competition archive." if downloaded else "Download skipped (already exists).")

    extracted = extract_archives(args.raw_dir)
    print(f"Extracted {len(extracted)} file(s).")

    resolved = validate_raw_dir(args.raw_dir)
    missing: list[str] = []
    for name in EXPECTED_FILES:
        path = resolved / name
        if path.exists():
            size_mib = path.stat().st_size / (1024**2)
            print(f"  {name}: {size_mib:.1f} MiB")
        else:
            print(f"  {name}: MISSING")
            missing.append(name)

    if missing:
        print(f"FAIL: missing expected file(s): {', '.join(missing)}")
        return 1

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
