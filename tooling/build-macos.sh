#!/usr/bin/env bash
# 构建 macOS 版 DSH Go。
#
#   bash tooling/build-macos.sh                  # release .app（本机架构裁剪 + 显式签名）
#   bash tooling/build-macos.sh --arch x64       # 目标架构 arm64 / x64（默认本机架构）
#   bash tooling/build-macos.sh --dmg            # 再打一个 DMG
#   bash tooling/build-macos.sh --slim           # 不内置运行时归档（首次安装时按需下载）
#   bash tooling/build-macos.sh --debug          # debug 构建（不裁剪、不重签）
#
# 前置：
#   - 完整 Xcode（不是只有 Command Line Tools）：sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
#   - Flutter 3.47.x（PATH 里有 flutter，或 FLUTTER=/path/to/flutter）
#   - 首次构建会自动生成目标架构的 macOS 运行时（runtime/build-runtime-macos.sh，约 2–5 分钟）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/app"
mode=release
dmg=0
slim=0
host_arch="$(uname -m)"
arch=""
[[ "$host_arch" == arm64 ]] && arch=arm64 || arch=x64

while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug) mode=debug ;;
    --release) mode=release ;;
    --dmg) dmg=1 ;;
    --slim) slim=1 ;;
    --arch=*) arch="${1#--arch=}" ;;
    --arch)
      arch="${2:-}"
      [[ -n "$arch" ]] || { echo "build-macos: --arch 需要 arm64 或 x64" >&2; exit 2; }
      shift
      ;;
    -h | --help) sed -n '2,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' ;;
    *) echo "build-macos: 未知参数 $1" >&2; exit 2 ;;
  esac
  shift
done

case "$arch" in
  arm64) ditto_arch=arm64; lipo_arch=arm64 ;;
  x64) ditto_arch=x86_64; lipo_arch=x86_64 ;;
  *) echo "build-macos: 不支持的架构 ${arch}（只支持 arm64 / x64）" >&2; exit 2 ;;
esac

die() { echo "build-macos: $*" >&2; exit 1; }

# 1. Xcode：Flutter 的 macOS 目标用 xcodebuild，只有 Command Line Tools 不够。
#    装了 Xcode 但没 sudo xcode-select 切换时，用 DEVELOPER_DIR 指过去就行。
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if ! xcodebuild -version >/dev/null 2>&1; then
  echo "build-macos: xcodebuild 不可用（当前 $(xcode-select -p 2>/dev/null)）" >&2
  echo "  需要完整 Xcode：从 App Store 安装，然后任选其一：" >&2
  echo "    sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
  echo "    DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bash tooling/build-macos.sh" >&2
  echo "  首次安装后若提示需要组件/许可：sudo xcodebuild -runFirstLaunch && sudo xcodebuild -license accept" >&2
  exit 1
fi
echo "== Xcode $(xcodebuild -version | head -1)"

# 2. Flutter
if [[ -n "${FLUTTER:-}" ]]; then
  flutter="$FLUTTER"
elif command -v flutter >/dev/null; then
  flutter="$(command -v flutter)"
elif [[ -x "$ROOT/.tools/flutter/bin/flutter" ]]; then
  flutter="$ROOT/.tools/flutter/bin/flutter"
elif [[ -x "$ROOT/../.tools/flutter/bin/flutter" ]]; then
  flutter="$ROOT/../.tools/flutter/bin/flutter"
else
  die "找不到 flutter。装 Flutter 3.47.x，或用 FLUTTER=/path/to/flutter 指定"
fi

# 3. 运行时（首次，或版本/架构变了：缓存可能还是旧的 tar）
runtime_version="$(grep -m1 '^RUNTIME_VERSION=' "$ROOT/runtime/build-runtime-macos.sh" | sed -E 's/.*:-([^}]+)\}.*/\1/')"
manifest="$APP/assets/runtime-macos/manifest.json"
manifest_field() { python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get(sys.argv[2],""))' "$manifest" "$1" 2>/dev/null || true; }
manifest_version="$(manifest_field runtimeVersion)"
manifest_abi="$(manifest_field abi)"
archive_name="$(python3 -c 'import json,os,sys;print(os.path.basename(json.load(open(sys.argv[1])).get("archive","")))' "$manifest" 2>/dev/null || true)"
if [[ -z "$archive_name" || ! -f "$APP/assets/runtime-macos/$archive_name" || ! -f "$manifest" || "$manifest_version" != "$runtime_version" || "$manifest_abi" != "$arch" ]]; then
  echo "== 生成引擎运行时（${arch}，版本 ${runtime_version:-?}，约 2–5 分钟）"
  rm -f "$APP/assets/runtime-macos"/runtime-arm64.tar.* "$APP/assets/runtime-macos"/runtime-x64.tar.* "$manifest"
  ARCH="$arch" bash "$ROOT/runtime/build-runtime-macos.sh"
  manifest_version="$(manifest_field runtimeVersion)"
  archive_name="$(python3 -c 'import json,os,sys;print(os.path.basename(json.load(open(sys.argv[1])).get("archive","")))' "$manifest")"
fi

# 4. 构建
cd "$APP"
"$flutter" pub get
"$flutter" build macos "--$mode"

products="$APP/build/macos/Build/Products"
out="$products/Release/dsh_go.app"
[[ "$mode" == debug ]] && out="$products/Debug/dsh_go.app"
[[ -d "$out" ]] || die "构建完成但没找到 $out"

