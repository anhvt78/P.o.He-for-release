"""Resolve POHE_HOME for standalone skill scripts.

Skill scripts may run outside the P.O.H process (e.g. system Python,
nix env, CI) where ``poh_constants`` is not importable.  This module
provides the same ``get_poh_home()`` and ``display_poh_home()``
contracts as ``poh_constants`` without requiring it on ``sys.path``.

When ``poh_constants`` IS available it is used directly so that any
future enhancements (profile resolution, Docker detection, etc.) are
picked up automatically.  The fallback path replicates the core logic
from ``poh_constants.py`` using only the stdlib.

All scripts under ``google-workspace/scripts/`` should import from here
instead of duplicating the ``POHE_HOME = Path(os.getenv(...))`` pattern.
"""

from __future__ import annotations

import os
from pathlib import Path

try:
    from poh_constants import display_poh_home
    from poh_constants import get_poh_home
except (ModuleNotFoundError, ImportError):

    def get_poh_home() -> Path:
        """Return the P.O.H home directory (default: ~/.hermes).

        Mirrors ``poh_constants.get_poh_home()``."""
        val = os.environ.get("POHE_HOME", "").strip()
        return Path(val) if val else Path.home() / ".hermes"

    def display_poh_home() -> str:
        """Return a user-friendly ``~/``-shortened display string.

        Mirrors ``poh_constants.display_poh_home()``."""
        home = get_poh_home()
        try:
            return "~/" + home.relative_to(Path.home()).as_posix()
        except ValueError:
            return str(home)
