# ===============================================
# Stage 1: Build the Elixir/Phoenix application
# ===============================================
# Official library/elixir has no 1.20-alpine tag; pin hexpm image (Elixir 1.20.2, OTP 27.3.x, Alpine 3.22).
# Use 1.20.2 (not the floating 1.20 tag): ~> 1.20 in mix.exs rejects 1.20.0-rc.*.
# Digest pins the multi-arch manifest (linux/amd64 + linux/arm64) for reproducible builds.
FROM hexpm/elixir:1.20.2-erlang-27.3.4.16-alpine-3.22.5@sha256:8deef81da92183def72077dd1d807e9703e60c933080dcfc9bbadc05fd35651b AS builder

# Install build dependencies
# ffmpeg is required during asset compilation (mix assets.deploy)
# bash runs mix_deps_get_retry.sh and install_asset_clis.sh (Alpine /bin/sh is busybox ash)
# curl downloads Tailwind/esbuild CLIs with OpenSSL (see install_asset_clis.sh)
RUN apk add --no-cache \
    build-base \
    git \
    python3 \
    nodejs \
    npm \
    zstd \
    ffmpeg \
    curl \
    bash

# Set environment variables
ENV MIX_ENV=prod \
    NODE_ENV=production

# Build version argument (can be overridden at build time)
ARG BUILD_VERSION

WORKDIR /app

# Install hex + rebar (Hex 2.5.1-dev until ignore_advisories ships on hex.pm)
COPY etc/scripts/install_hex.sh etc/scripts/install_hex.sh
COPY etc/scripts/mix_deps_get_retry.sh etc/scripts/mix_deps_get_retry.sh
COPY etc/scripts/install_asset_clis.sh etc/scripts/install_asset_clis.sh
RUN chmod +x etc/scripts/install_hex.sh etc/scripts/mix_deps_get_retry.sh etc/scripts/install_asset_clis.sh && \
    sh etc/scripts/install_hex.sh && \
    mix local.rebar --force

# Pre-install Tailwind 4.3.3 and esbuild 0.17.11 with curl/npm so
# mix assets.deploy does not download them via Erlang httpc (TLS depth: 2).
# Versions must stay in lockstep with config/config.exs.
RUN bash etc/scripts/install_asset_clis.sh --tailwind 4.3.3 --esbuild 0.17.11

# Install mix dependencies.
# Cache only ~/.hex (package tarballs). Do not cache-mount /root/.mix: that
# overlay hides the Hex archive from the previous layer, and Mix then
# auto-installs the latest Hex (2.6.0 on v2.49.1, run 40112796404 /
# job 120929589166) because locked deps call Mix.Hex.ensure_installed?(true).
# Retry hex.pm registry 5xx — Mix reports those as "Unknown package in lockfile".
COPY mix.exs mix.lock ./
# Path deps (currently vendor/blurhash) must exist before mix deps.get / deps.compile
COPY vendor vendor
RUN --mount=type=cache,target=/root/.hex \
    bash etc/scripts/mix_deps_get_retry.sh --only prod

# Copy config files and compile deps
COPY config/config.exs config/prod.exs config/runtime.exs config/
RUN mix deps.compile

COPY rel rel
COPY priv priv
COPY assets assets

# Copy all application files
COPY lib lib

# Package source files for Sentry source maps
RUN mix sentry.package_source_code

# Preserve original webmanifest before digesting (browsers need exact filename),
# compile assets, then restore it — all in one layer to avoid intermediate state
RUN if [ -f priv/static/site.webmanifest ]; then \
      cp priv/static/site.webmanifest priv/static/site.webmanifest.orig; \
    fi \
    && mix assets.deploy \
    && if [ -f priv/static/site.webmanifest.orig ]; then \
      mv priv/static/site.webmanifest.orig priv/static/site.webmanifest; \
    fi

# Compile the application with BUILD_VERSION set
# BUILD_VERSION is embedded at compile time in Ysc.BuildVersion module
# If BUILD_VERSION arg is not provided, calculate it from git
RUN BUILD_VERSION=${BUILD_VERSION:-$(git describe --first-parent --abbrev=10 --long --tags --dirty 2>/dev/null || echo "unknown")} \
    mix do compile --warnings-as-errors + release

# ===============================================
# Stage 2: Create the final production image
# ===============================================
FROM alpine:3.22@sha256:55ae5d250caebc548793f321534bc6a8ef1d116f334f18f4ada1b2daad3251b2 AS app

# Install runtime dependencies (chromium + fonts for ChromicPDF / TV poster capture)
RUN apk add --no-cache \
    libstdc++ \
    openssl \
    ncurses-libs \
    ca-certificates \
    tini \
    chromium \
    nss \
    freetype \
    harfbuzz \
    ttf-freefont

# Create non-root user and working directory in one layer
RUN adduser -D app && mkdir -p /app && chown app /app

WORKDIR /app

# Copy the release from the builder stage (rel/ is build config only; the compiled
# release in _build/prod/rel/ysc already has everything baked in)
COPY --from=builder --chown=app:app /app/_build/prod/rel/ysc ./
COPY --from=builder --chown=app:app /app/priv/static ./priv/static

# Ensure bin scripts have execute permissions
RUN chmod +x bin/* 2>/dev/null || true

# Set environment variables
ENV PORT=4000 \
    LANG=C.UTF-8 \
    LANGUAGE=en_US:en \
    LC_ALL=en_US.UTF-8 \
    PHX_SERVER=true

# Use the non-root user
USER app

EXPOSE 4000

ENTRYPOINT ["/sbin/tini", "-s", "--"]
CMD ["/app/bin/server", "start"]
