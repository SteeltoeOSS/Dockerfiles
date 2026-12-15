# check=skip=InvalidDefaultArgInFrom
# -----------------------------------------------------------------------------
# Health check layer, applied by build.ps1 on top of every image in this repository.
#
# The server images contain no shell and no HTTP client, so a Docker health check has
# nothing to run. This adds thc (https://github.com/dmikusa/tiny-health-checker), a
# small static binary that can only send an HTTP GET to localhost, and a HEALTHCHECK
# that uses it. That makes "docker compose up --wait" and
# "depends_on: condition: service_healthy" work without a healthcheck in the compose file.
# -----------------------------------------------------------------------------

# The image to add the health check to. Always passed by build.ps1; it has no usable default.
ARG BASE_IMAGE

# Pinned by digest so the download stage is reproducible; nothing from it except the
# thc binary ends up in the final image.
FROM alpine:3.23@sha256:469c9ea410b9215eaee7976ba6c0639039b444be8e5d638f7abbada189971eb2 AS thc
ARG TARGETARCH
ARG THC_VERSION=0.39.0
# SHA-256 of the release archives, from the .sha256 files published with the release.
ARG THC_SHA256_AMD64=cb1797948015da46c222764a99ee30c06a6a9a30f5b87f212a28ea3c6d07610d
ARG THC_SHA256_ARM64=c177033fd474af673bd64788d47e13708844f3946e1eb51cce6a422a23a5e8cc
RUN set -eu; \
    case "${TARGETARCH}" in \
        amd64) arch=x86_64; sha256="${THC_SHA256_AMD64}" ;; \
        arm64) arch=aarch64; sha256="${THC_SHA256_ARM64}" ;; \
        *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    name="tiny-health-checker-${arch}-unknown-linux-musl"; \
    wget -q -O /tmp/thc.tar.xz "https://github.com/dmikusa/tiny-health-checker/releases/download/v${THC_VERSION}/${name}.tar.xz"; \
    echo "${sha256}  /tmp/thc.tar.xz" | sha256sum -c -; \
    tar -xJf /tmp/thc.tar.xz -C /tmp; \
    mv "/tmp/${name}/thc" /thc

FROM ${BASE_IMAGE}
COPY --from=thc --chmod=0555 /thc /thc

# Port and path of the endpoint that returns HTTP 2xx once the server is ready.
# build.ps1 reads these from <image>/metadata/PORT and <image>/metadata/HEALTH_PATH.
ARG HEALTH_PORT
ARG HEALTH_PATH=/actuator/health

# thc reads its target from the environment. A container that listens on another port
# (for example with --server.port) can set THC_PORT to match.
ENV THC_PORT=${HEALTH_PORT} \
    THC_PATH=${HEALTH_PATH} \
    THC_USE_LOOPBACK_ADDRESS=true

# Exec form, because the image has no shell. The short start interval reports "healthy"
# soon after startup, without frequent checks for the rest of the container's life.
HEALTHCHECK --interval=30s --timeout=10s --start-period=120s --start-interval=2s --retries=3 \
    CMD ["/thc"]
