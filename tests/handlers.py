"""Tiny handlers used by the worker tests (kept importable, no side effects)."""

from __future__ import annotations

CALLS: list[str] = []


def echo(payload: str) -> str:
    CALLS.append(payload)
    return f"echo:{payload}"


def boom(payload: str) -> str:
    raise RuntimeError(f"boom on {payload}")


def pid_text(payload: str) -> str:
    import os

    return f"{payload}|{os.getpid()}"
