{
  description = "Nix environment for the Strata EXL3 port patch series (upstream layout + exl3-port additions)";

  # `tack init` populates ./.tack with your pins; nixpkgs is pinned there as a
  # fixed flakehub tarball of the rolling nixos-unstable alias, frozen by
  # `tack update` into .tack/pins.lock.json. Refresh with `tack update`.
  outputs = {self, ...} @ args: let
    inputs = (import ./.tack) {overrides = args.tackOverrides or {};};

    # The EXL3 engines are AMD-only (docs/AMD_HIP.md): one system, RDNA4 gfx1200/gfx1201.
    # Override per run with STRATA_HIP_ARCHS=gfx1100. CUDA is off: the cmake defs below pass
    # -DSTRATA_ENABLE_CUDA=OFF and no CUDA toolkit is pulled in.
    system = "x86_64-linux";
    pkgs = import inputs.nixpkgs {inherit system;};

    # ROCm 10.2 (TheRock) for the pure-nix engines: one self-contained SDK per GPU set, built with
    # our own pkgs (no follows -- therock pins its own nixpkgs). engines.nix builds against rock.sdk;
    # exl3Engines below relinks it onto rock.runtime so binaries ship the 4.3 GB runtime, not sdk.
    therock = inputs.therock-nixos;
    rock = therock.lib.mkTheRock {
      inherit pkgs;
      gfx = ["gfx1200" "gfx1201"]; # matches engines.nix's default gpuTargets (rdna4 family)
    };

    # The fork flake's env block, adapted to this tree's layout: ROCm comes from upstream's own
    # terminal/setup.py rocm_root() (the same signature the fork's root setup.py had) - a system
    # /opt/rocm 7 with hipcc + hipBLAS when present, else AMD's TheRock wheels in this checkout's
    # .venv. pip wheels dlopen libstdc++/zlib, which a Nix Python does not carry, and pip needs a
    # trust store on a non-NixOS host.
    envSetup = ''
            LD_LIBRARY_PATH="${pkgs.stdenv.cc.cc.lib}/lib:${pkgs.zlib}/lib"
            export LD_LIBRARY_PATH SSL_CERT_FILE="${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"

            # This PC's ROCm: its folders and HIP's env.  Returns 1 when there is none.
            strata_rocm() {
              # printenv, because these scripts run under `set -u` and the override is usually absent.
              archs="$(printenv STRATA_HIP_ARCHS)" || archs="gfx1200;gfx1201"
              # setup.py prints its own progress lines, so only its quoted ROCm locations are ours to eval.
              eval "$(archs="$archs" LD_LIBRARY_PATH="$LD_LIBRARY_PATH" \
                .venv/bin/python -c 'import os, pathlib, shlex, sys
      sys.path.insert(0, "terminal")
      import setup
      r, d = setup.rocm_root(os.environ["archs"].split(";"))
      q = shlex.quote
      print("ROCM_ROOT=" + q(str(r)))
      print("ROCM_LIBS=" + q(":".join(d)))
      print("ROCM_PREFIX=" + q(";".join([str(r)] + [str(pathlib.Path(x).parent) for x in d[1:]])))' \
                2>/dev/null | grep "^ROCM_")"
              if [ -z "$ROCM_ROOT" ]; then return 1; fi
              export ROCM_PATH="$ROCM_ROOT" HIP_PATH="$ROCM_ROOT" HIP_PLATFORM=amd HIP_COMPILER=clang HIP_RUNTIME=rocclr
              export PATH="$ROCM_ROOT/bin:$ROCM_ROOT/llvm/bin:$PATH"
              export LD_LIBRARY_PATH="$LD_LIBRARY_PATH:$ROCM_LIBS"
              export STRATA_ROCM_LIB="$ROCM_LIBS"   # run scripts otherwise only find ROCm in /opt/rocm
            }
    '';

    apps = rec {
      # Build Once: wheels, ROCm, then the default `strata` plus the EXL3 engine and its test
      # binaries. Geometry knob: STRATA_EXL3_GEOMETRY=qwen4 builds Qwen4-35B-A3B (qwen4_moe)
      # into build-qwen4-exl3-hip; unset/flash keeps the Qwen3.8-Flash-Next build byte-identical.
      build = pkgs.writeShellApplication {
        name = "strata-build";
        runtimeInputs = [pkgs.python3 pkgs.git pkgs.cmake pkgs.ninja pkgs.coreutils];
        text = ''
          ${envSetup}
          if [ ! -d engine ]; then echo "run from the Strata EXL3 port checkout (engine/ layout): nix run .#build" >&2; exit 1; fi
          if [ ! -x .venv/bin/python ]; then python3 -m venv .venv; fi
          echo "installing the wheels (terminal runtime + exl3 fixture spec) ..."
          .venv/bin/python -m pip install --disable-pip-version-check \
            -r terminal/requirements.txt -r tools/exl3/requirements.txt cmake ninja
          strata_rocm || { echo "no ROCm for gfx1200/gfx1201 on this PC: see docs/AMD_HIP.md" >&2; exit 1; }
          # HIP defs per INVENTORY.md §Slice 1.1, plus the exl3 option block and its fixture interpreter.
          defs="-DSTRATA_ENABLE_HIP=ON -DSTRATA_ENABLE_CUDA=OFF -DSTRATA_BUILD_TESTS=ON
            -DSTRATA_BUILD_EXL3=ON -DSTRATA_EXL3_PYTHON=$PWD/.venv/bin/python
            -DCMAKE_HIP_ARCHITECTURES=$archs -DCMAKE_HIP_COMPILER=$ROCM_ROOT/llvm/bin/clang++
            -DCMAKE_HIP_COMPILER_ROCM_ROOT=$ROCM_ROOT -DCMAKE_PREFIX_PATH=$ROCM_PREFIX"
          geom="$(printenv STRATA_EXL3_GEOMETRY)" || geom="flash"
          case "$geom" in
            flash) buildDir="build-exl3-hip" ;;
            qwen4) defs="$defs -DSTRATA_EXL3_QWEN4_35B=ON"; buildDir="build-qwen4-exl3-hip" ;;
            *) echo "STRATA_EXL3_GEOMETRY: 'flash' (default, Qwen3.8-Flash-Next) or 'qwen4' (Qwen4-35B-A3B)" >&2; exit 1 ;;
          esac
          echo "building the HIP engines for $archs ($geom geometry) against $ROCM_ROOT ..."
          # shellcheck disable=SC2086  # $defs is deliberately split into cmake arguments
          cmake -S engine -B "$buildDir" -G Ninja -DCMAKE_BUILD_TYPE=Release $defs \
            -DCMAKE_HIP_FLAGS="--rocm-path=$ROCM_ROOT --rocm-device-lib-path=$ROCM_ROOT/lib/llvm/amdgcn/bitcode"
          cmake --build "$buildDir" -j4 --target strata strata-exl3 \
            exl3_parity exl3_route_plan_test exl3_band8_store_test exl3_gemv_parity exl3_gpu_parity
          echo "built: $buildDir/{strata,strata-exl3} + the five exl3 test binaries"
        '';
      };

      # Format + lint: alejandra/shfmt rewrite in place; statix/shellcheck report. The tack-generated resolver is enumerated
      # out (alejandra's -e flag did not match it), so this works from any checkout even
      # without ./statix.toml present.
      style = pkgs.writeShellApplication {
        name = "strata-style";
        runtimeInputs = [pkgs.statix pkgs.alejandra pkgs.shellcheck pkgs.shfmt];
        text = ''
          statix check -i '.tack/*' "''${@:-.}"
          # Nix files on disk; .tack's generated resolver is excluded here, not by alejandra's
          # -e flag, which does not match it.
          mapfile -t nixf < <(find "''${@:-.}" -name '*.nix' -not -path '*/.tack/*')
          if [ ''${#nixf[@]} -gt 0 ]; then alejandra "''${nixf[@]}"; fi
          # Shell scripts on disk: shfmt (style) + shellcheck (correctness).
          mapfile -t sh < <(find "''${@:-.}" -name '*.sh' -not -path '*/.git/*')
          if [ ''${#sh[@]} -gt 0 ]; then
            rc=0
            shfmt -w "''${sh[@]}" || rc=1
            shellcheck "''${sh[@]}" || rc=1
            exit $rc
          fi
        '';
      };
    };

    # apply.sh plus exactly the top-level series it applies: a README or flake.nix edit must
    # not invalidate srcPkg -- that cascades into a full engines rebuild.
    applySrc = pkgs.lib.cleanSourceWith {
      src = self;
      filter = path: type: let
        name = builtins.baseNameOf path;
      in
        name
        == "apply.sh"
        || (builtins.dirOf path == toString self && pkgs.lib.hasSuffix ".patch" name);
    };

    # Patched Strata tree: the tack-pinned upstream base with this repo's series applied by
    # apply.sh (git am -3) -- the same step a downstream checkout runs. Read-only store tree:
    # builds happen in a writable checkout, not here.
    srcPkg =
      pkgs.runCommand "strata-exl3-src" {
        nativeBuildInputs = [pkgs.git pkgs.bash];
      } ''
        cp -R ${inputs.strata} base
        chmod -R u+w base
        git -C base init -q
        git -C base add -A
        export GIT_AUTHOR_NAME=nix GIT_AUTHOR_EMAIL=nix@invalid
        export GIT_COMMITTER_NAME=nix GIT_COMMITTER_EMAIL=nix@invalid
        git -C base commit -qm "upstream base 3c18849d1 (tack pin)"
        bash ${applySrc}/apply.sh "$PWD/base"
        # cp, not mv: git leaves transient maintenance locks that make mv fail on removal.
        mkdir $out
        cp -R base/. $out/
      '';

    # Pure-nix EXL3 engines on TheRock ROCm 10.2: compile against rock.sdk, relink onto runtime.
    exl3Engines = rock.relink (pkgs.callPackage ./engines.nix {
      src = srcPkg;
      inherit rock;
    });

    # Runtime wrappers for the binaries strata-build produces in a checkout: ROCm/HIP env from
    # envSetup, build dir overridable (STRATA_EXL3_BUILD_DIR) for the qwen4 geometry. The
    # -wrapper suffix keeps them clear of the engines' canonical bin names when both closures
    # are installed together (overlay attrs strata-exl3 vs strata-exl3-engines).
    engineTools = pkgs.symlinkJoin {
      name = "strata-exl3-tools";
      paths = map (tool:
        pkgs.writeShellScriptBin "${tool}-wrapper" ''
          ${envSetup}
          buildDir="''${STRATA_EXL3_BUILD_DIR:-build-exl3-hip}"
          if [ -x "$PWD/$buildDir/${tool}" ]; then
            strata_rocm || echo "warning: no ROCm on this PC; ${tool} may find no devices" >&2
            exec "$PWD/$buildDir/${tool}" "$@"
          fi
          # No checkout build here: the pure-nix ELF beside this wrapper (self-contained ROCm) answers instead.
          binDir=$(dirname "$0")
          if [ -x "$binDir/${tool}" ]; then exec "$binDir/${tool}" "$@"; fi
          echo "${tool}: no $PWD/$buildDir/${tool} and no pure-nix build beside this wrapper -- run the build app from an applied checkout (nix run <flake>#build)" >&2
          exit 1
        '') ["strata" "strata-exl3" "exl3_parity" "exl3_route_plan_test" "exl3_band8_store_test" "exl3_gemv_parity" "exl3_gpu_parity"];
    };

    # Serve python: exactly the launcher's serve-preflight probe (HANDOFF §4); tqdm/zstandard
    # are bench/converter deps, not needed to serve.
    py = pkgs.python3.withPackages (p: [p.jinja2 p.pyyaml p.regex p.psutil p.requests p.numpy p.pillow]);

    # `strata serve` UX without a checkout: the tree's POSIX launcher (terminal/bin/strata,
    # which honors $STRATA_PYTHON) on that python. The engines it spawns come from serve config.
    cli = pkgs.writeShellApplication {
      name = "strata-cli";
      runtimeInputs = [pkgs.coreutils];
      text = ''
        export STRATA_PYTHON="${py}/bin/python3"
        # The bin/ this entry lives in is the closure that carries the engine ELFs: serve reads it to resolve a bare exe name (patch 0119)
        cliBindir=$(cd "$(dirname "$0")" && pwd)
        export STRATA_CLI_BINDIR="$cliBindir"
        exec ${srcPkg}/terminal/bin/strata "$@"
      '';
    };

    # One closure for consumers and `nix build`: result/src = the patched repo, result/bin =
    # strata-build, the checkout wrappers, the pure-nix engine ELFs and the strata-cli frontend --
    # one build step.
    env = pkgs.runCommand "strata-exl3" {} ''
      mkdir $out
      ln -s ${srcPkg} $out/src
      ln -s ${(pkgs.symlinkJoin {
        name = "strata-exl3-bin";
        paths = [apps.build engineTools exl3Engines cli];
      })}/bin $out/bin
    '';
  in {
    packages.${system} = {
      default = env;
      build = env;
      strata-src = srcPkg;
      engines = exl3Engines;
      inherit cli;
    };

    # Consumer helper for downstream flake modules (e.g. hm-strata) that compile the engines on
    # their own nixpkgs for their own GPU set. TheRock is wired here -- SDK to build against, and
    # engines.nix's postFixup bakes the runtime onto RUNPATH -- so callers need no therock pin of
    # their own. Returned unrelinked (not rock.relink'd) so its configurePhase carries gpuTargets,
    # which hm-strata's test asserts on.
    lib = {
      mkEngines = {
        pkgs,
        gpuTargets ? ["gfx1200" "gfx1201"],
      }: let
        rock = therock.lib.mkTheRock {
          inherit pkgs;
          gfx = gpuTargets;
        };
      in
        pkgs.callPackage ./engines.nix {
          src = srcPkg;
          inherit rock gpuTargets;
        };
    };

    # NixOS/home-manager consumers: nixpkgs.overlays = [ inputs.strata-exl3.overlays.default ];
    # then, all three installable together without bin/ collisions:
    #   pkgs.strata-exl3         dev closure: bin/ wrappers + pure-nix engines + strata-cli + src/
    #   pkgs.strata-exl3-engines pure-nix ELF engines, canonical bin names, built for the rock
    #                            pin's GPU set (gfx1200+gfx1201; TheRock fixes it at eval time)
    #   pkgs.strata-exl3-cli     serve launcher on a nix python, no checkout
    overlays.default = final: prev: {
      strata-exl3 = env;
      strata-exl3-engines = rock.relink (final.callPackage ./engines.nix {
        src = srcPkg;
        inherit rock;
      });
      strata-exl3-cli = cli;
    };
    apps.${system} = {
      default = {
        type = "app";
        program = "${pkgs.lib.getExe apps.build}";
      };
      build = {
        type = "app";
        program = "${pkgs.lib.getExe apps.build}";
      };

      style = {
        type = "app";
        program = "${pkgs.lib.getExe apps.style}";
      };
    };

    # `nix develop` exports the runtime env the built engines need (ROCm libs, HIP vars), so no
    # manual exports are required; with no .venv/ROCm yet it warns instead of failing.
    devShells.${system}.default = pkgs.mkShell {
      name = "strata-exl3";
      nativeBuildInputs = [pkgs.python3 pkgs.git pkgs.cmake pkgs.ninja pkgs.coreutils pkgs.bashInteractive];
      shellHook =
        envSetup
        + ''
          # nix develop resolves bashInteractive through the flake's nixpkgs input, which tack
          # does not declare, so it falls back to plain stdenv bash; put the full-fat one on
          # PATH (nativeBuildInputs) and point SHELL at it for subshells.
          export SHELL=${pkgs.bashInteractive}/bin/bash
          strata_rocm || echo "no ROCm for gfx1200/gfx1201 yet: run 'nix run .#build' first (docs/AMD_HIP.md)" >&2
        '';
    };
  };
}
