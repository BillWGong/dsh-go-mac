#!/usr/bin/env bash
# 生成 macOS 本机引擎运行时包，供 DSH Go 的 Mac 版内置。
#
# 和 Android 版 runtime/build-runtime.sh 的差别：这里不需要 PRoot / Ubuntu rootfs。
# macOS 上直接用官方 Node 跑 DSH 的 npm 依赖树，所以运行时 = Node + DSH + pnpm
# + dsh-go-bridge，总大小比 Linux rootfs 小，启动也快得多。
#
#   bash runtime/build-runtime-macos.sh              # 当前机器架构，输出到 app/assets/runtime-macos/
#   ARCH=x64 bash runtime/build-runtime-macos.sh     # 指定目标架构（arm64 / x64）
#   OUT=/path bash runtime/build-runtime-macos.sh    # 输出到别处
#   bash runtime/build-runtime-macos.sh --clean      # 丢掉缓存重新下载
#
# 产物：
#   app/assets/runtime-macos/runtime-<arch>.tar.xz   （顶层目录 runtime/）
#   app/assets/runtime-macos/manifest.json           （版本、abi、sha256、启动 argv）
#
# 缓存：runtime/.cache/macos/（Node 发行版、npm ci 出来的依赖树），按架构分开存放，可重复使用。
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
CACHE="$HERE/.cache/macos"
WORK="$HERE/.work/macos"
OUT="${OUT:-$ROOT/app/assets/runtime-macos}"
STAGE="$WORK/stage"

DSH_VERSION="${DSH_VERSION:-0.3.0-rc.2}"
NODE_VERSION="${NODE_VERSION:-24.22.3}"
PNPM_VERSION="${PNPM_VERSION:-11.28.5}"
# 运行时内容（DSH 版本、bridge、依赖树）变了就必须换标识，不能复用旧的 macos-r8。
RUNTIME_VERSION="${RUNTIME_VERSION:-macos-r9}"
# 目标架构：不能依赖构建机的 uname 输出（Intel 运行时可从 Apple Silicon 交叉构建）。
ARCH="${ARCH:-$(uname -m)}"

clean=0
for arg in "$@"; do
  case "$arg" in
    --clean) clean=1 ;;
    -h | --help) sed -n '2,21p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "build-runtime-macos: unknown argument $arg" >&2; exit 2 ;;
  esac
done

case "$ARCH" in
  arm64 | x64) ;;
  *) echo "build-runtime-macos: 不支持的架构 ${ARCH}（只支持 arm64 / x64）" >&2; exit 2 ;;
esac
PLATFORM="darwin-$ARCH"
HOST_ARCH="$(uname -m)"
CROSS=0
[[ "$ARCH" != "$HOST_ARCH" ]] && CROSS=1

command -v node >/dev/null || { echo "build-runtime-macos: 需要 node（只用它跑 npm ci）" >&2; exit 1; }
command -v npm >/dev/null || { echo "build-runtime-macos: 需要 npm" >&2; exit 1; }
# 用哪个 npm：目标架构与本机一致时用运行时自带的 npm；交叉构建时用本机 npm，
# 并显式指定目标平台（npm 按本机平台挑可选原生依赖，不指定就会缺 darwin-x64 的 .node）。
if ((CROSS)); then
  NPM_BIN="$(command -v npm)"
  NPM_PLATFORM_ARGS="--os=darwin --cpu=$ARCH"
else
  NPM_BIN=""
  NPM_PLATFORM_ARGS=""
fi

mkdir -p "$CACHE" "$WORK" "$OUT"
if ((clean)); then
  rm -rf "$CACHE" "$WORK"
  mkdir -p "$CACHE" "$WORK"
fi

say() { printf '\n== %s\n' "$*"; }

# ---------------------------------------------------------------------------
# 1. Node（目标架构的官方发行版）

NODE_DIR="$CACHE/node-$ARCH"
# 旧缓存里 arm64 在 $CACHE/node：链接过来，不重复下载。
if [[ "$ARCH" == arm64 && ! -x "$NODE_DIR/bin/node" && -x "$CACHE/node/bin/node" ]]; then
  ln -sfn "$CACHE/node" "$NODE_DIR"
