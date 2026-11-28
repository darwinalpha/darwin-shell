"""Contract tests for cli.sh.

Each case runs in a fresh bash with captured streams. Specs are declared in
the test script itself; no test writes into the project tree.
"""

from __future__ import annotations

import os
import shutil
import subprocess

from darwin_shell import lib_dir

BASH = shutil.which("bash")


def _posix_path(path: object) -> str:
    cygpath = shutil.which("cygpath")
    if cygpath:
        return subprocess.run(
            [cygpath, "-u", str(path)], capture_output=True, text=True, check=True
        ).stdout.strip()
    return str(path)


def _bash(script: str, extra_env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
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


LOAD = 'source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90; dsh::use cli || exit 91'


def test_all_public_functions_support_help() -> None:
    result = _bash(
        LOAD + '''
for fn in spec flag value optional_value mutex help run remaining_append; do
  dsh::cli::"$fn" --help >/dev/null || { echo "no help: $fn" >&2; exit 10; }
done
'''
    )
    assert result.returncode == 0, result.stderr


def test_long_and_short_flags_write_into_caller_variables() -> None:
    result = _bash(
        LOAD + '''
dsh::cli::spec app || exit 10
dsh::cli::flag app fake --short f --into FAKE || exit 11
dsh::cli::run app --fake -f --unknown value || exit 12
[[ "$FAKE" == true ]] || exit 13
[[ "${DSH_CLI_REMAINING[0]}" == "--unknown" ]] || exit 14
[[ "${DSH_CLI_REMAINING[1]}" == "value" ]] || exit 15
'''
    )
    assert result.returncode == 0, result.stderr


def test_missing_value_returns_usage_code_and_never_exits() -> None:
    result = _bash(
        LOAD + '''
dsh::cli::spec app || exit 10
dsh::cli::value app limit --into LIMIT || exit 11
dsh::cli::run app --limit 2>/dev/null
rc=$?
[[ "$rc" -eq 2 ]] || exit 12
echo survived
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "survived"


def test_injected_check_validator_is_used() -> None:
    result = _bash(
        LOAD + '''
is_uint() { [[ "$1" =~ ^[0-9]+$ ]]; }
dsh::cli::spec app || exit 10
dsh::cli::value app limit --into LIMIT --check is_uint || exit 11
dsh::cli::run app --limit 12 || exit 12
[[ "$LIMIT" == 12 ]] || exit 13
dsh::cli::run app --limit abc 2>/dev/null
[[ $? -eq 2 ]] || exit 14
'''
    )
    assert result.returncode == 0, result.stderr


def test_missing_check_function_is_a_usage_error() -> None:
    result = _bash(
        LOAD + '''
dsh::cli::spec app || exit 10
dsh::cli::value app limit --into LIMIT --check no_such_validator || exit 11
dsh::cli::run app --limit 3 2>/dev/null
[[ $? -eq 2 ]] || exit 12
'''
    )
    assert result.returncode == 0, result.stderr


def test_optional_value_uses_default_when_absent() -> None:
    result = _bash(
        LOAD + '''
dsh::cli::spec app || exit 10
dsh::cli::optional_value app proxy --into PROXY --default direct || exit 11
dsh::cli::run app --proxy || exit 12
[[ "$PROXY" == direct ]] || exit 13
dsh::cli::spec app || exit 14
dsh::cli::optional_value app proxy --into PROXY --default direct || exit 15
dsh::cli::run app --proxy http://example.invalid || exit 16
[[ "$PROXY" == "http://example.invalid" ]] || exit 17
'''
    )
    assert result.returncode == 0, result.stderr


def test_mutex_rejects_two_options_from_one_group() -> None:
    result = _bash(
        LOAD + '''
dsh::cli::spec app || exit 10
dsh::cli::value app date --into DATE || exit 11
dsh::cli::value app start_date --into START || exit 12
dsh::cli::mutex app date start_date || exit 13
dsh::cli::run app --date 2026-01-01 >/dev/null || exit 14
dsh::cli::run app --date 2026-01-01 --start_date 2026-02-01 2>/dev/null
[[ $? -eq 2 ]] || exit 15
'''
    )
    assert result.returncode == 0, result.stderr


def test_required_option_is_enforced() -> None:
    result = _bash(
        LOAD + '''
dsh::cli::spec app || exit 10
dsh::cli::value app date --into DATE --required || exit 11
dsh::cli::run app 2>/dev/null
[[ $? -eq 2 ]] || exit 12
dsh::cli::run app --date 2026-01-01 || exit 13
[[ "$DATE" == 2026-01-01 ]] || exit 14
'''
    )
    assert result.returncode == 0, result.stderr


def test_double_dash_forces_passthrough_in_order() -> None:
    result = _bash(
        LOAD + '''
dsh::cli::spec app || exit 10
dsh::cli::flag app fake --into FAKE || exit 11
dsh::cli::run app --fake -- --cat value -x || exit 12
declare -a out=()
dsh::cli::remaining_append out || exit 13
[[ "${#out[@]}" -eq 3 ]] || exit 14
[[ "${out[0]}" == "--cat" ]] || exit 15
[[ "${out[1]}" == "value" ]] || exit 16
[[ "${out[2]}" == "-x" ]] || exit 17
'''
    )
    assert result.returncode == 0, result.stderr


def test_help_returns_usage_code_and_prints_generated_table() -> None:
    result = _bash(
        LOAD + '''
dsh::cli::spec app || exit 10
dsh::cli::flag app fake --short f --into FAKE --help 'simulate run' || exit 11
dsh::cli::value app limit --into LIMIT --help 'row limit' || exit 12
dsh::cli::run app --help
[[ $? -eq 2 ]] || exit 13
'''
    )
    assert result.returncode == 0, result.stderr
    assert "Usage: app [options]" in result.stdout
    assert "-f, --fake" in result.stdout
    assert "--limit VALUE" in result.stdout


def test_chinese_help_is_rendered_through_locale_table() -> None:
    result = _bash(
        LOAD + '''
dsh::cli::spec app || exit 10
dsh::cli::flag app fake --into FAKE || exit 11
dsh::cli::help app || exit 12
''',
        {"DARWIN_SH_LANG": "zh"},
    )
    assert result.returncode == 0, result.stderr
    assert "用法：app" in result.stdout


def test_forbidden_target_variable_is_rejected() -> None:
    result = _bash(
        LOAD + '''
dsh::cli::spec app || exit 10
dsh::cli::flag app fake --into BASH_ENV 2>/dev/null
[[ $? -eq 2 ]] || exit 11
'''
    )
    assert result.returncode == 0, result.stderr


def test_duplicate_option_is_rejected() -> None:
    result = _bash(
        LOAD + '''
dsh::cli::spec app || exit 10
dsh::cli::flag app fake || exit 11
dsh::cli::flag app fake 2>/dev/null
[[ $? -eq 2 ]] || exit 12
'''
    )
    assert result.returncode == 0, result.stderr


def test_value_with_percent_sign_is_not_reinterpreted() -> None:
    result = _bash(
        LOAD + '''
dsh::cli::spec app || exit 10
dsh::cli::value app msg --into MSG || exit 11
dsh::cli::run app --msg '100% done %1$s' || exit 12
[[ "$MSG" == '100% done %1$s' ]] || exit 13
'''
    )
    assert result.returncode == 0, result.stderr


def test_sourcing_does_not_change_shell_options_or_install_traps() -> None:
    result = _bash(
        '''
before="$(set +o)"
''' + LOAD + '''
after="$(set +o)"
[[ "$before" == "$after" ]] || exit 10
[[ -z "$(trap -p)" ]] || exit 11
'''
    )
    assert result.returncode == 0, result.stderr
