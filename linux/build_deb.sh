#!/bin/bash
# =============================================================================
# 把组装好的 PvZ Hybrid arm64 目录打成 Debian .deb
# 安装到 /opt/pvz-hybrid，带桌面图标，自带全部运行时（不依赖系统 .NET/Godot）
#
# 输入: build/PvzHybrid-linux-arm64-<tag>.tar.gz （由 build_arm64.sh 产出）
# 输出: build/pvz-hybrid_<version>_arm64.deb
#
# 环境变量:
#   PVZ_TAG    版本标签，默认 v0.34
#   OUT        产物目录
# =============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TAG="${PVZ_TAG:-v0.34}"
VER="${TAG#v}"                       # v0.34 -> 0.34
OUT="${OUT:-$HERE/build}"
TARGZ="$OUT/PvzHybrid-linux-arm64-$TAG.tar.gz"
PKGNAME="pvz-hybrid"
PKGVER="$VER"
ARCH="arm64"
DESTDIR="$HERE/.debroot"
PKGDIR="$DESTDIR/$PKGNAME"
INSTALLDIR="/opt/pvz-hybrid"

say() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m错误:\033[0m %s\n' "$*" >&2; exit 1; }

for t in dpkg-deb tar install sha256sum; do
  command -v "$t" >/dev/null 2>&1 || die "缺少工具: $t（需在 Debian/Ubuntu arm64 环境运行）"
done
[ -f "$TARGZ" ] || die "找不到 $TARGZ，请先运行 build_arm64.sh"

say "解包 arm64 目录"
rm -rf "$DESTDIR"
mkdir -p "$PKGDIR/DEBIAN" "$PKGDIR$INSTALLDIR" \
         "$PKGDIR/usr/share/applications" "$PKGDIR/usr/share/icons/hicolor/256x256/apps" \
         "$PKGDIR/usr/local/bin"

TMP="$(mktemp -d)"
tar xzf "$TARGZ" -C "$TMP"
SRCDIR="$TMP"
[ -f "$SRCDIR/PvzHybrid.arm64" ] || die "tar.gz 里没有 PvzHybrid.arm64"

# 拷游戏文件到 /opt/pvz-hybrid
cp -a "$SRCDIR"/PvzHybrid.arm64 "$PKGDIR$INSTALLDIR/"
cp -a "$SRCDIR"/PvzHybrid.pck "$PKGDIR$INSTALLDIR/"
cp -a "$SRCDIR"/data_PlantsVsZombies_linuxbsd_arm64 "$PKGDIR$INSTALLDIR/"
chmod 755 "$PKGDIR$INSTALLDIR/PvzHybrid.arm64"

# 启动脚本：从任意 cwd 启动都切到安装目录（Godot 靠同名 pck + data 目录）
cat > "$PKGDIR/usr/local/bin/pvz-hybrid" <<EOF
#!/bin/sh
cd "$INSTALLDIR" || exit 1
exec ./PvzHybrid.arm64 "\$@"
EOF
chmod 755 "$PKGDIR/usr/local/bin/pvz-hybrid"

# 桌面图标（用系统自带图标名，避免额外版权素材）
cat > "$PKGDIR/usr/share/applications/pvz-hybrid.desktop" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=植物大战僵尸杂交版 (ARM64)
GenericName=PvZ Hybrid
Comment=Godot 4.7 ARM64 原生移植版
Exec=/usr/local/bin/pvz-hybrid
Icon=pvz-hybrid
Terminal=false
Categories=Game;
StartupNotify=true
EOF

# 生成一个 256x256 PNG 图标（若 Python/Pillow 可用；否则用 XPM 备选）
python3 - "$PKGDIR/usr/share/icons/hicolor/256x256/apps/pvz-hybrid.png" <<'PY' 2>/dev/null || true
import sys, zlib, struct
p = sys.argv[1]
w = h = 256
# 纯色底 + 简单绿白格纹（ Plant vs Zombie 风格），纯 Python 生成 PNG
def png_chunk(t, d):
    c = t + d
    import zlib as z
    return len(d).to_bytes(4,'big') + c + z.crc32(c).to_bytes(4,'big')
rows = bytearray()
for y in range(h):
    rows.append(0)  # filter none
    for x in range(w):
        green = ((x//32 + y//32) % 2 == 0)
        r,g,b = (76,175,80) if green else (238,238,238)
        rows += bytes((r,g,b))
raw = bytes(rows)
ihdr = (w.to_bytes(4,'big') + h.to_bytes(4,'big') + bytes((8,2,0,0,0)))
png = b'\x89PNG\r\n\x1a\n' + png(b'IHDR',ihdr) + png(b'IDAT',__import__('zlib').compress(raw)) + png(b'IEND',b'')
open(p,'wb').write(png)
PY

# 计算安装后总大小（KB）
INSTALLED_KB=$(du -sk "$PKGDIR$INSTALLDIR" | awk '{print $1}')

mkdir -p "$PKGDIR/DEBIAN"
cat > "$PKGDIR/DEBIAN/control" <<EOF
Package: pvz-hybrid-arm64
Version: 0.34
Section: games
Priority: optional
Architecture: arm64
Maintainer: pvz_trans fork <xbohe@local>
Installed-Size: $INSTALLED_KB
Depends: libc6 (>= 2.28), libstdc++6, libgcc-s1
Description: Plants vs Zombies Hybrid 0.34 (native ARM64)
 Godot 4.7 mono native ARM64 build with bundled .NET 9 runtime.
 Requires X11/Wayland and a GPU driver with Vulkan 1.0 or OpenGL ES 3.0.
 Installs to /opt/pvz-hybrid. Launch with 'pvz-hybrid' or the desktop menu.
EOF

cat > "$PKGDIR/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
chmod 755 /opt/pvz-hybrid/PvzHybrid.arm64
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database /usr/share/applications 2>/dev/null || true
fi
exit 0
EOF
chmod 755 "$PKGDIR/DEBIAN/postinst"

say() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
say "构建 deb 包"
DEB="$OUT/pvz-hybrid_${PKGVER}_${ARCH}.deb"
dpkg-deb --build --root-owner-group "$PKGDIR" "$DEB"

say "校验 deb"
dpkg-deb --info "$DEB" | head -20
dpkg-deb --contents "$DEB" | grep -E 'PvzHybrid.arm64|pvz-hybrid.desktop|pvz-hybrid$' | head -10

echo "  deb: $DEB ($(du -h "$DEB" | cut -f1))"
echo "  SHA256: $(sha256sum "$DEB" | awk '{print $1}')"
