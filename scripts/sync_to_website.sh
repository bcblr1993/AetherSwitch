#!/bin/bash
set -euo pipefail

# ==============================================================================
# 一键同步 AetherSwitch 软件介绍至 aethernative-site 官网项目
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_DIR="$SCRIPT_DIR/../website_content/apps/aetherswitch"
TARGET_DIR="${1:-}"

if [ -z "$TARGET_DIR" ]; then
    # 尝试在周围目录寻找 aethernative-site
    CANDIDATES=(
        "$SCRIPT_DIR/../../aethernative-site"
        "$HOME/aethernative-site"
        "$HOME/Documents/aethernative-site"
        "$HOME/Documents/antigravity/aethernative-site"
    )
    for c in "${CANDIDATES[@]}"; do
        if [ -d "$c/src/content/apps" ]; then
            TARGET_DIR="$c"
            break
        fi
    done
fi

if [ -z "$TARGET_DIR" ] || [ ! -d "$TARGET_DIR/src/content/apps" ]; then
    echo "❌ 未找到有效的 aethernative-site 本地目录 (${TARGET_DIR:-未指定})。" >&2
    echo "👉 使用方法：./scripts/sync_to_website.sh /path/to/aethernative-site" >&2
    exit 1
fi

DEST="$TARGET_DIR/src/content/apps/aetherswitch"
echo "==> 校验待同步 YAML 配置..."
while IFS= read -r -d '' yaml_file; do
    ruby -ryaml -rdate -e 'f = ARGV[0]; YAML.respond_to?(:safe_load_file) ? YAML.safe_load_file(f, permitted_classes: [Date, Time]) : YAML.safe_load(File.read(f), [Date, Time])' "$yaml_file"
done < <(find "$SOURCE_DIR" -type f \( -name '*.yaml' -o -name '*.yml' \) -print0)

echo "==> 同步网站资源至: $DEST"
mkdir -p "$DEST"
# 版本记录由官网仓库的 Release 同步工作流维护，这里只同步软件介绍，避免用旧的 releases.yaml 覆盖。
rm -f "$DEST/releases.yaml"
for item in "$SOURCE_DIR"/*; do
    [ "$(basename "$item")" = "releases.yaml" ] && continue
    rm -rf "$DEST/$(basename "$item")"
    cp -R "$item" "$DEST/"
done

echo "=============================================================================="
echo "✅ 同步成功！"
echo "   前往网站目录: cd $TARGET_DIR"
echo "   本地开发预览: npm run dev"
echo "   静态构建校验: npm run build"
echo "=============================================================================="
