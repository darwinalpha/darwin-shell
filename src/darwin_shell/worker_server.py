"""Generic resident worker: one warm Python process serving many unit requests.

Why this exists
---------------
Every ``*_wrapper.sh`` in a pipeline pays a cold Python start (plus, for data
sources, an SDK import and a login) for *each* unit. A batch that runs 17k
units therefore pays that cost 17k times even though the work per unit is small.
The fix is not to move the orchestration into Python -- the wrappers own the
checkpoint contract -- but to keep **one** Python process alive and let the
wrapper hand it one request at a time.

This module is the server side of that: a transport-agnostic loop that reads
requests from a spool directory and writes responses back. It knows nothing
about fetching; the caller registers a handler ``module:function`` that takes a
payload string and returns a response string. That is what makes it reusable by
the clean / select / derive stages as well.

Transport
---------
Spool files, on purpose:

* works everywhere (Windows/Git Bash included) and needs no listening socket
  (sandboxes and CI runners often forbid binding a port);
* a request that is never answered leaves a file behind, which is debuggable;
* ``request`` id is the filename, so responses cannot be delivered out of order
  by mistake.

The client (``dsh::worker::request`` in ``share/worker.sh``) polls for the
response file. That poll costs ~0.1-0.2 s on Git Bash (``sleep`` granularity),
which is still an order of magnitude cheaper than a cold Python start; on Linux
the same code polls every 10 ms.

Failure policy
--------------
The response's first column is the unit exit code. Pass ``--fail-codes``
(e.g. ``1,2,3-4,7``) to let the server decide which codes count as failures
for the consecutive-failure breaker; handlers then return plain
``<code>[\\t<line>]``. Omitting it keeps the legacy ``FAIL\\t`` prefix for
callers that have not migrated yet.

Layout::

    <dir>/<name>/req/000001.req      request payload (one file, any text)
    <dir>/<name>/res/000001.res      response payload
    <dir>/<name>/res/000001.err      handler raised (response is still written)
    <dir>/<name>/pid                 server pid
    <dir>/<name>/ready               written once the handler is imported
    <dir>/<name>/stop                touch it to ask the server to exit
    <dir>/<name>/exit                written on exit, holds the reason
"""

from __future__ import annotations

import argparse
import importlib
import os
import signal
import sys
import time
import traceback
from pathlib import Path
from typing import Callable

Handler = Callable[[str], str]

POLL_SECONDS = 0.01

#: How many answered responses are kept on disk. The client no longer deletes
#: them (an `rm` per request is a process spawn on the caller's critical path);
#: the server prunes here instead, where unlinking is a syscall, not a fork.
RESPONSE_RETENTION = 100


def load_handler(spec: str) -> Handler:
    """Import ``module:function`` and hand back the callable."""
    module_name, _, attr = spec.partition(":")
    if not module_name or not attr:
        raise SystemExit(f"worker: --handler must look like module:function, got {spec!r}")
    module = importlib.import_module(module_name)
    try:
        handler = getattr(module, attr)
    except AttributeError as exc:  # pragma: no cover - operator typo
        raise SystemExit(f"worker: {module_name} has no attribute {attr!r}") from exc
    if not callable(handler):
        raise SystemExit(f"worker: {spec} is not callable")
    return handler


def parse_fail_codes(spec: str | None) -> frozenset[int] | None:
    """Parse ``--fail-codes`` (``1,2,3-4,7``) into an exit-code set.

    ``None`` means the server was not configured with a failure policy; it
    then falls back to the legacy ``FAIL\\t`` prefix for callers that have not
    migrated. An explicit spec (even empty) makes the server the single owner
    of failure semantics: the response's first column is parsed as an int and
    looked up in the set.
    """
    if spec is None:
        return None
    codes: set[int] = set()
    for part in spec.split(","):
        part = part.strip()
        if not part:
            continue
        if "-" in part:
            low, _, high = part.partition("-")
            codes.update(range(int(low), int(high) + 1))
        else:
            codes.add(int(part))
    return frozenset(codes)


def _write_atomic(path: Path, text: str) -> None:
    """tmp + rename: a reader never sees a half-written response."""
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(text, encoding="utf-8", newline="\n")
    os.replace(tmp, path)


def _next_request(req_dir: Path) -> Path | None:
    try:
        pending = sorted(req_dir.glob("*.req"))
    except OSError:
        return None
    return pending[0] if pending else None


