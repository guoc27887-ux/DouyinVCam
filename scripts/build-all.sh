#!/bin/sh
# 在 ASCII 临时目录构建，兼容包含中文的源码路径。只构建 rootless（无根）版。
set -eu

PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
export PATH LC_ALL=C COPYFILE_DISABLE=1

project_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
out_dir="$project_dir/packages"
scratch=$(mktemp -d /tmp/douyinvcam.XXXXXX)
trap 'rm -rf "$scratch"' EXIT
trap 'exit 1' HUP INT TERM

build_dir="$scratch/rootless"
mkdir -p "$build_dir"
echo "=== 构建 rootless ==="
rsync -a --exclude '.DS_Store' \
    "$project_dir/Makefile" "$project_dir/control" "$project_dir/DouyinVCam.plist" \
    "$project_dir/Tweak" "$project_dir/Preferences" "$project_dir/layout" "$build_dir/"
(
    cd "$build_dir"
    make package THEOS="${THEOS:-$HOME/theos}" THEOS_PACKAGE_SCHEME=rootless FINALPACKAGE=1
)

mkdir -p "$out_dir"
cp "$build_dir"/packages/*_iphoneos-arm64.deb "$out_dir/"
