#!/bin/bash
set -euo pipefail

arch=${1:?Usage: $0 x86_64|aarch64}
case "$arch" in
x86_64) cygwin=cygwin64 ;;
aarch64)
	cygwin=cygwin-aarch64
	cpu_options=(--with-arch=armv8-a --with-tune=cortex-a53)
	;;
*) printf 'Unsupported architecture: %s\n' "$arch" >&2; exit 2 ;;
esac

top=${TOP:-/work}
target=$arch-pc-cygwin
cpu_options=()
prefix=msys2-$arch
sysroot=/usr/$prefix
version=17.0.0
binutils_version=2.47.50
w32api_version=14.0.0
copr=https://download.copr.fedorainfracloud.org/results/@cygwin/cygwin/fedora-44-x86_64
source_rpm=cygwin-gcc-17.0.0-0.20260922.001f9af6.2.fc44.src.rpm
mkdir -p "$top"/{downloads,source,seeds}
cd "$top"

fetch() {
	local name=$1 path=${2:-$1}
	test -f downloads/"$name" || curl -fLsS --retry 3 "$copr/$path" -o downloads/"$name"
}

unpack() {
	local name=$1 directory=$2
	mkdir -p "$directory"
	rpm2cpio downloads/"$name" | (cd "$directory" && cpio -idm --no-absolute-filenames --quiet)
}

fetch "$source_rpm" "11255075-cygwin-gcc/$source_rpm"
printf '%s  %s\n' b2d86eaf5f5ca5612106f6d8c8ffee215026971e215eeffae4f894c1b898c0eb downloads/"$source_rpm" | sha256sum -c -
if test ! -f source/gcc.001f9af67f1adad05abcf9b3e83ecee163fa0f13.tar.gz; then
	rpm2cpio downloads/"$source_rpm" | (cd source && cpio -idm --no-absolute-filenames --quiet)
fi
printf '%s  %s\n' 6e22e59fa854ae53e70258659b5fe0362b15a54b74d126ec9295105964856967 source/gcc.*.tar.gz | sha256sum -c -
binutils_rpm=$cygwin-binutils-2.47.50-0.20260921.1469a04f.fc44.x86_64.rpm
bootstrap_rpm=$cygwin-bootstrap-headers-1.0.0-1.fc44.noarch.rpm
for suffix in binutils:11046324-cygwin-binutils/$binutils_rpm headers:10992062-cygwin-w32api-headers/$cygwin-w32api-headers-14.0.0-2.fc44.noarch.rpm runtime:10992485-cygwin-w32api-runtime/$cygwin-w32api-runtime-14.0.0-2.fc44.noarch.rpm bootstrap:10992074-cygwin-bootstrap-headers/$bootstrap_rpm; do
	path=${suffix#*:}
	fetch "${path##*/}" "$path"
	test -d seeds/"${suffix%%:*}" || unpack "${path##*/}" seeds/"${suffix%%:*}"
done

mkdir -p sysroot/usr
cp -a seeds/headers/usr/"$target"/sys-root/usr/include sysroot/usr/
cp -a seeds/bootstrap/usr/"$target"/sys-root/usr/include/. sysroot/usr/include/
source_dir=$top/build/gcc-001f9af67f1adad05abcf9b3e83ecee163fa0f13
mkdir -p "$top/build"
if test ! -d "$source_dir"; then
	tar -xzf source/gcc.*.tar.gz -C build
	count=0
	for patch in {0001..0013}-* 040[1-3]-* woarm64-* 05{39,40}-* 0601-* 100[1-3]-*; do
		patch -d "$source_dir" -p1 --no-backup-if-mismatch -s <source/"$patch"
		count=$((count + 1))
	done
	test "$count" = 43
fi
python3 - "$source_dir" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1])

