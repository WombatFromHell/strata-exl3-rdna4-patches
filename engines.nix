# Pure-nix build of the three EXL3 engines from this flake's own patched tree (flake output
# `engines`, overlay attr `strata-exl3-engines`): real ELF binaries for RDNA4, no checkout, no
# .venv, no network. The -DSTRATA_* defs mirror apps.build in flake.nix; the toolchain wiring
# differs on purpose: that flow probes system ROCm via terminal/setup.py, this one builds against
# TheRock's self-contained ROCm 10.2 SDK (rock.sdk) and flake.nix relinks it onto rock.runtime, so
# the binaries link the runtime, not the build prefix.
{
  lib,
  stdenv,
  cmake,
  ninja,
  patchelf,
  rock, # therock.lib.mkTheRock result; rock.sdk is the build-against SDK prefix
  src,
  gpuTargets ? ["gfx1200" "gfx1201"],
}: let
  inherit (rock) sdk;

  # One SDK tree replaces nixpkgs' split ROCm: hipcc, headers and the BLAS libs all live under
  # ${sdk}, so no per-package -I flags and a single --rocm-path. flake.nix relinks onto rock.runtime.
  hipFlagString = builtins.concatStringsSep " " [
    "-DCMAKE_HIP_COMPILER=${sdk}/lib/llvm/bin/clang++"
    "-DCMAKE_HIP_COMPILER_ROCM_ROOT=${sdk}"
    "-DCMAKE_PREFIX_PATH=${sdk}"
    "-DCMAKE_HIP_FLAGS='--rocm-path=${sdk} --rocm-device-lib-path=${sdk}/lib/llvm/amdgcn/bitcode'"
  ];
  commonDefs = builtins.concatStringsSep " " [
    "-DCMAKE_BUILD_TYPE=Release"
    "-DSTRATA_ENABLE_HIP=ON"
    "-DSTRATA_ENABLE_CUDA=OFF"
    "-DSTRATA_BUILD_EXL3=ON"
    # ';' is a cmake list separator but also a bash command separator: keep it quoted.
    "-DCMAKE_HIP_ARCHITECTURES='${builtins.concatStringsSep ";" gpuTargets}'"
  ];
in
  if gpuTargets == []
  then throw "strata-exl3-engines: gpuTargets must name at least one gfx architecture"
  else
    stdenv.mkDerivation {
      pname = "strata-exl3-engines";
      version = "unstable";
      inherit src; # flat tree, no sourceRoot

      nativeBuildInputs = [cmake ninja patchelf];

      env = {
        HIP_PLATFORM = "amd";
        HIP_COMPILER = "clang";
        HIP_RUNTIME = "rocclr";
        ROCM_PATH = "${sdk}";
        HIP_PATH = "${sdk}";
      };

      dontUseCmakeConfigure = true;

      configurePhase = ''
        runHook preConfigure
        cmake -G Ninja -S engine -B build-exl3-hip ${commonDefs} ${hipFlagString}
        # STRATA_EXL3_QWEN4_35B is a source macro only; the compiled shape (40 layers / 2048 wide) comes from
        # STRATA_GEOMETRY=q4_lite -- without it kCompiledGeometry defaults to flash_next (48 layers) and the loader
        # reads past the 40-layer pack ("missing tensor ...layers.40..."). It also compiles in the qwen4 speed paths.
        cmake -G Ninja -S engine -B build-qwen4-exl3-hip ${commonDefs} -DSTRATA_EXL3_QWEN4_35B=ON -DSTRATA_GEOMETRY=q4_lite ${hipFlagString}
        runHook postConfigure
      '';

      # $NPOS is the sandbox's CPU quota (nproc can over-report under cgroup limits). The
      # checkout flow's -j4 in flake.nix is a memory guard for interactive machines; it stays.
      buildPhase = ''
        runHook preBuild
        cmake --build build-exl3-hip -j $NPOS --target strata strata-exl3
        cmake --build build-qwen4-exl3-hip -j $NPOS --target strata strata-exl3
        runHook postBuild
      '';

      installPhase = ''
        runHook preInstall
        mkdir -p $out/bin
        install -Dm755 build-exl3-hip/strata $out/bin/strata
        install -Dm755 build-exl3-hip/strata-exl3 $out/bin/strata-exl3
        install -Dm755 build-qwen4-exl3-hip/strata-exl3 $out/bin/strata-exl3-qwen4
        # q4_lite-shaped main engine: the GGUF serve configs (.pi/qwen4-35b-a3b-gguf_local.json) need the
        # 2048/40 shape; the flash_next strata above refuses the 40-layer model at load (geometry_unsupported).
        install -Dm755 build-qwen4-exl3-hip/strata $out/bin/strata-qwen4
        # symlink, not copy: consumers reach terminal/bin/strata and the tests through it.
        ln -s $src $out/src
        runHook postInstall
      '';

      # Bake the TheRock runtime onto RUNPATH so the engines find libhipblas/rocblas/hipblaslt/
      # amdhip64 at runtime with no LD_LIBRARY_PATH. relink and hook only rewrite rpaths that
      # already name a ROCm; we build against rock.sdk with none recorded, so add it here.
      # installCheck (doInstallCheck below) runs after fixup, so its loader trace sees this.
      postFixup = ''
        for bin in strata strata-exl3 strata-exl3-qwen4 strata-qwen4; do
          patchelf --add-rpath ${rock.runtime}/lib "$out/bin/$bin"
        done
      '';

      doInstallCheck = true;

      # Never execute the engines here: they probe the card before parsing options, so even
      # --help segfaults (rc 139) in a device-less sandbox. Prove ELF + library resolution via
      # the loader trace instead, and that src/ is OUR patched tree via the series marker.
      installCheckPhase = ''
        runHook preInstallCheck
        for bin in strata strata-exl3 strata-exl3-qwen4 strata-qwen4; do
          if [ "$(head -c 4 "$out/bin/$bin" | od -An -tx1 | tr -d ' \n')" != "7f454c46" ]; then
            echo "$bin: not an ELF binary" >&2
            exit 1
          fi
          trace="$(LD_TRACE_LOADED_OBJECTS=1 "$out/bin/$bin" 2>&1)" || true
          if echo "$trace" | grep -q "not found"; then
            echo "$bin: unresolved libraries:" >&2
            echo "$trace" | grep "not found" >&2
            exit 1
          fi
        done
        if ! grep -q 'strata-exl3 --serve' "$out/src/engine/src/exl3/run/serve.cpp"; then
          echo "src/: not the EXL3 series tree" >&2
          exit 1
        fi
        runHook postInstallCheck
      '';
    }