fi
if [[ ! -x "$NODE_DIR/bin/node" ]]; then
  say "下载 Node $NODE_VERSION ($PLATFORM)"
  tar="$CACHE/node-v$NODE_VERSION-$PLATFORM.tar.gz"
  if [[ ! -f "$tar" ]]; then
    # 先国内镜像，再官方；两者内容相同。
    for url in \
      "https://npmmirror.com/mirrors/node/v$NODE_VERSION/node-v$NODE_VERSION-$PLATFORM.tar.gz" \
      "https://nodejs.org/dist/v$NODE_VERSION/node-v$NODE_VERSION-$PLATFORM.tar.gz"; do
      if curl -fL --retry 2 -o "$tar.part" "$url"; then mv "$tar.part" "$tar"; break; fi
    done
    [[ -f "$tar" ]] || { echo "下载 Node 失败" >&2; exit 1; }
  fi
  tmp="$CACHE/node-$ARCH.tmp"
  rm -rf "$tmp" && mkdir -p "$tmp"
  tar -xzf "$tar" -C "$tmp" --strip-components=1
  rm -rf "$NODE_DIR" && mv "$tmp" "$NODE_DIR"
fi
if ((CROSS)); then
  # 交叉构建时本机无法执行目标架构的 node：核对二进制架构与版本头文件。
  expect_file="${ARCH/x64/x86_64}"
  file -b "$NODE_DIR/bin/node" | grep -q "Mach-O 64-bit executable $expect_file" || {
    echo "Node 二进制架构不是 ${ARCH}：$(file -b "$NODE_DIR/bin/node")" >&2
    exit 1
  }
  node_major="${NODE_VERSION%%.*}"
  node_rest="${NODE_VERSION#*.}"
  node_minor="${node_rest%%.*}"
  node_patch="${node_rest##*.}"
  ver_header="$NODE_DIR/include/node/node_version.h"
  grep -q "^#define NODE_MAJOR_VERSION $node_major$" "$ver_header" &&
    grep -q "^#define NODE_MINOR_VERSION $node_minor$" "$ver_header" &&
    grep -q "^#define NODE_PATCH_VERSION $node_patch$" "$ver_header" || {
    echo "Node 版本不是 ${NODE_VERSION}（${ver_header}）" >&2
    exit 1
  }
else
  "$NODE_DIR/bin/node" --version
fi
NPM_BIN="${NPM_BIN:-$NODE_DIR/bin/npm}"

# ---------------------------------------------------------------------------
# 2. DSH 依赖树（npm ci，锁文件固定在 runtime/locks/）

DSH_DIR="$CACHE/dsh-$DSH_VERSION-$ARCH"
# 旧缓存里 arm64 在 $CACHE/dsh-$DSH_VERSION：链接过来，不重复安装。
if [[ "$ARCH" == arm64 && ! -d "$DSH_DIR/node_modules/@deepseek-ai/dsh" && -d "$CACHE/dsh-$DSH_VERSION/node_modules/@deepseek-ai/dsh" ]]; then
  ln -sfn "$CACHE/dsh-$DSH_VERSION" "$DSH_DIR"
fi
lock_dir="$HERE/locks/dsh-$DSH_VERSION-macos"
[[ -d "$lock_dir" ]] || lock_dir="$HERE/locks/dsh-$DSH_VERSION"
[[ -d "$lock_dir" ]] || { echo "缺少 DSH ${DSH_VERSION} 的锁文件：$lock_dir" >&2; exit 1; }
if [[ ! -d "$DSH_DIR/node_modules/@deepseek-ai/dsh" ]]; then
  say "安装 DSH ${DSH_VERSION}（npm ci，${PLATFORM}）"
  rm -rf "$DSH_DIR"
  mkdir -p "$DSH_DIR"
  cp "$lock_dir/package.json" "$lock_dir/package-lock.json" "$DSH_DIR/"
  # bash 3.2 treats an empty array expansion as unbound under set -u: plain words.
  # shellcheck disable=SC2086
  if ((CROSS)); then
    # 交叉构建时 install 脚本会用本机架构的 node 跑（例如 koffi 找不到本机预编译包就
    # 尝试源码编译并失败）：跳过脚本，只装包。原生模块都来自目标架构的可选包，无需构建；
    # 安装后恢复 spawn-helper 的可执行位。
    (cd "$DSH_DIR" && HOME="$CACHE/home" "$NPM_BIN" ci --ignore-scripts --no-audit --no-fund --loglevel=error $NPM_PLATFORM_ARGS)
    chmod +x "$DSH_DIR/node_modules/node-pty/prebuilds/$PLATFORM/spawn-helper" 2>/dev/null || true
  else
    (cd "$DSH_DIR" && HOME="$CACHE/home" "$NPM_BIN" ci --no-audit --no-fund --loglevel=error $NPM_PLATFORM_ARGS)
  fi
fi
# 目标架构的原生依赖必须齐全：缺任何一个都不允许产出「能装但跑不起来」的运行时。
for rel in \
  "@koromix/koffi-$PLATFORM" \
  "@img/sharp-$PLATFORM" \
  "@vscode/ripgrep-$PLATFORM" \
  "node-addon-require-builtin-$PLATFORM" \
  "sherpa-onnx-$PLATFORM" \
  "@deepseek-ai/libreoffice-kit-$PLATFORM" \
  "@deepseek-ai/node-addon-system-$PLATFORM" \
  "node-pty/prebuilds/$PLATFORM/pty.node" \
  "@deepseek-ai/dsh-cua-macos/native/bin/$PLATFORM/current.json"; do
  [[ -e "$DSH_DIR/node_modules/$rel" ]] || { echo "缺少 $PLATFORM 原生依赖：$rel" >&2; exit 1; }
