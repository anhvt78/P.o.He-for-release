"""Resolve POHE_HOME for standalone skill scripts.

Skill scripts may run outside the P.O.H process (system Python, nix env,
CI) where ``poh_constants`` is not importable.  This module provides the
same ``get_poh_home()`` contract without requiring it on ``sys.path``.

When ``poh_constants`` IS available it is used directly so profile
resolution and any future enhancements are picked up automatically.
"""

from __future__ import annotations

import os
from pathlib import Path

try:
    from poh_constants import get_poh_home
except (ModuleNotFoundError, ImportError):

    def get_poh_home() -> Path:
        """Return the P.O.H home directory (default: ``~/.hermes``)."""
        val = os.environ.get("POHE_HOME", "").strip()
        return Path(val) if val else Path.home() / ".hermes"
