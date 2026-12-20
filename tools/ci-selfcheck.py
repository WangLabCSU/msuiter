#!/usr/bin/env python3
"""CI selfcheck for msuiter (U-M0-07).

Static, network-free validation of the GitHub Actions wiring against the
contracts it is supposed to implement:

  * every workflow/dependabot file parses with yaml.safe_load;
  * every third-party action is pinned to a major version (@vN);
  * the ARCHITECTURE.md section 9 CI contract items are present
    (3 OS matrix incl. R-4.3 Linux + fail-allowed devel, --as-cran,
    _R_CHECK_LIMIT_CORES_, cargo test/clippy/deny, repo-mode testthat,
    scheduled valgrind + sanitizers, codecov wiring);
  * the ADR 0002 residuals are wired: MSRV 1.71 build proof on
    Linux + Windows (section 4.4/5), and the Cargo.lock pins
    (matrixmultiply 0.3.9, rayon 1.10.x, lock v3) asserted by a CI
    step next to the dependabot ignore rules (belt and braces);
  * the sharded CI contract (round 2, 2026-10-22; PR-gate slimming
    issue #76, 2026-11-05) is coherent: the three PR-gate release arms
    run the fan-out --no-tests check plus the tier-T0 attested shard
    fan-out (roster tools/ci/fanout-configs.tsv) against one shared
    INSTALL; the five version arms plus the T1 witness ride the nightly
    R-CMD-check-version-fanout (roster
    tools/ci/scheduled-fanout-configs.tsv) at --tier=T0,T1; the
    full-test-phase CRAN-shape monolith lives on the
    scheduled gate (scheduled.yml cran-shape-check); the instruments the
    lanes invoke exist and the attestation gate is wired;
  * every repository path referenced by a workflow actually exists
    (sanctioned build-output roots are excepted by EXACT token only, and a
    built-in firing control proves a genuinely dangling path still reddens).

Runs in CI (guard-prep job) and locally:  python3 tools/ci-selfcheck.py
Exit 0 = all checks pass; exit 1 = at least one FAIL printed.
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import action_pins

try:
    import yaml
except ImportError:
    # P2e degraded-mode behavior: when PyYAML is unavailable, fail with a
    # clear error naming what to install, rather than surfacing a raw traceback.
    sys.stderr.write(
        "ci-selfcheck: cannot run — PyYAML is not installed.\n"
        "  This script validates workflow YAML with yaml.safe_load().\n"
        "  Install it first, e.g.:  python3 -m pip install pyyaml\n"
        "  (inside a venv/conda env, use that environment's pip)\n")
    sys.exit(1)

REPO = Path(__file__).resolve().parent.parent
CI = REPO / ".github/workflows/ci.yml"
SCHED = REPO / ".github/workflows/scheduled.yml"
PKG = REPO / ".github/workflows/pkgdown.yaml"
REL = REPO / ".github/workflows/release.yml"
DEP = REPO / ".github/dependabot.yml"
LOCK = REPO / "src/rust/Cargo.lock"

failures = []


def check(name, ok, detail=""):
    tag = "PASS" if ok else "FAIL"
    print(f"{tag}  {name}" + (f" — {detail}" if detail and not ok else ""))
    if not ok:
        failures.append(name)
    return ok


def txt(path):
    return path.read_text(encoding="utf-8")


def load_yaml(path):
    return yaml.safe_load(txt(path))


def uses_list(doc):
    """All `uses:` targets in a workflow doc, as strings."""
    out = []

    def walk(node):
        if isinstance(node, dict):
            for k, v in node.items():
                if k == "uses" and isinstance(v, str):
                    out.append(v)
                else:
                    walk(v)
        elif isinstance(node, list):
            for v in node:
                walk(v)

    walk(doc)
    return out


def run_blocks(doc):
    """All `run:` script bodies in a workflow doc, as strings."""
    out = []

    def walk(node):
        if isinstance(node, dict):
            for k, v in node.items():
                if k == "run" and isinstance(v, str):
                    out.append(v)
                else:
                    walk(v)
        elif isinstance(node, list):
            for v in node:
                walk(v)

    walk(doc)
    return out


def job_script(doc, job):
    """Concatenated run scripts of one job."""
    return "\n".join(run_blocks(doc.get("jobs", {}).get(job, {})))


def bare_rhome_hits(text):
    """Offsets where the `R.home` closure is read without its call parens.

    Literal substring scan, never a regex: in a regex `R.home` would also
    match the correct `R.home()` (`.` is any char), which is exactly the
    vacuous form this law must not degrade into. The discriminator is the
    single `(` that follows a real call -- `R.home()` and `R.home("bin")`
    are both calls, and the argument-free form is NOT the only correct one.
    """
    out = []
    i = text.find("R.home")
    while i >= 0:
        if text[i + len("R.home"):i + len("R.home") + 1] != "(":
            out.append(i)
        i = text.find("R.home", i + 1)
    return out


def binless_rhome_hits(text):
    """Offsets where `file.path()` is handed a bare `R.home()` first argument.

    The call law above is necessary but not sufficient. `R.home()` returns the
    R home DIRECTOR, and `file.path(R.home(), "Rscript")` names `<home>/Rscript`
    -- a path that does not exist. system2() then fails with "error in running
    command" and a NULL `status` attribute, so the caller's
    `st <- attr(res, "status")` guard cannot fire either: the identical
    guard-blind class as the bare closure, one typo further along. Every
    file.path(R.home(), ...) in these workflows locates a BINARY, so require
    the "bin" component. Substring scan, never a regex (`.` matches `(`).
    """
    out = []
    i = text.find("file.path(")
    while i >= 0:
        j = i + len("file.path(")
        while j < len(text) and text[j] in " \t\n":
            j += 1
        if text.startswith("R.home()", j):
            k = j + len("R.home()")
            while k < len(text) and text[k] in " \t\n":
                k += 1
            if text.startswith(",", k):
                k += 1
                while k < len(text) and text[k] in " \t\n":
                    k += 1
                if not (text.startswith('"bin"', k) or text.startswith("'bin'", k)):
                    out.append(i)
        i = text.find("file.path(", i + 1)
    return out


# The instruments that make the sanitizer legs LOUD (issue #32 D1): without
# any one of them an instrument could be dead while the leg still reports
# green/red by accident. Pinned by name so gutting the harness is a guards
# failure, not a silent weakening.
LOUDNESS_LAW_MARKERS = (
    "probe_rustc",             # rustc must accept -Zsanitizer=<value>
    "census",                  # executed-work census: zero executed work -> red
    "build_canary",            # reviewed canary compiled with/without the sanitizer
    "run_canary",
    "assert_trip_reported",    # live canary violation MUST be reported
    "assert_trip_silent",      # uninstrumented canary MUST stay silent
    "assert_clean_silent",     # clean canary MUST stay silent
)


def loudness_law_markers():
    """Return the loudness-law markers missing from the leg harness."""
    harness = REPO / "tools/deep-checks/run_sanitizer_leg.sh"
    if not harness.is_file():
        return list(LOUDNESS_LAW_MARKERS) + ["tools/deep-checks/run_sanitizer_leg.sh"]
    h = harness.read_text(encoding="utf-8")
    return [m for m in LOUDNESS_LAW_MARKERS if m not in h]


# The valgrind counterpart (issue #32, D4): the weekly arm used to re-run the
# FULL testthat suite under valgrind through R CMD check --use-valgrind --
# measured 5 h 56 m on a single 'Running testthat.R' before the 360-min
# platform ceiling killed the job (2026-10-19 and 2026-10-20 cancelled;
# 2026-10-12 completed at 5 h 40 m 53 s, barely under). The arm's report was
# a weekly coin-flip AND its conclusion was masked by job-level
# continue-on-error. The bounded law: a nominated native-sentry roster runs
# under valgrind with an executed-work census, the ERROR SUMMARY / LEAK
# SUMMARY totals are required evidence (absence = valgrind never ran = red),
# the canaries prove the tool is live both ways, and a hard wall-clock budget
# makes slow-to-death impossible. Pinned by name so gutting any instrument is
# a guards failure, not a silent weakening.
VALGRIND_LOUDNESS_MARKERS = (
    "valgrind_report_census",  # ERROR SUMMARY / LEAK SUMMARY totals are required
    "census",                  # executed-work census: zero executed work -> red
    "build_canary",            # reviewed leaky/clean canaries
    "run_canary",
    "assert_trip_reported",    # valgrind-wrapped trip MUST be reported
    "assert_trip_silent",      # unwrapped trip MUST stay silent (discrimination)
    "assert_clean_silent",     # clean canary under valgrind MUST stay silent
    "valgrind_budget",         # hard wall-clock budget: slow-to-death impossible
    # PR #45 census-law markers: under --trace-children=yes the log is a
    # forest of per-pid report blocks in race order, so the census sums
    # across pids and adjudicates ownership; the blindness classes below
    # are regression-pinned by the fixture battery.
    "--trace-children=yes",    # the execve-escape cure (repro6 forensics)
    "sum_err",                 # ERROR SUMMARY is SUMMED over pids, never tail -1
    "HARD ZERO",               # any definitely-lost byte kills the leg
    "UNADJUDICATED",           # unowned loss records kill the leg loudly
    "UNACCOUNTED",             # counted errors without record heads kill the leg
    "NO SELF-DECEPTION",       # a dead suppression engine may guard nothing
    "run_census_fixtures",     # the census laws are fixture-tested, not assumed
    "census_fixture",
)


def census_law_problems():
    """Selfcheck the census layer of the valgrind harness (PR #45)."""
    harness = REPO / "tools/deep-checks/run_valgrind_leg.sh"
    if not harness.is_file():
        return ["tools/deep-checks/run_valgrind_leg.sh"]
    h = txt(harness)
    problems = []
    # The census function body must SUM, never take the last writer: a
    # per-pid line read through tail -1 is exactly the wrapper-masking bug
    # the repro6 forensics convicted (wrapper 0s over guest 2s).
    start = h.find("valgrind_report_census()")
    end = h.find("\n}", start) if start != -1 else -1
    census_body = h[start:end] if start != -1 and end != -1 else ""
    if not census_body:
        problems.append("census function not found")
    else:
        if any("tail -1" in line and not line.strip().startswith("#")
               for line in census_body.splitlines()):
            problems.append("tail -1 inside the census (last-writer masking)")
        if "sum_err" not in census_body:
            problems.append("ERROR SUMMARY not summed over pids")
        if "CENSUS pids=" not in census_body:
            problems.append("census attestation machine line missing")
    # The fixture battery must exist, be registered in both modes, and
    # balance its pass/die controls -- a fixture set that cannot fail is
    # the vacuous-green class wearing a lab coat.
    calls = re.findall(r"^\s*census_fixture (\S+) (pass|die) ", h, re.M)
    registered = {name for name, _ in calls}
    expected = {
        "clean-single", "tool-swarm", "guest-caches", "wrapper-mask",
        "unknown-owner", "definitely-lost", "silent-child", "unaccounted",
        "self-deception",
    }
    if missing := sorted(expected - registered):
        problems.append(f"census fixtures unregistered: {missing}")
    if sum(k == "die" for _, k in calls) < 4:
        problems.append("census fixtures lack sufficient firing controls")
    if sum(k == "pass" for _, k in calls) < 3:
        problems.append("census fixtures lack sufficient passing controls")
    if h.count("run_census_fixtures") < 3:  # definition + selftest + leg
        problems.append("fixture battery not wired into both modes")
    return problems


def valgrind_loudness_markers():
    """Return the loudness-law markers missing from the valgrind harness."""
    harness = REPO / "tools/deep-checks/run_valgrind_leg.sh"
    if not harness.is_file():
        return list(VALGRIND_LOUDNESS_MARKERS) + ["tools/deep-checks/run_valgrind_leg.sh"]
    h = harness.read_text(encoding="utf-8")
    return [m for m in VALGRIND_LOUDNESS_MARKERS if m not in h]


def main():
    # ---- files exist and parse -------------------------------------------
    for p in (CI, SCHED, DEP, LOCK,
              REPO / "src/rust/deny.toml",
              REPO / "tools/check-dep-direction.sh",
              REPO / "tools/vendor.sh",
              REPO / "tools/rng-kat.py",
              REPO / "tools/docs-sync.R",
              REPO / "tools/ci/gen-shard-manifest.R",
              REPO / "tools/ci/run-testthat-shard.R",
              REPO / "tools/ci/run-covr-shard.R",
              REPO / "tools/ci/ci-shard-aggregate.py",
              REPO / "tools/ci/covmerge.py",
              REPO / "tools/ci/covr-srt-shape.R",
              REPO / "tools/ci/run-covr-extras.R",
              REPO / "tools/ci/check-dep-declaration.R",
              REPO / "tools/ci/attest-r-version.R",
              REPO / "tools/ci/check-output-channel.R",
              REPO / "tools/ci/check-golden-refresh.R",
              REPO / "tools/ci/check-error-discipline.R",
              REPO / "tools/ci/check-r-dep-direction.R",
              REPO / "tools/ci/check-required-suggests.R",
              REPO / "tools/compat-matrix.R",
              REPO / "src/rust/audit.toml",
              REPO / "tools/ci/shard-manifest.tsv",
              REPO / "tools/ci/shard-weights.tsv",
              REPO / "tools/ci/fanout-configs.tsv",
              REPO / "tools/ci/scheduled-fanout-configs.tsv",
              REPO / "tools/ci/pr-gate-budget.tsv",
              REPO / "tools/test-heavy.R",
              REPO / "tests/heavy/helper-msuiter-shared.R",
              REPO / "tests/heavy/test-check-layout-sim-sentry.R",
              REPO / "tests/heavy/test-check-layout-sim-stale.R"):
        check(f"file exists: {p.relative_to(REPO)}", p.is_file())

    try:
        ci = load_yaml(CI)
        sched = load_yaml(SCHED)
        dep = load_yaml(DEP)
        pkgy = load_yaml(PKG) if PKG.is_file() else None
        check("workflow YAML parses (safe_load)", True)
    except Exception as e:  # noqa: BLE001 - report and stop
        check("workflow YAML parses (safe_load)", False, str(e))
        return 1

    ci_text = txt(CI)

    # ---- ci.yml triggers and global env ----------------------------------
    trig = ci.get(True) or ci.get("on") or {}
    # yaml 1.1 parses the bare key `on` as boolean True
    for t in ("push", "pull_request", "workflow_dispatch"):
        check(f"ci.yml trigger: {t}", t in trig)

    check("ci.yml env _R_CHECK_LIMIT_CORES_ (FFI contract 6)",
          "_R_CHECK_LIMIT_CORES_" in (ci.get("env") or {}))

    # ---- single fan-out check family (round 2, 2026-10-22) ----------------
    # <!-- census-exempt tokens: 07 10 2026 21 -->
    # Forensics: the deleted representative-arm-era law block carried two
    # dated citations in retired law names ("restructure 2026-10-21", the
    # per-audit comments of laws whose substance moved to the fan-out and
    # scheduled sections below); the claims they anchored are restated
    # verbatim there and the 4881 s witness rides this section's header.
    # The frozen 8-(arm) platform roster survives intact; round 2 moved the
    # schedule, not the coverage: EVERY arm now runs the fan-out body --
    # --no-tests check plus the K-way attested shard fan-out against one
    # shared INSTALL (roster: tools/ci/fanout-configs.tsv, emitted by
    # vendor-prep as a fromJSON matrix). The single-process CRAN-shape
    # monolith with the full test phase -- whose windows/release arm
    # measured 4881 s in run 39691982548, the whole run's critical path --
    # left the PR gate for the scheduled.yml cran-shape-check job. The
    # sealed unit in test-ci-shard-map.R pins both sides of that move.
    fanout_job = ci["jobs"].get("R-CMD-check-fanout", {})
    check("PR gate hosts one check family (monolithic job retired)",
          "R-CMD-check" not in ci["jobs"] and bool(fanout_job))
    fan_pairs = set()
    fan_tsv = REPO / "tools/ci/fanout-configs.tsv"
    if fan_tsv.is_file():
        for line in fan_tsv.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line and not line.startswith("#"):
                parts = line.split("\t")
                if len(parts) == 2:
                    fan_pairs.add((parts[0], parts[1]))
    expected = {
        ("macos-latest", "release"), ("windows-latest", "release"),
        ("ubuntu-latest", "release"),
    }
    check("PR-gate fan-out roster (tools/ci/fanout-configs.tsv) = the three "
          "release-R arms (issue #76 slimming; the version arms ride the "
          "nightly gate)",
          fan_pairs == expected, f"fanout={sorted(fan_pairs)}")
    sfan_tsv = REPO / "tools/ci/scheduled-fanout-configs.tsv"
    sfan_pairs = set()
    if sfan_tsv.is_file():
        for line in sfan_tsv.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line and not line.startswith("#"):
                parts = line.split("\t")
                if len(parts) == 2:
                    sfan_pairs.add((parts[0], parts[1]))
    check("scheduled version-arm roster = the five moved arms + the ubuntu/release T1 witness",
          sfan_pairs == {
              ("macos-latest", "oldrel-1"), ("ubuntu-latest", "4.3"),
              ("ubuntu-latest", "devel"), ("ubuntu-latest", "release"),
              ("ubuntu-latest", "oldrel-1"), ("windows-latest", "oldrel-1"),
          }, f"sched-fanout={sorted(sfan_pairs)}")
    check("the two rosters union to the historical eight-arm census (schedule moved, "
          "coverage did not)",
          fan_pairs | sfan_pairs == {
              ("macos-latest", "release"), ("macos-latest", "oldrel-1"),
              ("windows-latest", "release"), ("windows-latest", "oldrel-1"),
              ("ubuntu-latest", "release"), ("ubuntu-latest", "oldrel-1"),
              ("ubuntu-latest", "4.3"), ("ubuntu-latest", "devel"),
          })
    check("fan-out arms are data-driven (committed TSV via vendor-prep fromJSON)",
          "fromJSON(needs.vendor-prep.outputs.fanout-matrix)" in str(fanout_job)
          and "tools/ci/fanout-configs.tsv" in job_script(ci, "vendor-prep"))
    check("fan-out arm display names pinned (check-run census convention)",
          fanout_job.get("name") ==
          "R-CMD-check-fanout (${{ matrix.config.os }} / R ${{ matrix.config.r }})")
    check("fan-out arms bind the displaced test phase (--no-tests) in CRAN shape",
          '"--no-tests"' in str(fanout_job) and "--as-cran" in str(fanout_job)
          and "--no-manual" in str(fanout_job))
    fs = job_script(ci, "R-CMD-check-fanout")
    # The visible call every arm runs: the PR gate may not wrap the check in
    # the third-party action (ban law below), so the call is inlined and
    # must carry verbatim the retired wrapper's adjudication law -- the two
    # env guards, the error-level gate, the check_dir witness.
    check("fan-out arms adjudicate via a visible rcmdcheck::rcmdcheck call "
          "(error gate, env guards, check witness)",
          all(m in fs for m in (
              "rcmdcheck::rcmdcheck(", 'error_on = "error"',
              '_R_CHECK_FORCE_SUGGESTS_', '_R_CHECK_CRAN_INCOMING_',
              'check_dir = "check"')))
    # Firing controls (house law: a law that cannot fire is vacuous): the
    # predicates above must redden on gutted/planted subjects, never pass
    # by absence of what they scan.
    gutted = fs.replace('error_on = "error"', 'error_on = "warning"')
    check("fan-out check-call law firing control: gutted copy reddens",
          'error_on = "error"' in fs and 'error_on = "error"' not in gutted)

    def rp_present(t):
        return "check-r-package" in t
    check("ban-predicate firing control: planted occurrence detected, clean text passes",
          rp_present("uses: r-lib/actions/check-r-package@f9a7 # v2")
          and not rp_present("uses: r-lib/actions/setup-r@f9a7 # v2"))
    check("check-r-package is absent from the PR gate and lives on the scheduled gate",
          not rp_present(ci_text) and rp_present(txt(SCHED)))
    check("fan-out arms gate on the fan-out attestation census",
          "ci-shard-aggregate.py" in fs and "--kind fanout" in fs)
    check("fan-out arms share one INSTALL of the tree under test",
          "R CMD INSTALL --no-docs" in fs)
    check("fan-out arms run the K attested shard processes against that install",
          "run-testthat-shard.R" in fs and "--kind=fanout" in fs
          and "--mode=installed" in fs)
    check("fan-out arms post the check tree as post-mortem evidence on failure",
          "check-results-" in str(fanout_job) and "failure()" in str(fanout_job))
    all_pairs = fan_pairs | sfan_pairs
    check("devel only on Linux (union of the two gates)",
          all(os == "ubuntu-latest" for os, r in all_pairs if r == "devel"))
    check("R-4.3 only on Linux (union of the two gates)",
          all(os == "ubuntu-latest" for os, r in all_pairs if r == "4.3"))
    check("the PR-gate roster carries no version arm at all (issue #76 slimming)",
          not any(r in ("devel", "4.3", "oldrel-1") for (_o, r) in fan_pairs))
    vjob = sched["jobs"].get("R-CMD-check-version-fanout", {})
    check("the scheduled gate hosts the version fan-out with its own data-driven matrix",
          bool(vjob) and "vendor-prep" in str(vjob.get("needs"))
          and "fromJSON(needs.vendor-prep.outputs.version-matrix)" in str(vjob)
          and "tools/ci/scheduled-fanout-configs.tsv" in job_script(sched, "vendor-prep"))
    check("devel arm allowed to fail (continue-on-error) -- rides the version fan-out",
          "devel" in str(vjob.get("continue-on-error", "")))
    check("fail-fast disabled", fanout_job["strategy"].get("fail-fast") is False)
    # The devel user-agent and the 4.3 hard-mode provisioning travel with
    # the arm now that the arm is fan-out: dropping them replays the banked
    # failures (the '"hard"' Suggests skip drops knitr -> loadVignetteBuilder
    # exit 1 at 902 ms, and drops testthat -> the runner's "no package
    # called 'testthat'" hard-fail; CI audit 2026-10-07).
    check("devel arm carries the compatibility user-agent (moved verbatim with the arm)",
          "R/4.3.0 (github-actions)" in str(vjob)
          and "R/4.3.0 (github-actions)" not in str(fanout_job))
    check("4.3 floor arm ships the vignette builder via extras",
          "any::knitr" in str(vjob) and "any::knitr" not in str(fanout_job))
    check("4.3 floor arm ships the testthat runner deps via extras",
          "any::testthat" in str(vjob) and "any::withr" in str(vjob))
    check("4.3 floor arm skips the pandoc probe",
          "install-pandoc" in str(vjob))
    vs = job_script(sched, "R-CMD-check-version-fanout")
    check("the version fan-out runs the deep tier and hands the census its roster and budget",
          "--tier=T0,T1" in vs and "--tier T0,T1" in vs
          and "--t0-budget tools/ci/pr-gate-budget.tsv" in vs
          and "scheduled-fanout-configs.tsv" in vs
          and "--write-exclusion-marker" in vs
          and "attest-version-fanout" in str(vjob))

    # ---- sanctioned-skip ledger (tools/ci/shard-exclusions.tsv) --------------
    # An arm that cannot run a shard must say so from this ledger, and the
    # only lawful renderer of the on-disk marker is the aggregator itself:
    # ci.yml asks for one, it never synthesizes one. The validator is the
    # aggregator's own parse_exclusions -- loaded from source so the gate and
    # the census can never drift into disagreeing about what the ledger says.
    # The validator IS the census's own parser: loaded by exec of the
    # aggregator source (importlib's module_from_spec returns an unexecuted
    # module in this interpreter, measured 2026-10-22 -- the load must not
    # depend on that behavior).
    _agg_ns = {"__name__": "agg_law", "__file__": str(REPO / "tools/ci/ci-shard-aggregate.py")}
    _agg_src_path = str(REPO / "tools/ci/ci-shard-aggregate.py")
    with open(_agg_src_path, encoding="utf-8") as _fh:
        exec(compile(_fh.read(), _agg_src_path, "exec"), _agg_ns)
    _agg = _agg_ns
    excl_tsv = REPO / "tools/ci/shard-exclusions.tsv"
    _quiet = lambda s: None
    rows = _agg["parse_exclusions"](str(excl_tsv), _quiet) if excl_tsv.exists() else None
    check("sanctioned-skip ledger parses under the census's own parser",
          rows is not None, "path=%s" % excl_tsv)
    if rows:
        k_man = int(next((ln.split("=")[1] for ln in txt(excl_tsv.parent / "shard-manifest.tsv").splitlines()
                         if ln.startswith("# k=")), "0"))
        roster_shards = {int(sh) for sh, _ in (ln.split("\t")[:2]
                         for ln in txt(excl_tsv.parent / "shard-manifest.tsv").splitlines()
                         if not ln.startswith("#") and not ln.startswith("shard") and ln.strip())}
        check("ledger arms are fan-out arms (PR-gate or scheduled version roster)",
              all((o, c) in (fan_pairs | sfan_pairs) for (o, c, _s) in rows))
        check("ledger shards exist in the manifest",
              all(int(s) in roster_shards for (_o, _c, s) in rows))
        check("ledger never empties an arm (some shard must always run)",
              all(sum(1 for (o2, c2, _s) in rows if (o2, c2) == (o, c)) < k_man
                  for (o, c, _s) in rows))
        check("no ledger row for the repo lanes (fan-out only, kind=repo has no tags)",
              all(o.endswith("-latest") for (o, _c, _s) in rows))
        check("ledger cause of record is a real sentence (not a placeholder)",
              all(len(c) >= 60 and " " in c for c in rows.values()))
        gutted = dict(rows); gutted[("ghost-latest", "release", "1")] = "ghost"
        check("ledger gate firing control: an off-roster row is caught by the same law",
              all((o, c) in (fan_pairs | sfan_pairs) for (o, c, _s) in gutted) is False)
    check("fan-out wave renders markers ONLY via the aggregator writer",
          "--write-exclusion-marker" in fs and "shard-exclusions.tsv" in fs)
    check("fan-out census is handed the ledger",
          "--exclusions" in fs and "tools/ci/shard-exclusions.tsv" in fs)

    # ---- tier partition + committed PR-gate budget (issue #76) ------------
    w_tsv = REPO / "tools/ci/shard-weights.tsv"
    tsv_rows = [ln.split("\t") for ln in txt(w_tsv).splitlines()
                if ln.strip() and not ln.startswith("#")]
    check("weights table is the four-column shape (file, seconds, expects, tier)",
          tsv_rows[0] == ["file", "seconds", "expects", "tier"]
          and all(len(r) == 4 for r in tsv_rows[1:]), str(tsv_rows[:1]))
    tiers_of = {r[0]: r[3] for r in tsv_rows[1:]}
    check("every weights row names a lawful tier",
          bool(tiers_of) and set(tiers_of.values()) <= {"T0", "T1", "T2"},
          str(sorted(set(tiers_of.values()))))
    check("the tier-T2 class is the two provisioning simulations, and they live in tests/heavy",
          sorted(f for f, t in tiers_of.items() if t == "T2") ==
          ["test-check-layout-sim-sentry.R", "test-check-layout-sim-stale.R"]
          and not (REPO / "tests/testthat/test-check-layout-sim-sentry.R").exists()
          and not (REPO / "tests/testthat/test-check-layout-sim-stale.R").exists())
    check("the tier-T1 deep battery is the named four (xval, refdb, sentries, driver)",
          sorted(f for f, t in tiers_of.items() if t == "T1") ==
          sorted(["test-xval-m2-extract.R", "test-refdb.R",
                  "test-ms-qc-sentries.R", "test-ms-benchmark-driver.R"]))
    check("the bit-identity battery stays in the PR-gate tier",
          all(tiers_of.get(f) == "T0" for f in
              ("test-kernel-bit-identity.R", "test-kernel-batch-bridge.R",
               "test-kernel-batch-bridge-boot1.R",
               "test-kernel-batch-bridge-boot2.R",
               "test-kernel-batch-bridge-boot3.R",
               "test-kernel-batch-bridge-boot4.R")))
    m_rows = [ln.split("\t") for ln in txt(REPO / "tools/ci/shard-manifest.tsv").splitlines()
              if ln.strip() and not ln.startswith("#") and not ln.startswith("shard")]
    check("manifest rows are four-column and tier-lockstep with the weights table",
          bool(m_rows) and all(len(r) == 4 for r in m_rows)
          and all(tiers_of.get(r[1]) == r[3] for r in m_rows), "tier lockstep drift")
    kv = {}
    bud_tsv = REPO / "tools/ci/pr-gate-budget.tsv"
    if bud_tsv.is_file():
        for ln in bud_tsv.read_text(encoding="utf-8").splitlines():
            if ln.strip() and not ln.startswith("#"):
                p = ln.split("\t")
                if len(p) >= 2:
                    kv[p[0]] = p[1]
    try:
        measured, ceiling = int(kv["t0-measured"]), int(kv["t0-ceiling"])
        numeric = True
    except (KeyError, ValueError):
        measured = ceiling = None
        numeric = False
    check("pr-gate-budget.tsv carries numeric t0-measured <= t0-ceiling",
          numeric and measured <= ceiling, str(kv))
    # seconds may be fractional in the weights table (witness:
    # test-scenario-atlas.R rides 2.2); the committed law is the rounded
    # integer sum -- the same arithmetic the generator and aggregator run.
    t0sum = sum(int(round(float(r[1]))) for r in tsv_rows[1:]
                if len(r) == 4 and r[3] == "T0")
    check("the committed T0 weight re-prices to the committed measurement",
          numeric and t0sum == measured, f"recomputed={t0sum} committed={measured}")
    check("the PR-gate battery fits its committed ceiling",
          numeric and t0sum <= ceiling, f"t0sum={t0sum} ceiling={ceiling}")
    # firing controls (house law: a law that cannot fire is vacuous)
    gut = dict(tiers_of)
    gut["test-xval-m2-extract.R"] = "T0"
    check("tier laws firing control: a demoted deep-battery file is caught",
          sorted(f for f, t in gut.items() if t == "T1") !=
          sorted(["test-xval-m2-extract.R", "test-refdb.R",
                  "test-ms-qc-sentries.R", "test-ms-benchmark-driver.R"]))
    gut_b = dict(kv); gut_b["t0-measured"] = str(int(kv.get("t0-measured", "0")) + 7)
    check("budget law firing control: a drifted measurement trips the equality",
          int(gut_b["t0-measured"]) != t0sum and t0sum == (measured if numeric else t0sum))
    fs_guards = job_script(ci, "guards")
    fs_gsh = job_script(ci, "guards-shards")
    fs_cov = job_script(sched, "coverage")
    check("fan-out arms run the PR-gate tier and the census carries the committed budget",
          "--tier=T0" in fs and "--tier T0" in fs
          and "--t0-budget tools/ci/pr-gate-budget.tsv" in fs)
    check("guards-shards runs no testthat wave at all (issue #76: the PR gate's "
          "second full-roster pass retired -- what remains is the build and "
          "the declaration census)",
          "--tier" not in fs_gsh and "run-testthat-shard.R" not in fs_gsh
          and "R CMD INSTALL" in fs_gsh and "check-dep-declaration.R" in fs_gsh)
    check("the guards attestation gate now censuses the FAN-OUT evidence at the "
          "PR-gate tier, budget-bearing, per-arm expectations (issue #76 retarget)",
          "--tier T0" in fs_guards and "--kind fanout" in fs_guards
          and "--t0-budget tools/ci/pr-gate-budget.tsv" in fs_guards
          and "--expect-config" in fs_guards and "--advisory" not in fs_guards)
    check("the guards census is data-driven off the committed roster: one "
          "per-arm loop, no hand-written per-shard list to forget",
          "while IFS=$'\\t' read -r os r" in fs_guards
          and "done < tools/ci/fanout-configs.tsv" in fs_guards)
    check("guards downloads one attestation bundle per PR-gate arm (roster census, "
          "literal steps -- download-artifact cannot loop)",
          all(f"attest-fanout-{os_}-{r}" in str(ci["jobs"]["guards"])
              for os_, r in sorted(fan_pairs)))
    check("covr shards and the covr census share one tier window (nightly since #76)",
          "--tier=T0,T1" in fs_cov and "--tier T0,T1" in fs_cov)
    check("the heavy face is committed, tier-driven and self-tested",
          (REPO / "tools/test-heavy.R").is_file()
          and "--self-test" in txt(REPO / "tools/test-heavy.R")
          and "--tier" in txt(REPO / "tools/test-heavy.R"))

    # ---- check-run census ([ci-checkrun-level-green] convention) ------------
    # Run-level green can hide a dead arm, so the expected PR-gate check-run
    # count is pinned: 3 fan-out arms (the TSV is the source; issue #76
    # slimming) + vendor-prep + guard-prep + guards-shards + guards + rust +
    # msrv x2 + style = 11 (issue #76 moved the coverage leg to the nightly
    # gate; the nightly job census below counts it there; issue #172 added the
    # single style arm; the guard-prep split added the vendor-prep arm). A
    # family vanishing from ci.yml reddens here before CI could ever miss it.
    def arms(jobname):
        if jobname == "R-CMD-check-fanout":
            return len(fan_pairs)
        mat = (ci["jobs"][jobname].get("strategy") or {}).get("matrix") or {}
        n = 1
        for axis in mat.values():
            if isinstance(axis, list):
                n *= len(axis)
        return n
    census = {j: arms(j) for j in ci["jobs"]}
    check("PR-gate check-run census = 11 arms",
          sum(census.values()) == 11, str(census))
    check("check-run census firing control: an amputated family drops the count",
          sum(c for j, c in census.items() if j != "rust") == 10)
    check("check-run census C3 control: the coverage leg rides the nightly "
          "file, not this one (a re-smuggled covr veto would double-count)",
          "coverage" not in ci["jobs"] and "coverage" in sched["jobs"])

    # ---- style gate (issue #172: air + Jarl) -------------------------------
    # The formatter/linter gate is a HARD gate: an air or Jarl violation must
    # redden the job, so no continue-on-error may ride it. Both tools are
    # self-contained binaries shipped by their own setup actions, so the job
    # installs neither an R nor a rust toolchain (the setup_jobs loop below
    # would otherwise demand a rust toolchain of it). A "simplification" that
    # drops either the check or its pin reddens here.
    st = ci["jobs"].get("style", {})
    check("style job exists -- the air/Jarl gate (issue #172)",
          bool(st), "no style job in ci.yml")
    check("style job is a hard gate (no continue-on-error)",
          st.get("continue-on-error") is not True)
    check("style job is offline-cheap (carries a timeout-minutes budget)",
          isinstance(st.get("timeout-minutes"), (int, float))
          and 0 < st.get("timeout-minutes") <= 30,
          f"got {st.get('timeout-minutes')}")
    st_uses = uses_list(st)
    check("style job configures air via posit-dev/setup-air",
          any(u.startswith("posit-dev/setup-air@") for u in st_uses))
    check("style job configures Jarl via etiennebacher/setup-jarl",
          any(u.startswith("etiennebacher/setup-jarl@") for u in st_uses))
    st_text = job_script(ci, "style")
    check("style job runs the air formatting verdict there (air format . --check)",
          "air format . --check" in st_text)
    check("style job needs no R toolchain (the binaries ship themselves)",
          not any("r-lib/actions/setup-r@" in u for u in st_uses))
    # The toolchain versions are pinned, not left at the actions' "latest"
    # default: a new air/Jarl release must not redden a byte-frozen tree with
    # no source change. Each setup step must carry its own with.version.
    st_versions = {}
    for step in st.get("steps", []):
        use = step.get("uses", "")
        for tool in ("posit-dev/setup-air@", "etiennebacher/setup-jarl@"):
            if use.startswith(tool):
                st_versions[tool] = str((step.get("with") or {}).get("version", ""))
    check("style job pins the air binary version (not 'latest')",
          bool(st_versions.get("posit-dev/setup-air@")),
          "setup-air step carries no with.version")
    check("style job pins the Jarl binary version (not 'latest')",
          bool(st_versions.get("etiennebacher/setup-jarl@")),
          "setup-jarl step carries no with.version")
    # Firing controls (house law): the needles above must redden on gutted
    # subjects, never pass by absence of what they scan.
    st_gutted = "\n".join(r for r in st_text.splitlines()
                          if "air format . --check" not in r)
    check("style-gate firing control: gutted run body reddens the air verdict",
          "air format . --check" in st_text
          and "air format . --check" not in st_gutted)
    check("style-gate firing control: a setup-r-using copy trips the no-R law",
          any("r-lib/actions/setup-r@" in u for u in
              st_uses + ["r-lib/actions/setup-r@f9a7 # v2"]))
    # The version-pin needles above must redden when the with.version is
    # stripped from a step, not pass by absence of what they scan.
    st_unpinned = {"steps": [
        {k: v for k, v in step.items() if k != "with"}
        for step in st.get("steps", [])]}
    check("style-gate firing control: stripping with.version reddens the pin law",
          not any(
              str((step.get("with") or {}).get("version", ""))
              for step in st_unpinned["steps"]
              if step.get("uses", "").startswith(
                  ("posit-dev/setup-air@", "etiennebacher/setup-jarl@"))))

    # every job that runs R must also set up SOME rust toolchain before
    # src/rust builds (extendr 0.9 needs R_HOME; the compiler needs a
    # toolchain). The MSRV proof itself lives in the msrv job + the
    # release gate (both assert rustc 1.71.0 explicitly) -- the rust job
    # deliberately tests stable (CI audit 2026-10-06).
    setup_jobs = [j for j, d in ci["jobs"].items()
                  if any("r-lib/actions/setup-r@" in u for u in uses_list(d))]
    for j in setup_jobs:
        script = job_script(ci, j)
        has_toolchain = ("rustup toolchain install 1.71.0" in script
                         or "rustup default stable" in script)
        check(f"job '{j}' sets up a rust toolchain (before src/rust build)",
              has_toolchain)

    # ---- rust job ---------------------------------------------------------
    rs = job_script(ci, "rust")
    check("cargo test --workspace", "cargo test --workspace" in rs)
    check("clippy --workspace --all-targets -- -D warnings",
          "cargo clippy --workspace --all-targets -- -D warnings" in rs)
    check("cargo deny check (all four sections)", "cargo deny check" in rs)
    check("cargo-deny installed via taiki-e/install-action",
          any(u.startswith("taiki-e/install-action@") and "cargo-deny" in str(d)
              for d in ci["jobs"]["rust"]["steps"] for u in uses_list(d)))

    # ---- guard-prep / guards / guards-shards (U-M0-01/02/05/06 handoff) --
    # The static guard scripts and the shard-manifest byte-gate live in
    # guard-prep, the single vendor generation point in vendor-prep; the suite
    # executes as K attested parallel shard processes in guards-shards; `guards` keeps the
    # name and now IS the attestation census gate -- a vanished or
    # zero-executed shard cannot pass it (the instruments self-test that,
    # and test-ci-shard-map.R demands the controls fire).
    vp = job_script(ci, "vendor-prep")
    gp = job_script(ci, "guard-prep")
    check("vendor-prep runs tools/vendor.sh --check",
          "sh tools/vendor.sh --check" in vp)
    for name, needle in [
        ("tools/check-dep-direction.sh", "sh tools/check-dep-direction.sh"),
        ("tools/rng-kat.py", "python3 tools/rng-kat.py"),
        ("tools/docs-sync.R", "Rscript tools/docs-sync.R"),
        ("tools/ci-selfcheck.py", "python3 tools/ci-selfcheck.py"),
        ("shard-manifest byte-gate", "gen-shard-manifest.R"),
    ]:
        check(f"guard-prep runs {name}", needle in gp)
    # Toolchain-precedence law: a step may only speak a language whose
    # toolchain step already ran in its job. CI run 39614157155 proved the
    # cost of the assumption: the Rscript byte-gate at step 8 died on
    # "Rscript: command not found" while setup-r sat at step 9.
    gp_steps = ci["jobs"]["guard-prep"]["steps"]
    setup_idx = next((i for i, s2 in enumerate(gp_steps)
                      if "setup-r@" in str(s2.get("uses", ""))), None)
    gate_idx = next((i for i, s2 in enumerate(gp_steps)
                     if "gen-shard-manifest.R" in str(s2.get("run", ""))), None)
    def precedes(a, b):
        return a is not None and b is not None and a < b
    check("guard-prep: setup-r precedes the shard-manifest byte-gate",
          precedes(setup_idx, gate_idx), f"setup-r@{setup_idx} gate@{gate_idx}")
    check("precedence-detector firing control: missing steps cannot pass",
          not precedes(setup_idx, None) and not precedes(None, gate_idx))
    check("vendor-prep asserts Cargo.lock pins (matrixmultiply 0.3.9)",
          'version = "0.3.9"' in vp)
    check("vendor-prep asserts lock v3", "version = 3" in vp)
    check("vendor-prep is the single vendor-tarball generation point",
          "upload-artifact@" in str(ci["jobs"]["vendor-prep"])
          and all("download-artifact@" in str(j) or j is ci["jobs"]["vendor-prep"]
                   for j in ci["jobs"].values()
                   if "vendor-tarball" in str(j)))
    g = job_script(ci, "guards")
    check("guards job is the strict attestation census gate -- over the fan-out "
          "evidence it now consumes (issue #76; the zero-executed and missing-"
          "arm deaths it catches are the same class the wave-era gate caught)",
          "ci-shard-aggregate.py" in g and "--kind fanout" in g
          and "--advisory" not in g)
    check("guards job needs the evidence it consumes: prep + the fan-out fleet "
          "(the guards-shards wave it used to read is retired)",
          set(ci["jobs"]["guards"].get("needs", []))
          == {"guard-prep", "R-CMD-check-fanout"})
    gs = job_script(ci, "guards-shards")
    check("guards-shards is the shared INSTALL + the fail-closed declaration "
          "census ONLY -- the K-shard wave is retired, and it may not creep "
          "back onto this lane (issue #76)",
          "run-testthat-shard.R" not in gs and "R CMD INSTALL" in gs
          and "check-dep-declaration.R" in gs)
    check("the fan-out attestation upload the guards gate consumes cannot be "
          "silently empty (the law travelled with the evidence)",
          any(s2.get("with", {}).get("if-no-files-found") == "error"
              for s2 in ci["jobs"]["R-CMD-check-fanout"]["steps"]
              if isinstance(s2, dict) and "upload-artifact@" in str(s2.get("uses", ""))))
    check("every manifest file reaches a shard: census unit ships in the suite",
          (REPO / "tests/testthat/test-ci-shard-map.R").is_file()
          and (REPO / "tests/testthat/helper-ci-shard-census.R").is_file())

    # ---- MSRV proof job (ADR 0002 §4.4/§5 residual) ------------------------
    msrv = ci["jobs"]["msrv"]
    check("msrv matrix = {ubuntu, windows}",
          set(msrv["strategy"]["matrix"]["os"]) == {"ubuntu-latest",
                                                    "windows-latest"})
    m = job_script(ci, "msrv")
    check("msrv runs cargo +1.71.0 test --workspace (test builds all targets)",
          "cargo +1.71.0 test --workspace" in m)
    check("msrv has no redundant cargo build step ahead of cargo test",
          "cargo +1.71.0 build" not in m)

    # ---- coverage (nightly since issue #76; wiring + the gating law) --------
    cov_job_text = str(sched["jobs"].get("coverage", {}))
    check("coverage job uses covr", "covr::" in cov_job_text)
    check("coverage test leg is sharded through the shared runner",
          "run-covr-shard.R" in cov_job_text)
    check("coverage merges fragments through covmerge (single cobertura contract)",
          "covmerge.py" in cov_job_text and "cobertura.xml" in cov_job_text)
    # The R-side line floor (ARCHITECTURE §9) is ENFORCED, not advisory:
    # covmerge exits 1 BELOW the floor after writing both artifacts so the
    # upload survives as evidence (audit P2-3, 2026-12-20).
    check("coverage enforces the R >= 85% floor through covmerge --min-coverage 0.85",
          "--min-coverage 0.85" in cov_job_text)

    def codecov_upload_guarded(doc):
        steps = doc.get("jobs", {}).get("coverage", {}).get("steps", []) or []
        for s2 in steps:
            if isinstance(s2, dict) and "codecov" in str(s2.get("uses", "")):
                cond = str(s2.get("if", ""))
                return "always()" in cond
        return False

    check("Codecov upload runs even when the coverage floor fails (evidence survives)",
          codecov_upload_guarded(sched))
    fake_cov_doc = {"jobs": {"coverage": {"steps": [
        {"name": "Merge coverage fragments (covmerge)",
         "run": "python3 tools/ci/covmerge.py --min-coverage 0.85"},
        {"name": "Upload coverage to Codecov",
         "uses": "codecov/codecov-action@x", "with": {"files": "cobertura.xml"}},
    ]}}}
    check("coverage floor law firing control: an unguarded Codecov upload is refused",
          codecov_upload_guarded(fake_cov_doc) is False)
    coe_steps = [s2 for s2 in sched["jobs"].get("coverage", {}).get("steps", [])
                 if isinstance(s2, dict) and s2.get("continue-on-error") is True]
    # One non-fatal step carries the whole parallel covr wave (test shards +
    # examples/vignettes ride the same background-pid wave). The census that
    # adjudicates it is fatal: the advisory era retired 2026-10-24 (f091163)
    # and the zero-fragment merge path reddens with it (045dc9b).
    check("coverage wave is non-fatal while the census gating it is fatal",
          "--advisory" not in cov_job_text
          and len(coe_steps) >= 1
          and any("run-covr-shard.R" in str(s2.get("run", "")) for s2 in coe_steps)
          and any("ci-shard-aggregate.py" in str(s2.get("run", ""))
                  and "--ledger" in str(s2.get("run", ""))
                  for s2 in sched["jobs"]["coverage"]["steps"]
                  if isinstance(s2, dict) and not s2.get("continue-on-error") is True),
          f"no-advisory + gated --ledger census + {len(coe_steps)} continue-on-error steps")
    check("coverage job keeps its rust toolchain face (src/rust build premise "
          "travelled with the job)",
          "rustup toolchain install 1.71.0" in job_script(sched, "coverage"))
    th = sched["jobs"].get("test-heavy", {})
    # 120 -> 180 (review-06 T-4 follow-up, 2026-11-29; run 46149191651 job
    # 140991861448): the sentry simulate measured 67m41s against its 1250 s
    # sealed weight (the CS-10..21 rows joined the manifest at 1 s
    # placeholders) and the stale simulate was killed at ~49m in -- the
    # serial T2 floor is >= 117m. SUPERSEDED (2026-12-15, run 49395257192,
    # job 152030285328): the 2026-11-29 re-seal's T2 rows (3745/3741 s) did
    # not reproduce and were retracted (cause unknown) -- fresh transcripts
    # measure 133.478 s (stale) + 135.502 s (sentry) = 269 s, the job in
    # 9m07s (install 43 s, battery 4m30s). 180 = floor + headroom, kept
    # pending a numeric slowness class. The pin travels with the ratchet so
    # the budget cannot drift silently either way.
    check("nightly test-heavy job exists -- the tier-T2 class runs in CI on the "
          "nightly gate, not nowhere (issue #76 kept the heavy witnesses, it did "
          "not drop them)",
          bool(th) and th.get("needs") == ["vendor-prep"]
          and th.get("timeout-minutes") == 180
          and "r-lib/actions/setup-r@" in str(uses_list(th))
          and any("R CMD INSTALL" in str(s2) for s2 in th.get("steps", []))
          and "attest-r-version.R" in str(th))
    ths = job_script(sched, "test-heavy")
    check("the nightly heavy leg invokes the COMMITTED face at the explicit tier "
          "-- local and nightly are literally one code (issue #76)",
          "tools/test-heavy.R" in ths and "--tier=T2" in ths)
    th_gutted = {k: v for k, v in th.items() if k != "steps"}
    check("test-heavy law firing control: a steps-less job cannot pass for a face",
          "tools/test-heavy.R" not in str(th_gutted))
    check("codecov upload wired", "codecov/codecov-action@" in cov_job_text)
    codecov_steps = [s for s in sched["jobs"].get("coverage", {}).get("steps", [])
                     if "codecov/codecov-action@" in str(s.get("uses", ""))]
    check("codecov upload not gated (fail_ci_if_error false)",
          any(s.get("with", {}).get("fail_ci_if_error") is False
              for s in codecov_steps))

    # ---- warning-zero laws (push-run 39864490318 adjudication, 2026-10-23) --
    # Each scanner here carries a firing positive control (house law: a
    # scanner that cannot be proven to fire is a vacuous green and is
    # refused), and each law closes one annotation class the archived run
    # spoke against main@e42260a.
    def _red_lines(blocks, pred):  # noqa - nested law helper
        return [ln for sc in blocks for ln in sc.splitlines() if pred(ln)]

    all_runs = run_blocks(ci) + run_blocks(sched)
    # Comment-skip law as the INSTALL rule above: the archived incident may
    # be NAMED in an adjudication comment (it is); an executed call may not.
    to_srt_hits = _red_lines(all_runs,
                             lambda ln: "covr::" in ln and "to_srt" in ln
                             and not ln.lstrip().startswith("#"))
    check("workflow text bans the phantom covr::to_srt call (covr 3.6.5 has no such export)",
          not to_srt_hits, str(to_srt_hits))
    check("to_srt ban fires on an injected violation (firing control)",
          _red_lines(["x <- covr::to_srt(cov, file = y)"],
                     lambda ln: "covr::" in ln and "to_srt" in ln) != [])

    install_flags = ("--no-build-vignettes", "--no-manual")
    viol = _red_lines(all_runs,
                      lambda ln: "R CMD INSTALL" in ln and not ln.lstrip().startswith("#")
                      and any(f in ln for f in install_flags))
    check("no R CMD INSTALL line passes a vignette/manual option (INSTALL's parser rejects them)",
          not viol, str(viol))
    check("INSTALL-option ban fires on an injected violation (firing control)",
          _red_lines(["R CMD INSTALL --no-docs --no-build-vignettes ."],
                     lambda ln: "R CMD INSTALL" in ln and not ln.lstrip().startswith("#")
                     and any(f in ln for f in install_flags)) != [])

    # The cargo-audit ignore ledger: src/rust/audit.toml is the one place an
    # advisory may be silenced, every entry needs adjudication text, the
    # roster is FROZEN to the adjudicated set (an ID is immutable, so a
    # future CVE in the same crate must still fire), and ci.yml must derive
    # its flags from the ledger -- cargo-audit 0.22.x is measured NOT to load
    # audit.toml itself, so the workflow is what makes the ledger speak.
    audit_ledger = REPO / "src/rust/audit.toml"
    ledger_ids = re.findall(r'"(RUSTSEC-[0-9]+-[0-9]+)"', txt(audit_ledger)) \
        if audit_ledger.is_file() else []
    check("audit.toml ignore roster == the adjudicated set",
          set(ledger_ids) == {"RUSTSEC-2024-0436"}, str(sorted(ledger_ids)))
    ledger_txt = txt(audit_ledger) if audit_ledger.is_file() else ""
    check("every audit.toml ignore carries adjudication text",
          bool(ledger_ids) and all(i in ledger_txt for i in ledger_ids)
          and "Adjudicated" in ledger_txt,
          "missing 'Adjudicated' provenance")
    rust_runs = job_script(ci, "rust")
    check("rust arm derives cargo-audit ignores from the ledger (single source)",
          "audit.toml" in rust_runs and "--ignore" in rust_runs,
          "cargo-audit 0.22.x does not load audit.toml unaided")

    # R-version banner attestation: the 4.3 floor arm's DESCRIPTION claim was
    # certified by five manual greps once; from now the arms certify it
    # themselves, fail-closed, and the fan-out matrix label must match what
    # the resolver actually delivered.
    fan_text = job_script(ci, "R-CMD-check-fanout")
    gp_text = job_script(ci, "guard-prep")
    gs_text = job_script(ci, "guards-shards")
    check("every R arm attests its version banner (fan-out, guards-shards, guard-prep)",
          all("attest-r-version.R" in t for t in (fan_text, gs_text, gp_text)))
    check("numeric matrix labels are certified by the attestation",
          "matrix.config.r" in fan_text and "--label=" in fan_text)
    check("guard-prep runs the warning-zero tool self-tests (firing controls gate)",
          all(f"{t} --selftest" in gp_text
              for t in ("run-covr-extras.R", "check-dep-declaration.R",
                        "check-required-suggests.R",
                        "attest-r-version.R", "check-output-channel.R",
                        "check-golden-refresh.R", "check-error-discipline.R",
                        "check-r-dep-direction.R")))
    gp_lines = [ln.strip() for ln in gp_text.splitlines()]
    check("output-channel gate (CONTRIBUTING section 8) runs fail-closed over R/",
          "Rscript tools/ci/check-output-channel.R" in gp_lines
          and "Rscript tools/ci/check-output-channel.R --selftest" in gp_lines)
    check("golden-refresh gate (CONTRIBUTING section 5) runs fail-closed over the PR range",
          "Rscript tools/ci/check-golden-refresh.R" in gp_lines
          and "Rscript tools/ci/check-golden-refresh.R --selftest" in gp_lines)
    check("error-discipline gate (ARCHITECTURE 3.5 / CONTRIBUTING 7) runs fail-closed over R/",
          "Rscript tools/ci/check-error-discipline.R" in gp_lines
          and "Rscript tools/ci/check-error-discipline.R --selftest" in gp_lines)
    check("R dependency-direction gate (ARCHITECTURE 3.1) runs fail-closed over R/",
          "Rscript tools/ci/check-r-dep-direction.R" in gp_lines
          and "Rscript tools/ci/check-r-dep-direction.R --selftest" in gp_lines)
    check("covmerge floor-gate self-test runs in guard-prep (firing controls gate)",
          "python3 tools/ci/covmerge.py --self-test" in gp_lines)
    check("coverage extras leg rides the committed attested runner",
          "run-covr-extras.R" in cov_job_text)
    check("dep-declaration census runs fail-closed in the guards lane",
          "check-dep-declaration.R" in gs_text and "--selftest" not in gs_text.split("check-dep-declaration.R")[1][:60])
    check("required-Suggests census runs fail-closed in the guards lane",
          "check-required-suggests.R" in gs_text and "--selftest" not in gs_text.split("check-required-suggests.R")[1][:60])

    # ---- action pinning (major version) -----------------------------------
    # All four workflows, not just the two the PR gate runs: pkgdown.yaml and
    # release.yml carried pins nothing here ever inspected, which is how a
    # dependabot bump of the Pages uploads slipped past every check in this
    # file (the pkgdown pin check below was length-only).
    pairs = (action_pins.uses_pairs(ci_text)
             + action_pins.uses_pairs(txt(SCHED))
             + action_pins.uses_pairs(txt(PKG))
             + action_pins.uses_pairs(txt(REL)))
    bad = [f"{u} #{c}" for u, c in pairs
           if not action_pins.is_acceptably_pinned(u, c)]
    check("all actions pinned (major tag or attested SHA)", not bad, str(bad))
    check("r-lib actions @v2",
          all(action_pins.has_major(u, c, 2) for u, c in pairs
              if u.startswith("r-lib/actions/")))
    # The style-gate pins (issue #172): SHA-pinned with their audit notes, so
    # an anonymised bump (a bare SHA with no `# vN`) reddens the generic law
    # above while a swap of the tool family reddens these.
    check("air/Jarl setup actions pinned to audited SHAs",
          action_pins.has_major("posit-dev/setup-air@482cb5912394878ab5a63b75db0f9d19cc6df5ba",
                                "v1.0.3", 1)
          and action_pins.has_major("etiennebacher/setup-jarl@eabf7e572f2991d165059007531b9bbe2987e39c",
                                    "v0.1.1", 0))

    # ---- scheduled.yml -----------------------------------------------------
    # yaml 1.1 parses the bare key `on` as boolean True
    sch = sched.get(True) or sched.get("on") or {}
    check("scheduled: workflow_dispatch available", "workflow_dispatch" in sch)
    crons = sch.get("schedule", [])
    check("scheduled: nightly cron (issue #76: day-of-week must be * -- the T1 "
          "deep battery, the version arms and the covr leg earn a nightly "
          "cadence, not a weekly one)",
          bool(crons) and re.fullmatch(r"\S+ \S+ \S+ \S+ \*",
                                       crons[0].get("cron", "")) is not None,
          str(crons))
    check("nightly-cron law firing control: a weekly schedule is refused",
          re.fullmatch(r"\S+ \S+ \S+ \S+ \*", "23 4 * * 1") is None)
    # ---- valgrind leg: the loudness-law extension (issue #32, D1 class) ----
    # Law change (this selfcheck moves WITH the contract it governs): the
    # retired valgrind job ran `rcmdcheck(..., error_on="never",
    # --use-valgrind)` -- it could not fail even when valgrind reported real
    # defects, it raced the 6 h platform ceiling and lost (measured history:
    # one completed/success at 5 h 40 m 53 s, then cancelled at 6 h 00 m 53 s),
    # and its job-level continue-on-error: true masked even the cancellation
    # as a green job. A report-only arm that never demonstrably produced its
    # report is the D1 vacuous-green class exactly. The arm now runs the
    # bounded native-sentry leg: nominated roster, REQUIRED ERROR/LEAK
    # SUMMARY totals, canaries both ways, hard wall-clock budget -- and it is
    # a HARD gate: no continue-on-error on either heavy leg.
    vg = sched["jobs"].get("valgrind", {})
    check("scheduled: valgrind job is a hard gate (no continue-on-error)",
          bool(vg) and vg.get("continue-on-error") is not True)
    # The runner pin (issue #74 residue, 2026-11-07). The leg's census
    # adjudicates the WHOLE traced process forest, so its verdict is only as
    # stable as the image beneath it. The hosted ubuntu-latest flipped
    # 24.04 -> 26.04; 26.04's uutils coreutils leaks 43673 B in
    # /usr/bin/uname, which --trace-children=yes walks into the trace, and
    # the HARD ZERO law (run_valgrind_leg.sh, exit 2) aborts a leg whose
    # package is clean. Measured witnesses: 24.04 GREEN with dlbytes=0
    # tool=5 files=3 tests=413; both 26.04 runs HARD ZERO on
    # /usr/bin/uname -m, 43673 B in each. Pin the environment; never widen
    # the adjudication and never soften the gate.
    ron = vg.get("runs-on")
    check("scheduled: valgrind leg pins a dated runner image, never -latest",
          isinstance(ron, str)
          and re.fullmatch(r"ubuntu-[0-9][0-9]\.[0-9][0-9]", ron) is not None,
          f"got {ron!r}")
    check("valgrind runner-pin law firing control: a rolling tag is refused",
          re.fullmatch(r"ubuntu-[0-9][0-9]\.[0-9][0-9]", "ubuntu-latest") is None)
    check("scheduled: valgrind job carries a timeout-minutes budget",
          isinstance(vg.get("timeout-minutes"), (int, float))
          and 0 < vg.get("timeout-minutes") <= 120,
          f"got {vg.get('timeout-minutes')}")
    vt = job_script(sched, "valgrind")
    check("scheduled: valgrind step invokes the loudness-law leg harness",
          "run_valgrind_leg.sh leg" in vt)
    check("scheduled: the vacuous whole-suite --use-valgrind mode is retired",
          "--use-valgrind" not in vt)
    missing_vg = valgrind_loudness_markers()
    check("valgrind harness exists and enforces the loudness law "
          "(report census, canary trip/silent gates, wall-clock budget)",
          not missing_vg, f"missing {missing_vg}")
    census_problems = census_law_problems()
    check("valgrind census enforces the census law (summed over pids, no "
          "last-writer reads; fixture battery with firing and passing controls)",
          not census_problems, f"{census_problems}")
    sani = sched["jobs"].get("sanitizer", {})
    sani_matrix = sani.get("strategy", {}).get("matrix", {}) or {}
    sani_set = set(sani_matrix.get("sanitizer", []))
    # Issue #32 D1 law change (this selfcheck moves WITH the contract it
    # governs): the matrix value `undefined` never existed in rustc's
    # -Zsanitizer vocabulary -- the retired leg died at target discovery and
    # produced zero signal while looking red. The executed set is now the
    # rustc-accepted {address, leak}; pinned by EXACT set equality so any
    # silent addition (including a reintroduced `undefined`), removal, or
    # substitution goes red.
    check("scheduled: sanitizer matrix = exact set {address, leak} (rustc-accepted)",
          sani_set == {"address", "leak"}, f"got {sorted(sani_set)}")
    # Wiring moved from the retired RUSTFLAGS inline step to the loudness-law
    # harness. Both halves stay loaded: the workflow must invoke the leg
    # script with the matrix value, and the harness itself must still carry
    # every loudness-law instrument (a deleted canary or deleted census dies
    # the guards arm, so a dead instrument cannot masquerade as green).
    leg = job_script(sched, "sanitizer")
    check("scheduled: sanitizer legs invoke the loudness-law harness per matrix value",
          "run_sanitizer_leg.sh leg" in leg and "${{ matrix.sanitizer }}" in leg)
    missing_markers = loudness_law_markers()
    check("sanitizer harness exists and enforces the loudness law "
          "(rustc probe, executed-work census, canary trip/clean gates)",
          not missing_markers, f"missing {missing_markers}")
    # Issue #32: the sanitizer job's continue-on-error:true is retired with
    # the harness. Pre-#37 archived weekly logs show the pre-harness legs
    # "passing" in 22 s/12 s (whole jobs, checkout included) -- a masked dead
    # arm is exactly what the flag let through. The harness now dies loudly
    # on every vacuous shape, so the mask is gone: green means the harness
    # said LEG GREEN, never "the step never failed".
    check("scheduled: sanitizer job is a hard gate (no continue-on-error)",
          bool(sani) and sani.get("continue-on-error") is not True)
    check("scheduled: sanitizer job carries a timeout-minutes budget",
          isinstance(sani.get("timeout-minutes"), (int, float))
          and 0 < sani.get("timeout-minutes") <= 120,
          f"got {sani.get('timeout-minutes')}")

    # ---- scheduled pkgdown site build (U-M7-04 slice-C, C5) ----------------
    # The per-PR check-run topology is a moving target (13 arms pre-shard,
    # 15 after the 2026-10-21 shard restructure, 9 after the issue #76
    # PR-gate slimming), so the site render stays pinned to the nightly deep
    # check -- and it is a HARD gate: no continue-on-error.
    site = sched["jobs"].get("site", {})
    check("scheduled: pkgdown site job exists", bool(site))
    check("scheduled: site job is a hard gate (no continue-on-error)",
          bool(site) and site.get("continue-on-error") is not True)
    st = job_script(sched, "site")
    check("scheduled: site job renders via pkgdown::build_site",
          "pkgdown::build_site" in st)
    check("scheduled: site job asserts reference index + extending article rendered",
          "reference/index.html" in st and "articles/extending.html" in st)
    check("scheduled: site job uploads the rendered site artifact",
          any("upload-artifact@" in u for u in uses_list(site)))

    # ---- scheduled reverse-dependency compatibility matrix (A17) ----------
    # ARCHITECTURE 3.4 / A17: five public surfaces promise a reverse-dependency
    # compatibility matrix over the certified engines; before this the promise
    # had no workflow at all (a doc-only law). The honoured instrument is a
    # dormant guard reading the MEASURED crandb reverse-dependency set.
    # Lane probe 2026-12-08: msuiter is unpublished (crandb /msuiter -> 404)
    # and /-/revdeps/msuiter -> {} (empty), so it can only voice DORMANT
    # today and arms the first night the roster is non-empty.
    cm = sched["jobs"].get("compat-matrix", {})
    check("scheduled: compat-matrix job exists (A17 promised instrument)",
          bool(cm))
    check("scheduled: compat-matrix job is a hard gate (no continue-on-error)",
          bool(cm) and cm.get("continue-on-error") is not True)
    check("scheduled: compat-matrix job carries a timeout-minutes budget",
          isinstance(cm.get("timeout-minutes"), (int, float))
          and 0 < cm.get("timeout-minutes") <= 30,
          f"got {cm.get('timeout-minutes')}")
    cmt = job_script(sched, "compat-matrix")
    check("scheduled: compat-matrix runs the guard self-test (firing control)",
          "tools/compat-matrix.R --selftest" in cmt)
    check("scheduled: compat-matrix reads the MEASURED reverse-dependency set",
          "tools/compat-matrix.R" in cmt and "--live" in cmt)
    check("scheduled: compat-matrix gate is fail-closed in Rscript",
          "attr(res" in cmt and "stop(" in cmt)

    # ---- R.home must be CALLED, in every workflow ---------------------------
    # Measured defect (2026-11-07): the site job's two `shell: Rscript {0}`
    # steps read `file.path(R.home, "Rscript")`. `R.home` alone is the base
    # closure, not the path; file.path() coerces it, system2() forces the
    # argument inside its own body, and the Rscript aborts with "cannot
    # coerce type 'closure' to vector of type 'character'" BEFORE either
    # step's own `st <- attr(res, "status")` guard is computed -- so the
    # step's stop() never runs and the hard gate fails as a bare error.
    # `.github` is in .Rbuildignore, so no local R CMD check can see this.
    wfdir = REPO / ".github/workflows"
    wf_bare = {}
    wf_binless = {}
    for wf in sorted(wfdir.glob("*.yml")):
        body = txt(wf)
        for h in bare_rhome_hits(body):
            wf_bare.setdefault(wf.name, []).append(body[h:h + 34])
        for h in binless_rhome_hits(body):
            wf_binless.setdefault(wf.name, []).append(body[h:h + 40])
    check("every workflow calls R.home(), never the bare closure",
          not wf_bare, str(wf_bare))
    # Second shape, measured one PR later: the call alone still lands on a
    # file that cannot exist. A guard over `attr(res, "status")` is blind to
    # both classes (the status is NULL when the spawn never happens), so this
    # must be a source law, not a runtime probe.
    check('every workflow locates R binaries under R.home("bin"), never '
          "file.path(R.home(), ...)", not wf_binless, str(wf_binless))
    # Firing controls (house law: a law that cannot fire is vacuous): both
    # measured typo shapes must be caught, and every correct form -- which a
    # naive `R.home` regex would wrongly flag -- must pass.
    check("R.home-call law firing control: the bare closure is caught, both "
          "call forms pass",
          bool(bare_rhome_hits('system2(file.path(R.home, "Rscript"), a)'))
          and not bare_rhome_hits("cat(R.home())")
          and not bare_rhome_hits('file.path(R.home("bin"), "Rscript")'))
    check("R.home-bin law firing control: the binless call is caught, the "
          "bin-bearing form and a bare value read pass",
          bool(binless_rhome_hits('system2(file.path(R.home(), "Rscript"), a)'))
          and not binless_rhome_hits('file.path(R.home("bin"), "Rscript")')
          and not binless_rhome_hits("cat(R.home())")
          and not binless_rhome_hits('file.path(R.home("bin"), "R")'))

    # ---- the Pages publishing workflow (push-built pkgdown site) -----------
    # The site is published on every push to main by .github/workflows/
    # pkgdown.yaml (repo Pages build_type: workflow). The scheduled site job
    # above stays the weekly deep check; this one is the publisher.
    pk = pkgy or {}
    check("pkgdown.yaml exists and parses", bool(pk))
    pkjobs = pk.get("jobs") or {}
    bd = pkjobs.get("build-deploy", {})
    check("pkgdown.yaml: build-deploy job exists", bool(bd))
    check("pkgdown.yaml: pushes to main trigger the build",
          str(pk.get("on", {}).get("push", {}).get("branches", "")).find("main") >= 0
          or bool(pk.get(True, {}).get("push", {}).get("branches")))
    check("pkgdown.yaml: job carries a measured timeout (hang-detector law)",
          isinstance(bd.get("timeout-minutes"), (int, float))
          and 0 < bd.get("timeout-minutes") <= 120,
          f"got {bd.get('timeout-minutes')}")
    pkperm = (bd.get("permissions") or {})
    check("pkgdown.yaml: Pages write + id-token permissions",
          pkperm.get("pages") == "write" and pkperm.get("id-token") == "write")
    pktxt = PKG.read_text() if PKG.is_file() else ""
    check("pkgdown.yaml: builds the RELEASE face (the Pages artifact root is docs/, not docs/dev)",
          'development = list(mode = "release")' in pktxt)
    check("pkgdown.yaml: writes the GitHub-Pages extras (.nojekyll at the docs/ root)",
          '.nojekyll' in pktxt and "build_github_pages" not in pktxt)
    check("pkgdown.yaml: uploads the Pages artifact via actions/upload-pages-artifact",
          any("upload-pages-artifact@" in u
              for j in pkjobs.values()
              for u in [str(s.get("uses", "")) for s in j.get("steps", [])]))
    # Uploading alone stores the artifact and publishes nothing -- the site
    # stayed 404 until the publisher step and its environment gate landed.
    check("pkgdown.yaml: publishes via actions/deploy-pages (the upload alone is not a deploy)",
          any("deploy-pages@" in u
              for j in pkjobs.values()
              for u in [str(s.get("uses", "")) for s in j.get("steps", [])]))
    pkenv = bd.get("environment") or {}
    pkenv_name = pkenv.get("name") if isinstance(pkenv, dict) else pkenv
    check("pkgdown.yaml: the job declares the github-pages environment (deploy-pages requires it)",
          pkenv_name == "github-pages", f"got {pkenv_name!r}")
    check("pkgdown.yaml: provisions the MSRV Rust toolchain (the guides compile the engine)",
          "rustup toolchain install 1.71.0" in pktxt)
    check("pkgdown.yaml: actions are SHA-pinned (house discipline)",
          all(len(u.split("@", 1)[1]) >= 40 for u in
              [str(s.get("uses", "")) for j in pkjobs.values()
               for s in j.get("steps", [])] if "@" in u and u.count("@") == 1
              and not str(u).startswith("Rscript")))

    # ---- Pages artifact dotfile containment (upload-pages-artifact >= v4) --
    # v4.0.0's action.yml tars with an UNCONDITIONAL `--exclude=.[^/]*`, so
    # every dotfile at the artifact root -- including the `.nojekyll` the
    # build step above writes -- is dropped from the artifact; v5.0.0 keeps
    # that exclude behind the `include-hidden-files` input, whose declared
    # default is "false", so the drop is the DEFAULT there too. Either major
    # silently un-writes the `.nojekyll` law two checks up, and nothing else
    # here would notice: the upload/deploy checks above are name-only and the
    # pin check is length-only. Require the explicit opt-in with any such pin.
    def pages_dotfile_ok(major, include_hidden):
        """True iff a Pages upload pin at `major` keeps the root dotfiles."""
        return major < 4 or include_hidden in (True, "true")

    def pages_upload_steps(doc):
        return [s for j in (doc.get("jobs") or {}).values()
                for s in j.get("steps", [])
                if str(s.get("uses", "")).startswith(
                    "actions/upload-pages-artifact@")]

    def pages_hidden_opted_in(doc):
        return all((s.get("with") or {}).get("include-hidden-files")
                   in (True, "true") for s in pages_upload_steps(doc))

    pages_major = max([action_pins.major_of(u, c) or 0 for u, c in
                       action_pins.uses_pairs(pktxt)
                       if u.startswith("actions/upload-pages-artifact@")] or [0])
    check("pkgdown.yaml: an upload-pages-artifact pin >= v4 opts hidden files "
          "back in (v4+ drops dotfiles, so docs/.nojekyll would vanish silently)",
          pages_dotfile_ok(pages_major, pages_hidden_opted_in(pk)),
          f"declared major {pages_major}, with.include-hidden-files absent")
    check("Pages dotfile law firing control: a v4+ pin without the opt-in is refused",
          not pages_dotfile_ok(4, False) and not pages_dotfile_ok(5, None)
          and pages_dotfile_ok(3, False) and pages_dotfile_ok(4, True)
          and pages_dotfile_ok(5, "true"))

    # ---- the transient-deploy retry law (2026-12-09) -----------------------
    # deploy-pages failed on main twice with "Found 0 artifact(s)" and "Is
    # githubstatus.com reporting issues..." the second after an upload that
    # had just reported success (47793580930, 48219565500), with byte-identical
    # YAML green in between: the artifact metadata is eventually consistent.
    # The cure is a retry, and the retry must GATE: attempt 1 is advisory
    # (continue-on-error, so its failure is recorded in `outcome`, not fatal),
    # the retry is not -- a real defect reddens the job on attempt 2. Pinned
    # so a "simplification" back to a single fatal step (the flaky red) or to
    # an unbounded advisory step (a masked defect) is a guards failure.
    def deploy_steps(doc):
        return [s for j in (doc.get("jobs") or {}).values()
                for s in j.get("steps", [])
                if isinstance(s, dict)
                and str(s.get("uses", "")).startswith("actions/deploy-pages@")]

    dps = deploy_steps(pk)
    check("pkgdown.yaml: the Pages deploy is retried once against the transient "
          "`Found 0 artifact(s)` artifact-metadata miss",
          len(dps) == 2, f"got {len(dps)} deploy-pages steps")
    check("pkgdown.yaml: deploy attempt 1 is advisory (continue-on-error) and "
          "attempt 2 is the gate",
          len(dps) == 2
          and dps[0].get("continue-on-error") is True
          and dps[1].get("continue-on-error") is not True
          and isinstance(dps[0].get("id"), str) and dps[0]["id"]
          and isinstance(dps[1].get("id"), str) and dps[1]["id"]
          and dps[0]["id"] != dps[1]["id"])
    check("pkgdown.yaml: the retry is conditioned on attempt 1's outcome "
          "(and backs off first -- the metadata is eventually consistent)",
          len(dps) == 2
          and f"steps.{dps[0].get('id')}.outcome == 'failure'"
          in str(dps[1].get("if", ""))
          and any(isinstance(s, dict)
                  and "sleep" in str(s.get("run", ""))
                  and f"steps.{dps[0].get('id')}.outcome == 'failure'"
                  in str(s.get("if", ""))
                  for j in (pk.get("jobs") or {}).values()
                  for s in j.get("steps", [])))
    check("pkgdown.yaml: the environment URL falls back to the retry's page_url "
          "(the deploy that succeeded is the one that must speak)",
          "steps.deployment_retry.outputs.page_url" in pktxt)
    def deploy_retry_law_ok(doc):
        """True iff the doc carries the advisory-then-gating retry pair."""
        s = deploy_steps(doc)
        return (len(s) == 2
                and s[0].get("continue-on-error") is True
                and s[1].get("continue-on-error") is not True
                and isinstance(s[0].get("id"), str) and s[0]["id"]
                and isinstance(s[1].get("id"), str) and s[1]["id"]
                and s[0]["id"] != s[1]["id"]
                and f"steps.{s[0]['id']}.outcome == 'failure'" in str(s[1].get("if", "")))

    check("deploy-retry law firing control: the single-fatal and the "
          "both-advisory shapes are refused, the retry pair is accepted",
          not deploy_retry_law_ok({"jobs": {"j": {"steps": [
              {"uses": "actions/deploy-pages@x", "id": "deployment"}]}}})
          and not deploy_retry_law_ok({"jobs": {"j": {"steps": [
              {"uses": "actions/deploy-pages@x", "id": "deployment",
               "continue-on-error": True},
              {"uses": "actions/deploy-pages@x", "id": "deployment_retry",
               "continue-on-error": True,
               "if": "steps.deployment.outcome == 'failure'"}]}}})
          and deploy_retry_law_ok(pk))

    # ---- the CRAN-shape monolith the PR gate retired (round 2) --------------
    # Sealed by test-ci-shard-map.R: the full-test-phase monolith must keep
    # a home on the scheduled gate with the verbatim args/error-on contract
    # and must NOT return to the PR gate (the ci-side ban law above and the
    # sealed unit's own firing controls hold that line).
    cjob = sched["jobs"].get("cran-shape-check", {})
    check("scheduled: cran-shape-check monolith is wired", bool(cjob))
    check("scheduled: monolith needs the per-run vendor-prep",
          cjob.get("needs") == ["vendor-prep"])
    check("scheduled: monolith covers the two release legs the PR gate retired",
          {(str(c["os"]), str(c["r"])) for c in
           (cjob.get("strategy") or {}).get("matrix", {}).get("config", [])}
          == {("ubuntu-latest", "release"), ("windows-latest", "release")})
    check("scheduled: monolith uses check-r-package @v2 (SHA-pinned)",
          any(u.startswith("r-lib/actions/check-r-package")
              and action_pins.has_major(u, c, 2)
              for u, c in action_pins.uses_pairs(txt(SCHED))))
    check("scheduled: monolith args are the sealed CRAN-shape contract",
          'c("--no-manual", "--as-cran")' in str(cjob))
    check("scheduled: monolith runs the FULL test phase (no --no-tests)",
          "--no-tests" not in str(cjob))
    # Inputs are hyphenated and RAW R expressions: an error_on key is
    # silently dropped (warning default) and an unquoted error renders as
    # the R symbol (CI audit 2026-10-07, rounds 4/5). Parsed dict, not
    # text: comments must not feed the predicate.
    check("scheduled: monolith gate is hyphenated error-on, quoted R literal",
          "'error-on': '\"error\"'" in str(cjob) and "error_on" not in str(cjob))
    check("scheduled: monolith uploads testthat snapshots (test phase is real)",
          "'upload-snapshots': True" in str(cjob))
    check("scheduled: monolith fail-fast disabled",
          (cjob.get("strategy") or {}).get("fail-fast") is False)
    vp = sched["jobs"].get("vendor-prep", {})
    check("scheduled: vendor-prep is the monolith's per-run vendor generation point",
          "tools/vendor.sh --check" in job_script(sched, "vendor-prep")
          and any("upload-artifact@" in u for u in uses_list(vp))
          and "vendor-tarball" in str(vp))

    # ---- dependabot --------------------------------------------------------
    ecosystems = {u["package-ecosystem"]: u for u in dep.get("updates", [])}
    check("dependabot: cargo + github-actions ecosystems",
          {"cargo", "github-actions"} <= set(ecosystems))
    check("dependabot: both weekly",
          all(e.get("schedule", {}).get("interval") == "weekly"
              for e in ecosystems.values()))
    check("dependabot: cargo watches /src/rust",
          ecosystems.get("cargo", {}).get("directory") == "/src/rust")
    ignores = {
        i.get("dependency-name"): i.get("versions", [])
        for i in ecosystems.get("cargo", {}).get("ignore", [])
    }
    check("dependabot ignore: matrixmultiply >=0.3.10 (ADR 0002 §4.4)",
          any(v.startswith(">=") and "0.3.10" in v
              for v in ignores.get("matrixmultiply", [])),
          str(ignores))
    check("dependabot ignore: rayon >=1.11 (ADR 0002 §4.4)",
          any("1.11" in v for v in ignores.get("rayon", [])), str(ignores))
    # sha2 0.11.x declares rustc 1.88 AND edition 2024, so cargo 1.71 cannot
    # even parse its transitives (PR #182 CI: "failed to parse the `edition`
    # key" on hybrid-array 0.4.16 under msrv/guard-prep, plus the 0.11 API
    # break at refdb/src/sha256.rs). Same MSRV-1.71 pin class as the two
    # above; without this ignore the bump recurs weekly.
    check("dependabot ignore: sha2 >=0.11 (ADR 0002 §4.4)",
          any("0.11" in v for v in ignores.get("sha2", [])), str(ignores))

    # ---- S7/ggplot2 float-pin law (every Suggests-resolving job) ----------
    # The attested pair is S7 0.2.2 + ggplot2 4.0.4 (ci.yml fanout forensics,
    # 2026-11-20 / 2026-12-03). The feed floats S7 1.0.0 and ggplot2 4.0.5
    # break vignette setup chunks and S7 props<- respectively. House law:
    # EVERY job whose setup-r-dependencies resolves Suggests (`needs:` check
    # or soft) must carry, AFTER setup-r-dependencies, the pak pin + both
    # fail-closed assertions. release.yml has no pak/ggplot2 and pins S7 by
    # archive URL + assertion instead.
    PIN_STEP = "Pin S7 0.2.2 and ggplot2 4.0.4 against feed floats (fail-closed)"

    def steps_after_setup(steps):
        """Steps following the LAST setup-r-dependencies step."""
        idx = -1
        for i, s in enumerate(steps or []):
            if isinstance(s, dict) and "setup-r-dependencies" in str(s.get("uses", "")):
                idx = i
        return list(steps[idx + 1:]) if idx >= 0 else []

    def setup_resolves_suggests(s):
        """r-lib setup-r-dependencies resolves Suggests unless dependencies
        is hard-only (its default dependencies is '"all"')."""
        deps = str((s.get("with") or {}).get("dependencies", "")).lower()
        return not ("hard" in deps and "all" not in deps and "soft" not in deps)

    def s7_gg_pinned_after_setup(doc, job):
        steps = doc.get("jobs", {}).get(job, {}).get("steps", []) or []
        tail = steps_after_setup(steps)
        body = "\n".join(
            s.get("run", "") for s in tail
            if isinstance(s, dict) and s.get("name") == PIN_STEP
        )
        return (
            "pak::pkg_install(c(\"S7@0.2.2\", \"ggplot2@4.0.4\"), ask = FALSE)" in body
            and 'stop("S7 pin not in effect: got ", s7)' in body
            and 'stop("ggplot2 pin not in effect: got ", gg)' in body
        )

    docs = {"ci.yml": ci, "scheduled.yml": sched, "pkgdown.yaml": pkgy}
    # Glob any other workflow too, so a new Suggests-resolving workflow
    # cannot be fail-open.
    for _wf in sorted((REPO / ".github/workflows").glob("*.y*ml")):
        if _wf.name not in docs:
            docs[_wf.name] = load_yaml(_wf)
    s7_gg_targets = []
    for doc_name, doc in docs.items():
        if not doc:
            continue
        for job, spec in (doc.get("jobs") or {}).items():
            for s in spec.get("steps", []) or []:
                if not isinstance(s, dict):
                    continue
                if "setup-r-dependencies" not in str(s.get("uses", "")):
                    continue
                needs = str((s.get("with") or {}).get("needs", "")).strip()
                # r-lib action: default dependencies resolves Suggests;
                # `needs: soft|check|coverage` also does. Hard-only skips it.
                if needs in ("soft", "check", "coverage") or setup_resolves_suggests(s):
                    s7_gg_targets.append((doc_name, job))
    s7_gg_unpinned = [f"{d}:{j}" for d, j in s7_gg_targets
                      if not s7_gg_pinned_after_setup(docs[d], j)]
    check("every Suggests-resolving job pins S7 0.2.2 + ggplot2 4.0.4 "
          "post-setup with fail-closed assertions",
          bool(s7_gg_targets) and not s7_gg_unpinned,
          f"unpinned: {s7_gg_unpinned}; targets: {sorted(set(s7_gg_targets))}")
    # Firing control: a job whose pin step sits BEFORE setup-r-dependencies
    # (or is absent) must be caught by the ordering predicate.
    fake_doc = {"jobs": {"j": {"steps": [
        {"name": PIN_STEP, "run": (
            'pak::pkg_install(c("S7@0.2.2", "ggplot2@4.0.4"), ask = FALSE)\n'
            's7 <- as.character(utils::packageVersion("S7"))\n'
            'if (!identical(s7, "0.2.2")) stop("S7 pin not in effect: got ", s7)\n'
            'gg <- as.character(utils::packageVersion("ggplot2"))\n'
            'if (!identical(gg, "4.0.4")) stop("ggplot2 pin not in effect: got ", gg)')},
        {"uses": "r-lib/actions/setup-r-dependencies@x", "with": {"needs": "check"}},
    ]}}}
    check("S7/ggplot2 pin-law firing control: a pre-setup pin is refused",
          not s7_gg_pinned_after_setup(fake_doc, "j"))
    # release.yml: no pak / ggplot2; S7 pinned by archive URL + assertion,
    # INSIDE the build-binaries job and before rlang is installed.
    rel_doc = load_yaml(REL)
    rel_steps = rel_doc.get("jobs", {}).get("build-binaries", {}).get("steps", []) or []
    rel_runs = [str(s.get("run", "")) for s in rel_steps if isinstance(s, dict)]
    rel_join = "\n".join(rel_runs)
    s7_pos = rel_join.find("Archive/S7/S7_0.2.2.tar.gz")
    rlang_pos = rel_join.find('install.packages("rlang"')
    check("release.yml build-binaries pins S7 0.2.2 by archive URL and asserts it",
          'repos = NULL, type = "source"' in rel_join
          and 'stop("S7 pin not in effect: got ", s7)' in rel_join
          and 'install.packages(c("S7", "rlang")' not in rel_join
          and s7_pos >= 0 and rlang_pos > s7_pos)
    # DESCRIPTION must NOT carry upper bounds: pkgdepends/pak on RSPM only see
    # the current feed version, so `S7 (<= 0.2.2)` makes setup-r-dependencies
    # unsolvable (observed red on PR #225) and blocks downstream installs once
    # the feed moves past the bound. The pin lives in the post-setup steps.
    # Only CEILINGS are forbidden: a lower bound (>=) is still allowed.
    desc_text = txt(REPO / "DESCRIPTION")
    check("DESCRIPTION carries no upper-bound S7/ggplot2 pin (setup must solve)",
          not re.search(r"(?:S7|ggplot2) \(<=", desc_text))

    # ---- Required-Suggests installation census law (audit P2-3) -----------
    # House law: every job that resolves Suggests through setup-r-dependencies
    # runs the fail-closed census AFTER setup, so a declared Suggests package
    # that is missing from the library (requireNamespace() FALSE) reddens the
    # lane instead of silently skipping its tests/vignettes. The one documented
    # exemption is the version-fanout job: its 4.3 arm is hard-only by
    # declaration (sigminer/BSgenome excluded there), so the census carries
    # `if: matrix.config.r != '4.3'`.
    CENSUS_STEP = "Required-Suggests installation census (fail-closed)"
    CENSUS_RUN = "Rscript tools/ci/check-required-suggests.R"

    def reqsug_census_step(doc, job):
        steps = doc.get("jobs", {}).get(job, {}).get("steps", []) or []
        for s in steps_after_setup(steps):
            if isinstance(s, dict) and s.get("name") == CENSUS_STEP \
                    and CENSUS_RUN in str(s.get("run", "")):
                return s
        return None

    census_missing = [f"{d}:{j}" for d, j in s7_gg_targets
                      if reqsug_census_step(docs[d], j) is None]
    check("every Suggests-resolving job runs the required-Suggests census post-setup",
          bool(s7_gg_targets) and not census_missing,
          f"missing: {census_missing}; targets: {sorted(set(s7_gg_targets))}")
    VF_JOB = "R-CMD-check-version-fanout"
    vf_step = reqsug_census_step(docs.get("scheduled.yml") or {}, VF_JOB)
    check("version-fanout census exempts the hard-only 4.3 arm by condition",
          vf_step is not None
          and str(vf_step.get("if", "")).strip() == "matrix.config.r != '4.3'")
    vf_setup = [s for s in (docs.get("scheduled.yml") or {}).get("jobs", {})
                .get(VF_JOB, {}).get("steps", []) or []
                if isinstance(s, dict)
                and "setup-r-dependencies" in str(s.get("uses", ""))]
    vf_43 = [s for s in vf_setup
             if str(s.get("if", "")).strip() == "matrix.config.r == '4.3'"]
    vf_43_with = vf_43[0].get("with", {}) if vf_43 else {}
    vf_43_extras = str(vf_43_with.get("extra-packages", ""))
    vf_43_text = str(vf_43)
    vf_other = [s for s in vf_setup if s not in vf_43]
    check("version-fanout 4.3 arm stays hard-only, other arms resolve Suggests",
          bool(vf_43)
          and vf_43_with.get("dependencies") in ('"hard"', 'hard')
          and "sigminer" not in vf_43_text
          and "BSgenome" not in vf_43_text
          and "sigminer" not in vf_43_extras
          and "BSgenome" not in vf_43_extras
          and bool(vf_other)
          and any(str(s.get("with", {}).get("needs", "")) == "check"
                  for s in vf_other))
    uncond_missing = [
        f"{d}:{j}" for d, j in set(s7_gg_targets)
        if (d, j) != ("scheduled.yml", VF_JOB)
        and "if" in (reqsug_census_step(docs[d], j) or {})
    ]
    check("required-Suggests census is unconditional outside the 4.3-arm exemption",
          not uncond_missing, str(uncond_missing))
    fake_census_doc = {"jobs": {"j": {"steps": [
        {"name": CENSUS_STEP, "run": CENSUS_RUN},
        {"uses": "r-lib/actions/setup-r-dependencies@x", "with": {"needs": "check"}},
    ]}}}
    fake_absent_doc = {"jobs": {"j": {"steps": [
        {"uses": "r-lib/actions/setup-r-dependencies@x", "with": {"needs": "check"}},
    ]}}}
    check("required-Suggests census law firing controls: pre-setup and absent steps refused",
          reqsug_census_step(fake_census_doc, "j") is None
          and reqsug_census_step(fake_absent_doc, "j") is None)
    reqsug_text = txt(REPO / "tools/ci/check-required-suggests.R")
    check("check-required-suggests.R carries the selftest (missing fires, constraint strips)",
          "--selftest" in reqsug_text and "REQSUG SELF-TEST OK" in reqsug_text)
    covmerge_text = txt(REPO / "tools/ci/covmerge.py")
    check("covmerge.py carries the --min-coverage floor and its firing-control self-test",
          "--min-coverage" in covmerge_text and "--self-test" in covmerge_text
          and "COVERAGE FLOOR FAILED" in covmerge_text)

    # ---- Cargo.lock pins (same assertion the CI step makes) ----------------
    lock = txt(LOCK)
    check("Cargo.lock stays version 3 (reads under cargo 1.71)",
          re.search(r"^version = 3$", lock, re.M) is not None)
    check("Cargo.lock pins matrixmultiply 0.3.9",
          re.search(r'name = "matrixmultiply"\nversion = "0\.3\.9"', lock)
          is not None)
    check("Cargo.lock pins rayon 1.10.x",
          re.search(r'name = "rayon"\nversion = "1\.10\.\d+"', lock) is not None)


    # ---- Bioconductor release pin law (R_BIOC_VERSION 3.24) ----------------
    # Forensics 2026-12-19 (runs 50454344727 / 50447348861): pak maps R 4.6.x
    # to Bioc 3.23 by default; Bioc 3.23's BiocParallel 1.46.0 vendors
    # boost_patch_1_87 headers that call the 2-arg CtorArgN::construct_n while
    # BH 1.93 expects 3 args -> compile error at segment_manager.hpp:737.
    # Bioc 3.24 (current release, maps to R 4.6) serves BiocParallel 1.48.1,
    # which declares LinkingTo BH (>= 1.90.0). pak's get_bioc_version() honors
    # a non-empty R_BIOC_VERSION; setup-r-dependencies calls pak under the job
    # env. Law: every job calling setup-r-dependencies on R release pins it.
    # The mixed scheduled version roster pins only its release arm through the
    # step-level conditional: the empty string is falsy for pak's nzchar().
    BIOC_PIN = "3.24"
    BIOC_COND = "${{ matrix.config.r == 'release' && '3.24' || '' }}"
    RELEASE_ONLY_SRD = {
        ("ci.yml", "guards-shards"), ("ci.yml", "R-CMD-check-fanout"),
        ("scheduled.yml", "valgrind"), ("scheduled.yml", "site"),
        ("scheduled.yml", "coverage"), ("scheduled.yml", "test-heavy"),
        ("scheduled.yml", "cran-shape-check"),
        ("pkgdown.yaml", "build-deploy"),
    }
    bioc_docs = {wf.name: load_yaml(wf)
                 for wf in sorted((REPO / ".github/workflows").glob("*.y*ml"))}
    if "ci.yml" not in bioc_docs or "scheduled.yml" not in bioc_docs:
        bioc_docs.update({"ci.yml": ci, "scheduled.yml": sched})

    def bioc_pin_problems(docs):
        probs = []
        seen = set()
        for dn, doc in docs.items():
            if not doc:
                continue
            for job, spec in (doc.get("jobs") or {}).items():
                steps = spec.get("steps", []) or []
                srds = [s for s in steps if isinstance(s, dict)
                        and "setup-r-dependencies" in str(s.get("uses", ""))]
                if not srds:
                    continue
                jenv = (spec.get("env") or {}).get("R_BIOC_VERSION")
                if (dn, job) in RELEASE_ONLY_SRD:
                    seen.add((dn, job))
                    if jenv != BIOC_PIN:
                        probs.append(
                            f"{dn}:{job} job env missing R_BIOC_VERSION")
                elif (dn, job) == ("scheduled.yml",
                                   "R-CMD-check-version-fanout"):
                    seen.add((dn, job))
                    if jenv not in (None, ""):
                        probs.append(
                            f"{dn}:{job} puts a job-level pin on a mixed roster")
                    for s in srds:
                        cond = str(s.get("if", ""))
                        senv = (s.get("env") or {}).get("R_BIOC_VERSION")
                        if "!= '4.3'" in cond:
                            if senv != BIOC_COND:
                                probs.append(
                                    f"{dn}:{job} release arm lacks the "
                                    "conditional pin")
                        elif "== '4.3'" in cond:
                            if senv not in (None, ""):
                                probs.append(
                                    f"{dn}:{job} 4.3 hard-only arm carries "
                                    "a pin")
                        else:
                            probs.append(
                                f"{dn}:{job} srd step lacks an R-arm guard")
                    # Any other step that invokes pak (e.g. the S7/ggplot2
                    # pin) on the release arm must see the same Bioc pin, or
                    # its pak call falls back to the R-mapped Bioc 3.23.
                    for s in steps:
                        if not isinstance(s, dict):
                            continue
                        run = str(s.get("run", ""))
                        if "setup-r-dependencies" in str(s.get("uses", "")):
                            continue
                        if "pak::" not in run:
                            continue
                        senv = (s.get("env") or {}).get("R_BIOC_VERSION")
                        if senv != BIOC_COND:
                            probs.append(
                                f"{dn}:{job} pak step {s.get('name', '')!r} "
                                "lacks the release-arm R_BIOC_VERSION")
                else:
                    probs.append(
                        f"{dn}:{job} unclassified setup-r-dependencies job")
        release_seen = seen - {("scheduled.yml", "R-CMD-check-version-fanout")}
        if release_seen != RELEASE_ONLY_SRD:
            probs.append(
                f"roster drift: missing {sorted(RELEASE_ONLY_SRD - release_seen)} extra {sorted(release_seen - RELEASE_ONLY_SRD)}")
        return probs

    def _bioc_fake(over=None):
        d = {}
        for dn, job in RELEASE_ONLY_SRD:
            d.setdefault(dn, {"jobs": {}})
            d[dn]["jobs"][job] = {
                "env": {"R_BIOC_VERSION": BIOC_PIN},
                "steps": [{"uses": "r-lib/actions/setup-r-dependencies@x"}]}
        fan = d.setdefault("scheduled.yml", {"jobs": {}})["jobs"]
        fan["R-CMD-check-version-fanout"] = {"steps": [
            {"uses": "r-lib/actions/setup-r-dependencies@x",
             "if": "matrix.config.r != '4.3'",
             "env": {"R_BIOC_VERSION": BIOC_COND}},
            {"uses": "r-lib/actions/setup-r-dependencies@x",
             "if": "matrix.config.r == '4.3'"},
            {"name": "Pin S7", "run": "pak::pkg_install('S7@0.2.2')",
             "env": {"R_BIOC_VERSION": BIOC_COND}}]}
        if over == "unpinned":
            del d["ci.yml"]["jobs"]["guards-shards"]["env"]
        elif over == "joblevel":
            fan["R-CMD-check-version-fanout"]["env"] = {
                "R_BIOC_VERSION": BIOC_PIN}
        elif over == "43pinned":
            fan["R-CMD-check-version-fanout"]["steps"][1]["env"] = {
                "R_BIOC_VERSION": BIOC_PIN}
        elif over == "pakunpinned":
            fan["R-CMD-check-version-fanout"]["steps"][2]["env"] = {}
        return d

    bioc_probs = bioc_pin_problems(bioc_docs)
    check("every R-release setup-r-dependencies job pins R_BIOC_VERSION 3.24 "
          "(mixed roster: release arm only, via step conditional)",
          not bioc_probs, "; ".join(bioc_probs))
    check("Bioc pin-law positive control: the canonical roster passes",
          bioc_pin_problems(_bioc_fake()) == [])
    check("Bioc pin-law firing control: an unpinned release job is refused",
          any("guards-shards job env missing" in p
              for p in bioc_pin_problems(_bioc_fake("unpinned"))))
    check("Bioc pin-law firing control: a job-level pin on the mixed roster "
          "is refused",
          any("job-level pin on a mixed roster" in p
              for p in bioc_pin_problems(_bioc_fake("joblevel"))))
    check("Bioc pin-law firing control: a pin on the 4.3 hard-only arm is "
          "refused",
          any("4.3 hard-only arm carries a pin" in p
              for p in bioc_pin_problems(_bioc_fake("43pinned"))))
    check("Bioc pin-law firing control: an unpinned pak step on the mixed "
          "roster is refused",
          any("lacks the release-arm R_BIOC_VERSION" in p
              for p in bioc_pin_problems(_bioc_fake("pakunpinned"))))

    # ---- referenced paths exist -------------------------------------------
    # Sanctioned build-output allowance (issue #32, controller law change
    # recorded here and in the lane manifest): `docs/dev` is the pkgdown
    # devel-mode OUTPUT ROOT that the site job's existence probe asserts at
    # RUNTIME (development.mode: devel writes docs/dev/, the site root is
    # reserved for release builds). It is a build artifact, never a
    # committed path -- exactly the class the D1 loudness lesson warned
    # about from the other side: a check must not gate on a path the
    # configuration never writes, and this scanner must not demand a path
    # the build only produces. The allowance is EXACT-TOKEN (no prefix, no
    # glob) and stays honest via the firing control below: a genuinely
    # dangling sibling of the sanctioned root must still go red.
    sanctioned_build_outputs = {"docs/dev"}

    def missing(refs):
        return [t for t in sorted(refs)
                if t.rstrip("/") not in sanctioned_build_outputs
                and not (REPO / t.rstrip("/")).exists()]

    refs = set()
    for wtext in (ci_text, txt(SCHED)):
        for m2 in re.finditer(
                r"(?:tools|src/rust|docs|tests)/[A-Za-z0-9_][A-Za-z0-9_./-]*",
                wtext):
            token = m2.group(0).rstrip(".-")
            refs.add(token)
    missing_paths = missing(refs)
    check("every repo path referenced by a workflow exists "
          "(sanctioned build outputs excepted by exact token)",
          not missing_paths, str(missing_paths))
    # Firing control (house law: scanners without a firing positive control
    # are vacuous and refused): the allowance admits ONLY the sanctioned
    # token; its uncommitted sibling and a bogus tools/ path must redden.
    control = missing({"docs/dev", "docs/dev/",
                       "docs/dev/nothing-committed-here-9f3b",
                       "tools/no-such-tool-9f3b.sh"})
    check("path-scanner firing control: narrow allowance, dangling paths still red",
          control == ["docs/dev/nothing-committed-here-9f3b",
                      "tools/no-such-tool-9f3b.sh"],
          f"control leaked {control}")

    print()
    if failures:
        print(f"ci-selfcheck: FAIL ({len(failures)} check(s))")
        return 1
    print("ci-selfcheck: PASS (all CI wiring assertions hold)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
