# A minimal build-and-test environment for nimJPEGio: what its CI uses, nothing more.
# Ubuntu 24.04, gcc and clang (`nim asan` uses clang), Nim with its bundled atlas and nimble, and nph.
# See README.md in this folder. tests/tcontainer.nim keeps it in step with .github/workflows/ci.yml.
FROM ubuntu:24.04

ARG NIM_VERSION=2.4.2
ARG USERNAME=dev
ARG USER_UID=1000
ARG USER_GID=1000
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends \
      build-essential ca-certificates curl git xz-utils clang libclang-rt-18-dev python3 \
 && rm -rf /var/lib/apt/lists/*

# Nim from nim-lang.org's release archive (x86-64 or arm64).
RUN arch=$(dpkg --print-architecture) \
 && case "$arch" in amd64) a=linux_x64 ;; arm64) a=linux_arm64 ;; *) echo "no Nim archive for $arch" >&2; exit 1 ;; esac \
 && curl -fsSL -o /tmp/nim.tar.xz "https://nim-lang.org/download/nim-${NIM_VERSION}-${a}.tar.xz" \
 && mkdir -p /opt/nim && tar -xJf /tmp/nim.tar.xz -C /opt/nim --strip-components=1 && rm /tmp/nim.tar.xz
ENV PATH=/opt/nim/bin:$PATH

# nph, the formatter: `nim fmt`, and the test that checks the formatting. On x86-64 only: the archive
# 0.7.0 offers for arm64 holds an x86-64 program, so there the test leaves the check to CI.
ARG NPH_VERSION=0.7.0
ARG NPH_SHA256=1a01337e704e18471cf5d584547ff82ce92cb54df1e44b25c5027c73cc67479f
RUN if [ "$(dpkg --print-architecture)" = amd64 ]; then \
      curl -fsSL -o /tmp/nph.tar.gz "https://github.com/arnetheduck/nph/releases/download/v${NPH_VERSION}/nph-linux_x64.tar.gz" \
      && echo "${NPH_SHA256}  /tmp/nph.tar.gz" | sha256sum --check --strict - \
      && tar -xzf /tmp/nph.tar.gz -C /usr/local/bin --no-same-owner nph && rm /tmp/nph.tar.gz \
      && nph --version; \
    fi

# A user of its own (Ubuntu 24.04's image has `ubuntu` at 1000: replaced).
RUN (userdel -r ubuntu 2>/dev/null || true) \
 && groupadd -o --gid "${USER_GID}" "${USERNAME}" \
 && useradd -o --uid "${USER_UID}" --gid "${USER_GID}" -m -s /bin/bash "${USERNAME}"
# Windows drive mounts can make the checkout and its dependencies appear owned by another user.
# Git refuses them for dubious ownership, so `nim depsSync` stops.
RUN git config --system --add safe.directory '*'
USER ${USERNAME}
