#!/bin/bash
# 下载 openGauss 6.0.3 安装包脚本
# 用法: ./download_opengauss.sh [--arch arm64|amd64] [--type Enterprise-Edition|Simplified|Lite] [--output-dir /path]

set -euo pipefail

# 默认值
TARGETARCH=""
SOFTWARE_TYPE="Enterprise-Edition"
OUTPUT_DIR="."

# 自动检测架构
detect_arch() {
    local machine
    machine=$(uname -m)
    case "$machine" in
        x86_64)  echo "amd64" ;;
        aarch64) echo "arm64" ;;
        arm64)   echo "arm64" ;;
        *)       echo ""; echo "错误: 不支持的架构 $machine" >&2; exit 1 ;;
    esac
}

usage() {
    cat <<EOF
用法: $0 [选项]

选项:
  --arch <arm64|amd64>                           目标架构 (默认: 自动检测)
  --type <Enterprise-Edition|Simplified|Lite>    软件版本类型 (默认: Enterprise-Edition)
  --output-dir <路径>                             下载目录 (默认: 当前目录)
  -h, --help                                     显示帮助信息

示例:
  $0 --arch amd64 --type Enterprise-Edition
  $0 --type Lite --output-dir /tmp
EOF
    exit 0
}

# 解析参数
while [[ $# -gt 0 ]]; do
    case "$1" in
        --arch)       TARGETARCH="$2"; shift 2 ;;
        --type)       SOFTWARE_TYPE="$2"; shift 2 ;;
        --output-dir) OUTPUT_DIR="$2"; shift 2 ;;
        -h|--help)    usage ;;
        *)            echo "错误: 未知参数 $1"; usage ;;
    esac
done

# 自动检测架构
if [[ -z "$TARGETARCH" ]]; then
    TARGETARCH=$(detect_arch)
    echo "自动检测架构: $TARGETARCH"
fi

# 参数校验
if [[ "$TARGETARCH" != "arm64" && "$TARGETARCH" != "amd64" ]]; then
    echo "错误: 架构必须为 arm64 或 amd64，当前值: $TARGETARCH"
    exit 1
fi

if [[ "$SOFTWARE_TYPE" != "Enterprise-Edition" && "$SOFTWARE_TYPE" != "Simplified" && "$SOFTWARE_TYPE" != "Lite" ]]; then
    echo "错误: 版本类型必须为 Enterprise-Edition、Simplified 或 Lite，当前值: $SOFTWARE_TYPE"
    exit 1
fi

# 创建输出目录
mkdir -p "$OUTPUT_DIR"

# 基础 URL
BASE_URL="https://opengauss.obs.cn-south-1.myhuaweicloud.com/6.0.3/openEuler22.03"

# 根据架构确定平台标识
if [[ "$TARGETARCH" == "arm64" ]]; then
    PLATFORM="arm"
    ARCH_SUFFIX="aarch64"
else
    PLATFORM="x86"
    ARCH_SUFFIX="x86_64"
fi

# 根据版本类型确定下载文件名
case "$SOFTWARE_TYPE" in
    Enterprise-Edition)
        FILENAME="openGauss-All-6.0.3-openEuler22.03-${ARCH_SUFFIX}.tar.gz"
        ;;
    Simplified)
        FILENAME="openGauss-Server-6.0.3-openEuler22.03-${ARCH_SUFFIX}.tar.bz2"
        ;;
    Lite)
        FILENAME="openGauss-Lite-6.0.3-openEuler22.03-${ARCH_SUFFIX}.tar.gz"
        ;;
esac

DOWNLOAD_URL="${BASE_URL}/${PLATFORM}/${FILENAME}"
OUTPUT_FILE="${OUTPUT_DIR}/${FILENAME}"

echo "========================================"
echo "openGauss 安装包下载"
echo "========================================"
echo "架构:     $TARGETARCH ($ARCH_SUFFIX)"
echo "版本类型: $SOFTWARE_TYPE"
echo "下载地址: $DOWNLOAD_URL"
echo "保存路径: $OUTPUT_FILE"
echo "========================================"

# 下载
wget --progress=bar:force:noscroll "$DOWNLOAD_URL" -O "$OUTPUT_FILE"

echo ""
echo "下载完成: $OUTPUT_FILE"
echo "文件大小: $(du -h "$OUTPUT_FILE" | cut -f1)"
