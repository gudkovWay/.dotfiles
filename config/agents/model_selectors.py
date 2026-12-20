#!/usr/bin/env python3
"""Fail-closed loader for canonical client/model selectors (no tokens/secrets).

Shared handoff between package 02 (Config) and package 05 (Remote AI Manage).
Unknown client sources or unknown model aliases raise UnknownSelectorError
rather than silently falling back to OMP or another model.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
from typing import Any


class UnknownSelectorError(ValueError):
    """Raised when a client source or model alias cannot be safely resolved."""


def default_selectors_path() -> Path:
    override = os.environ.get("AGENTS_MODEL_SELECTORS_FILE")
    if override:
        return Path(override)
    local_candidate = Path(__file__).resolve().parent / "model-selectors.json"
    if local_candidate.is_file():
        return local_candidate
    return Path.home() / ".config/agents/model-selectors.json"


def load_selector_registry(path: Path | str | None = None) -> dict[str, Any]:
    target = Path(path) if path else default_selectors_path()
    data = json.loads(target.read_text(encoding="utf-8"))
    if not isinstance(data, dict) or not isinstance(data.get("clients"), dict):
        raise ValueError(f"Invalid model-selectors registry: {target}")
    return data


def read_omp_profile_default(omp_config_path: Path | str | None = None) -> str | None:
    """Read modelRoles.default from OMP config.yml without loading any secrets."""
    cfg = Path(omp_config_path) if omp_config_path else (Path.home() / ".omp/agent/config.yml")
    if not cfg.is_file():
        return None
    in_roles = False
    for raw in cfg.read_text(encoding="utf-8", errors="ignore").splitlines():
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        if indent == 0:
            in_roles = stripped == "modelRoles:"
            continue
        if in_roles and stripped.startswith("default:"):
            val = stripped.partition(":")[2].strip().strip('"').strip("'")
            return val or None
    return None


def resolve_client_model(
    source: str,
    model_alias: str | None = None,
    *,
    registry_path: Path | str | None = None,
    omp_config_path: Path | str | None = None,
    allow_legacy_compat: bool = True,
) -> dict[str, Any]:
    """Resolve (source, model_alias) strictly without silent client/model fallback."""
    if not isinstance(source, str) or not source.strip():
        raise UnknownSelectorError("Client source is required and cannot be empty")
    norm_source = source.strip().lower()
    registry = load_selector_registry(registry_path)
    clients = registry["clients"]
    if norm_source not in clients:
        known = ", ".join(sorted(clients.keys()))
        raise UnknownSelectorError(
            f"Unknown client source {source!r}; known sources: {known}"
        )

    client_cfg = clients[norm_source]
    models = client_cfg.get("models") or {}
    alias = (model_alias or "default").strip()
    if not alias:
        alias = "default"

    if alias in models:
        entry = dict(models[alias])
        entry["source"] = norm_source
        entry["alias"] = alias
        if entry.get("inherits_profile") and norm_source == "omp":
            entry["resolved_profile_default"] = read_omp_profile_default(omp_config_path)
        return entry

    # Allow exact canonical selector or explicit legacy-compat selector for existing sessions.
    for key, spec in models.items():
        if not isinstance(spec, dict):
            continue
        if spec.get("selector") == alias:
            entry = dict(spec)
            entry["source"] = norm_source
            entry["alias"] = key
            return entry
        if allow_legacy_compat and alias in (spec.get("legacy_compat_selectors") or []):
            entry = dict(spec)
            entry["source"] = norm_source
            entry["alias"] = key
            entry["selector"] = alias
            entry["legacy_compat"] = True
            return entry

    known_aliases = ", ".join(sorted(models.keys()))
    raise UnknownSelectorError(
        f"Unknown model alias {model_alias!r} for client {norm_source!r}; known aliases: {known_aliases}"
    )


if __name__ == "__main__":
    import argparse

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", default="omp")
    parser.add_argument("--alias", default="default")
    parser.add_argument("--registry", type=Path, default=None)
    parser.add_argument("--omp-config", type=Path, default=None)
    args = parser.parse_args()
    print(
        json.dumps(
            resolve_client_model(
                args.source,
                args.alias,
                registry_path=args.registry,
                omp_config_path=args.omp_config,
            ),
            ensure_ascii=False,
            indent=2,
        )
    )
