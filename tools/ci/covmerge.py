#!/usr/bin/env python3
"""Merge covr shard fragments into the single coverage artifacts (2026-10-21).

The lane SRT is our own line format, written by tools/ci/run-covr-shard.R:
one "hits|filename:line" row per covr tally_coverage(by="line") triple
(covr exports no to_srt -- the trio is what its to_cobertura renders).
Merging is additive per instrumented line, which is the covr union
semantics the unsharded run had: an execution in any shard counts.

Outputs: the merged SRT (auditable witness) and a cobertura.xml carrying
the same per-file lineHits the unsharded covr::to_cobertura would have
rendered -- the Codecov upload contract is unchanged (files: cobertura.xml).

--min-coverage FLOOR (fraction, e.g. 0.85) enforces the R-side line floor
(ARCHITECTURE §9): when the merged covered/instrumented rate falls below
FLOOR the merge exits 1 after writing both artifacts, so the upload still
exists as evidence of what failed while the lane turns red.
"""
import argparse, sys, xml.etree.ElementTree as ET
from collections import defaultdict


def parse_srt(path):
    merged = defaultdict(int)
    instruments = set()
    with open(path, encoding="utf-8") as fh:
        for raw in fh:
            line = raw.rstrip("\n")
            if not line:
                continue
            hits, sep, name = line.partition("|")
            if not sep or not hits.isdigit() or not name:
                raise SystemExit("not a covr SRT line (%s): %r" % (path, line))
            merged[name] += int(hits)
            instruments.add(name)
    return merged, instruments


def parse_srt_many(paths):
    merged, instruments = defaultdict(int), set()
    for path in paths:
        m, ins = parse_srt(path)
        for name, hits in m.items():
            merged[name] += hits
        instruments |= ins
    return merged, instruments


def render_cobertura(merged, out_path):
    by_file = defaultdict(list)
    for name in sorted(merged):
        fpath, _, lineno = name.rpartition(":")
        if not lineno.isdigit():
            raise SystemExit("SRT name lacks :line suffix: %r" % name)
        by_file[fpath].append((int(lineno), merged[name]))
    cov = ET.Element("coverage", {"line-rate": "0", "lines-covered": "0",
                                  "lines-valid": "0", "timestamp": "epoch"})
    sources = ET.SubElement(cov, "sources")
    ET.SubElement(sources, "source").text = ""
    packages = ET.SubElement(cov, "packages")
    tot_cov = tot_val = 0
    for fpath in sorted(by_file):
        entries = by_file[fpath]
        cls = ET.SubElement(packages, "classes")
        c = ET.SubElement(cls, "class", {"name": fpath, "filename": fpath,
                                         "line-rate": "0", "complexity": "0"})
        lines = ET.SubElement(c, "lines")
        ncov = sum(1 for _, h in entries if h > 0)
        for (lineno, hits) in entries:
            ET.SubElement(lines, "line", {"number": str(lineno), "hits": str(hits),
                                          "branch": "false", "cond": "true"})
        c.set("line-rate", str(round(ncov / len(entries), 6) if entries else 0))
        cov.set("lines-covered", str(int(cov.get("lines-covered")) + ncov))
        cov.set("lines-valid", str(int(cov.get("lines-valid")) + len(entries)))
        tot_cov += ncov; tot_val += len(entries)
    cov.set("line-rate", str(round(tot_cov / tot_val, 6) if tot_val else 0))
    ET.indent(cov)
    ET.ElementTree(cov).write(out_path, encoding="utf-8", xml_declaration=False)


def floor_ok(merged, floor):
    """Return (rate, covered, valid, ok): line-coverage rate against FLOOR."""
    valid = len(merged)
    covered = sum(1 for h in merged.values() if h > 0)
    rate = (covered / valid) if valid else 0.0
    return rate, covered, valid, valid > 0 and rate >= floor


