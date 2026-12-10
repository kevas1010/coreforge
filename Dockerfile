# Reproducible CoreForge environment (Ubuntu 24.04).
#   docker build -t coreforge .
#   docker run --rm -it -v "$PWD":/work -w /work coreforge make test
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
        verilator yosys iverilog gtkwave \
        gcc-riscv64-unknown-elf binutils-riscv64-unknown-elf \
        make g++ git python3 python3-pip python3-venv ca-certificates \
    && rm -rf /var/lib/apt/lists/*

COPY requirements.txt /tmp/requirements.txt
RUN pip3 install --break-system-packages -r /tmp/requirements.txt

WORKDIR /work
