# Strata-EXL3-patchset-upstream

The `exl3-port` work series over **clean upstream Strata main**, exported with `git format-patch`.
Base = upstream commit `3c18849d1` ("Linux SYCL package build: a pure AOT build must say min_runtime") - verified identical to the merge-base of `exl3-port` and to `../Strata`'s `main`. Source branch =
`exl3-port` in `/var/mnt/data0/temp/Strata-EXL3-WIP` (tracks `upstream/main`, which is `../Strata`).

This is the documented set of changes for porting into upstream: the Phase 1+ layout mapping (strata-exl3
target, artifact layer, kernels + CPU parity), the fork-port tools and switches (STRATA_EXL3_DETERMINISTIC,
native trellis embedding load, run_exl3 config), the nix builder adaptation, and the native GGUF route slices
1 / 1c / 2 / 2b / docs (auto defaults on a native pack, generator-naming errors, co-located artifacts,
`gguf-prepare.sh`). The fork's own divergence series lives in `../Strata-EXL3-patchset` (15 patches over its
base import `d5068a94c`) - different target, not replaced by this one. The series also carries
`docs/RDNA4_PERFORMANCE.md`: the RDNA4 performance inventory - what is applied by default (bit-exact,
with the evidence each switch carries), what stays opt-in with its quality notes, and the EXL3 tuned
path whose startup wiring is phase 1 of the port's multi-phase implementation plan.

## Build (nix)

`flake.nix` pins its inputs through tack (`.tack/`, frozen in `.tack/pins.lock.json`; refresh
deliberately with `tack update`): nixpkgs as a fixed flakehub tarball of the rolling
nixos-unstable `0.1` alias, and `strata` as upstream Niko1221/Strata at base 3c18849d1 (fetch
pin).

`nix build <this-repo>` (or `.#build`) produces one closure:

    result/src   the patched Strata repo: the pinned base with the whole series applied by
                 apply.sh (git am -3) inside the derivation, .git history included
    result/bin   strata-build plus wrappers for strata, strata-exl3 and the five exl3 test
                 binaries (ROCm/HIP env baked in; STRATA_EXL3_BUILD_DIR picks the build dir)

`packages.strata-src` exposes just the patched tree for consumers (e.g. a NixOS system flake).
The wrappers run whatever a build produced in a checkout: `nix run <this-repo>#build` from an
applied target (`./apply.sh <target-repo-dir>` first) creates `.venv`, installs the wheels,
finds ROCm (system `/opt/rocm` or TheRock wheels in `.venv`; none for gfx1200/gfx1201 -> fail
with a pointer to docs/AMD_HIP.md), then cmake/ninja builds `strata`, `strata-exl3` and the
five exl3 test binaries. AMD-only, RDNA4 by default (`STRATA_HIP_ARCHS=gfx1100` overrides).
Geometry knob: `STRATA_EXL3_GEOMETRY=qwen4` builds Qwen4-35B-A3B into `build-qwen4-exl3-hip`;
unset/flash keeps the Qwen3.8-Flash-Next build. `nix develop` on the same flake exports the
runtime env (ROCm libs, HIP vars) without building.


## apply.sh <target-repo-dir>

Applies the whole series with `git am -3` onto a git checkout **at base commit `3c18849d1`** - e.g. a fresh
clone of upstream Strata at that commit. A checkout newer than the base is not guaranteed clean; if upstream
moves, rebase `exl3-port` and regenerate rather than applying here.

## Regenerate (after any new gated commit on exl3-port)

