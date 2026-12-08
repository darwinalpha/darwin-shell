"""Worker suite: the resident server loop and the bash client that drives it."""

from __future__ import annotations

import os
import subprocess
import sys
import time
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[1]
TESTS = Path(__file__).resolve().parent
SHARE = REPO / "src" / "darwin_shell" / "share"


def _server(dir_: Path, name: str, handler: str, *extra: str) -> subprocess.Popen:
    env = {**os.environ, "PYTHONPATH": str(TESTS), "PYTHONUNBUFFERED": "1"}
    return subprocess.Popen(
        [sys.executable, "-m", "darwin_shell.worker_server",
         "--dir", str(dir_), "--name", name, "--handler", handler, *extra],
        env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )


def _wait_for(path: Path, timeout: float = 20.0) -> bool:
    deadline = time.time() + timeout
    while time.time() < deadline:
        if path.exists():
            return True
        time.sleep(0.02)
    return False


def _request(dir_: Path, name: str, request_id: str, payload: str) -> Path:
    base = dir_ / name
    tmp = base / "req" / f"{request_id}.req.tmp"
    tmp.write_text(payload, encoding="utf-8")
    os.replace(tmp, base / "req" / f"{request_id}.req")
    return base / "res" / f"{request_id}.res"


@pytest.fixture()
def spool(tmp_path: Path):
    proc = _server(tmp_path, "t", "handlers:echo", "--idle-timeout", "20")
    try:
        assert _wait_for(tmp_path / "t" / "ready"), proc.stderr.read()
        yield tmp_path, proc
    finally:
        (tmp_path / "t" / "stop").write_text("", encoding="utf-8")
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:  # pragma: no cover - hang guard
            proc.kill()


def test_serves_requests_in_order_and_reports_its_own_pid(spool):
    directory, proc = spool
    base = directory / "t"

    for index in ("000001", "000002"):
        response = _request(directory, "t", index, f"payload-{index}")
        assert _wait_for(response), f"no response for {index}"
        assert response.read_text(encoding="utf-8") == f"echo:payload-{index}"
        # The request file is consumed so a restart cannot replay it.
        assert not (base / "req" / f"{index}.req").exists()

    # The launcher owns "pid"; the server keeps its python pid separately
    # (on Windows these are different id spaces).
    assert (base / "pid.python").is_file()
    assert proc.poll() is None


def test_handler_failure_is_reported_without_killing_the_worker(tmp_path: Path):
    proc = _server(tmp_path, "b", "handlers:boom", "--idle-timeout", "20")
    try:
        assert _wait_for(tmp_path / "b" / "ready"), proc.stderr.read()
        response = _request(tmp_path, "b", "000001", "x")
        error = tmp_path / "b" / "res" / "000001.err"
        assert _wait_for(error)
        assert "boom on x" in error.read_text(encoding="utf-8")
        assert response.is_file()           # empty response, but delivered
        assert proc.poll() is None          # the loop survives

        # Still serving afterwards.
        (tmp_path / "b" / "stop").write_text("", encoding="utf-8")
        assert proc.wait(timeout=10) == 0
        assert (tmp_path / "b" / "exit").read_text(encoding="utf-8").strip() == "stopped"
    finally:
        if proc.poll() is None:  # pragma: no cover
            proc.kill()


def test_responses_are_retained_not_deleted_by_the_client(tmp_path: Path):
    """The client only reads; the server keeps the last N responses.

    Deleting from the client cost a process spawn per request on the caller's
    critical path -- measurable on Windows, pointless anywhere.
    """
    from darwin_shell.worker_server import RESPONSE_RETENTION

    proc = _server(tmp_path, "r", "handlers:echo", "--idle-timeout", "60")
    try:
        assert _wait_for(tmp_path / "r" / "ready"), proc.stderr.read()
        total = RESPONSE_RETENTION + 3
        for index in range(total):
            response = _request(tmp_path, "r", f"{index:06d}", f"p{index}")
            assert _wait_for(response, timeout=30), f"no response {index}"

        kept = sorted(p.name for p in (tmp_path / "r" / "res").glob("*.res"))
        assert len(kept) == RESPONSE_RETENTION
        # The newest is there, the oldest was pruned by the server.
        assert f"{total - 1:06d}.res" in kept
        assert "000000.res" not in kept
    finally:
        (tmp_path / "r" / "stop").write_text("", encoding="utf-8")
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:  # pragma: no cover
            proc.kill()


def test_responses_are_retained_not_deleted_by_the_client(tmp_path: Path):
    """The client only reads; the server keeps the last N responses.

    Deleting from the client cost a process spawn per request on the caller's
    critical path -- measurable on Windows, pointless anywhere.
    """
    from darwin_shell.worker_server import RESPONSE_RETENTION

    proc = _server(tmp_path, "r", "handlers:echo", "--idle-timeout", "60")
    try:
        assert _wait_for(tmp_path / "r" / "ready"), proc.stderr.read()
        total = RESPONSE_RETENTION + 3
        for index in range(total):
            response = _request(tmp_path, "r", f"{index:06d}", f"p{index}")
            assert _wait_for(response, timeout=30), f"no response {index}"

        kept = sorted(p.name for p in (tmp_path / "r" / "res").glob("*.res"))
        assert len(kept) == RESPONSE_RETENTION
        # The newest is there, the oldest was pruned by the server.
        assert f"{total - 1:06d}.res" in kept
        assert "000000.res" not in kept
    finally:
        (tmp_path / "r" / "stop").write_text("", encoding="utf-8")
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:  # pragma: no cover
            proc.kill()


