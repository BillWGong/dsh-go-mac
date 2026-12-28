#!/usr/bin/env bash
# 生成 macOS（Apple Silicon）本机引擎运行时包，供 DSH Go 的 Mac 版内置。
#
# 和 Android 版 runtime/build-runtime.sh 的差别：这里不需要 PRoot / Ubuntu rootfs。
# macOS 上直接用官方 Node darwin-arm64 跑 DSH 的 npm 依赖树，所以运行时 = Node + DSH + pnpm
# + dsh-go-bridge，总大小比 Linux rootfs 小，启动也快得多。
#
#   bash runtime/build-runtime-macos.sh              # arm64，输出到 app/assets/runtime-macos/
#   OUT=/path bash runtime/build-runtime-macos.sh    # 输出到别处
#   bash runtime/build-runtime-macos.sh --clean      # 丢掉缓存重新下载
#
# 产物：
#   app/assets/runtime-macos/runtime-arm64.tar.xz    （顶层目录 runtime/）
#   app/assets/runtime-macos/manifest.json           （版本、sha256、启动 argv）
#
# 缓存：runtime/.cache/macos/（Node 发行版、npm ci 出来的依赖树），可重复使用。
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

clean=0
for arg in "$@"; do
  case "$arg" in
    --clean) clean=1 ;;
    -h | --help) sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "build-runtime-macos: unknown argument $arg" >&2; exit 2 ;;
  esac
done

if [[ $(uname -m) != arm64 ]]; then
  echo "build-runtime-macos: 需要 Apple Silicon（当前 $(uname -m)）；Intel Mac 请把 NODE_ARCH 改成 x64 并自行验证。" >&2
  exit 1
fi

command -v node >/dev/null || { echo "build-runtime-macos: 需要 node（只用它跑 npm ci）" >&2; exit 1; }
command -v npm >/dev/null || { echo "build-runtime-macos: 需要 npm" >&2; exit 1; }

mkdir -p "$CACHE" "$WORK" "$OUT"
if ((clean)); then
  rm -rf "$CACHE" "$WORK"
  mkdir -p "$CACHE" "$WORK"
fi

say() { printf '\n== %s\n' "$*"; }

# ---------------------------------------------------------------------------
# 1. Node darwin-arm64

NODE_DIR="$CACHE/node"
if [[ ! -x "$NODE_DIR/bin/node" ]]; then
  say "下载 Node $NODE_VERSION (darwin-arm64)"
  tar="$CACHE/node-v$NODE_VERSION-darwin-arm64.tar.gz"
  if [[ ! -f "$tar" ]]; then
    # 先国内镜像，再官方；两者内容相同。
    for url in \
      "https://npmmirror.com/mirrors/node/v$NODE_VERSION/node-v$NODE_VERSION-darwin-arm64.tar.gz" \
      "https://nodejs.org/dist/v$NODE_VERSION/node-v$NODE_VERSION-darwin-arm64.tar.gz"; do
      if curl -fL --retry 2 -o "$tar.part" "$url"; then mv "$tar.part" "$tar"; break; fi
    done
    [[ -f "$tar" ]] || { echo "下载 Node 失败" >&2; exit 1; }
  fi
  tmp="$CACHE/node.tmp"
  rm -rf "$tmp" && mkdir -p "$tmp"
  tar -xzf "$tar" -C "$tmp" --strip-components=1
  rm -rf "$NODE_DIR" && mv "$tmp" "$NODE_DIR"
fi
"$NODE_DIR/bin/node" --version

# ---------------------------------------------------------------------------
# 2. DSH 依赖树（npm ci，锁文件固定在 runtime/locks/）

DSH_DIR="$CACHE/dsh-$DSH_VERSION"
lock_dir="$HERE/locks/dsh-$DSH_VERSION-macos"
[[ -d "$lock_dir" ]] || lock_dir="$HERE/locks/dsh-$DSH_VERSION"
[[ -d "$lock_dir" ]] || { echo "缺少 DSH ${DSH_VERSION} 的锁文件：$lock_dir" >&2; exit 1; }
if [[ ! -d "$DSH_DIR/node_modules/@deepseek-ai/dsh" ]]; then
  say "安装 DSH ${DSH_VERSION}（npm ci）"
  rm -rf "$DSH_DIR"
  mkdir -p "$DSH_DIR"
  cp "$lock_dir/package.json" "$lock_dir/package-lock.json" "$DSH_DIR/"
  (cd "$DSH_DIR" && HOME="$CACHE/home" "$NODE_DIR/bin/npm" ci --no-audit --no-fund --loglevel=error)
