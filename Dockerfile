FROM node:22-bookworm

# Install Bun (required for build scripts)
RUN curl -fsSL https://bun.sh/install | bash
ENV PATH="/root/.bun/bin:${PATH}"

RUN corepack enable

WORKDIR /app

ARG OPENCLAW_DOCKER_APT_PACKAGES=""
RUN if [ -n "$OPENCLAW_DOCKER_APT_PACKAGES" ]; then \
      apt-get update && \
      DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $OPENCLAW_DOCKER_APT_PACKAGES && \
      apt-get clean && \
      rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*; \
    fi

COPY package.json pnpm-lock.yaml pnpm-workspace.yaml .npmrc ./
COPY ui/package.json ./ui/package.json
COPY patches ./patches
COPY scripts ./scripts

RUN pnpm install --frozen-lockfile

COPY . .
RUN pnpm build
# Force pnpm for UI build (Bun may fail on ARM/Synology architectures)
ENV OPENCLAW_PREFER_PNPM=1
RUN pnpm ui:build

ENV NODE_ENV=production

# Install Python + pip
RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3 python3-pip && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*

# Install torch (CPU-only) from the PyTorch index
RUN python3 -m pip install --break-system-packages --no-cache-dir \
    torch --index-url https://download.pytorch.org/whl/cpu

# Install faster-whisper from PyPI (default index)
RUN python3 -m pip install --break-system-packages --no-cache-dir faster-whisper

# Sanity-check imports so build fails if deps are broken
RUN python3 - << 'EOF'
import torch
from faster_whisper import WhisperModel

print("torch version:", torch.__version__)
model = WhisperModel("tiny", device="cpu", compute_type="int8")
print("faster-whisper OK")
EOF

# Pre-download Piper binary + voice model for ARM64
RUN mkdir -p /tmp/piper && \
    curl -L -o /tmp/piper/en-us-lessac-medium.onnx \
      https://huggingface.co/rhasspy/piper-voices/resolve/main/en/en_US/lessac/medium/en-us-lessac-medium.onnx && \
    curl -L -o /tmp/piper/piper \
      https://github.com/rhasspy/piper/releases/download/v1.2.0/piper_arm64 && \
    chmod +x /tmp/piper/piper && \
    ln -sf /tmp/piper/en-us-lessac-medium.onnx /tmp/en-us-lessac-medium.onnx && \
    ln -sf /tmp/piper/piper /tmp/piper-bin && \
    ls -la /tmp/piper /tmp/en-us-lessac-medium.onnx

# Allow non-root user to write temp files during runtime/tests.
RUN chown -R node:node /app

# Security hardening: Run as non-root user
# The node:22-bookworm image includes a 'node' user (uid 1000)
# This reduces the attack surface by preventing container escape via root privileges
USER node

# Start gateway server with default config.
# Binds to loopback (127.0.0.1) by default for security.
#
# For container platforms requiring external health checks:
#   1. Set OPENCLAW_GATEWAY_TOKEN or OPENCLAW_GATEWAY_PASSWORD env var
#   2. Override CMD: ["node","openclaw.mjs","gateway","--allow-unconfigured","--bind","lan"]
CMD ["node", "openclaw.mjs", "gateway", "--allow-unconfigured"]