done
installed_dsh="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$DSH_DIR/node_modules/@deepseek-ai/dsh/package.json")"
[[ "$installed_dsh" == "$DSH_VERSION" ]] || { echo "DSH 版本不符：$installed_dsh != $DSH_VERSION" >&2; exit 1; }

# ---------------------------------------------------------------------------
# 3. pnpm（插件安装用）

if [[ ! -x "$NODE_DIR/bin/pnpm" ]]; then
  say "安装 pnpm $PNPM_VERSION"
  # shellcheck disable=SC2086
  HOME="$CACHE/home" "$NPM_BIN" install -g "pnpm@$PNPM_VERSION" --prefix "$NODE_DIR" \
    --no-audit --no-fund --loglevel=error $NPM_PLATFORM_ARGS
fi

# ---------------------------------------------------------------------------
# 4. 组装

say "组装运行时"
rm -rf "$STAGE"
mkdir -p "$STAGE/runtime/node" "$STAGE/runtime/dsh"
# $NODE_DIR / $DSH_DIR 可能是指向共享缓存的符号链接：拷贝内容而不是链接本身，
# 否则归档里只有一个悬空链接，App 安装后会缺少 Node。
cp -R "$NODE_DIR/." "$STAGE/runtime/node/"
cp -R "$DSH_DIR/." "$STAGE/runtime/dsh/"
[[ -x "$STAGE/runtime/node/bin/node" ]] || { echo "运行时组装失败：缺少 node/bin/node" >&2; exit 1; }
[[ -f "$STAGE/runtime/dsh/node_modules/@deepseek-ai/dsh/lib/bin.js" ]] || { echo "运行时组装失败：缺少 DSH 入口" >&2; exit 1; }
# bridge 的 PDF 文本提取依赖（pdfjs-dist）有自己的锁文件；按上游 bridge_dependencies.py
# 只装并拷贝运行时实际用到的子集（含许可证）。
say "安装 bridge 与锁定依赖"
bridge_prefix="$WORK/bridge-prefix"
rm -rf "$bridge_prefix" "$STAGE/runtime/bridge"
mkdir -p "$bridge_prefix"
cp "$HERE/bridge/dsh-go-bridge/package.json" "$HERE/bridge/dsh-go-bridge/package-lock.json" "$bridge_prefix/"
(cd "$bridge_prefix" && HOME="$CACHE/home" "$NPM_BIN" ci --ignore-scripts --omit=optional --no-audit --no-fund --loglevel=error)
python3 -I "$HERE/lib/bridge_dependencies.py" --prefix "$bridge_prefix" --out "$STAGE/runtime/bridge"
mkdir -p "$STAGE/runtime/etc/dsh-app" "$STAGE/runtime/home/.dsh" "$STAGE/runtime/tmp"
chmod 700 "$STAGE/runtime/home" "$STAGE/runtime/home/.dsh"

say "应用 dsh 补丁"
# Use the same pinned, strict patch chain as the Android runtime. Plain `patch`
# can fuzz a hunk into the wrong context and silently break the next patch.
python3 -I "$HERE/lib/rtbuild.py" patch-dsh \
  --prefix "$STAGE/runtime/dsh" --dsh-version "$DSH_VERSION" --target android --patches "$HERE/patches"

say "裁剪开发元数据与其它架构预编译"
# 与上游 rtbuild.py 的 PRUNE_DEV_METADATA / TS_SOURCE_DIRS / foreign-prebuild 同口径：
# source map、类型声明、只在构建期用的 TS 源码、非目标架构（$PLATFORM）的预编译二进制都不进运行时。
# 许可证、README 与运行期资源保持不动。
python3 -I - "$STAGE/runtime" "$PLATFORM" <<'PY'
import os, shutil, sys

root = sys.argv[1]
platform = sys.argv[2]
nm = os.path.join(root, "dsh", "node_modules")
removed = 0

def size_of(path):
    if os.path.isfile(path):
        return os.path.getsize(path)
    return sum(os.path.getsize(os.path.join(dp, f)) for dp, _, fs in os.walk(path) for f in fs)

for dirpath, _, filenames in os.walk(nm):
    for fn in filenames:
        if fn.endswith((".map", ".d.ts", ".d.mts", ".d.cts")):
            p = os.path.join(dirpath, fn)
            try:
                removed += os.path.getsize(p)
                os.remove(p)
            except OSError:
                pass

