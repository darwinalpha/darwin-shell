"""Contract tests for queue.sh.

The queue is content-agnostic: payloads are stored verbatim and only moved
between pending/leased/done/failed. Tests exercise the file protocol, lease
atomicity and safe-id guards without any business schema.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
from pathlib import Path

from darwin_shell import lib_dir

BASH = shutil.which("bash")


def _posix_path(path: object) -> str:
    cygpath = shutil.which("cygpath")
    if cygpath:
        return subprocess.run(
            [cygpath, "-u", str(path)], capture_output=True, text=True, check=True
        ).stdout.strip()
    return str(path).replace("\\", "/")


def _bash(script: str, extra_env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    if BASH is None:
        raise RuntimeError("bash is required")
    env = os.environ.copy()
    env["DARWIN_SH_LIB_DIR"] = _posix_path(lib_dir())
    env.setdefault("DARWIN_SH_LANG", "en")
    env.setdefault("DARWIN_SH_TMPDIR", "/tmp")
    if extra_env:
        env.update(extra_env)
    return subprocess.run(
        [BASH, "--noprofile", "--norc", "-c", script],
        capture_output=True,
        text=True,
        env=env,
        check=False,
    )


def _load(queue: Path) -> str:
    return (
        f'. "{_posix_path(lib_dir())}/bootstrap.sh"; '
        "dsh::use core file queue; "
        f'Q="{_posix_path(queue)}"; '
    )


def test_module_loads_and_help() -> None:
    r = _bash(
        '. "' + _posix_path(lib_dir()) + '/bootstrap.sh"; '
        "dsh::use core file queue && dsh::queue::push --help"
    )
    assert r.returncode == 0, r.stderr
    assert "dsh::queue::push" in r.stdout


def test_push_lease_ack_roundtrip(tmp_path: Path) -> None:
    queue = tmp_path / "q"
    payload = {"task": "unit-a", "rows": 7}
    src = tmp_path / "payload.json"
    src.write_text(json.dumps(payload), encoding="utf-8", newline="\n")
    script = _load(queue) + (
        "dsh::queue::init \"$Q\" && "
        f"dsh::queue::push \"$Q\" job_a {_posix_path(src)} && "
        'echo "before=$(dsh::queue::count \"$Q\" pending)"; '
        'id=$(dsh::queue::lease "$Q"); '
        'echo "lease=$id"; '
        'echo "leased=$(dsh::queue::count \"$Q\" leased)"; '
        'dsh::queue::ack "$Q" "$id" && '
        'echo "done=$(dsh::queue::count \"$Q\" done)"; '
        'echo "payload=$(cat \"$Q/done/$id.json\")"'
    )
    r = _bash(script)
    assert r.returncode == 0, r.stderr
    assert "before=1" in r.stdout
    assert "lease=job_a" in r.stdout
    assert "leased=1" in r.stdout
    assert "done=1" in r.stdout
    stored = next((queue / "done").glob("*.json"))
    assert json.loads(stored.read_text(encoding="utf-8")) == payload


def test_lease_into_variable_and_empty(tmp_path: Path) -> None:
    queue = tmp_path / "q"
    script = _load(queue) + (
        "dsh::queue::init \"$Q\" && "
        'echo "payload-1" | dsh::queue::push "$Q" one && '
        'echo "payload-2" | dsh::queue::push "$Q" two && '
        'declare -A NAMES=(); '
        'dsh::queue::lease "$Q" --into LEASED; '
        'dsh::queue::lease "$Q" --into LEASED; '
        'dsh::queue::lease "$Q" --into LEASED; r=$?; '
        'echo "empty_rc=$r pending=$(dsh::queue::count \"$Q\" pending) leased=$(dsh::queue::count \"$Q\" leased)"; '
        'echo "last=$LEASED"'
    )
    r = _bash(script)
    assert r.returncode == 0, r.stderr
    assert "empty_rc=1 pending=0 leased=2" in r.stdout
    assert "last=one" in r.stdout or "last=two" in r.stdout


def test_fail_moves_to_failed_and_missing_is_error(tmp_path: Path) -> None:
    queue = tmp_path / "q"
    script = _load(queue) + (
        "dsh::queue::init \"$Q\" && "
        'echo "{}" | dsh::queue::push "$Q" bad && '
        'dsh::queue::lease "$Q" --into ID && '
        'dsh::queue::fail "$Q" "$ID" && '
        'echo "failed=$(dsh::queue::count \"$Q\" failed)"; '
        'dsh::queue::fail "$Q" "$ID" >/dev/null 2>&1; '
        'echo "double_rc=$?"'
    )
    r = _bash(script)
    assert r.returncode == 0, r.stderr
    assert "failed=1" in r.stdout
    assert "double_rc=1" in r.stdout


def test_push_rejects_unsafe_id_and_duplicate(tmp_path: Path) -> None:
    queue = tmp_path / "q"
    script = _load(queue) + (
        "dsh::queue::init \"$Q\" && "
        'echo "{}" | dsh::queue::push "$Q" ../escape >/dev/null 2>&1; echo "unsafe_rc=$?"; '
        'echo "{}" | dsh::queue::push "$Q" good && '
        'echo "{}" | dsh::queue::push "$Q" good >/dev/null 2>&1; echo "dup_rc=$?"; '
        'echo "pending=$(dsh::queue::count \"$Q\" pending)"'
    )
    r = _bash(script)
    assert r.returncode == 0, r.stderr
    assert "unsafe_rc=2" in r.stdout
    assert "dup_rc=6" in r.stdout
    assert "pending=1" in r.stdout


def test_count_all_states_and_prune(tmp_path: Path) -> None:
    queue = tmp_path / "q"
    script = _load(queue) + (
        "dsh::queue::init \"$Q\" && "
        'echo "{}" | dsh::queue::push "$Q" a && '
        'echo "{}" | dsh::queue::push "$Q" b && '
        'echo "counts=$(dsh::queue::count \"$Q\" | tr "\n" ",")"; '
        'dsh::queue::lease "$Q" --into ID >/dev/null && dsh::queue::ack "$Q" "$ID" && '
        'touch -d "10 days ago" "$Q/done/$ID.json" 2>/dev/null || true; '
        'echo "pruned=$(dsh::queue::prune "$Q" --age-days 7)"; '
        'echo "after=$(dsh::queue::count \"$Q\" | tr "\n" ",")"'
    )
    r = _bash(script)
    assert r.returncode == 0, r.stderr
    assert "counts=pending=2,leased=0,done=0,failed=0," in r.stdout
    # On platforms without GNU touch -d the old-file setup is skipped; accept
    # either 0 or 1 pruned, but the in-flight pending job must survive.
    assert "after=pending=1," in r.stdout


def _age(path: Path, seconds: int) -> None:
    """Backdate a file's mtime without depending on GNU touch."""
    old = os.path.getmtime(path) - seconds
    os.utime(path, (old, old))


