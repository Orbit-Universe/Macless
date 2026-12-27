# rnios-android: runs lib/android-build.sh for bin/build-apk-remote on the build server (docs/REMOTE-BUILD.md).
# The Android SDK, Gradle caches, Node (~/.iosbuild/node) and the apps live in the bind-mounted home folder shared
# with rnios-builder, so this image only carries the JDK and a few tools. Use the same user as rnios-builder:
#   docker build -t rnios-android -f rnios-android.Dockerfile \
#     --build-arg USER_NAME="$(whoami)" --build-arg USER_UID="$(id -u)" .
FROM ubuntu:24.04
ARG USER_NAME
ARG USER_UID=1000
RUN test -n "$USER_NAME" || { echo "pass --build-arg USER_NAME=<your WSL user name>" >&2; exit 1; }
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    openjdk-17-jdk-headless libatomic1 ccache unzip zip curl git rsync jq python3 file procps ca-certificates \
  && rm -rf /var/lib/apt/lists/*
RUN userdel -r ubuntu 2>/dev/null; useradd -u "$USER_UID" -m -s /bin/bash "$USER_NAME"
USER $USER_NAME
WORKDIR /home/$USER_NAME
