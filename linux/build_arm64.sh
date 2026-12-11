#!/bin/bash
# =============================================================================
# 植物大战僵尸杂交版 -> Linux ARM64 (linuxbsd) 组装脚本
#
# 思路：不碰私有 Godot 重建工程，全部用公开原料"换运行时"：
#   1. 上游 Linux x86_64 发布包 -> 原版 pck + 纯 IL 游戏程序集 + 依赖
#   2. Godot 4.7.2 mono 导出模板 -> linux_release.arm64 引擎
#   3. NuGet .NET 9.0.17 linux-arm64 runtime/host pack -> arm64 原生库
#
# 放到 fork 仓库的 linux/build_arm64.sh，或直接本地运行。
#
# 环境变量（可选）:
#   PVZ_TAG      上游版本标签，默认 v0.34
#   X64_ZIP      本地已有的 x86_64 包路径（避免重复下载）
#   GODOT_VER    Godot 版本，默认 4.7.2-stable
#   DOTNET_VER   .NET 运行时版本，默认 9.0.17（必须与游戏 runtimeconfig 一致）
#   OUT          输出目录，默认 ./build/linux-arm64
#   WORK         工作/缓存目录，默认 ./.arm64-work
# =============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TAG="${PVZ_TAG:-v0.34}"
X64_ZIP="${X64_ZIP:-$HERE/PvzHybrid-linux-x86_64-$TAG.zip}"
GODOT_VER="${GODOT_VER:-4.7.2-stable}"
DOTNET_VER="${DOTNET_VER:-9.0.17}"
# 规范化 tag：允许 4.7.2 与 4.7.2-stable 两种写法，避免拼出 -stable-stable
GODOT_TAG="$GODOT_VER"
case "$GODOT_TAG" in
  *-stable) ;;
  *) GODOT_TAG="${GODOT_TAG}-stable" ;;
esac
OUT="${OUT:-$HERE/build/linux-arm64}"
WORK="${WORK:-$HERE/.arm64-work}"
NUGET_BASE="${NUGET_BASE:-https://api.nuget.org/v3-flatcontainer}"

say() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m错误:\033[0m %s\n' "$*" >&2; exit 1; }

mkdir -p "$WORK" "$OUT"

# -----------------------------------------------------------------------------
# 0. 工具检查
# -----------------------------------------------------------------------------
for t in curl unzip python3 file tar; do
  command -v "$t" >/dev/null 2>&1 || die "缺少工具: $t"
done

# -----------------------------------------------------------------------------
# 1. 上游 Linux x86_64 发布包 -> pck + data 目录
# -----------------------------------------------------------------------------
if [ ! -f "$X64_ZIP" ]; then
  URL="https://github.com/liiilhhh02/pvz_trans/releases/download/$TAG/PvzHybrid-linux-x86_64-$TAG.zip"
  say "下载上游 x86_64 发布包: $URL"
  curl -fL --retry 3 -o "$X64_ZIP" "$URL" || die "下载失败，可手动下载后用 X64_ZIP 指定路径"
fi

X64_DIR="$WORK/x64"
if [ ! -d "$X64_DIR" ]; then
  say "解压 x86_64 包"
  mkdir -p "$X64_DIR"
  unzip -q "$X64_ZIP" -d "$X64_DIR"
fi

PCK="$(find "$X64_DIR" -maxdepth 2 -type f -name 'PvzHybrid.pck' | head -1)"
X64_DATA="$(find "$X64_DIR" -maxdepth 2 -type d -name 'data_PlantsVsZombies_linuxbsd_x86_64' | head -1)"
[ -n "$PCK" ] || die "包里找不到 PvzHybrid.pck"
[ -n "$X64_DATA" ] || die "包里找不到 data_PlantsVsZombies_linuxbsd_x86_64"
say "pck: $(du -h "$PCK" | cut -f1), data: $(du -sh "$X64_DATA" | cut -f1)"
say "上游 pck SHA256: $(sha256sum "$PCK" | awk '{print $1}') (大小 $(stat -c%s "$PCK" 2>/dev/null || wc -c < "$PCK"))"

# 从游戏自带 runtimeconfig 读出精确的 .NET 版本（不要用默认值猜，版本不符 hostfxr 报 0x80008096）
GAME_NET_VER="$(python3 - "$X64_DATA/PlantsVsZombies.runtimeconfig.json" <<'PY'
import json, sys
try:
    j = json.load(open(sys.argv[1], encoding='utf-8'))
    for f in j['runtimeOptions'].get('includedFrameworks', []):
        if f.get('name') == 'Microsoft.NETCore.App':
            print(f['version']); break
except Exception:
    pass
PY
)"
if [ -n "$GAME_NET_VER" ]; then
  say "游戏要求 .NET $GAME_NET_VER（runtimeconfig），覆盖默认值 $DOTNET_VER"
  DOTNET_VER="$GAME_NET_VER"
