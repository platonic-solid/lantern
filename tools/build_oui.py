#!/usr/bin/env python3
"""Build data/oui.tsv.gz from the IEEE public OUI registry.

Usage:
    curl -L -o data/oui_raw.csv https://standards-oui.ieee.org/oui/oui.csv
    python3 tools/build_oui.py
"""
import csv
import gzip
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "data" / "oui_raw.csv"
OUT = ROOT / "data" / "oui.tsv.gz"


def main() -> None:
    if not RAW.exists():
        raise SystemExit(f"missing {RAW}; download it from https://standards-oui.ieee.org/oui/oui.csv")
    rows: dict[str, str] = {}
    with RAW.open(newline="", encoding="utf-8", errors="replace") as f:
        for row in csv.DictReader(f):
            prefix = (row.get("Assignment") or "").strip().upper()
            org = (row.get("Organization Name") or "").strip()
            if len(prefix) == 6 and org:
                # collapse "Foo Co., Ltd." style suffixes for a cleaner UI
                for suffix in (", Ltd.", " Ltd.", ", Inc.", " Inc.", " Corporation", " Corp."):
                    if org.endswith(suffix):
                        org = org[: -len(suffix)]
                rows.setdefault(prefix, org)
    with gzip.open(OUT, "wt", encoding="utf-8") as f:
        for prefix in sorted(rows):
            f.write(f"{prefix}\t{rows[prefix]}\n")
    print(f"wrote {OUT} ({len(rows)} prefixes, {OUT.stat().st_size / 1024:.0f} KB)")


if __name__ == "__main__":
    main()
