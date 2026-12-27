# rnios-builder: runs `build-ipa --unsigned` for bin/build-ipa-remote on a Linux build server (docs/REMOTE-BUILD.md).
# The toolchain, the iOS SDK, the pipeline and the caches live in a bind-mounted home folder, so this image only carries
# the system packages setup.sh installs. It contains nothing from Apple.
#
# The user and home must match your WSL / Linux user, because paths into the toolchain (env.sh, gem wrappers) are baked in:
#   docker build -t rnios-builder -f rnios-builder.Dockerfile \
#     --build-arg USER_NAME="$(whoami)" --build-arg USER_UID="$(id -u)" .
FROM ubuntu:24.04
ARG USER_NAME
ARG USER_UID=1000
RUN test -n "$USER_NAME" || { echo "pass --build-arg USER_NAME=<your WSL user name>" >&2; exit 1; }
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    build-essential clang lld llvm cmake ninja-build unzip p7zip-full cpio curl git jq rsync file \
    python3 python3-pip libxml2-dev libssl-dev zlib1g-dev libbz2-dev liblzma-dev uuid-dev pkg-config \
    ruby-full libcurl4-openssl-dev libsqlite3-dev libncurses-dev libfuse2t64 \
    imagemagick gnupg2 libedit2 libpython3-dev libz3-dev libarchive-tools librsvg2-bin \
    ca-certificates zip util-linux procps sudo \
  && rm -rf /var/lib/apt/lists/*
RUN userdel -r ubuntu 2>/dev/null; useradd -u "$USER_UID" -m -s /bin/bash "$USER_NAME"
USER $USER_NAME
WORKDIR /home/$USER_NAME
