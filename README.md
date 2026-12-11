# Strata-EXL3-patchset-upstream

The `exl3-port` work series over **clean upstream Strata main**, exported with `git format-patch`.

## Contents

- [What this is](#what-this-is)
- [Build (nix)](#build-nix)
- [Consuming this flake](#consuming-this-flake)
- [apply.sh](#applysh-target-repo-dir)
- [Series state](#series-state)
- [Regenerate](#regenerate)
- [Faithfulness check](#faithfulness-check)
- [Notes for an upstream PR](#notes-for-an-upstream-pr)
- [Quarantine: R1b](#quarantine-r1b)

## What this is

- **Base**: clean upstream Strata main at the pinned base commit documented under
  [apply.sh](#applysh-target-repo-dir) - verified identical to the merge-base of `exl3-port` and
  to `../Strata`'s `main`.
- **Source branch**: `exl3-port` in `/var/mnt/data0/temp/Strata-EXL3-WIP` (tracks `upstream/main`).
- **What it carries**: the Phase 1+ layout mapping (strata-exl3 target, artifact layer, kernels +
  CPU parity); the fork-port tools and switches (`STRATA_EXL3_DETERMINISTIC`, native trellis
  embedding load, `run_exl3` config); the nix builder adaptation; the native GGUF route slices
  1 / 1c / 2 / 2b / docs; and `docs/RDNA4_PERFORMANCE.md` - the RDNA4 performance inventory: what
  is applied by default (bit-exact, with the evidence each switch carries), what stays opt-in with
  its quality notes, and the EXL3 tuned path whose startup wiring is phase 1 of the port's
  multi-phase implementation plan.
- **Not this series**: the fork's own divergence lives in `../Strata-EXL3-patchset` (15 patches
  over its base import `d5068a94c`) - different target, not replaced by this one.

## Build (nix)

`flake.nix` pins its inputs through tack (`.tack/`, frozen in `.tack/pins.lock.json`; refresh
deliberately with `tack update`): nixpkgs as a fixed flakehub tarball of the rolling
nixos-unstable `0.1` alias, and `strata` as upstream Niko1221/Strata pinned at the series' base
commit (fetch pin; see [apply.sh](#applysh-target-repo-dir)).

`nix build <this-repo>` (or `.#build`) produces one closure:

    result/src   the patched Strata repo: the pinned base with the whole series applied by
                 apply.sh (git am -3) inside the derivation, .git history included
    result/bin   strata-build, the -wrapper-suffixed checkout launchers for strata, strata-exl3
                 and the five exl3 test binaries (ROCm/HIP env baked in; STRATA_EXL3_BUILD_DIR
                 picks the build dir; with no checkout build present they fall back to the
                 pure-nix ELFs beside them), the pure-nix engine ELFs strata, strata-exl3 and
                 strata-exl3-qwen4, and the strata-cli frontend -- one build step carries the
                 whole runtime

`packages.strata-src` exposes just the patched tree for consumers (e.g. a NixOS system flake).
The wrappers run whatever a build produced in a checkout: `nix run <this-repo>#build` from an
applied target (`./apply.sh <target-repo-dir>` first) creates `.venv`, installs the wheels,
finds ROCm (system `/opt/rocm` or TheRock wheels in `.venv`; none for gfx1200/gfx1201 -> fail
with a pointer to docs/AMD_HIP.md), then cmake/ninja builds `strata`, `strata-exl3` and the
five exl3 test binaries. AMD-only, RDNA4 by default (`STRATA_HIP_ARCHS=gfx1100` overrides).
Geometry knob: `STRATA_EXL3_GEOMETRY=qwen4` builds Qwen4-35B-A3B into `build-qwen4-exl3-hip`;
unset/flash keeps the Qwen3.8-Flash-Next build. `nix develop` on the same flake exports the
runtime env (ROCm libs, HIP vars) without building.

## Consuming this flake

Add it as an input (`inputs.strata-exl3.url = "git+<this repo's URL once pushed>"`, or a local
path) and use:

- `packages.<system>.strata-src` -- the patched Strata tree (pinned base + series applied by
  apply.sh, `.git` history included), read-only; point builds at it with
  `src = inputs.strata-exl3.packages.${system}.strata-src;`.
- `packages.<system>.engines` -- pure-nix build of the three engines: `bin/{strata,strata-exl3,
  strata-exl3-qwen4}` are real ELF binaries for gfx1200/gfx1201 (no checkout, no `.venv`, no
  network). installCheck proves ELF + library resolution, not device execution -- the first run on
  a real card is the acceptance test. `gpuTargets` is overridable via `.override`.
- `packages.<system>.cli` (`strata-cli`) -- the `strata serve` UX without a checkout: the tree's
  launcher on a nix python carrying its preflight deps.
- `packages.<system>.build` (alias `default`) -- the closure above: `src/` plus `bin/` wrappers,
  the pure-nix engines and the `strata-cli` frontend, one closure and one build step.
- `apps.<system>`: `build` (or `default`) runs the runtime builder in whatever checkout you
  invoke it from; `style` is the lint gate (statix + alejandra + shfmt + shellcheck).
- `devShells.<system>.default` -- `nix develop` exports the engine runtime env (ROCm libs, HIP
  vars) without building.

NixOS/home-manager consumers can use the overlay instead of wiring packages by hand:

    nixpkgs.overlays = [ inputs.strata-exl3.overlays.default ];
    # -> pkgs.strata-exl3         dev closure (bin/ wrappers + pure-nix engines + src/)
    # -> pkgs.strata-exl3-engines pure-nix ELF engines, canonical bin names
    # -> pkgs.strata-exl3-cli     serve launcher on a nix python

Pin movement is a maintainer act: `tack update strata` / `tack update nixpkgs`, then commit
`.tack/pins.lock.json`.

## apply.sh <target-repo-dir>

Applies the whole series with `git am -3` onto a git checkout **at base commit `3c18849d1`** -
e.g. a fresh clone of upstream Strata at that commit. A checkout newer than the base is not
guaranteed clean; if upstream moves, rebase `exl3-port` and regenerate rather than applying here.

## Series state

Regenerated 2026-12-10 after the EXL3 serve slices and the DO-1 history rewrite; tip `2dd491915`
- "exl3 run: multi-request lifecycle test (A2b)". The whole series applies cleanly onto the
base, pruned of pure-`.pi/` dev-harness records (see Regenerate); patch numbers keep their
git-history slots, so gaps between them are expected.

Two facts worth knowing before reading individual patches:

- `0114` + `0115` are the R1b commit and its revert - a net-zero pair kept for series history, so
  the applied tree carries no R1b change (see Quarantine).
- DO-1 (`0104`) was rewritten in history: 19 gfx12 tuned perf keys; `STRATA_KV_PREFETCH` stays
  out of the defaults - `=1` deadlocks the EXL3 spec window on gfx1201 (bisect-measured), and a
  test asserts its absence from the table. The fix-on-top commit was dropped.

## Regenerate

After any new gated commit on `exl3-port`, from `/var/mnt/data0/temp/Strata-EXL3-WIP`:

    rm -f /var/mnt/data0/temp/Strata-EXL3-patchset-upstream/*.patch
    git format-patch <pinned-base>..exl3-port -o /var/mnt/data0/temp/Strata-EXL3-patchset-upstream/

Then prune the dev-harness records so only project code stays in the series (pure-`.pi/` patches
are removed; `.pi/` file sections are stripped from mixed ones):

    python3 -c "
    import glob, os, re
    for p in sorted(glob.glob('/var/mnt/data0/temp/Strata-EXL3-patchset-upstream/[0-9]*.patch')):
        parts = re.split(r'(?m)^(?=diff --git )', open(p).read())
        keep = [d for d in parts[1:] if not d.startswith('diff --git a/.pi/')]
        if parts[1:] and not keep: os.remove(p)
        elif len(keep) != len(parts) - 1: open(p, 'w').write(parts[0] + ''.join(keep))
    "

## Faithfulness check

After applying, the target tree must be identical to `exl3-port` **minus `.pi/`** (the series is
pruned; `.pi/` stays a local dev-harness record). Tree hashes compare across repos:

    git -C <target> add -A && applied=$(git -C <target> write-tree)
    # expected tree = exl3-port with .pi/ removed, built in a throwaway index:
    GIT_INDEX_FILE=<tmpfile> git -C /var/mnt/data0/temp/Strata-EXL3-WIP read-tree exl3-port
    git -C /var/mnt/data0/temp/Strata-EXL3-WIP ls-files | grep '^\.pi/' | xargs -r \
      git -C /var/mnt/data0/temp/Strata-EXL3-WIP update-index --force-remove
    GIT_INDEX_FILE=<tmpfile> git -C /var/mnt/data0/temp/Strata-EXL3-WIP write-tree   # must equal $applied

Latest result, 2026-12-10, through the nix build: `packages.strata-src` (pinned base + apply.sh
inside the derivation) is byte-identical to `exl3-port` minus `.pi/` (`diff -rq`, clean).

## Notes for an upstream PR

- Commits touching only `.pi/` (HANDOFF, PLAN, port harness scripts) are dev-harness records; the
  exported series is already pruned of them (see Regenerate) - they document the work, they are
  not upstream material.
- Gates and measurements live in `exl3-port`'s `.pi/PLAN.md` per commit message (gfx1201 runs,
  byte-identity checks). Cite them in the PR; do not re-measure claims that were not produced on
  your hardware.
- Pre-existing branch check failures at export time (docs step: settings register lacks the
  STRATA_EXL3_* switches; `tools/strata_tokenizer.py` allowlist path) - fix before an upstream
  PR, they are not new.

## Quarantine: R1b

`quarantines/` holds quarantined patches, kept in source tracking for posterity while they are
actively worked on. Nothing applies or copies them: apply.sh globs only top-level `NNNN-*.patch`
(subdirectories are invisible to it), and no build output contains the directory.

Currently R1b: `0114` = "HIP EXL3 route plans resident-expert layers on the device by default"
(serve-side `STRATA_VERIFY_DEVICE_PLAN=1`; +19% measured on gfx1201) and `0115` = its revert.
Both also sit in the main series as a canceling pair, so no R1b change is in the applied tree;
the quarantined copies are the pre-rewrite versions (differing only in series-position labels).

Re-applying - drop `0115`, keep `0114`, keep the +19% - waits on:

- The deadlock it shipped alongside being root-fixed engine-side. Fork `be79ac725`:
  `STRATA_KV_PREFETCH` is no longer default-on with EXL3 models; the serve table was also
  rewritten to never inject it. Before that fix, the `run_exl3.py` env whitelist meant the table's
  `=0` never reached the engine, so every serve run hung on the PREFETCH path - R1b was never
  cleanly A/B-tested against the hang, and its innocence or guilt is **unproven**.
- One live serve cycle on the fixed binary decides: EXL3 fragment with and without
  `STRATA_VERIFY_DEVICE_PLAN`. Passes both ways -> re-apply `0114`, drop `0115`, keep the +19%.
  Hangs with it on -> R1b is a genuine co-trigger; research the interaction before any
  re-application.