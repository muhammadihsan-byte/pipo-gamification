#!/usr/bin/env python3
"""Prepare ephemeral QA Debug config only. Never edit Release or SPM settings."""
from pathlib import Path
import sys

ORIGINAL = 'SWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";'
SCOPED = 'SWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG PIPO_ISSUE80_STAGING $(inherited)";'


def prepare(source: str) -> str:
    if source.count(ORIGINAL) != 1 or "PIPO_ISSUE80_STAGING" in source or "PIPO_ISSUE80_BRIDGE" in source:
        raise ValueError("Unexpected project configuration; refusing to expand flags")
    return source.replace(ORIGINAL, SCOPED, 1)


if __name__ == "__main__":
    path = Path(sys.argv[1])
    path.write_text(prepare(path.read_text()))