else
  say "无法从 runtimeconfig 读出 .NET 版本，沿用 $DOTNET_VER"
fi

# -----------------------------------------------------------------------------
# 2. Godot 4.7.2 mono 导出模板 -> linux_release.arm64
# -----------------------------------------------------------------------------
TPL="$WORK/linux_release.arm64"
if [ ! -f "$TPL" ]; then
  TPZ="$WORK/Godot_v${GODOT_TAG}_mono_export_templates.tpz"
  if [ ! -f "$TPZ" ]; then
    URL="https://github.com/godotengine/godot/releases/download/${GODOT_TAG}/Godot_v${GODOT_TAG}_mono_export_templates.tpz"
    say "下载 Godot mono 导出模板（约 1.2GB，只取 arm64 模板）"
    curl -fL --retry 3 -o "$TPZ" "$URL" || die "模板下载失败"
  fi
  say "提取 templates/linux_release.arm64"
  unzip -o -j -q "$TPZ" "templates/linux_release.arm64" -d "$WORK/tpl" \
    || die "tpz 里没有 templates/linux_release.arm64，请确认 Godot 版本"
  cp "$WORK/tpl/linux_release.arm64" "$TPL"
fi
chmod +x "$TPL"
file "$TPL" | grep -qi 'aarch64\|ARM aarch64' || die "Godot 模板不是 ARM64 架构: $(file "$TPL")"
say "Godot 引擎: $(file -b "$TPL")"

# -----------------------------------------------------------------------------
# 3. .NET 9 linux-arm64 runtime + host pack
# -----------------------------------------------------------------------------
RT_NUPKG="$WORK/microsoft.netcore.app.runtime.linux-arm64.$DOTNET_VER.nupkg"
HOST_NUPKG="$WORK/microsoft.netcore.app.host.linux-arm64.$DOTNET_VER.nupkg"
if [ ! -f "$RT_NUPKG" ]; then
  URL="$NUGET_BASE/microsoft.netcore.app.runtime.linux-arm64/$DOTNET_VER/microsoft.netcore.app.runtime.linux-arm64.$DOTNET_VER.nupkg"
  say "下载 .NET runtime pack: $URL"
  curl -fL --retry 3 -o "$RT_NUPKG" "$URL" || die "runtime pack 下载失败"
fi
if [ ! -f "$HOST_NUPKG" ]; then
  URL="$NUGET_BASE/microsoft.netcore.app.host.linux-arm64/$DOTNET_VER/microsoft.netcore.app.host.linux-arm64.$DOTNET_VER.nupkg"
  say "下载 .NET host pack: $URL"
  curl -fL --retry 3 -o "$HOST_NUPKG" "$URL" || die "host pack 下载失败"
fi

RT_DIR="$WORK/rt"; HOST_DIR="$WORK/host"
[ -d "$RT_DIR" ] || { mkdir -p "$RT_DIR"; unzip -q "$RT_NUPKG" -d "$RT_DIR"; }
[ -d "$HOST_DIR" ] || { mkdir -p "$HOST_DIR"; unzip -q "$HOST_NUPKG" -d "$HOST_DIR"; }