From `/var/mnt/data0/temp/Strata-EXL3-WIP`:

    rm -f /var/mnt/data0/temp/Strata-EXL3-patchset-upstream/*.patch
    git format-patch 3c18849d1..exl3-port -o /var/mnt/data0/temp/Strata-EXL3-patchset-upstream/

Then prune the dev-harness records so only project code stays in the series (2026-12-09: the export was
pruned to 40 patches - 68 pure-`.pi/` patches removed, `.pi/` file sections stripped from 17 mixed ones;
patch numbers keep their git-history slots, gaps are expected):

    python3 -c "
    import glob, os, re
    for p in sorted(glob.glob('/var/mnt/data0/temp/Strata-EXL3-patchset-upstream/[0-9]*.patch')):
        parts = re.split(r'(?m)^(?=diff --git )', open(p).read())
        keep = [d for d in parts[1:] if not d.startswith('diff --git a/.pi/')]
        if parts[1:] and not keep: os.remove(p)
        elif len(keep) != len(parts) - 1: open(p, 'w').write(parts[0] + ''.join(keep))
    "


Regenerated 2026-12-10 after the EXL3 serve slices landed: now **47 patches**, tip `2dd491915` —
adds `0117` `strata-exl3 --serve` resident loop (A2a) and `0118` multi-request lifecycle test (A2b);
`0114`/`0115` are the R1b commit + its revert, a net-zero pair kept for series history (the evaluated
R1b copy stays in `quarantine-R1b/`). apply.sh dry-run onto base 3c18849d1: green; faithfulness:
applied tree byte-identical to `exl3-port` minus `.pi/` (`diff -rq`, clean clone).

## Faithfulness check

After applying, the target tree must be identical to `exl3-port` **minus `.pi/`** (the series is pruned;
`.pi/` stays a local dev-harness record). Tree hashes compare across repos:

    git -C <target> add -A && applied=$(git -C <target> write-tree)
    # expected tree = exl3-port with .pi/ removed, built in a throwaway index:
    GIT_INDEX_FILE=<tmpfile> git -C /var/mnt/data0/temp/Strata-EXL3-WIP read-tree exl3-port
    git -C /var/mnt/data0/temp/Strata-EXL3-WIP ls-files | grep '^\.pi/' | xargs -r \
      git -C /var/mnt/data0/temp/Strata-EXL3-WIP update-index --force-remove
    GIT_INDEX_FILE=<tmpfile> git -C /var/mnt/data0/temp/Strata-EXL3-WIP write-tree   # must equal $applied

Self-test PASSED 2026-12-09 on this base after the prune: clean clone of `../Strata` at `3c18849d1` + all 40 patches -> tree identical to the `exl3-port` tree minus `.pi/` (`9d08b233...`). The earlier `nix run .#build` EXIT 0 was on the unpruned 102-patch set; the pruning removed no project file, so the build claim still holds.

## Notes for an upstream PR

- Commits touching only `.pi/` (HANDOFF, PLAN, port harness scripts) are dev-harness records; the exported
  series is already pruned of them (see Regenerate) - they document the work, they are not upstream material.
- Gates and measurements live in `exl3-port`'s `.pi/PLAN.md` per commit message (gfx1201 runs, byte-identity
  checks). Cite them in the PR; do not re-measure claims that were not produced on your hardware.
- Pre-existing branch check failures at export time (docs step: settings register lacks the STRATA_EXL3_*
  switches; `tools/strata_tokenizer.py` allowlist path) - fix before an upstream PR, they are not new.
Regenerated 2026-12-10 after the DO-1 history rewrite: **45 patches** in this directory, of which **43
apply** - `0114` (R1b) and its revert `0115` moved to `quarantine-R1b/`, which apply.sh does not see.
The pair cancelled net-zero, so the applied tree still equals `exl3-port` minus `.pi/`. DO-1 (`0104`)
was rewritten in history: 19 keys, `STRATA_KV_PREFETCH` never present (it deadlocks the EXL3 spec window
on gfx1201; bisect-measured; opt-in only), and the fix-on-top commit was dropped.

## Quarantine: R1b (`quarantine-R1b/`) - problematic, research required before re-applying

`0114` = "HIP EXL3 route plans resident-expert layers on the device by default" (serve-side
`STRATA_VERIFY_DEVICE_PLAN=1`; +19% measured on gfx1201) and `0115` = its revert. Both patch files are
kept **unmodified** per policy and stay out of the applied set until:

- The deadlock it shipped alongside is root-fixed engine-side. Fork `be79ac725`: `STRATA_KV_PREFETCH`
  is no longer default-on with EXL3 models; the serve table was also rewritten to never inject it.
  Before that fix, the `run_exl3.py` env whitelist meant the table's `=0` never reached the engine, so
  every serve run hung on the PREFETCH path - R1b was never cleanly A/B-tested against the hang, and
  its innocence or guilt is **unproven**.
- One live serve cycle on the fixed binary decides: EXL3 fragment with and without
  `STRATA_VERIFY_DEVICE_PLAN`. Passes both ways -> re-apply `0114`, drop `0115`, keep the +19%.
  Hangs with it on -> R1b is a genuine co-trigger; research the interaction before any re-application.

Self-test PASSED 2026-12-10 after the DO-1 rewrite and R1b quarantine: clean clone at `3c18849d1` +
the 43 applying patches -> tree identical to `exl3-port` minus `.pi/` (the quarantined pair is net-zero,
so exclusion changes nothing in the applied tree).
