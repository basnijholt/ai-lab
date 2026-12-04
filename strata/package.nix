{
  lib,
  stdenvNoCC,
  cudaPackages,
  autoAddDriverRunpath,
  cmake,
  ninja,
  makeWrapper,
  python3,
  zstd,
  fetchFromGitHub,
  writeText,
}:

let
  version = "0.2.26";
  src = fetchFromGitHub {
    owner = "Niko1221";
    repo = "Strata";
    rev = "v${version}";
    hash = "sha256-GXCi4rWE+6zW9IPmGJU1C74nTeMm0xbv2RCD5PnyTyE=";
  };

  # Keep native builds separate so Python and config edits don't recompile CUDA.
  native =
    name: source: target: flags:
    cudaPackages.backendStdenv.mkDerivation (
      {
        pname = name;
        inherit version src;
        strictDeps = true;
        nativeBuildInputs = [
          autoAddDriverRunpath
          cmake
          ninja
          cudaPackages.cuda_nvcc
        ];
        buildInputs = [
          zstd
          cudaPackages.cccl
          cudaPackages.cuda_cudart
          cudaPackages.libcublas
        ];
        cmakeDir = "../${source}";
        cmakeFlags = [
          "-DCMAKE_C_FLAGS=-march=znver2"
          "-DCMAKE_CXX_FLAGS=-march=znver2"
          "-DCMAKE_CUDA_FLAGS=-Xcompiler=-march=znver2"
          "-DCMAKE_CUDA_ARCHITECTURES=86-real"
          "-DCMAKE_CUDA_RUNTIME_LIBRARY=Shared"
        ]
        ++ flags;
        ninjaFlags = [ target ];
        installPhase = ''
          runHook preInstall
          install -Dm755 ${lib.optionalString (target == "strata-vision") "bin/"}${target} "$out/bin/${name}"
          runHook postInstall
        '';
      }
      // lib.optionalAttrs (source == "engine") {
        postPatch = ''
          # v0.2.26 passes help text as an fprintf format string; this unescaped
          # percent crashes both geometries before --help completes.
          substituteInPlace engine/src/program/generate.cpp \
            --replace-fail 'Decode about 3% slower' 'Decode about 3%% slower'
        '';
      }
    );
  engine =
    name: flags:
    native name "engine" "strata" (
      [
        "-DSTRATA_ENABLE_CUDA=ON"
        "-DSTRATA_BUILD_TESTS=OFF"
        "-DSTRATA_NATIVE_EXPERTS=ON"
        "-DSTRATA_Q6K_EXPERTS=ON"
        "-DSTRATA_BUILD_INKLING=OFF"
      ]
      ++ flags
    );
  # The server reserves the strata-q4-lite prefix for the standalone protocol.
  ggufEngine = engine "strata-qwen4-gguf" [ "-DSTRATA_GEOMETRY=q4_lite" ];
  vision = native "strata-vision" "terminal/tools/vision" "strata-vision" [
    "-DSTRATA_VISION_CUDA=ON"
  ];
  python = python3.withPackages (
    ps: with ps; [
      jinja2
      numpy
      pillow
      psutil
      pyyaml
      regex
      requests
      tqdm
      truststore
      zstandard
    ]
  );

  stateDir = "/var/lib/strata";
  modelDir = "${stateDir}/models/qwen4-35b-a3b";
  trunk = "${modelDir}/trunk40.gguf";
  serverConfig = {
    exe = "${ggufEngine}/bin/strata-qwen4-gguf";
    cwd = modelDir;
    log = "${stateDir}/qwen4-35b-a3b.log";
    tokenizer = "${modelDir}/pack/tokenizer";
    model_name = "qwen4:35b-a3b-strata";
    strict_model = true;
    arch = "qwen4exp_q4_lite";
    backend = "cuda";
    host = "127.0.0.1";
    # The proxy keeps the incoming Host header. IP literals and localhost
    # already pass Strata's Host check; list the DNS names clients use.
    allowed_hosts = [
      "pc"
      "pc.local"
      "llama.local"
      "llama.lab.nijho.lt"
    ];
    gpu = [
      0
      1
    ];
    layer_split = "auto";
    drafting = "off"; # Use the Qwen4 MTP path, not generic DFlash discovery.
    qwen4_mtp = "${modelDir}/mtp-rt";
    qwen4_mtp_mode = "on";
    # The engine parser expects each option and its value as separate strings.
    args =
      lib.cli.toCommandLine
        (name: {
          option = "--${name}";
          sep = null;
          explicitBool = false;
        })
        {
          pack = "${modelDir}/pack";
          native = trunk;
          native-dense-gguf = trunk;
          ple-gguf = "${modelDir}/ple.gguf";
          ple-io = "mmap";
          expert-profile = "${modelDir}/expert-profile-40x256.bin";
          expert-cache = "auto";
          prefill = 4096;
          max-context = 262144;
          kv = "int8";
          vram-reserve-mib = 512;
          vision = true;
        };
    vision = {
      exe = "${vision}/bin/strata-vision";
      mmproj = "${modelDir}/mmproj-BF16.gguf";
      model = trunk;
      # Keep the resident projector in RAM, not in either GPU's expert budget.
      gpu = false;
    };
  };
  configFile = writeText "qwen4-35b-a3b.json" (builtins.toJSON serverConfig);
