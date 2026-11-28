"""Contract tests for datetime.sh.

Time-dependent cases freeze the clock via DARWIN_SH_NOW so no test depends on
the real wall clock. Calendar validation is pure bash and needs no date binary.
"""

from __future__ import annotations

import os
import shutil
import subprocess

from darwin_shell import lib_dir

BASH = shutil.which("bash")
DATE = shutil.which("date")


def _posix_path(path: object) -> str:
    cygpath = shutil.which("cygpath")
    if cygpath:
        return subprocess.run(
            [cygpath, "-u", str(path)], capture_output=True, text=True, check=True
        ).stdout.strip()
    return str(path).replace("\\", "/")


def _bash(
    script: str, extra_env: dict[str, str] | None = None
) -> subprocess.CompletedProcess[str]:
    if BASH is None:
        raise RuntimeError("bash is required")
    env = os.environ.copy()
    env["DARWIN_SH_LIB_DIR"] = _posix_path(lib_dir())
    env.setdefault("DARWIN_SH_LANG", "en")
    if extra_env:
        env.update(extra_env)
    return subprocess.run(
        [BASH, "--noprofile", "--norc", "-c", script],
        capture_output=True,
        text=True,
        env=env,
        check=False,
    )


LOAD = 'source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90; dsh::use datetime || exit 91'


def test_all_public_functions_support_help() -> None:
    result = _bash(
        LOAD + '''
for fn in now today stamp to_compact to_standard normalize valid compare add month_range; do
  dsh::datetime::"$fn" --help >/dev/null || { echo "no help: $fn" >&2; exit 10; }
done
'''
    )
    assert result.returncode == 0, result.stderr


def test_load_does_not_mutate_shell_or_tz() -> None:
    result = _bash(
        '''
before_flags="$-"
before_tz="${TZ-<unset>}"
''' + LOAD + '''
[[ "$-" == "$before_flags" ]] || exit 10
[[ "${TZ-<unset>}" == "$before_tz" ]] || exit 11
echo survived
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "survived"


def test_format_conversions_and_normalize() -> None:
    result = _bash(
        LOAD + '''
[[ "$(dsh::datetime::to_compact 2026-08-25)" == 20260825 ]] || exit 10
[[ "$(dsh::datetime::to_compact 20260825)" == 20260825 ]] || exit 11
[[ "$(dsh::datetime::to_standard 20260825)" == 2026-08-25 ]] || exit 12
[[ "$(dsh::datetime::to_standard 2026-08-25)" == 2026-08-25 ]] || exit 13
[[ "$(dsh::datetime::normalize 20260825)" == 2026-08-25 ]] || exit 14
dsh::datetime::normalize 25-08-2026 >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 15
'''
    )
    assert result.returncode == 0, result.stderr


def test_valid_checks_real_calendar_dates() -> None:
    result = _bash(
        LOAD + '''
dsh::datetime::valid 2024-02-29 || exit 10       # leap year
dsh::datetime::valid 20000229 || exit 11          # compact leap year
dsh::datetime::valid 2026-02-28 || exit 12
dsh::datetime::valid 2026-12-31 || exit 13
dsh::datetime::valid 2026-02-29 2>/dev/null
[[ $? -eq 1 ]] || exit 14                         # not a leap year
dsh::datetime::valid 1900-02-29 2>/dev/null
[[ $? -eq 1 ]] || exit 15                         # century not leap
dsh::datetime::valid 2026-13-01 2>/dev/null
[[ $? -eq 1 ]] || exit 16
dsh::datetime::valid 2026-00-10 2>/dev/null
[[ $? -eq 1 ]] || exit 17
dsh::datetime::valid 2026-04-31 2>/dev/null
[[ $? -eq 1 ]] || exit 18
dsh::datetime::valid not-a-date 2>/dev/null
[[ $? -eq 1 ]] || exit 19
echo survived
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "survived"


def test_compare_normalizes_both_sides() -> None:
    result = _bash(
        LOAD + '''
[[ "$(dsh::datetime::compare 2026-08-25 20260826)" == -1 ]] || exit 10
[[ "$(dsh::datetime::compare 20260826 2026-08-26)" == 0 ]] || exit 11
[[ "$(dsh::datetime::compare 2026-09-01 2026-08-31)" == 1 ]] || exit 12
dsh::datetime::compare 2026-01-01 >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 13
'''
    )
    assert result.returncode == 0, result.stderr


def test_now_uses_override_and_rejects_bad_value() -> None:
    result = _bash(
        LOAD + '''
[[ "$(dsh::datetime::now)" == 1700000000 ]] || exit 10
DARWIN_SH_NOW=bad dsh::datetime::now >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 11
echo survived
''',
        extra_env={"DARWIN_SH_NOW": "1700000000"},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "survived"


def test_today_and_stamp_are_deterministic() -> None:
    # 2023-11-14 22:13:20 UTC
    result = _bash(
        LOAD + '''
[[ "$(dsh::datetime::today)" == 2023-11-14 ]] || exit 10
[[ "$(dsh::datetime::today compact)" == 20231114 ]] || exit 11
[[ "$(dsh::datetime::stamp)" == '2023-11-14 22:13:20' ]] || exit 12
dsh::datetime::today bad-format >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 13
''',
        extra_env={"DARWIN_SH_NOW": "1700000000", "TZ": "UTC"},
    )
    assert result.returncode == 0, result.stderr


def test_add_supports_days_weeks_months_years() -> None:
    if DATE is None:
        return
    result = _bash(
        LOAD + '''
[[ "$(dsh::datetime::add 2026-02-28 '+1 day')" == 2026-03-01 ]] || exit 10
[[ "$(dsh::datetime::add 20260825 '-1 month')" == 2026-07-25 ]] || exit 11
[[ "$(dsh::datetime::add 2026-01-01 '+1 year')" == 2027-01-01 ]] || exit 12
[[ "$(dsh::datetime::add 2026-01-01 '+1 week')" == 2026-01-08 ]] || exit 13
dsh::datetime::add 2026-01-01 '+1 fortnight' >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 14
echo survived
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "survived"


def test_month_range() -> None:
    if DATE is None:
        return
    result = _bash(
        LOAD + '''
mapfile -t lines < <(dsh::datetime::month_range 2026-02)
[[ "${#lines[@]}" -eq 2 ]] || exit 10
[[ "${lines[0]}" == 2026-02-01 ]] || exit 11
[[ "${lines[1]}" == 2026-02-28 ]] || exit 12
mapfile -t leap < <(dsh::datetime::month_range 2024-02)
[[ "${leap[1]}" == 2024-02-29 ]] || exit 13
dsh::datetime::month_range 2026-13 >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 14
'''
    )
    assert result.returncode == 0, result.stderr


def test_tz_is_scoped_to_date_invocation() -> None:
    if DATE is None:
        return
    result = _bash(
        LOAD + '''
before="${TZ-<unset>}"
out="$(dsh::datetime::stamp)"
[[ "$out" == 2023-11-14* ]] || { echo "out=$out" >&2; exit 10; }
[[ "${TZ-<unset>}" == "$before" ]] || exit 11
echo survived
''',
        extra_env={"DARWIN_SH_NOW": "1700000000", "TZ": "UTC", "DARWIN_SH_TZ": "UTC"},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "survived"
