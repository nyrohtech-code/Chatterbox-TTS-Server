# =============================================================================
# Stage 1 — Builder
# Uses the devel image which includes gcc, g++, make, and other build tools
# needed to compile Python extension modules (e.g. praat-parselmouth, resampy).
# =============================================================================
FROM docker.io/nvidia/cuda:12.8.1-devel-ubuntu22.04 AS builder

ARG RUNTIME=nvidia

ENV DEBIAN_FRONTEND=noninteractive
ENV PYTHONDONTWRITEBYTECODE=1
ENV PYTHONUNBUFFERED=1

# Install build-time system dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    libsndfile1 \
    libsndfile1-dev \
    ffmpeg \
    python3 \
    python3-pip \
    python3-dev \
    python3-venv \
    git \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Create and activate a virtual environment so all packages land in one
# portable directory that can be copied cleanly into the runtime stage.
RUN python3 -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"

# Upgrade pip inside the venv
RUN pip install --no-cache-dir --upgrade pip

WORKDIR /build

# Copy requirement files first to maximise layer-cache reuse
COPY requirements.txt requirements-nvidia.txt ./

# Install dependencies:
# 1. Base requirements (CPU torch + all server deps + chatterbox deps)
# 2. Conditionally install NVIDIA CUDA torch (overrides CPU torch)
# 3. Chatterbox with --no-deps to prevent pip from pulling conflicting torch/onnx
RUN pip install --no-cache-dir -r requirements.txt && \
    if [ "$RUNTIME" = "nvidia" ]; then \
        pip install --no-cache-dir -r requirements-nvidia.txt; \
    fi && \
    pip install --no-cache-dir --no-deps \
        git+https://github.com/devnen/chatterbox-v2.git@master \
        s3tokenizer==0.3.0 \
        onnx==1.16.0 && \
    pip install --no-cache-dir "protobuf>=4.25.0"

# =============================================================================
# Stage 2 — Runtime
# Lean image: no build tools, no dev headers, no compiler toolchain.
# Only the pre-built venv and the application code are copied in.
# =============================================================================
FROM docker.io/nvidia/cuda:12.8.1-runtime-ubuntu22.04 AS runtime

ENV DEBIAN_FRONTEND=noninteractive
ENV PYTHONDONTWRITEBYTECODE=1
ENV PYTHONUNBUFFERED=1
# Hugging Face model cache directory
ENV HF_HOME=/app/hf_cache
# Use the venv from the builder stage for all python/pip invocations
ENV PATH="/opt/venv/bin:$PATH"
ENV VIRTUAL_ENV="/opt/venv"

# Install only runtime system libraries (no build-essential, no *-dev, no git)
RUN apt-get update && apt-get install -y --no-install-recommends \
    libsndfile1 \
    ffmpeg \
    python3 \
    python3-distutils \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Convenience symlink so scripts can call `python` as well as `python3`
RUN ln -s /usr/bin/python3 /usr/bin/python

# Copy the fully-built virtual environment from the builder stage
COPY --from=builder /opt/venv /opt/venv

# Set up the application working directory
WORKDIR /app

# Copy application source code
COPY . .

# Create runtime directories expected by the application
RUN mkdir -p model_cache reference_audio outputs voices logs hf_cache

# Expose the port the application listens on
EXPOSE 8004

# Start the server
CMD ["python3", "server.py"]