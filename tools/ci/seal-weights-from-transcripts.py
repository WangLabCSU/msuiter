#!/usr/bin/env python3
"""seal-weights-from-transcripts.py -- the FILETIME-based re-seal face
(review-06 T-4 follow-up, 2026-11-29).

The shard weights table (tools/ci/shard-weights.tsv) prices the roster the
CI partitioner balances against; the CS-10..21 scenario rows joined at 1 s
placeholders and the manifest could not see the suite's real serial weight
(the 2026-11-28 nightly: sentry simulate 67m41s vs its 1250 s row; T0+T1
wave 58m43s vs the ~25 min sharded pricing -- both superseded by the
2026-12-15 re-seal: the 2026-11-29 seal did not reproduce and was
retracted, T2 3745/3741 -> 133/136 s, cause unknown). The census reporter now emits
one `FILETIME[lane#shard] <file> elapsed=<s>` line per completed file in
every fan-out arm's transcript, and the arms upload shard-logs/ on green
(same date) — so the table re-seals from ordinary green runs.

usage:
  python3 tools/ci/seal-weights-from-transcripts.py \
    --transcript-dirs <dir1> <dir2> ... \
    --weights tools/ci/shard-weights.tsv \
    --out <new-weights.tsv> [--basis <note>]

Reads every shard-*.log under the given directories, collects per-file
elapsed seconds (median across the runs that executed the file — medians,
not sums, so a slow co-tenancy night cannot price a file), joins against
the committed roster, and writes a new weights TSV with the same header
comment block (a dated re-seal note appended). Fail-closed: a roster file
with no measurement dies loudly; an unregistered measured file dies loudly
(the weights table is the roster — report the drift, never silently widen).

Basis note (written into the header): fanout/heavy logs only — covr's
instrumented lanes time an inflated face and never re-seal weights.
"""
from __future__ import annotations

import argparse
import re
import statistics
import sys
from collections import defaultdict
from pathlib import Path

FILETIME = re.compile(r"FILETIME\[(?P<lane>[a-z-]+)#(?P<shard>[0-9-]+)\]\s+(?P<file>\S+)\s+elapsed=(?P<secs>[0-9.]+)\s*$")


def collect(dirs: list[Path]) -> dict[str, list[float]]:
    seen: dict[str, list[float]] = defaultdict(list)
    for d in dirs:
        for log in sorted(d.glob("shard-*.log")):
            for line in log.read_text(errors="replace").splitlines():
                m = FILETIME.search(line)
                if m:
                    seen[m.group("file")].append(float(m.group("secs")))
    return seen


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--transcript-dirs", nargs="+", required=True)
    ap.add_argument("--weights", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--basis", default="FILETIME census, fanout/heavy transcripts (median per file)")
    args = ap.parse_args()

    weights_path = Path(args.weights)
    lines = weights_path.read_text().splitlines()
    header, rows = [], []
    for line in lines:
        if line.startswith("#") or not line.strip():
            header.append(line)
        elif line.startswith("file\t"):
            header.append(line)  # the column row stays in place
        else:
            cols = line.split("\t")
            if len(cols) != 4:
                print(f"seal-weights: DEFECT: malformed weights row: {line!r}", file=sys.stderr)
                return 2
            rows.append(cols)

    measured = collect([Path(d) for d in args.transcript_dirs])
    out_rows, unmeasured, unregistered = [], [], []
    for file, secs, expects, tier in rows:
        if file in measured:
            med = statistics.median(measured[file])
            out_rows.append([file, str(int(max(0, round(med)))), expects, tier])
        else:
            unmeasured.append(file)
            out_rows.append([file, secs, expects, tier])  # keep the sealed value, flagged below
    for f in sorted(set(measured) - {r[0] for r in rows}):
        unregistered.append(f)

    if unmeasured:
        print("seal-weights: DEFECT: roster files with no FILETIME measurement "
              "(keep their sealed value and investigate):", file=sys.stderr)
        for f in unmeasured:
            print(f"  unmeasured: {f}", file=sys.stderr)
    if unregistered:
        print("seal-weights: DEFECT: measured files not on the committed roster "
              "(the manifest is the roster — reconcile before sealing):", file=sys.stderr)
        for f in unregistered:
            print(f"  unregistered: {f}", file=sys.stderr)
    if unmeasured or unregistered:
        return 2

    with open(args.out, "w") as fh:
        fh.write("\n".join(header))
        fh.write(f"\n# {args.basis}\n")
        for r in out_rows:
            fh.write("\t".join(r) + "\n")
    print(f"seal-weights: wrote {args.out} ({len(out_rows)} rows; "
          f"{sum(1 for r in out_rows if r[0] in measured)} re-measured)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
