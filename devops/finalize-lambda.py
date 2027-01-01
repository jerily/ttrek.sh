#!/usr/bin/env python3
"""Check runtime files, omit website content, and set executable modes."""
import os
from pathlib import Path
import re
import stat
import sys
import tempfile
import zipfile


# The Markdown packages pull in tdbcsqlite3 even for PostgreSQL builds.
SQLITE_RUNTIME = re.compile(
    r"local/(?:bin/sqlite3|lib(?:64)?/(?:"
    r"(?:sqlite|libsqlite|tdbcsqlite|tpersist-sqlite|tsession-sqlite).*"
    r"|tcl[89]/[^/]+/tdbc/sqlite3-[^/]+))"
)


def finalize(path):
    descriptor, temporary = tempfile.mkstemp(dir=path.parent, suffix=".zip")
    os.close(descriptor)
    try:
        with zipfile.ZipFile(path) as source, zipfile.ZipFile(temporary, "w") as target:
            for required in ("bootstrap", "local/bin/tclsh", "etc/config.ini", "etc/releases.json"):
                source.getinfo(required)
            if "etc/config.local.ini" in source.namelist():
                raise ValueError("Local configuration must not be in the deployment archive")
            for entry in source.infolist():
                if entry.filename.startswith("content/") or entry.filename == "etc/content-snapshot.data":
                    continue
                if SQLITE_RUNTIME.fullmatch(entry.filename):
                    continue
                if entry.filename in ("bootstrap", "local/bin/tclsh"):
                    entry.create_system = 3
                    entry.external_attr = (stat.S_IFREG | 0o755) << 16
                target.writestr(entry, source.read(entry))
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: finalize-lambda.py ARCHIVE")
    finalize(Path(sys.argv[1]).resolve())