def macro(relative, name):
    lines = (root / relative).read_text().splitlines()
    prefix = '#define ' + name
    starts = [i for i, line in enumerate(lines)
              if line.startswith(prefix) and line[len(prefix):len(prefix) + 1] in (' ', '(', '\t')]
    if len(starts) != 1:
        raise RuntimeError(f'{relative}: expected one {name} definition, got {len(starts)}')
    end = starts[0]
    while lines[end].endswith('\\'):
        end += 1
    return lines[starts[0]:end + 1]

def replace_once(relative, old, new):
    path = root / relative
    text = path.read_text()
    if text.count(old) != 1:
        raise RuntimeError(f'{relative}: expected one {old!r}, got {text.count(old)}')
    path.write_text(text.replace(old, new))

builtins = macro('gcc/config/i386/cygwin.h', 'EXTRA_OS_CPP_BUILTINS')
end = builtins.index('  while (0)')
builtins[end - 1:end] = [
    '      builtin_define ("__MSYS__");\\',
    '      builtin_assert ("system=msys");\\',
    builtins[end - 1],
]
fragments = ['/* MSYS extensions to patched GCC 17 Cygwin macros. */',
             '#undef EXTRA_OS_CPP_BUILTINS\n' + '\n'.join(builtins)]
for name, old in (
    ('SUB_LINK_ENTRY32', '#define SUB_LINK_ENTRY32 "-e __cygwin_dll_entry@12"'),
    ('SUB_LINK_ENTRY64', '#define SUB_LINK_ENTRY64 "-e _cygwin_dll_entry"'),
    ('LIBGCC_SONAME', '#define LIBGCC_SONAME "cyggcc_s-seh-1.dll"'),
):
    lines = macro('gcc/config/i386/cygwin-w64.h', name)
    if lines != [old]:
        raise RuntimeError(f'unexpected {name}: {lines!r}')
    if name == 'LIBGCC_SONAME':
        lines[0] = '#define LIBGCC_SONAME "msys-2.0.dll"'
    else:
        entry = '__cygwin_dll_entry@12' if name.endswith('32') else '_cygwin_dll_entry'
        lines[0] = lines[0].replace(entry, 'msys_dll_init')
    fragments.append('#undef ' + name + '\n' + '\n'.join(lines))
(root / 'gcc/config/i386/msys.h').write_text('\n\n'.join(fragments) + '\n')
replace_once('gcc/config/i386/cygwin.h', '  -lcygwin \\', '  -lmsys-2.0 \\')
replace_once('gcc/config/i386/cygwin-w64.h', '--dll-search-prefix=cyg', '--dll-search-prefix=msys-')
replace_once('libgcc/config/i386/t-cygwin', '-lcygwin', '-lmsys-2.0')
PY
sed -i '/^\ttm_file="${tm_file} i386\/cygwin-w64.h"$/a\
\tif test x$with_msys = xyes; then\
\t\ttm_file="${tm_file} i386/msys.h"\
\tfi' "$source_dir/gcc/config.gcc"
export PATH="$top/seeds/binutils/usr/bin:$PATH"
mkdir -p build/gcc
cd build/gcc
"$source_dir/configure" \
	--target="$target" --host="$(uname -m)-pc-linux-gnu" --build="$(uname -m)-pc-linux-gnu" \
	--prefix=/usr --with-sysroot="$sysroot" --with-msys "${cpu_options[@]}" \
	--with-default-libstdcxx-abi=gcc4-compatible --enable-languages=c,c++ \
	--disable-multilib --disable-nls --disable-werror --disable-shared \
	--disable-shared-libgcc --disable-threads --disable-lto --disable-gcov \
	--disable-libssp --disable-libgomp --disable-libatomic --disable-libquadmath \
	--disable-libgccjit --disable-bootstrap --without-isl
make -j"${JOBS:-$(nproc)}" all-gcc
CFLAGS=-Dinhibit_libc
make all-target-libgcc CFLAGS_FOR_TARGET="$CFLAGS -isystem $sysroot/usr/include/w32api"
make install-gcc install-target-libgcc DESTDIR="$top/stage" CFLAGS_FOR_TARGET="$CFLAGS -isystem $sysroot/usr/include/w32api"