def serve(
    *,
    directory: Path,
    name: str,
    handler: Handler,
    max_units: int | None = None,
    max_age: float | None = None,
    idle_timeout: float | None = None,
    max_consecutive_failures: int | None = None,
    fail_codes: frozenset[int] | None = None,
    on_exit: Callable[[], None] | None = None,
) -> int:
    """Run the request loop until a stop file, a limit, or idle timeout."""
    base = directory / name
    req_dir = base / "req"
    res_dir = base / "res"
    req_dir.mkdir(parents=True, exist_ok=True)
    res_dir.mkdir(parents=True, exist_ok=True)

    # The launcher owns "pid": on Windows the MSYS pid that bash's $! reports
    # is NOT os.getpid(), and mixing the two makes liveness checks lie. Keep
    # the python pid under a separate name for diagnostics only.
    (base / "pid.python").write_text(str(os.getpid()), encoding="utf-8")
    (base / "ready").write_text("ready\n", encoding="utf-8")
    if (base / "stop").exists():
        (base / "stop").unlink()

    started = time.monotonic()
    last_activity = started
    served = 0
    reason = "idle-timeout"
    answered: list[str] = []
    consecutive_failures = 0

    def _terminate(_signum: int, _frame: object) -> None:
        raise KeyboardInterrupt

    for sig in (signal.SIGTERM, signal.SIGINT):
        try:
            signal.signal(sig, _terminate)
        except (ValueError, OSError):  # pragma: no cover - platform limits
            pass

    try:
        while True:
            if (base / "stop").exists():
                reason = "stopped"
                break
            if max_units is not None and served >= max_units:
                reason = "max-units"
                break
            if max_age is not None and (time.monotonic() - started) >= max_age:
                reason = "max-age"
                break

            request = _next_request(req_dir)
            if request is None:
                if idle_timeout is not None and (time.monotonic() - last_activity) >= idle_timeout:
                    reason = "idle-timeout"
                    break
                time.sleep(POLL_SECONDS)
                continue

            payload = request.read_text(encoding="utf-8")
            response = ""
            error = ""
            try:
                response = handler(payload)
            except Exception as exc:  # noqa: BLE001 - one request must not end the worker
                error = f"{type(exc).__name__}: {exc}"
                response = ""
                (res_dir / "last_error.txt").write_text(
                    traceback.format_exc(), encoding="utf-8"
                )
            # Respond first, then consume the request: a crash between the two
            # leaves the request file behind (replayed) instead of losing the
            # unit silently.
            _write_atomic(res_dir / f"{request.stem}.res", response)
            if error:
                _write_atomic(res_dir / f"{request.stem}.err", error)
            request.unlink()

            # Retention instead of deletion-by-client: ids are monotonic, so
            # the oldest entry is simply the one that fell out of the window.
            answered.append(request.stem)
            while len(answered) > RESPONSE_RETENTION:
                stale = answered.pop(0)
                for suffix in (".res", ".err"):
                    try:
                        (res_dir / f"{stale}{suffix}").unlink()
                    except OSError:
                        pass

            # Failure semantics live here, not in every handler. With
            # --fail-codes the response's first column is the unit exit code;
            # without it we keep the legacy ``FAIL\t`` prefix for callers that
            # have not migrated. Too many in a row usually means the SDK
            # session is stuck: recycle instead of writing hundreds of fails.
            if fail_codes is not None:
                head = response.split("\t", 1)[0].strip()
                try:
                    is_failure = int(head) in fail_codes
                except ValueError:
                    is_failure = False
            else:
                is_failure = response.startswith("FAIL\t")
            if is_failure:
                consecutive_failures += 1
            else:
                consecutive_failures = 0
            if (
                max_consecutive_failures is not None
                and consecutive_failures >= max_consecutive_failures
            ):
                reason = "max-consecutive-failures"
                break

            served += 1
            last_activity = time.monotonic()
    except KeyboardInterrupt:
        reason = "signal"
    finally:
        # The handler may own long-lived resources (an SDK session, a DB pool).
        # A worker that lives for 500 units must not leave them open at exit.
        # Generic hook: the server still knows nothing about the business.
        if on_exit is not None:
            try:
                on_exit()
            except Exception:  # noqa: BLE001 - teardown must never fail the exit
                pass
        _write_atomic(base / "exit", f"{reason}\n")
        for leftover in (base / "ready", base / "pid.python"):
            try:
                leftover.unlink()
            except OSError:
                pass
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="darwin-worker", description=__doc__)
    parser.add_argument("--dir", required=True, help="spool root")
    parser.add_argument("--name", required=True, help="worker name (one per source/stage)")
    parser.add_argument("--handler", required=True, help="module:function")
    parser.add_argument("--max-units", type=int, default=None, help="exit after N requests")
    parser.add_argument("--max-age", type=float, default=None, help="exit after N seconds")
    parser.add_argument("--idle-timeout", type=float, default=None, help="exit when idle N seconds")
    parser.add_argument("--on-exit", default=None, help="module:function called once before the worker exits")
    parser.add_argument("--max-consecutive-failures", type=int, default=None,
                        help="recycle after N consecutive failed responses")
    parser.add_argument("--fail-codes", default=None,
                        help="comma-separated exit codes that count as failures "
                             "(e.g. 1,2,3-4,7); omit for legacy FAIL\\t prefix")
    args = parser.parse_args(argv)

    handler = load_handler(args.handler)
    on_exit = load_handler(args.on_exit) if args.on_exit else None
    return serve(
        directory=Path(args.dir),
        name=args.name,
        handler=handler,
        max_units=args.max_units,
        max_age=args.max_age,
        idle_timeout=args.idle_timeout,
        max_consecutive_failures=args.max_consecutive_failures,
        fail_codes=parse_fail_codes(args.fail_codes),
        on_exit=on_exit,
    )


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main(sys.argv[1:]))
