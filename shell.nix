{ pkgs ? import <nixpkgs> { config.allowUnfree = true; } }:

pkgs.mkShell {
  name = "ai-lab-env";
  
  # Allow building with -march=native
  NIX_ENFORCE_NO_NATIVE = "0";

  # CTranslate2's wheel loads CUDA 12 libraries at runtime, not CUDA 13.
  WHISPER_CUDA_LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath [
    pkgs.cudaPackages_12_9.libcublas
    pkgs.cudaPackages_12_9.cudnn
  ];

  buildInputs = with pkgs; [
    # Build tools
    cmake
    ninja
    pkg-config
    just

    # Compilers
    gcc
    go

    # Python & Tools
    python312
    uv
    cacert
    espeak-ng  # Required for Kokoro TTS

    # CUDA packages
    cudaPackages.cudatoolkit
    cudaPackages.cuda_nvcc
    cudaPackages.cuda_cudart
    cudaPackages.cccl
    cudaPackages.libcublas
    cudaPackages.cudnn

    # System libraries (ComfyUI & others)
    stdenv.cc.cc.lib
    zlib
    zstd
    libGL
    glib
    openssl
    glibc.bin  # Provides ldconfig for Triton

    # Optional dependencies
    curl
    openblas
    ccache
    fd
    ripgrep
  ];

  shellHook = ''
    export AI_LAB_NIX_SHELL=1

    # CUDA Environment
    export CUDA_PATH="${pkgs.cudaPackages.cudatoolkit}"
    export CUDA_HOME="${pkgs.cudaPackages.cudatoolkit}"
    export CUDA_TOOLKIT_ROOT_DIR="${pkgs.cudaPackages.cudatoolkit}"
    export CMAKE_CUDA_COMPILER="${pkgs.cudaPackages.cuda_nvcc}/bin/nvcc"
    
    # Setup library paths
    export LD_LIBRARY_PATH=${
      pkgs.lib.makeLibraryPath [
        "/run/opengl-driver"
        pkgs.stdenv.cc.cc.lib
        pkgs.zlib
        pkgs.zstd
        pkgs.cudaPackages.cudatoolkit
        pkgs.cudaPackages.cuda_cudart
        pkgs.cudaPackages.cudnn
        pkgs.libGL
        pkgs.glib.out
        pkgs.libx11
        pkgs.libxext
        pkgs.libxrender
        pkgs.libice
        pkgs.libsm
        pkgs.openssl
      ]
    }:$LD_LIBRARY_PATH

    export LIBRARY_PATH=${
      pkgs.lib.makeLibraryPath [
        pkgs.cudaPackages.cudatoolkit
        pkgs.cudaPackages.cuda_cudart
        pkgs.zlib
        pkgs.zstd
        pkgs.openssl
      ]
    }:/run/opengl-driver/lib:$LIBRARY_PATH

    export PATH="${pkgs.cudaPackages.cuda_nvcc}/bin:${pkgs.glibc.bin}/bin:$PATH"

    # Honor the host CA configuration (including local custom roots).
    if [ -r /etc/ssl/certs/ca-certificates.crt ]; then
      export SSL_CERT_FILE="''${SSL_CERT_FILE:-/etc/ssl/certs/ca-certificates.crt}"
    else
      export SSL_CERT_FILE="''${SSL_CERT_FILE:-${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt}"
    fi

    # Tell Triton where to find libcuda.so (avoids calling /sbin/ldconfig on NixOS)
    export TRITON_LIBCUDA_PATH=/run/opengl-driver/lib

    echo "Environment loaded. Use 'just' to run commands."
    echo "TRITON_LIBCUDA_PATH: $TRITON_LIBCUDA_PATH"
  '';
}