FROM docker.io/library/ubuntu:24.04@sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09 AS build
RUN apt-get update -qq && apt-get install -yqq --no-install-recommends ca-certificates clang-18 curl git libc6-dev lld-18 >/dev/null \
  && ln -s clang-18 /usr/bin/clang && ln -s ld.lld-18 /usr/bin/ld.lld && ln -s wasm-ld-18 /usr/bin/wasm-ld
# When changing the version, also change `toolchain` in workspace.blood and run `blood pkg update`.
# The checksums are on the release's page.
RUN set -eu; version=0.0.30; \
  case "$(uname -m)" in \
    x86_64) target=linux-x86_64 sha256=634709a5df3dcea0b6922ad6d48c426cfe92987f1457c4a13e678ab4915cf1ab ;; \
    aarch64) target=linux-arm64 sha256=db755c912a1de54152ba1cb7bebcc0cf7266356416df4f29e650df3bae96a387 ;; \
  esac; \
  curl -fsSL --retry 3 -o /tmp/blood.tar.gz "https://github.com/anomalyco/blood/releases/download/v$version/blood-$version-$target.tar.gz"; \
  echo "$sha256  /tmp/blood.tar.gz" | sha256sum -c -; \
  mkdir /opt/blood; tar -xzf /tmp/blood.tar.gz -C /opt/blood; rm /tmp/blood.tar.gz; \
  ln -s /opt/blood/blood /usr/local/bin/blood
WORKDIR /build
COPY workspace.blood package.blood package.lock ./
COPY src/page/package.blood src/page/
COPY src/ui/package.blood src/ui/
RUN blood pkg fetch
COPY src src
# Blood builds for CPUs with AVX2 unless told otherwise. This runs on any x86-64.
ENV BLOOD_CPU=generic
RUN blood build --release --frozen -o /molt

# The same with the page.
FROM build AS build-ui
RUN src/ui/build.sh /ui
RUN blood build molt.page.main --release --frozen -o /molt-ui

# AWS-LC needs glibc. This image has that, public certificate authorities, and no shell.
FROM gcr.io/distroless/base-nossl-debian13@sha256:aab9cf53da97798026be648b5437aedac7ea65ef03cdc43b2a5f362e07f4f603 AS base
USER 65532:65532
ENTRYPOINT ["/molt"]

# With `--target ui`. Its tags end with -ui.
FROM base AS ui
COPY --from=build-ui /molt-ui /molt
COPY --from=build-ui /ui /ui

# The default: no page, and nothing that listens.
FROM base
COPY --from=build /molt /molt
