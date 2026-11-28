"""Contract tests for notify.sh.

Rendering is data-driven and separable from delivery. Transports declare their
own capacity, receive the full message on stdin and own their exit codes.
"""

from __future__ import annotations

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


LOAD = 'source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90; dsh::use notify || exit 91'

CAPTURE = r'''
_capture() {
  cat > "$DSH_MSG_FILE"
  printf 'E=%s N=%s\n' "$1" "$2"
  return "${DSH_CAPTURE_RC:-0}"
}
'''


def test_help_and_no_source_side_effects() -> None:
    result = _bash(
        'before="$-"\n' + LOAD + r'''
after="$-"
[[ "$before" == "$after" ]] || exit 10
[[ -z "$(trap -p)" ]] || exit 11
for fn in configure render send from_result; do
  dsh::notify::"$fn" --help >/dev/null || { echo "no help: $fn" >&2; exit 12; }
done
dsh::notify::transport::register --help >/dev/null || exit 13
dsh::notify::formatter::register --help >/dev/null || exit 14
echo ok
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_render_is_data_driven_and_keeps_repeated_list_items(tmp_path: Path) -> None:
    result = _bash(
        LOAD + r'''
out="$(dsh::notify::render done script=fetch success=98 fail=2 \
  report=/tmp/report.json "list:failed=a b" "list:failed=c/d" \
  "msg:error=bad \\ path")" || exit 10
[[ "$out" == *"[OK]"* ]] || exit 11
[[ "$out" == *"fetch"* ]] || exit 12
[[ "$out" == *"success=98"* && "$out" == *"fail=2"* ]] || exit 13
[[ "$out" == *"  - a b"* && "$out" == *"  - c/d"* ]] || exit 14
[[ "$out" == *"  - bad \\ path"* ]] || exit 15
[[ "$out" == *"Report: /tmp/report.json"* ]] || exit 16
echo ok
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_labels_and_headline_avoid_duplicate_counters() -> None:
    result = _bash(
        LOAD + r'''
dsh::notify::configure --label success=成功 --label fail=失败 || exit 10
out="$(dsh::notify::render done script=fetch success=1 headline="OK 1")" || exit 11
[[ "$out" == *"OK 1"* ]] || exit 12
[[ "$out" == *"成功: 1"* ]] || exit 13
[[ "$out" != *"success=1"* ]] || exit 14
echo ok
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_send_dispatches_through_stdin_and_preserves_transport_status(tmp_path: Path) -> None:
    msg_file = tmp_path / "message.txt"
    result = _bash(
        LOAD + CAPTURE + r'''
dsh::notify::transport::register stub _capture || exit 10
DSH_CAPTURE_RC=0
out="$(dsh::notify::send done script=fetch)" || exit 11
[[ "$out" == "E=done N=stub" ]] || exit 12
grep -q "completed fetch" "$DSH_MSG_FILE" || exit 13
DSH_CAPTURE_RC=9
dsh::notify::send done script=fetch >/dev/null
rc=$?
[[ "$rc" -eq 9 ]] || exit 14
echo ok
''',
        {"DSH_MSG_FILE": _posix_path(msg_file)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_unlimited_transport_preserves_the_tail_of_a_long_message(tmp_path: Path) -> None:
    msg_file = tmp_path / "long.txt"
    result = _bash(
        LOAD + CAPTURE + r'''
dsh::notify::transport::register stub _capture || exit 10
dsh::notify::send done success=1 \
  "msg:error=alpha" "msg:error=beta" "msg:error=omega" >/dev/null || exit 11
grep -q -- "- alpha" "$DSH_MSG_FILE" || exit 12
grep -q -- "- omega" "$DSH_MSG_FILE" || exit 13
echo ok
''',
        {"DSH_MSG_FILE": _posix_path(msg_file)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_transport_limit_keeps_head_and_tail(tmp_path: Path) -> None:
    msg_file = tmp_path / "capped.txt"
    result = _bash(
        LOAD + CAPTURE + r'''
dsh::notify::configure --head-lines 4 --tail-lines 1 || exit 10
dsh::notify::transport::register stub _capture --limit 120 || exit 11
args=()
for i in $(seq 1 10); do args+=("msg:error=item-$i"); done
dsh::notify::send done success=1 "${args[@]}" >/dev/null || exit 12
len=$(($(wc -c < "$DSH_MSG_FILE") - 1))
[[ "$len" -le 120 ]] || exit 13
grep -q -- "- item-1" "$DSH_MSG_FILE" || exit 14
grep -q -- "- item-10" "$DSH_MSG_FILE" || exit 15
grep -q "omitted" "$DSH_MSG_FILE" || exit 16
echo ok
''',
        {"DSH_MSG_FILE": _posix_path(msg_file)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_configure_cap_wins_when_smaller_than_transport_limit(tmp_path: Path) -> None:
    msg_file = tmp_path / "min.txt"
    result = _bash(
        LOAD + CAPTURE + r'''
dsh::notify::configure --max-chars 40 --head-lines 2 --tail-lines 2 || exit 10
dsh::notify::transport::register stub _capture --limit 200 || exit 11
dsh::notify::transport::register stub2 _capture --limit 200 || exit 12
dsh::notify::send done --transport stub2 \
  message=abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ >/dev/null || exit 12
len=$(($(wc -c < "$DSH_MSG_FILE") - 1))
[[ "$len" -le 40 ]] || exit 13
grep -q "truncated" "$DSH_MSG_FILE" || exit 14
grep -q "UVWXYZ" "$DSH_MSG_FILE" || exit 15
echo ok
''',
        {"DSH_MSG_FILE": _posix_path(msg_file)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_registration_errors_and_missing_transport() -> None:
    result = _bash(
        LOAD + r'''
dsh::notify::transport::register bad-name _capture >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 10
dsh::notify::transport::register ok __no_such_func__ >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 11
dsh::notify::transport::register ok _capture --limit -1 >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 12
dsh::notify::configure --bogus >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 13
dsh::notify::send done >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 14
dsh::notify::send done --transport missing >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 15
echo ok
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_formatter_override() -> None:
    result = _bash(
        LOAD + r'''
_custom() {
  local -n ref="$2"
  printf 'CUSTOM %s %s\n' "$1" "${ref[script]:-none}"
}
dsh::notify::formatter::register done _custom || exit 10
out="$(dsh::notify::render done script=fetch)" || exit 11
[[ "$out" == "CUSTOM done fetch" ]] || exit 12
echo ok
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_from_result_converts_flat_array(tmp_path: Path) -> None:
    msg_file = tmp_path / "from_result.txt"
    result = _bash(
        LOAD + CAPTURE + r'''
dsh::notify::transport::register stub _capture || exit 10
declare -A args=(
  [counter.success]=3 [counter.fail]=1
  [list.failed.count]=2 [list.failed.0]=a [list.failed.1]=b
  [msg.error.count]=1 [msg.error.0]=boom
)
dsh::notify::from_result args --event done >/dev/null || exit 11
grep -q "success=3" "$DSH_MSG_FILE" || exit 12
grep -q -- "- a" "$DSH_MSG_FILE" || exit 13
grep -q -- "- b" "$DSH_MSG_FILE" || exit 14
grep -q -- "- boom" "$DSH_MSG_FILE" || exit 15
echo ok
''',
        {"DSH_MSG_FILE": _posix_path(msg_file)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_chinese_help_and_rendered_labels() -> None:
    result = _bash(
        LOAD + r'''
help_text="$(dsh::notify::configure --help)" || exit 10
[[ "$help_text" == *"用法"* ]] || exit 11
out="$(dsh::notify::render done script=获取 status=partial)" || exit 12
[[ "$out" == *"完成"* ]] || exit 13
[[ "$out" == *"状态：partial"* ]] || exit 14
err="$(dsh::notify::send done --transport missing 2>&1)"
[[ "$err" == *"未知传输通道"* ]] || exit 15
echo ok
''',
        {"DARWIN_SH_LANG": "zh"},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"
