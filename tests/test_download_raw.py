from __future__ import annotations

import zipfile
from pathlib import Path
from typing import Any

import pytest

from scripts.download_raw import (
    EXPECTED_FILES,
    download_competition_files,
    extract_archives,
    validate_raw_dir,
)


def test_validate_raw_dir_rejects_outside_data(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    assert validate_raw_dir(data_root / "raw", data_root=data_root) == (data_root / "raw").resolve()

    with pytest.raises(ValueError):
        validate_raw_dir(tmp_path / "raw", data_root=data_root)

    with pytest.raises(ValueError):
        validate_raw_dir(Path("/tmp/kkbox-raw"), data_root=data_root)


def test_download_competition_files_invokes_kaggle_cli(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    raw_dir = data_root / "raw"
    calls: list[tuple[list[str], bool]] = []

    def fake_runner(cmd: list[str], *, check: bool = False, **_kwargs: Any) -> None:
        calls.append((cmd, check))

    ran = download_competition_files(
        raw_dir,
        competition="kkbox-churn-prediction-challenge",
        skip_existing=True,
        runner=fake_runner,
        data_root=data_root,
    )
    assert ran is True
    assert len(calls) == 1
    cmd, check = calls[0]
    assert check is True
    assert cmd[1:] == [
        "competitions",
        "download",
        "-c",
        "kkbox-churn-prediction-challenge",
        "-p",
        str(raw_dir.resolve()),
    ]


def test_download_competition_files_skips_when_zip_exists(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    raw_dir = data_root / "raw"
    raw_dir.mkdir(parents=True)
    (raw_dir / "kkbox-churn-prediction-challenge.zip").write_bytes(b"zip")
    calls: list[list[str]] = []

    def fake_runner(cmd: list[str], **_kwargs: Any) -> None:
        calls.append(cmd)

    ran = download_competition_files(
        raw_dir,
        skip_existing=True,
        runner=fake_runner,
        data_root=data_root,
    )
    assert ran is False
    assert calls == []


def test_download_competition_files_skips_when_all_csvs_exist(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    raw_dir = data_root / "raw"
    raw_dir.mkdir(parents=True)
    for name in EXPECTED_FILES:
        (raw_dir / name).write_text("col\n1\n")
    calls: list[list[str]] = []

    def fake_runner(cmd: list[str], **_kwargs: Any) -> None:
        calls.append(cmd)

    ran = download_competition_files(
        raw_dir,
        skip_existing=True,
        runner=fake_runner,
        data_root=data_root,
    )
    assert ran is False
    assert calls == []


def test_extract_archives_skips_7z_when_csv_exists(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    raw_dir = data_root / "raw"
    raw_dir.mkdir(parents=True)
    (raw_dir / "train.csv.7z").write_bytes(b"archive")
    (raw_dir / "train.csv").write_text("msno,is_churn\n")
    calls: list[list[str]] = []

    def fake_runner(cmd: list[str], **_kwargs: Any) -> None:
        calls.append(cmd)

    extracted = extract_archives(
        raw_dir,
        runner=fake_runner,
        seven_zip_bin="/opt/homebrew/bin/7zz",
        data_root=data_root,
    )
    assert extracted == []
    assert calls == []


def test_extract_archives_invokes_seven_zip_when_csv_missing(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    raw_dir = data_root / "raw"
    raw_dir.mkdir(parents=True)
    archive = raw_dir / "train.csv.7z"
    archive.write_bytes(b"archive")
    calls: list[tuple[list[str], bool]] = []

    def fake_runner(cmd: list[str], *, check: bool = False, **_kwargs: Any) -> None:
        calls.append((cmd, check))
        (raw_dir / "train.csv").write_text("msno,is_churn\n")

    extracted = extract_archives(
        raw_dir,
        runner=fake_runner,
        seven_zip_bin="/opt/homebrew/bin/7zz",
        data_root=data_root,
    )
    assert extracted == [raw_dir.resolve() / "train.csv"]
    assert calls == [
        (
            [
                "/opt/homebrew/bin/7zz",
                "e",
                "-y",
                f"-o{raw_dir.resolve()}",
                str(archive.resolve()),
            ],
            True,
        )
    ]


def test_extract_archives_finds_nested_7z_and_extracts_flat(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    raw_dir = data_root / "raw"
    nested = raw_dir / "data" / "churn_comp_refresh"
    nested.mkdir(parents=True)
    archive = nested / "transactions_v2.csv.7z"
    archive.write_bytes(b"archive")
    calls: list[list[str]] = []

    def fake_runner(cmd: list[str], **_kwargs: Any) -> None:
        calls.append(cmd)
        (raw_dir / "transactions_v2.csv").write_text("msno\n")

    extracted = extract_archives(
        raw_dir,
        runner=fake_runner,
        seven_zip_bin="/opt/homebrew/bin/7zz",
        data_root=data_root,
    )
    assert extracted == [raw_dir.resolve() / "transactions_v2.csv"]
    assert calls == [
        [
            "/opt/homebrew/bin/7zz",
            "e",
            "-y",
            f"-o{raw_dir.resolve()}",
            str(archive.resolve()),
        ]
    ]


def test_extract_archives_handles_zip_and_skips_existing_csv(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    raw_dir = data_root / "raw"
    raw_dir.mkdir(parents=True)
    outer_zip = raw_dir / "kkbox-churn-prediction-challenge.zip"
    with zipfile.ZipFile(outer_zip, "w") as zf:
        zf.writestr("train.csv.7z", b"fake-7z")
        zf.writestr("members_v3.csv.7z", b"fake-7z")
    (raw_dir / "train.csv").write_text("already-extracted\n")

    extracted = extract_archives(
        raw_dir,
        runner=lambda *_a, **_kw: None,
        seven_zip_bin="/opt/homebrew/bin/7zz",
        data_root=data_root,
    )
    assert not (raw_dir / "train.csv.7z").exists()
    assert (raw_dir / "members_v3.csv.7z").exists()
    assert raw_dir.resolve() / "members_v3.csv.7z" in extracted


def test_extract_archives_rejects_zip_slip(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    raw_dir = data_root / "raw"
    raw_dir.mkdir(parents=True)
    outer_zip = raw_dir / "malicious.zip"
    with zipfile.ZipFile(outer_zip, "w") as zf:
        zf.writestr("../escape.csv", b"evil")

    with pytest.raises(ValueError, match="outside"):
        extract_archives(
            raw_dir,
            runner=lambda *_a, **_kw: None,
            seven_zip_bin="/opt/homebrew/bin/7zz",
            data_root=data_root,
        )
