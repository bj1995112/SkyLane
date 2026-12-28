#!/usr/bin/env bash
# 自构建 sing-box libbox.aar 并放入 android/app/libs/。
# 渠道结论与理由见 docs/kernel-integration.md 第 1 节：
# 官方不分发 AAR，CI 从锁定 tag 用 SagerNet gomobile 自构建。
# 前置：Go（版本以 sing-box go.mod 为准）、JDK 17、Android SDK/NDK r28。
set -euo pipefail

SING_BOX_VERSION="${SING_BOX_VERSION:-v1.14.11}"
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIBS_DIR="${PROJECT_ROOT}/android/app/libs"
WORK_DIR="${LIBBOX_WORK_DIR:-${PROJECT_ROOT}/build/libbox-src}"

mkdir -p "${LIBS_DIR}" "${WORK_DIR}"

if [ ! -d "${WORK_DIR}/sing-box/.git" ]; then
  git clone --depth 1 --branch "${SING_BOX_VERSION}" \
    https://github.com/SagerNet/sing-box.git "${WORK_DIR}/sing-box"
fi

cd "${WORK_DIR}/sing-box"
echo "sing-box ${SING_BOX_VERSION} @ $(git rev-parse HEAD)"
go version
java -version

# gomobile/gobind 版本由上游 Makefile 锁定，不要用 x/mobile 原版替代。
make lib_install
# build tags 由 cmd/internal/build_libbox 的 sharedTags 决定，不手写。
# TODO(ci): 限制为 arm64 单 ABI 以缩短构建（核对 build_libbox 的
# 平台参数支持后再加），并按 SING_BOX_VERSION 做 Actions cache。
make lib_android

cp -f libbox.aar "${LIBS_DIR}/libbox.aar"
echo "libbox.aar SHA-256:"
sha256sum "${LIBS_DIR}/libbox.aar" || shasum -a 256 "${LIBS_DIR}/libbox.aar"
ls -lh "${LIBS_DIR}/libbox.aar"
