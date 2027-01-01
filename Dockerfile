FROM ubuntu:24.04@sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09 AS build
RUN apt-get update -qq && apt-get install -yqq --no-install-recommends ca-certificates clang-18 curl git libc6-dev lld-18 >/dev/null \
  && ln -s clang-18 /usr/bin/clang && ln -s ld.lld-18 /usr/bin/ld.lld
WORKDIR /build
COPY scripts/install-toolchain.sh scripts/
RUN scripts/install-toolchain.sh /opt/blood && ln -s /opt/blood/blood /usr/local/bin/blood
COPY package.blood package.lock ./
RUN blood pkg fetch
COPY src src
# Blood builds for CPUs with AVX2 unless told otherwise. This runs on any x86-64.
ENV BLOOD_CPU=generic
RUN blood build --release --frozen -o /molt

# AWS-LC needs glibc. This image has that, public certificate authorities, and no shell.
FROM gcr.io/distroless/base-nossl-debian13@sha256:aab9cf53da97798026be648b5437aedac7ea65ef03cdc43b2a5f362e07f4f603
COPY --from=build /molt /molt
USER 65532:65532
ENTRYPOINT ["/molt"]