def test_max_units_stops_the_server(tmp_path: Path):
    proc = _server(tmp_path, "m", "handlers:echo", "--max-units", "1")
    assert _wait_for(tmp_path / "m" / "ready"), proc.stderr.read()
    _request(tmp_path, "m", "000001", "only")
    assert proc.wait(timeout=20) == 0
    assert (tmp_path / "m" / "exit").read_text(encoding="utf-8").strip() == "max-units"


def test_worker_recycles_after_consecutive_failures(tmp_path: Path):
    """--fail-codes owns failure semantics; the breaker recycles on a streak."""
    proc = _server(
        tmp_path, "f", "handlers:code_only",
        "--max-consecutive-failures", "3", "--fail-codes", "3",
    )
    assert _wait_for(tmp_path / "f" / "ready"), proc.stderr.read()
    for index in range(3):
        response = _request(tmp_path, "f", f"{index:06d}", "3")
        assert _wait_for(response, timeout=30), f"no response {index}"
        assert response.read_text(encoding="utf-8") == "3"
    assert proc.wait(timeout=15) == 0
    assert (tmp_path / "f" / "exit").read_text(encoding="utf-8").strip() == (
        "max-consecutive-failures"
    )


def test_fail_codes_whitelist_does_not_trip_breaker(tmp_path: Path):
    """A long streak of business codes (5) must not recycle the worker."""
    proc = _server(
        tmp_path, "w", "handlers:code_with_line",
        "--max-consecutive-failures", "3", "--fail-codes", "1,2,3-4,7",
    )
    assert _wait_for(tmp_path / "w" / "ready"), proc.stderr.read()
    for index in range(5):
        response = _request(tmp_path, "w", f"{index:06d}", f"line-{index}")
        assert _wait_for(response, timeout=30), f"no response {index}"
        assert response.read_text(encoding="utf-8") == f"5\tline-{index}"
    assert proc.poll() is None, "exit-5 is a normal outcome, not a worker failure"
    (tmp_path / "w" / "stop").write_text("", encoding="utf-8")
    assert proc.wait(timeout=15) == 0


def test_legacy_fail_prefix_still_works(tmp_path: Path):
    """Callers that have not migrated keep the old prefix-based breaker."""
    proc = _server(
        tmp_path, "l", "handlers:legacy_fail", "--max-consecutive-failures", "2"
    )
    assert _wait_for(tmp_path / "l" / "ready"), proc.stderr.read()
    for index in range(2):
        response = _request(tmp_path, "l", f"{index:06d}", "3")
        assert _wait_for(response, timeout=30), f"no response {index}"
        assert response.read_text(encoding="utf-8") == "FAIL\t3"
    assert proc.wait(timeout=15) == 0
    assert (tmp_path / "l" / "exit").read_text(encoding="utf-8").strip() == (
        "max-consecutive-failures"
    )


def test_on_exit_hook_runs_once(tmp_path: Path):
    """The teardown hook must run even when the server is stopped by a file."""
    exit_file = tmp_path / "hook.txt"
    env = {**os.environ, "PYTHONPATH": str(TESTS), "WORKER_EXIT_FILE": str(exit_file)}
    proc = subprocess.Popen(
        [sys.executable, "-m", "darwin_shell.worker_server",
         "--dir", str(tmp_path), "--name", "x", "--handler", "handlers:echo",
         "--on-exit", "handlers:note_exit", "--idle-timeout", "60"],
        env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    assert _wait_for(tmp_path / "x" / "ready"), proc.stderr.read()
    (tmp_path / "x" / "stop").write_text("", encoding="utf-8")
    assert proc.wait(timeout=15) == 0
    assert exit_file.read_text(encoding="utf-8") == "closed\n"


def test_bash_client_start_request_stop(tmp_path: Path):
    """The client half: start -> request (twice, one via --into) -> stop."""
    script = f"""
set -u
. "{SHARE}/bootstrap.sh"
dsh::use core log worker
dsh::worker::start t --dir "{tmp_path}" --cmd "{sys.executable} -m darwin_shell.worker_server --handler handlers:echo --idle-timeout 30" || exit $?
dsh::worker::alive t --dir "{tmp_path}" || exit 20
dsh::worker::request t --dir "{tmp_path}" --payload one || exit $?
dsh::worker::request t --dir "{tmp_path}" --payload two --into REPLY || exit $?
printf 'into=%s\\n' "$REPLY"
dsh::worker::stop t --dir "{tmp_path}"
dsh::worker::alive t --dir "{tmp_path}" && exit 21
exit 0
"""
    env = {**os.environ, "PYTHONPATH": str(TESTS), "DARWIN_SH_LIB_DIR": str(SHARE)}
    result = subprocess.run(
        ["bash", "-c", script], env=env, capture_output=True, text=True, timeout=180
    )
    assert result.returncode == 0, result.stderr
    assert "echo:one" in result.stdout
    assert "into=echo:two" in result.stdout


def test_client_reports_a_dead_worker(tmp_path: Path):
    script = f"""
set -u
. "{SHARE}/bootstrap.sh"
dsh::use core log worker
dsh::worker::request missing --dir "{tmp_path}" --payload x
echo "rc=$?"
"""
    env = {**os.environ, "PYTHONPATH": str(TESTS), "DARWIN_SH_LIB_DIR": str(SHARE)}
    result = subprocess.run(
        ["bash", "-c", script], env=env, capture_output=True, text=True, timeout=60
    )
    assert "rc=9" in result.stdout
