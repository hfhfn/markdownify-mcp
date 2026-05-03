# Base stage will contain python dependencies
FROM oven/bun:debian AS base
WORKDIR /app

# Optional proxy for build & runtime. Pass via:
#   docker build --build-arg HTTPS_PROXY=http://host.docker.internal:7890 ...
# NOTE: 127.0.0.1 inside a container is NOT the host. Use host.docker.internal
# on macOS/Windows Docker Desktop, or your host's LAN IP on Linux.
ARG HTTP_PROXY=
ARG HTTPS_PROXY=
ENV HTTP_PROXY=${HTTP_PROXY}
ENV HTTPS_PROXY=${HTTPS_PROXY}

# Install dependencies
RUN apt-get update && apt-get install -y --no-install-recommends python3 python3-venv bash git && rm -rf /var/lib/apt/lists/*

# Copy the source code
COPY . .
# Remove the python version, otherwise it won't find python
RUN rm .python-version

# Install Python dependencies (full extras: PDF, DOCX/XLSX/PPTX, audio transcription, image OCR)
RUN python3 -m venv .venv && .venv/bin/pip install "markitdown[all]>=0.1.5"

# Use a separate stage for building to save space
FROM base AS builder

# Install dependencies. --ignore-scripts skips preinstall.js (which would re-run
# setup.sh to recreate the venv that base already built).
RUN bun install --ignore-scripts

# Build the project
RUN bun run build

# Final stage for the image (doing the build separately saves about 100MB)
FROM base AS runner

# Install production dependencies. --ignore-scripts: same reason as builder.
RUN bun install --production --ignore-scripts

# Copy the built application
COPY --from=builder /app/dist ./dist

ENTRYPOINT ["bun", "dist/index.js"]