in
stdenvNoCC.mkDerivation {
  pname = "strata";
  inherit version src;
  nativeBuildInputs = [ makeWrapper ];
  dontBuild = true;

  postPatch = ''
    # setup's quant catalog does not list UD-Q5_K_XL. A custom --native
    # Qwen4 GGUF still uses the GGUF (rather than standalone .strata) flags.
    substituteInPlace terminal/serve/qwen4_kind.py \
      --replace-fail '    be = str(cfg.get("backend") or "cuda").lower()' \
        $'    if build is None and "--native" in args:\n        build = qwen4_family.GGUF_BUILD\n    be = str(cfg.get("backend") or "cuda").lower()' \
      --replace-fail 'gguf = qwen4_family.is_gguf_build(qwen4_family.build_of_model_name(cfg.get("model_name")))' \
        'gguf = qwen4_family.is_gguf_build(build)'

    # The proxy accepts untrusted image references. Guard both entry points:
    # request preparation can call download() directly, bypassing load().
    inlineOnlyGuard=$'        if os.environ.get("STRATA_INLINE_IMAGES_ONLY") == "1":\n            raise ValueError("only inline data: image URLs are allowed")\n'
    substituteInPlace terminal/serve/server.py \
      --replace-fail '        if source.startswith(("http://", "https://")):' \
        "$inlineOnlyGuard"'        if source.startswith(("http://", "https://")):' \
      --replace-fail '        too_big = f"the image URL' \
        "$inlineOnlyGuard"'        too_big = f"the image URL'
  '';

  installPhase = ''
    runHook preInstall
    share="$out/share/strata"
    mkdir -p "$out/bin" "$share/engine/third_party"
    cp -r terminal tools "$share/"
    cp -r engine/third_party/strata-gguf-py "$share/engine/third_party/"
    install -m644 ${./prepare-qwen4.py} "$share/terminal/tools/prepare_qwen4.py"
    install -m644 ${configFile} "$share/qwen4-35b-a3b.json"

    ln -s ${ggufEngine}/bin/strata-qwen4-gguf "$out/bin/strata-qwen4-gguf"
    ln -s ${vision}/bin/strata-vision "$out/bin/strata-vision"
    makeWrapper ${python}/bin/python3 "$out/bin/strata-server" \
      --add-flags "$share/terminal/serve/server.py"
    makeWrapper ${python}/bin/python3 "$out/bin/strata-qwen4-server" \
      --set STRATA_INLINE_IMAGES_ONLY 1 \
      --add-flags "$share/terminal/serve/server.py" \
      --add-flags "--engine strata --config $share/qwen4-35b-a3b.json"
    makeWrapper ${python}/bin/python3 "$out/bin/strata-prepare-qwen4" \
      --add-flags "$share/terminal/tools/prepare_qwen4.py"
    runHook postInstall
  '';

  meta = {
    description = "Strata CUDA model runtime and OpenAI-compatible server (Zen 2, sm_86)";
    homepage = "https://github.com/Niko1221/Strata";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
  };
}