for rel in ("openai/src", "@anthropic-ai/sdk/src", "@js-temporal/polyfill/lib", "minisearch/src"):
    p = os.path.join(nm, rel)
    if os.path.isdir(p):
        removed += size_of(p)
        shutil.rmtree(p)

for rel in ("node-pty/prebuilds", "@deepseek-ai/libreoffice-kit/frame-forwarding/prebuilds"):
    p = os.path.join(nm, rel)
    if os.path.isdir(p):
        for name in os.listdir(p):
            if name != platform:
                target = os.path.join(p, name)
                removed += size_of(target)
                if os.path.isdir(target):
                    shutil.rmtree(target)
                else:
                    os.remove(target)

print(f"pruned {removed / 1048576:.1f} MiB")
PY

cat >"$STAGE/runtime/etc/dsh-app/runtime.json" <<EOF
{
  "runtimeVersion": "$RUNTIME_VERSION",
  "abi": "$ARCH",
  "platform": "$PLATFORM",
  "dshVersion": "$DSH_VERSION",
  "nodeVersion": "$NODE_VERSION",
  "pnpmVersion": "$PNPM_VERSION",
  "bridgeVersion": "$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$HERE/bridge/dsh-go-bridge/package.json")"
}
EOF

say "打包（xz）"
archive="runtime-$ARCH.tar.xz"
rm -f "$OUT/$archive"
# xz 比 gzip 小得多（Node + DSH 依赖树以 JS/文本为主），DMG 里已压缩的
# 归档也不会再被 UDZO 压小；系统自带的 bsdtar 直接支持解压 .tar.xz。
tar --no-xattrs -cJf "$OUT/$archive" -C "$STAGE" runtime
bytes=$(stat -f%z "$OUT/$archive")
sha=$(shasum -a 256 "$OUT/$archive" | cut -d' ' -f1)
unpacked=$(du -sk "$STAGE/runtime" | cut -f1)

# ---------------------------------------------------------------------------
# 5. manifest.json

say "写 manifest"
python3 - "$OUT" "$archive" "$bytes" "$sha" "$((unpacked * 1024))" "$DSH_VERSION" "$NODE_VERSION" "$RUNTIME_VERSION" "$ARCH" "$PLATFORM" <<'PY'
import json, os, sys
out, archive, size, sha, unpacked, dsh, node, runtime_version, abi, platform = sys.argv[1:11]
manifest = {
    "runtimeVersion": runtime_version,
    "abi": abi,
    "platform": platform,
    "archive": f"assets/runtime-macos/{archive}",
    "archiveBytes": int(size),
    "archiveSha256": sha,
    "uncompressedBytes": int(unpacked),
    "dshVersion": dsh,
    "nodeVersion": node,
    "launch": {
        "argv": [
            "{RUNTIME}/node/bin/node",
            "{RUNTIME}/dsh/node_modules/@deepseek-ai/dsh/lib/bin.js",
            "{DSH_PROFILE_ARGS}",
            "--host", "127.0.0.1",
            "--port", "{PORT}",
            "--no-open",
        ],
        "env": {},
        "profile": "web",
        "patch": "{RUNTIME}/etc/dsh-app/dsh-web.patch.yml",
        "tokenLine": {
            "regex": "^dsh web: (http://127\\.0\\.0\\.1:[0-9]+/)\\?token=([A-Za-z0-9_-]+)",
        },
    },
}
with open(os.path.join(out, "manifest.json"), "w") as f:
    json.dump(manifest, f, indent=2)
    f.write("\n")
print(json.dumps({k: manifest[k] for k in ("runtimeVersion", "abi", "platform", "archiveBytes", "dshVersion", "nodeVersion")}, indent=2))
PY

say "校验 manifest"
python3 - "$OUT/manifest.json" "$DSH_VERSION" "$RUNTIME_VERSION" "$ARCH" "$PLATFORM" <<'PY'
import json, os, sys
path, expected, runtime_version, abi, platform = sys.argv[1:6]
manifest = json.load(open(path))
assert manifest["runtimeVersion"] == runtime_version, (manifest["runtimeVersion"], runtime_version)
assert manifest["dshVersion"] == expected, (manifest["dshVersion"], expected)
assert manifest["abi"] == abi, (manifest["abi"], abi)
assert manifest["platform"] == platform, (manifest["platform"], platform)
archive = os.path.join(os.path.dirname(path), os.path.basename(manifest["archive"]))
assert os.path.isfile(archive), archive
print(f"manifest ok: {manifest['runtimeVersion']} / {manifest['platform']} / DSH {manifest['dshVersion']}")
PY

say "完成：$OUT/${archive}（$((bytes / 1048576)) MiB，解包 $((unpacked / 1024)) MiB）"