def self_test(out):
    import tempfile, os
    base = tempfile.mkdtemp("covmerge-selftest-")
    try:
        fa = os.path.join(base, "a.srt"); fb = os.path.join(base, "b.srt")
        open(fa, "w").write("1|R/x.R:3\n0|R/x.R:4\n5|R/y.R:1\n")
        open(fb, "w").write("2|R/x.R:3\n7|R/x.R:4\n0|R/y.R:1\n")
        merged, ins = parse_srt_many([fa, fb])
        ok = (merged["R/x.R:3"] == 3 and merged["R/x.R:4"] == 7
             and merged["R/y.R:1"] == 5 and len(ins) == 3)
        out("covmerge: additive merge control %s" % ("FIR" if ok else "BROKEN"))
        xml = os.path.join(base, "cobertura.xml")
        render_cobertura(dict(merged), xml)
        body = open(xml, encoding="utf-8").read()
        ok2 = ('number="4" hits="7"' in body.replace("\n", " ").replace("  ", " ")
               or ('number="4"' in body and 'hits="7"' in body))
        ok2 = ok2 and 'name="R/x.R"' in body and 'hits="3"' in body
        out("covmerge: cobertura render control %s" % ("FIR" if ok2 else "BROKEN"))
        # floor gate controls: the merged fixture is 3/3 covered (rate 1.0),
        # so use a sparse fixture for the firing/pass controls.
        sparse = {"R/a.R:1": 1, "R/a.R:2": 0, "R/a.R:3": 0, "R/a.R:4": 0,
                  "R/b.R:1": 2, "R/b.R:2": 0, "R/b.R:3": 0}  # 2/7 = 0.285714
        r_lo, _, _, ok_lo = floor_ok(sparse, 0.85)
        ok3 = (not ok_lo) and abs(r_lo - 2 / 7) < 1e-9
        out("covmerge: floor gate firing control %s" % ("FIR" if ok3 else "BROKEN"))
        r_hi, _, _, ok_hi = floor_ok(sparse, 0.25)
        ok4 = ok_hi and abs(r_hi - 2 / 7) < 1e-9
        out("covmerge: floor gate pass control %s" % ("FIR" if ok4 else "BROKEN"))
        # exact-boundary control: 17/20 = 0.85 passes 0.85, 16/20 fails it.
        at = {"R/c.R:%d" % i: (1 if i < 18 else 0) for i in range(1, 21)}
        below = dict(at)
        below["R/c.R:17"] = 0
        ok5 = floor_ok(at, 0.85)[3] and not floor_ok(below, 0.85)[3] \
            and floor_ok(dict(merged), 0.85)[3]
        out("covmerge: floor gate boundary control %s" % ("FIR" if ok5 else "BROKEN"))
        # CLI control: main() itself must exit 1 below the floor AFTER
        # writing both artifacts (evidence survives the red exit).
        import io, contextlib
        sparse_srt = os.path.join(base, "sparse.srt")
        with open(sparse_srt, "w") as fh:
            for name, hits in sparse.items():
                fh.write("%d|%s\n" % (hits, name))
        cli_srt = os.path.join(base, "cli-out.srt")
        cli_xml = os.path.join(base, "cli-out.xml")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc_lo = main(["--fragments", sparse_srt, "--out-srt", cli_srt,
                          "--cobertura", cli_xml, "--min-coverage", "0.85"])
        ok6 = (rc_lo == 1 and os.path.exists(cli_srt) and os.path.exists(cli_xml)
               and "COVERAGE FLOOR FAILED" in buf.getvalue())
        out("covmerge: CLI floor gate firing control %s" % ("FIR" if ok6 else "BROKEN"))
        buf2 = io.StringIO()
        with contextlib.redirect_stdout(buf2):
            rc_hi = main(["--fragments", sparse_srt, "--out-srt", cli_srt,
                          "--cobertura", cli_xml, "--min-coverage", "0.25"])
        ok7 = rc_hi == 0 and "floor=0.2500 OK" in buf2.getvalue()
        out("covmerge: CLI floor gate pass control %s" % ("FIR" if ok7 else "BROKEN"))
        if not (ok and ok2 and ok3 and ok4 and ok5 and ok6 and ok7):
            out("COVMERGE SELF-TEST FAILED")
            return 1
        out("COVMERGE SELF-TEST OK")
        return 0
    finally:
        import shutil; shutil.rmtree(base, ignore_errors=True)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--fragments", nargs="+")
    ap.add_argument("--out-srt"); ap.add_argument("--cobertura")
    ap.add_argument("--min-coverage", type=float, default=None)
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args(argv)
    out = lambda s: print(s, flush=True)
    if a.self_test:
        return self_test(out)
    if not a.fragments:
        out("covmerge: --fragments is required")
        return 2
    merged, _ = parse_srt_many(a.fragments)
    if a.out_srt:
        with open(a.out_srt, "w") as fh:
            for name in sorted(merged):
                fh.write("%d|%s\n" % (merged[name], name))
    if a.cobertura:
        render_cobertura(dict(merged), a.cobertura)
    out("covmerge: fragments=%d instrumented=%d covered=%d"
        % (len(a.fragments), len(merged), sum(1 for h in merged.values() if h > 0)))
    if a.min_coverage is not None:
        rate, covered, valid, ok = floor_ok(merged, a.min_coverage)
        out("covmerge: coverage rate=%.4f covered=%d valid=%d floor=%.4f %s"
            % (rate, covered, valid, a.min_coverage, "OK" if ok else "BELOW"))
        if not ok:
            out("covmerge: COVERAGE FLOOR FAILED (%.4f < %.4f; covered=%d valid=%d)"
                % (rate, a.min_coverage, covered, valid))
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