fi
installed_dsh="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$DSH_DIR/node_modules/@deepseek-ai/dsh/package.json")"
[[ "$installed_dsh" == "$DSH_VERSION" ]] || { echo "DSH 版本不符：$installed_dsh != $DSH_VERSION" >&2; exit 1; }

# ---------------------------------------------------------------------------
# 3. pnpm（插件安装用）

if [[ ! -x "$NODE_DIR/bin/pnpm" ]]; then
  say "安装 pnpm $PNPM_VERSION"
  HOME="$CACHE/home" "$NODE_DIR/bin/npm" install -g "pnpm@$PNPM_VERSION" --prefix "$NODE_DIR" \
    --no-audit --no-fund --loglevel=error
fi

# ---------------------------------------------------------------------------
# 4. 组装

say "组装运行时"
rm -rf "$STAGE"
mkdir -p "$STAGE/runtime"
cp -R "$NODE_DIR" "$STAGE/runtime/node"
cp -R "$DSH_DIR" "$STAGE/runtime/dsh"
# bridge 的 PDF 文本提取依赖（pdfjs-dist）有自己的锁文件；按上游 bridge_dependencies.py
# 只装并拷贝运行时实际用到的子集（含许可证）。
say "安装 bridge 与锁定依赖"
bridge_prefix="$WORK/bridge-prefix"
rm -rf "$bridge_prefix" "$STAGE/runtime/bridge"
mkdir -p "$bridge_prefix"
cp "$HERE/bridge/dsh-go-bridge/package.json" "$HERE/bridge/dsh-go-bridge/package-lock.json" "$bridge_prefix/"
(cd "$bridge_prefix" && HOME="$CACHE/home" "$NODE_DIR/bin/npm" ci --ignore-scripts --omit=optional --no-audit --no-fund --loglevel=error)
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
# source map、类型声明、只在构建期用的 TS 源码、非 darwin-arm64 的预编译二进制都不进运行时。
# 许可证、README 与运行期资源保持不动。
python3 -I - "$STAGE/runtime" <<'PY'
import os, shutil, sys

root = sys.argv[1]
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
            if name != "darwin-arm64":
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
  "platform": "darwin-arm64",
  "dshVersion": "$DSH_VERSION",
  "nodeVersion": "$NODE_VERSION",
  "pnpmVersion": "$PNPM_VERSION",
  "bridgeVersion": "$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$HERE/bridge/dsh-go-bridge/package.json")"
}
EOF

say "打包（xz）"
archive="runtime-arm64.tar.xz"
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
python3 - "$OUT" "$archive" "$bytes" "$sha" "$((unpacked * 1024))" "$DSH_VERSION" "$NODE_VERSION" "$RUNTIME_VERSION" <<'PY'
import json, os, sys
out, archive, size, sha, unpacked, dsh, node, runtime_version = sys.argv[1:9]
manifest = {
    "runtimeVersion": runtime_version,
    "abi": "arm64",
    "platform": "darwin-arm64",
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
print(json.dumps({k: manifest[k] for k in ("runtimeVersion", "archiveBytes", "dshVersion", "nodeVersion")}, indent=2))
PY

say "校验 manifest"
python3 - "$OUT/manifest.json" "$DSH_VERSION" "$RUNTIME_VERSION" <<'PY'
import json, os, sys
path, expected, runtime_version = sys.argv[1:4]
manifest = json.load(open(path))
assert manifest["runtimeVersion"] == runtime_version, (manifest["runtimeVersion"], runtime_version)
assert manifest["dshVersion"] == expected, (manifest["dshVersion"], expected)
archive = os.path.join(os.path.dirname(path), os.path.basename(manifest["archive"]))
assert os.path.isfile(archive), archive
print(f"manifest ok: {manifest['runtimeVersion']} / DSH {manifest['dshVersion']}")
PY

say "完成：$OUT/${archive}（$((bytes / 1048576)) MiB，解包 $((unpacked / 1024)) MiB）"