RT_LIB="$(find "$RT_DIR" -type d -path '*/lib/net9.0' | head -1)"
RT_NATIVE="$(find "$RT_DIR" -type d -path '*/runtimes/linux-arm64/native' | head -1)"
HOST_NATIVE="$(find "$HOST_DIR" -type d -path '*/runtimes/linux-arm64/native' | head -1)"
[ -n "$RT_LIB" ] || die "runtime pack 里找不到 lib/net9.0"
[ -n "$RT_NATIVE" ] || die "runtime pack 里找不到 runtimes/linux-arm64/native"
[ -n "$HOST_NATIVE" ] || die "host pack 里找不到 runtimes/linux-arm64/native"

# -----------------------------------------------------------------------------
# 4. 组装 data_PlantsVsZombies_linuxbsd_arm64
# -----------------------------------------------------------------------------
DATA_NAME="data_PlantsVsZombies_linuxbsd_arm64"
DATA_OUT="$OUT/$DATA_NAME"
rm -rf "$DATA_OUT"
mkdir -p "$DATA_OUT"

# 框架 DLL 名单（runtime pack 提供 arm64 版本，覆盖 x64 包里的纯 IL/R2R 版本）
find "$RT_LIB" -maxdepth 1 -type f -name '*.dll' -printf '%f\n' | sort -u > "$WORK/framework_dlls.txt"
say "框架 DLL: $(wc -l < "$WORK/framework_dlls.txt") 个（用 arm64 runtime pack 版本）"

