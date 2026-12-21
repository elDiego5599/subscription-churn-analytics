from __future__ import annotations

import os
from collections import namedtuple
from pathlib import Path

import pytest

from scripts.check_env import (
    check_disk_space,
    check_kaggle_credentials,
    check_seven_zip,
    default_data_root,
    find_seven_zip,
    validate_data_dir,
)

Usage = namedtuple("Usage", ["total", "used", "free"])


def test_missing_kaggle_dir_fails(tmp_path: Path) -> None:
    status = check_kaggle_credentials(tmp_path / "missing")
    assert not status.ok
    assert status.kind is None
    assert "not found" in status.message.lower()


def test_empty_kaggle_dir_fails(tmp_path: Path) -> None:
    status = check_kaggle_credentials(tmp_path)
    assert not status.ok
    assert status.kind is None


def test_access_token_valid_mode_and_size(tmp_path: Path) -> None:
    token = tmp_path / "access_token"
    token.write_bytes(b"placeholder-token-value")
    os.chmod(token, 0o600)

    status = check_kaggle_credentials(tmp_path)
    assert status.ok
    assert status.kind == "access_token"
    assert status.mode == "0o600"
    assert status.size_bytes == len(b"placeholder-token-value")
    assert "placeholder-token-value" not in status.message


def test_access_token_permissive_mode_rejected(tmp_path: Path) -> None:
    token = tmp_path / "access_token"
    token.write_bytes(b"placeholder-token-value")
    os.chmod(token, 0o644)

    status = check_kaggle_credentials(tmp_path)
    assert not status.ok
    assert status.kind == "access_token"
    assert status.mode == "0o644"
    assert "0600" in status.message


def test_access_token_empty_rejected(tmp_path: Path) -> None:
    token = tmp_path / "access_token"
    token.write_bytes(b"")
    os.chmod(token, 0o600)

    status = check_kaggle_credentials(tmp_path)
    assert not status.ok
    assert status.kind == "access_token"
    assert status.size_bytes == 0


def test_legacy_kaggle_json_valid(tmp_path: Path) -> None:
    cred = tmp_path / "kaggle.json"
    cred.write_bytes(b'{"username":"u","key":"k"}')
    os.chmod(cred, 0o600)

    status = check_kaggle_credentials(tmp_path)
    assert status.ok
    assert status.kind == "kaggle.json"
    assert status.mode == "0o600"
    assert status.size_bytes > 0


def test_check_disk_space_pass_and_fail(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    target = tmp_path / "nested" / "raw"

    monkeypatch.setattr(
        "scripts.check_env.shutil.disk_usage",
        lambda _p: Usage(100 * 1024**3, 40 * 1024**3, 60 * 1024**3),
    )
    ok_status = check_disk_space(target, min_free_gb=45.0)
    assert ok_status.ok
    assert ok_status.free_gb == pytest.approx(60.0)

    monkeypatch.setattr(
        "scripts.check_env.shutil.disk_usage",
        lambda _p: Usage(100 * 1024**3, 80 * 1024**3, 20 * 1024**3),
    )
    fail_status = check_disk_space(target, min_free_gb=45.0)
    assert not fail_status.ok
    assert fail_status.free_gb == pytest.approx(20.0)


def test_find_and_check_seven_zip(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(
        "scripts.check_env.shutil.which",
        lambda name: "/opt/homebrew/bin/7zz" if name == "7zz" else None,
    )
    assert find_seven_zip() == "/opt/homebrew/bin/7zz"
    assert check_seven_zip() is True

    monkeypatch.setattr("scripts.check_env.shutil.which", lambda _name: None)
    assert find_seven_zip() is None
    assert check_seven_zip() is False


def test_default_data_root_handles_worktree(tmp_path: Path) -> None:
    main_repo = tmp_path / "repo"
    worktree = main_repo / ".worktrees" / "ingest-profile"
    worktree.mkdir(parents=True)

    assert default_data_root(main_repo) == main_repo / "data"
    assert default_data_root(worktree) == main_repo / "data"


def test_validate_data_dir_allows_subpath_and_rejects_escape(tmp_path: Path) -> None:
    data_root = tmp_path / "data"
    assert validate_data_dir(data_root, data_root=data_root) == data_root.resolve()
    assert (
        validate_data_dir(data_root / "raw", data_root=data_root) == (data_root / "raw").resolve()
    )

    with pytest.raises(ValueError):
        validate_data_dir(tmp_path, data_root=data_root)

    with pytest.raises(ValueError):
        validate_data_dir(data_root / ".." / "outside", data_root=data_root)