package() {
	local name=$1 version=$2 license=$3 summary=$4 root=$5
	mkdir -p "$top/rpmbuild/SPECS"
	shift 5
	{
		printf '%s\n' "%global debug_package %{nil}" "Name: $name" "Version: $version" \
			'Release: 1%{?dist}' "Summary: $summary" "License: $license" \
			"Requires: $prefix-filesystem = 17.0.0-1%{?dist}" '' '%description' "$summary" '' '%files -f files'
		find "$root" \( -type f -o -type l \) -printf '/%P\n'
	} >"$top/rpmbuild/SPECS/$name.spec"
	rpmbuild -bb --buildroot "$root" --define "_topdir $top/rpmbuild" "$top/rpmbuild/SPECS/$name.spec"
}
for name in filesystem gcc cpp gcc-c++ binutils w32api-headers w32api-runtime; do mkdir -p packages/"$name"; done
mkdir -p packages/filesystem"$sysroot"/{bin,include,lib,usr/{include,lib}}
mkdir -p packages/filesystem/usr/lib/gcc/"$target"/"$version" packages/filesystem/usr/libexec/gcc/"$target"/"$version"
package "$prefix-filesystem" "$version" MIT 'MSYS cross-compiler directory layout' "$top/packages/filesystem"

cp -a stage/usr/. packages/gcc/usr/
mkdir -p packages/cpp/usr/{bin,libexec/gcc/"$target"/"$version"} packages/gcc-c++/usr/{bin,libexec/gcc/"$target"/"$version"}
mv packages/gcc/usr/bin/"$target-"{g++,c++} packages/gcc-c++/usr/bin/
mv packages/gcc/usr/bin/"$target-cpp" packages/cpp/usr/bin/
mv packages/gcc/usr/libexec/gcc/"$target"/"$version"/cc1 packages/cpp/usr/libexec/gcc/"$target"/"$version"/
mv packages/gcc/usr/libexec/gcc/"$target"/"$version"/cc1plus packages/gcc-c++/usr/libexec/gcc/"$target"/"$version"/
package "$prefix-gcc" "$version" GPL-3.0-or-later 'MSYS cross GCC driver and static libgcc' "$top/packages/gcc"
package "$prefix-cpp" "$version" GPL-3.0-or-later 'MSYS cross GCC C compiler' "$top/packages/cpp"
package "$prefix-gcc-c++" "$version" GPL-3.0-or-later 'MSYS cross GCC C++ compiler' "$top/packages/gcc-c++"
cp -a seeds/binutils/. packages/binutils/
package "$prefix-binutils" "$binutils_version" GPL-3.0-or-later 'Cygwin binutils for the MSYS cross compiler' "$top/packages/binutils"
mkdir -p packages/w32api-headers"$sysroot"/usr
cp -a sysroot/usr/include packages/w32api-headers"$sysroot"/usr/
package "$prefix-w32api-headers" "$w32api_version" MIT 'Cygwin Windows API and GCC bootstrap headers' "$top/packages/w32api-headers"
mkdir -p packages/w32api-runtime"$sysroot"/usr/lib
cp -a seeds/runtime/usr/"$target"/sys-root/usr/lib/w32api packages/w32api-runtime"$sysroot"/usr/lib/
package "$prefix-w32api-runtime" "$w32api_version" MIT 'Cygwin Windows API import libraries' "$top/packages/w32api-runtime"
mkdir -p rpms
cp rpmbuild/RPMS/*/*.rpm rpms/
test "$(find rpms -name '*.rpm' -type f | wc -l)" = 7
printf '#ifndef __MSYS__\n#error Not an MSYS compiler\n#endif\n' > smoke.c
"$top/stage/usr/bin/$target-gcc" -c smoke.c -o smoke.o
test -f "$top/stage$("$top/stage/usr/bin/$target-gcc" -print-libgcc-file-name)"
file smoke.o rpms/*.rpm