# 从 x64 data 复制游戏文件：跳过 .so，框架 DLL 用 arm64 版覆盖
for f in "$X64_DATA"/*; do
  [ -f "$f" ] || continue
  name="$(basename "$f")"
  case "$name" in
    *.so) continue ;;
    *.dll)
      if grep -qx "$name" "$WORK/framework_dlls.txt"; then
        cp "$RT_LIB/$name" "$DATA_OUT/$name"
      else
        cp "$f" "$DATA_OUT/$name"
      fi
      ;;
    *)
      cp "$f" "$DATA_OUT/$name"
      ;;
  esac
done

# 用 arm64 runtime pack 的框架 DLL 全部覆盖（防止遗漏）
cp "$RT_LIB"/*.dll "$DATA_OUT/"

# arm64 原生库：runtime pack + host pack 的 .so 放到 data 目录根
# （Godot 从数据目录根找 libhostfxr.so，见 MIGRATION_NOTES 第 3 节）
find "$RT_NATIVE" -maxdepth 1 -type f -name '*.so' -exec cp {} "$DATA_OUT/" \;
find "$HOST_NATIVE" -maxdepth 1 -type f -name '*.so' -exec cp {} "$DATA_OUT/" \;

# hostfxr 兜底：某些版本 host pack 里叫 apphost，libhostfxr.so 在 runtime pack
[ -f "$DATA_OUT/libhostfxr.so" ] || die "data 目录缺 libhostfxr.so，检查 .NET pack 内容"

# deps.json: RID 从 linux-x64 改成 linux-arm64
python3 - "$DATA_OUT" <<'PY'
import pathlib, sys
d = pathlib.Path(sys.argv[1])
n = 0
for p in d.glob('*.deps.json'):
    s = p.read_text(encoding='utf-8')
    if 'linux-x64' in s:
        p.write_text(s.replace('linux-x64', 'linux-arm64'), encoding='utf-8')
        n += 1
print(f'  deps.json RID 改写: {n} 个')
PY

# 程序集 PE machine 补丁：CoreCLR 对带 RID machine 的程序集拒绝绑定，
# 必须把 PE machine 从 0x8664/0xaa64 改成 AnyCPU(0x14c)。只改 2 字节，不改 IL。
# 见 MIGRATION_NOTES 第 4 节（macOS 上同理，Linux arm64 CoreCLR 也要求）。
python3 - "$DATA_OUT/PlantsVsZombies.dll" <<'PY'
import sys, struct
p = sys.argv[1]
d = bytearray(open(p, 'rb').read())
pe = struct.unpack_from('<I', d, 0x3c)[0]
off = pe + 4
old = struct.unpack_from('<H', d, off)[0]
if old != 0x14c:
    struct.pack_into('<H', d, off, 0x14c)
    open(p, 'wb').write(d)
print(f'  PE machine 0x{old:04x} -> 0x14c (AnyCPU)')
PY

# 程序集校验：除 PE machine 2 字节外，必须与原版逐字节一致
python3 - "$DATA_OUT/PlantsVsZombies.dll" "$X64_DATA/PlantsVsZombies.dll" <<'PY'
import sys, struct
a = open(sys.argv[1], 'rb').read()
b = open(sys.argv[2], 'rb').read()
if len(a) != len(b):
    print(f'!! 程序集长度不一致: {len(a)} vs {len(b)}'); sys.exit(1)
pe = struct.unpack_from('<I', b, 0x3c)[0]
diffs = [i for i in range(len(a)) if a[i] != b[i]]
unexpected = [i for i in diffs if i not in (pe+4, pe+5)]
if unexpected:
    print(f'!! 除 machine 外还有 {len(unexpected)} 处差异，例如 {unexpected[:8]}'); sys.exit(1)
import hashlib
print(f'  程序集校验通过（仅 machine 2 字节不同），md5={hashlib.md5(b).hexdigest()}')
PY

# -----------------------------------------------------------------------------
# 5. 引擎 + pck + 打包
# -----------------------------------------------------------------------------
cp "$TPL" "$OUT/PvzHybrid.arm64"
cp "$PCK" "$OUT/PvzHybrid.pck"
chmod +x "$OUT/PvzHybrid.arm64"

say "校验产物架构"
file "$OUT/PvzHybrid.arm64" | grep -qi 'aarch64' || die "PvzHybrid.arm64 不是 ARM64"
so_count=0
for so in "$DATA_OUT"/*.so; do
  [ -f "$so" ] || continue
  file "$so" | grep -qi 'aarch64' || die "原生库不是 ARM64: $so"
  so_count=$((so_count+1))
done
say "ARM64 原生库: $so_count 个，全部通过"

cat > "$OUT/启动说明.txt" <<EOF
植物大战僵尸杂交版 Linux ARM64 (linuxbsd)
版本: $TAG / Godot $GODOT_VER / .NET $DOTNET_VER

运行:
  cd 本目录
  ./PvzHybrid.arm64

必须同目录:
  PvzHybrid.arm64 / PvzHybrid.pck / $DATA_NAME/

要求:
  - ARM64 (aarch64) CPU，如飞腾 D3000
  - glibc 版本需 >= Godot 4.7 模板要求（如报 GLIBC 错误见下方）
  - X11 或 Wayland，GPU 驱动需支持 Vulkan 1.0 或 OpenGL ES 3.0

常见问题:
  1. 报 GLIBC_x.xx not found -> 麒麟 V10 是 glibc 2.28。
     用随项目的 kylin glibc loader 方案启动（不修改系统），
     或找 glibc 2.31 以下基线构建的 Godot 模板。
  2. 黑屏/缺素材 -> pck 版本与程序集不匹配，确认来自同一发布包。
  3. .NET hostfxr 相关错误 -> data 目录名必须是 $DATA_NAME。
  4. 启动日志: 游戏 user://logs/godot.log
EOF

ARCHIVE="$OUT/../PvzHybrid-linux-arm64-$TAG.tar.gz"
say "打包: $ARCHIVE"
tar czf "$ARCHIVE" -C "$OUT" .

say "完成"
echo "  目录: $OUT ($(du -sh "$OUT" | cut -f1))"
echo "  归档: $ARCHIVE ($(du -h "$ARCHIVE" | cut -f1))"
echo "  SHA256: $(sha256sum "$ARCHIVE" | awk '{print $1}')"