# 5. Release：按目标架构裁剪（去掉另一架构的冗余切片），显式重签。
#    Xcode 用 ad-hoc 身份签的 App 会被注入 get-task-allow；这里按 Release.entitlements 重签。
if [[ "$mode" == release ]]; then
  app="$products/Release-$arch/DSH Go Mac.app"
  rm -rf "$products/Release-$arch"
  mkdir -p "$products/Release-$arch"
  ditto --arch "$ditto_arch" "$out" "$app"
else
  app="$out"
fi

# 运行时要完整：manifest 必须在；完整版还要归档，精简版（--slim）去掉归档、首次安装时下载。
runtime_assets="$app/Contents/Frameworks/App.framework/Resources/flutter_assets/assets/runtime-macos"
[[ -f "$runtime_assets/manifest.json" ]] || die "运行时不完整：App 里缺少 manifest.json（先跑 runtime/build-runtime-macos.sh）"
# assets 目录里可能同时放着两个架构的归档：只保留目标架构的那一个。
for other in "$runtime_assets"/runtime-*.tar.*; do
  [[ -e "$other" ]] || continue
  [[ "$(basename "$other")" == "$archive_name" ]] || rm -f "$other"
done
if ((slim)); then
  rm -f "$runtime_assets"/runtime-arm64.tar.* "$runtime_assets"/runtime-x64.tar.*
else
  [[ -f "$runtime_assets/$archive_name" ]] || die "运行时不完整：App 里缺少 ${archive_name}（先跑 runtime/build-runtime-macos.sh，或加 --slim 构建按需下载版）"
fi

if [[ "$mode" == release ]]; then
  # 版本号：用户可见版本（2.4.1-rc.3）写进 DSHUserVersion；CFBundleShortVersionString
  # 只允许数字段（macOS 要求），用主版本 2.4.1；CFBundleVersion 是构建号 8。
  # Flutter 会把 2.4.1-rc.3 拍平成 2.4.1.3，旧版客户端因此无法比较 RC 与正式版。
  bundle_full="$(grep -m1 '^version:' "$APP/pubspec.yaml" | awk '{print $2}')"
  bundle_name="${bundle_full%%+*}"
  bundle_short="${bundle_name%%-*}"
  bundle_number="${bundle_full##*+}"
  [[ "$bundle_short" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || die "CFBundleShortVersionString 必须为数字段：$bundle_short"
  [[ "$bundle_number" =~ ^[0-9]+$ ]] || die "CFBundleVersion 必须为整数：$bundle_number"
  plist="$app/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $bundle_short" "$plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $bundle_number" "$plist"
  if /usr/libexec/PlistBuddy -c "Print :DSHUserVersion" "$plist" >/dev/null 2>&1; then
    /usr/libexec/PlistBuddy -c "Set :DSHUserVersion $bundle_name" "$plist"
  else
    /usr/libexec/PlistBuddy -c "Add :DSHUserVersion string $bundle_name" "$plist"
  fi
  echo "== 版本：${bundle_name}（CFBundleShortVersionString=${bundle_short}，CFBundleVersion=${bundle_number}）"

  # 每个 Mach-O 都必须是目标架构单架构。
  while IFS= read -r -d '' bin; do
    if file -b "$bin" | grep -q 'Mach-O'; then
      archs="$(lipo -archs "$bin" 2>/dev/null || true)"
      [[ "$archs" == "$lipo_arch" ]] || die "$bin 的架构是 [$archs]，应为 $lipo_arch-only"
    fi
  done < <(find "$app" -type f -print0)

  sign_identity="${DSH_MAC_IDENTITY:--}"
  sign_args=(--force --sign "$sign_identity")
  # Developer ID 才加 hardened runtime（ad-hoc 没有团队标识，开了会拒签自己的框架）。
  if [[ "$sign_identity" == "Developer ID Application"* ]]; then
    sign_args+=(--options runtime --timestamp)
  fi
  while IFS= read -r -d '' part; do
    codesign "${sign_args[@]}" "$part"
  done < <(find "$app/Contents/Frameworks" -maxdepth 1 \( -name '*.dylib' -o -name '*.framework' \) -print0)
  codesign "${sign_args[@]}" --entitlements "$APP/macos/Runner/Release.entitlements" "$app"
  codesign --verify --strict --deep "$app" || die "签名校验失败：$app"
  echo "== 签名：${sign_identity}（$lipo_arch-only）"
fi

echo
echo "App: $app"
echo "运行：open \"$app\""

# 6. 可选 DMG
if ((dmg)); then
  version="$(grep -m1 '^version:' "$APP/pubspec.yaml" | awk '{print $2}' | cut -d+ -f1)"
  suffix=""; ((slim)) && suffix="-slim"
  target="$APP/build/macos/dsh-go-mac-$version-macos-$arch$suffix.dmg"
  rm -f "$target"
  stage="$(mktemp -d)"
  # Finder / 安装路径都用显示名，DMG 里也放「DSH Go Mac.app」：
  # 拖进 Applications 会直接覆盖旧版本，而不是并排多出一个 dsh_go.app。
  cp -R "$app" "$stage/DSH Go Mac.app"
  ln -s /Applications "$stage/Applications"
  codesign --verify --deep --strict "$stage/DSH Go Mac.app" || die "DMG 里的签名校验失败"
  hdiutil create -volname "DSH Go Mac" -srcfolder "$stage" -ov -format UDZO "$target" >/dev/null
  rm -rf "$stage"
  echo "DMG: $target"
fi