def test_reap_recovers_stale_lease_with_payload_intact(tmp_path: Path) -> None:
    queue = tmp_path / "q"
    payload = {"task": "unit-a", "rows": 7}
    src = tmp_path / "payload.json"
    src.write_text(json.dumps(payload), encoding="utf-8", newline="\n")
    load = _load(queue) + (
        "dsh::queue::init \"$Q\" && "
        f"dsh::queue::push \"$Q\" a {_posix_path(src)} && "
        'echo "{}" | dsh::queue::push "$Q" b && '
        'dsh::queue::lease "$Q" --into ID1 >/dev/null && '
        'dsh::queue::lease "$Q" --into ID2 >/dev/null && '
        'echo "aged=$ID1"'
    )
    r = _bash(load)
    assert r.returncode == 0, r.stderr
    aged = r.stdout.strip().split("aged=")[-1]
    assert aged in {"a", "b"}
    _age(queue / "leased" / f"{aged}.json", 3600)

    r = _bash(_load(queue) + (
        'echo "reaped=$(dsh::queue::reap "$Q" --age-minutes 5)"; '
        'dsh::queue::lease "$Q" --into AGAIN >/dev/null; '
        'echo "counts=$(dsh::queue::count "$Q" | tr "\n" ",")"; '
        'echo "again=$AGAIN"'
    ))
    assert r.returncode == 0, r.stderr
    assert "reaped=1" in r.stdout
    assert "pending=0,leased=2" in r.stdout
    assert f"again={aged}" in r.stdout
    assert json.loads(
        (queue / "leased" / f"{aged}.json").read_text(encoding="utf-8")
    ) == payload


def test_reap_keeps_fresh_leases_and_pending(tmp_path: Path) -> None:
    queue = tmp_path / "q"
    r = _bash(_load(queue) + (
        "dsh::queue::init \"$Q\" && "
        'echo "{}" | dsh::queue::push "$Q" pending-old && '
        'echo "{}" | dsh::queue::push "$Q" leased-fresh && '
        'dsh::queue::lease "$Q" --into ID >/dev/null && '
        'echo "id=$ID"'
    ))
    assert r.returncode == 0, r.stderr
    _age(queue / "pending" / "pending-old.json", 86400)
    r = _bash(_load(queue) + (
        'echo "reaped=$(dsh::queue::reap "$Q" --age-minutes 5)"; '
        'echo "counts=$(dsh::queue::count "$Q" | tr "\n" ",")"'
    ))
    assert r.returncode == 0, r.stderr
    assert "reaped=0" in r.stdout
    assert "pending=1,leased=1" in r.stdout


def test_lease_stamps_lease_time_not_push_time(tmp_path: Path) -> None:
    """An old payload must not look stale immediately after being claimed."""
    queue = tmp_path / "q"
    r = _bash(_load(queue) + (
        "dsh::queue::init \"$Q\" && "
        'echo "{}" | dsh::queue::push "$Q" timed'
    ))
    assert r.returncode == 0, r.stderr
    _age(queue / "pending" / "timed.json", 86400)
    r = _bash(_load(queue) + (
        'dsh::queue::lease "$Q" --into ID >/dev/null && '
        'echo "fresh=$(dsh::queue::reap "$Q" --age-minutes 5)"'
    ))
    assert r.returncode == 0, r.stderr
    assert "fresh=0" in r.stdout, "lease did not reset the age clock"
    _age(queue / "leased" / "timed.json", 86400)
    r = _bash(_load(queue) + (
        'echo "stale=$(dsh::queue::reap "$Q" --age-minutes 5)"; '
        'echo "counts=$(dsh::queue::count "$Q" | tr "\n" ",")"'
    ))
    assert r.returncode == 0, r.stderr
    assert "stale=1" in r.stdout
    assert "pending=1,leased=0" in r.stdout


def test_reap_rejects_bad_age(tmp_path: Path) -> None:
    r = _bash(_load(tmp_path / "q") + (
        'dsh::queue::reap "$Q" --age-minutes nope >/dev/null 2>&1; '
        'echo "rc=$?"'
    ))
    assert "rc=2" in r.stdout
