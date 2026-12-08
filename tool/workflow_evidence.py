"""Shared GitHub Actions evidence helpers for the promotion check."""

from __future__ import annotations

import json
import re
import subprocess
from typing import Any

COMMIT_PATTERN = re.compile(r"^[0-9a-f]{40}$")


class ContractError(ValueError):
    """A promotion input violates the protected workflow contract."""


def normalize_commit(value: Any) -> str:
    normalized = str(value).strip().lower()
    if not COMMIT_PATTERN.fullmatch(normalized):
        raise ContractError("commit must be one full 40-character Git SHA")
    return normalized


def verify_push_run(runs: dict[str, Any], commit: str, branch: str, workflow: str) -> dict:
    """Require a successful push of the specified workflow, branch and candidate."""
    commit = normalize_commit(commit)
    workflow_runs = runs.get("workflow_runs")
    if not isinstance(workflow_runs, list) or any(
        not isinstance(run, dict) for run in workflow_runs
    ):
        raise ContractError("Actions response must contain workflow run objects")
    for run in workflow_runs:
        if (
            run.get("path") == f".github/workflows/{workflow}"
            and run.get("head_sha") == commit
            and run.get("head_branch") == branch
            and run.get("event") == "push"
            and run.get("status") == "completed"
            and run.get("conclusion") == "success"
        ):
            return run
    raise ContractError(f"no successful completed {branch} push of {workflow} for the exact commit")


def object_value(value: Any, label: str) -> dict:
    if not isinstance(value, dict):
        raise ContractError(f"invalid {label} response")
    return value


def gh_json(endpoint: str, body: dict | None = None) -> Any:
    # Fixed executable/argument vector, no shell, no signing-secret endpoints.
    command = [
        "gh",
        "api",
        "--hostname",
        "github.com",
        "--header",
        "Cache-Control: no-cache",
        "--method",
        "GET" if body is None else "POST",
        endpoint,
    ]
    if body is not None:
        command += ["--input", "-"]
    unknown = "approval outcome unknown; inspect GitHub history and do not automatically retry"
    try:
        result = subprocess.run(  # noqa: S603, S607 -- fixed gh executable; validated API paths, no shell.
            command,
            input=None if body is None else json.dumps(body),
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=30,
            check=False,
        )
    except subprocess.TimeoutExpired as error:
        raise ContractError(unknown if body is not None else "GitHub API read timed out") from error
    except OSError as error:
        raise ContractError(
            unknown if body is not None else "cannot execute the authenticated GitHub CLI"
        ) from error
    except UnicodeError as error:
        raise ContractError(
            unknown if body is not None else "GitHub returned invalid UTF-8"
        ) from error
    if result.returncode:
        raise ContractError(unknown if body is not None else "GitHub API read failed")
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError as error:
        raise ContractError(
            unknown if body is not None else "GitHub returned invalid JSON"
        ) from error
