FROM nvidia/cuda@sha256:13adcab240e4d8fde48262f293881afd5cc61ac639a3f6bc911d7b8d8e8bc4d0 AS build

RUN apt-get -o Dir::Etc::sourcelist=/etc/apt/sources.list.d/ubuntu.sources \
        -o Dir::Etc::sourceparts=- update \
    && DEBIAN_FRONTEND=noninteractive \
        apt-get -o Dir::Etc::sourcelist=/etc/apt/sources.list.d/ubuntu.sources \
        -o Dir::Etc::sourceparts=- install -y --no-install-recommends \
        ca-certificates cmake git ninja-build python3

RUN git init /src \
    && git -C /src fetch --depth=1 https://github.com/ggml-org/llama.cpp e922afc6eaafefa3aafe1ef5a806643171b46841 \
    && git -C /src switch --detach FETCH_HEAD

COPY patches/glimmer-turbo.patch /tmp/glimmer-turbo.patch
RUN git -C /src apply /tmp/glimmer-turbo.patch \
    && ln -s /usr/local/cuda/lib64/stubs/libcuda.so /tmp/libcuda.so.1 \
    && cmake -S /src -B /out -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_EXE_LINKER_FLAGS=-Wl,-rpath-link,/tmp \
        -DGGML_NATIVE=OFF -DGGML_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=86-real \
        -DLLAMA_OPENSSL=OFF -DLLAMA_BUILD_UI=OFF -DLLAMA_USE_PREBUILT_UI=OFF \
        -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DGGML_CCACHE=OFF \
    && cmake --build /out -j 4 --target llama-server

FROM nvidia/cuda@sha256:4fe619e1c198e6d82e08f4a4e6e8186443a4a3692a38fa120a7c2d78aafebead
LABEL turbo.sha=3e5dfe8808c09177b22c5d15e392531f2af3c576 \
      llama.sha=e922afc6eaafefa3aafe1ef5a806643171b46841
RUN apt-get -o Dir::Etc::sourcelist=/etc/apt/sources.list.d/ubuntu.sources \
        -o Dir::Etc::sourceparts=- update \
    && DEBIAN_FRONTEND=noninteractive \
        apt-get -o Dir::Etc::sourcelist=/etc/apt/sources.list.d/ubuntu.sources \
        -o Dir::Etc::sourceparts=- install -y --no-install-recommends \
        libgomp1 \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /out/bin/ /out/bin/
ENV LD_LIBRARY_PATH=/out/bin:/usr/local/nvidia/lib64:/usr/local/cuda/lib64:/usr/local/nvidia/lib \
    OMP_NUM_THREADS=2
USER 1000:100
WORKDIR /out/bin
ENTRYPOINT ["/out/bin/llama-server"]
CMD ["--version"]
