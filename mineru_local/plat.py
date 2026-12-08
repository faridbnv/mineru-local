"""OS dispatcher for mineru_local. Keeps OS-specific code out of core, CLI and UI."""
from __future__ import annotations

import sys

if sys.platform == "win32":
    from .platform_windows import *  # noqa: F401, F403
elif sys.platform == "darwin":
    from .platform_macos import *  # noqa: F401, F403
else:
    raise NotImplementedError(f"Unsupported OS: {sys.platform}")
