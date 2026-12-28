#!/usr/bin/env bash
# 自构建 sing-box libbox.aar 并放入 android/app/libs/。
# 渠道结论与理由见 docs/kernel-integration.md 第 1 节：
# 官方不分发 AAR，CI 从锁定 tag 用 SagerNet gomobile 自构建。
# 前置：Go（版本以 sing-box go.mod 为准）、JDK 17、Android SDK/NDK r28。
# 环境变量：
#   SING_BOX_VERSION  锁定 tag，默认 v1.14.11（与工作流 env 对齐）
#   LIBBOX_WORK_DIR   源码克隆目录，默认 build/libbox-src
#   ANDROID_NDK_HOME / ANDROID_HOME  显式指定，避免 runner 预置值覆盖锁定版本
set -euo pipefail

SING_BOX_VERSION="${SING_BOX_VERSION:-v1.14.11}"
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIBS_DIR="${PROJECT_ROOT}/android/app/libs"
WORK_DIR="${LIBBOX_WORK_DIR:-${PROJECT_ROOT}/build/libbox-src}"

mkdir -p "${LIBS_DIR}" "${WORK_DIR}"

# 工具链版本显式打印，构建日志即校验锚点（见 docs/kernel-integration.md）。
echo "== toolchain =="
go version
java -version 2>&1 | head -1
echo "JAVA_HOME=${JAVA_HOME:-<unset>}"
echo "ANDROID_HOME=${ANDROID_HOME:-<unset>}"
echo "ANDROID_NDK_HOME=${ANDROID_NDK_HOME:-<unset>}"
if [ -n "${ANDROID_NDK_HOME:-}" ] && [ -f "${ANDROID_NDK_HOME}/source.properties" ]; then
  grep -E '^Pkg.Revision' "${ANDROID_NDK_HOME}/source.properties" || true
fi
# Go 版本以 go.mod 为准，禁止 GOTOOLCHAIN 自动下载其它版本覆盖。
export GOTOOLCHAIN=local

if [ ! -d "${WORK_DIR}/sing-box/.git" ]; then
  git clone --depth 1 --branch "${SING_BOX_VERSION}" \
    https://github.com/SagerNet/sing-box.git "${WORK_DIR}/sing-box"
fi

cd "${WORK_DIR}/sing-box"
echo "sing-box ${SING_BOX_VERSION} @ $(git rev-parse HEAD)"
grep -E '^go ' go.mod || true

# gomobile/gobind 版本由上游 Makefile 锁定，不要用 x/mobile 原版替代。
make lib_install
# 只构建 arm64 单 ABI（出包 ABI 一致，显著缩短 gomobile 全量构建）：
# build_libbox 的 -platform 透传给 gomobile bind -target。
# build tags 由 cmd/internal/build_libbox 的 sharedTags 决定，不手写。
# 注意：上游仍会连带产出 libbox-legacy.aar（minSdk 21 变体），SkyLane 不用，删掉。
go run ./cmd/internal/build_libbox -target android -platform android/arm64
rm -f libbox-legacy.aar

cp -f libbox.aar "${LIBS_DIR}/libbox.aar"
echo "libbox.aar SHA-256:"
sha256sum "${LIBS_DIR}/libbox.aar" || shasum -a 256 "${LIBS_DIR}/libbox.aar"
ls -lh "${LIBS_DIR}/libbox.aar"
# 供 CI Step Summary / 后续步骤读取（本地运行时无此变量则跳过）。
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "libbox_sha256=$(sha256sum "${LIBS_DIR}/libbox.aar" | awk '{print $1}')" >> "${GITHUB_OUTPUT}"
  echo "sing_box_commit=$(git rev-parse HEAD)" >> "${GITHUB_OUTPUT}"
fi
