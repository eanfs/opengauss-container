#!/bin/bash
# deploy_cm_cluster.sh
# openGauss CM 集群跨主机部署脚本（1主1备）
# 目标服务器：172.16.12.82 (Primary) / 172.16.12.70 (Standby)
# 镜像：swr.cn-east-3.myhuaweicloud.com/intetech/opengauss-cm:6.0.3

set -e

# ============================================
# 配置区域
# ============================================
IMAGE_REPO="swr.cn-east-3.myhuaweicloud.com/intetech/opengauss-cm"
IMAGE_TAG="6.0.3"
IMAGE="${IMAGE_REPO}:${IMAGE_TAG}"

PRIMARY_IP="172.16.12.82"
STANDBY_IP="172.16.12.70"
PRIMARY_NAME="primary"
STANDBY_NAME="standby1"

SERVER_USER="root"
SERVER_PASS="xiding@2021"

GS_PASSWORD="Gauss@123"  # 数据库密码，需满足复杂度要求

OG_SUBNET="172.11.0.0/24"
OG_NETWORK="og-network"

CONTAINER_PRIMARY_IP="172.11.0.2"
CONTAINER_STANDBY_IP="172.11.0.3"

DATA_VOLUME="/data/opengauss_volume"

# ============================================
# 功能函数
# ============================================

# 远程执行命令
remote_exec() {
    local host=$1
    shift
    local cmd="$@"
    sshpass -p "${SERVER_PASS}" ssh -o StrictHostKeyChecking=no ${SERVER_USER}@${host} "${cmd}"
}

# 远程执行命令（带交互式 tty）
remote_exec_tty() {
    local host=$1
    shift
    local cmd="$@"
    sshpass -p "${SERVER_PASS}" ssh -t -o StrictHostKeyChecking=no ${SERVER_USER}@${host} "${cmd}"
}

usage() {
    cat << EOF
openGauss CM 集群跨主机部署工具

用法: $0 <command>

命令:
  push        将本地镜像推送到 SWR
  pull        在两台服务器上拉取镜像
  deploy      部署集群（创建网络 + 启动容器）
  status      查看集群状态
  clean       清理容器和网络
  all         执行完整流程（push + pull + deploy）

环境:
  Primary:  ${PRIMARY_IP} (${PRIMARY_NAME})
  Standby:  ${STANDBY_IP} (${STANDBY_NAME})
  Image:    ${IMAGE}
EOF
}

# ============================================
# Step 1: 推送镜像到 SWR
# ============================================
push_image() {
    echo "============================================"
    echo "Step 1: 推送镜像到 SWR"
    echo "============================================"

    echo ">>> 登录 SWR (cn-east-3)..."
    docker login swr.cn-east-3.myhuaweicloud.com

    echo ">>> 标记镜像..."
    # 如果本地镜像名称不同，先 tag
    local local_image=$(docker images --format '{{.Repository}}:{{.Tag}}' | grep -i opengauss | grep "6.0.3" | head -1)
    if [ -z "${local_image}" ]; then
        echo "ERROR: 本地未找到 6.0.3 版本的 opengauss 镜像"
        echo "请先构建或拉取镜像，例如："
        echo "  sh buildDockerImage.sh -v 6.0.3 -i"
        exit 1
    fi

    echo "找到本地镜像: ${local_image}"
    if [ "${local_image}" != "${IMAGE}" ]; then
        echo ">>> docker tag ${local_image} ${IMAGE}"
        docker tag "${local_image}" "${IMAGE}"
    fi

    echo ">>> docker push ${IMAGE}"
    docker push "${IMAGE}"

    echo ">>> 镜像推送完成: ${IMAGE}"
}

# ============================================
# Step 2: 在服务器上拉取镜像
# ============================================
pull_image() {
    echo "============================================"
    echo "Step 2: 在两台服务器上拉取镜像"
    echo "============================================"

    for host in ${PRIMARY_IP} ${STANDBY_IP}; do
        echo ">>> [${host}] 登录 SWR 并拉取镜像..."
        remote_exec ${host} "docker login swr.cn-east-3.myhuaweicloud.com -u cn-east-3@\$(cat /root/.swr_ak 2>/dev/null || echo 'YOUR_AK') -p \$(cat /root/.swr_sk 2>/dev/null || echo 'YOUR_SK') || echo 'SWR login may need manual setup'"
        remote_exec ${host} "docker pull ${IMAGE}"
        # tag 为本地短名称，方便使用
        remote_exec ${host} "docker tag ${IMAGE} opengauss:${IMAGE_TAG}"
        echo ">>> [${host}] 镜像拉取完成"
    done
}

# ============================================
# Step 3: 部署集群
# ============================================
deploy_cluster() {
    echo "============================================"
    echo "Step 3: 部署 openGauss CM 集群"
    echo "============================================"

    # --- 3.1 配置 consul（在 Primary 节点上） ---
    echo ">>> [${PRIMARY_IP}] 部署 consul 服务..."
    remote_exec ${PRIMARY_IP} "
        docker rm -f consul 2>/dev/null || true
        docker pull progrium/consul 2>/dev/null || true
        docker run -d -p 8500:8500 -h consul --name consul --restart=always progrium/consul -server -bootstrap
    "
    echo ">>> consul 已启动在 ${PRIMARY_IP}:8500"

    # --- 3.2 配置两台服务器的 Docker daemon 支持 overlay ---
    echo ""
    echo "============================================"
    echo "注意：需要在两台服务器上配置 Docker daemon 支持 overlay 网络"
    echo "============================================"
    echo ""
    echo "请在两台服务器上执行以下操作（如果尚未配置）："
    echo ""
    echo "1. 编辑 /usr/lib/systemd/system/docker.service"
    echo "   在 ExecStart 一栏后面追加："
    echo "   -H tcp://0.0.0.0:2376 -H unix:///var/run/docker.sock --cluster-store=consul://${PRIMARY_IP}:8500 --cluster-advertise=eth0:2376"
    echo ""
    echo "2. 重启 Docker："
    echo "   systemctl daemon-reload && systemctl restart docker"
    echo ""
    read -p "Docker daemon 是否已配置完成？[y/N]: " confirmed
    if [ "${confirmed}" != "y" ] && [ "${confirmed}" != "Y" ]; then
        echo "请先完成 Docker daemon 配置后再执行部署。"
        echo "也可以跳过 overlay 网络，使用 --net=host 模式部署（执行: $0 deploy-host）"
        exit 1
    fi

    # --- 3.3 创建 overlay 网络 ---
    echo ">>> 创建 overlay 网络: ${OG_NETWORK} (${OG_SUBNET})..."
    remote_exec ${PRIMARY_IP} "
        docker network rm ${OG_NETWORK} 2>/dev/null || true
        docker network create -d overlay --subnet ${OG_SUBNET} --gateway 172.11.0.1 ${OG_NETWORK}
    "

    # --- 3.4 清理旧容器、创建数据目录 ---
    for host in ${PRIMARY_IP} ${STANDBY_IP}; do
        echo ">>> [${host}] 清理旧容器、准备数据目录..."
        remote_exec ${host} "
            docker rm -f opengauss-primary opengauss-standby 2>/dev/null || true
            mkdir -p ${DATA_VOLUME}
        "
    done

    # --- 3.5 启动 Primary 容器 ---
    echo ">>> [${PRIMARY_IP}] 启动 Primary 容器..."
    remote_exec ${PRIMARY_IP} "
        docker run -d -it -P \
            --sysctl kernel.sem='250 6400000 1000 25600' \
            --security-opt seccomp=unconfined \
            -v ${DATA_VOLUME}:/volume \
            --name opengauss-primary \
            --net ${OG_NETWORK} \
            --ip '${CONTAINER_PRIMARY_IP}' \
            -h=${PRIMARY_NAME} \
            -e primaryhost='${CONTAINER_PRIMARY_IP}' \
            -e primaryname='${PRIMARY_NAME}' \
            -e standbyhosts='${CONTAINER_STANDBY_IP}' \
            -e standbynames='${STANDBY_NAME}' \
            -e GS_PASSWORD='${GS_PASSWORD}' \
            opengauss:${IMAGE_TAG}
    "

    # --- 3.6 启动 Standby 容器 ---
    echo ">>> [${STANDBY_IP}] 启动 Standby 容器..."
    remote_exec ${STANDBY_IP} "
        docker run -d -it -P \
            --sysctl kernel.sem='250 6400000 1000 25600' \
            --security-opt seccomp=unconfined \
            -v ${DATA_VOLUME}:/volume \
            --name opengauss-standby \
            --net ${OG_NETWORK} \
            --ip '${CONTAINER_STANDBY_IP}' \
            -h=${STANDBY_NAME} \
            -e primaryhost='${CONTAINER_PRIMARY_IP}' \
            -e primaryname='${PRIMARY_NAME}' \
            -e standbyhosts='${CONTAINER_STANDBY_IP}' \
            -e standbynames='${STANDBY_NAME}' \
            -e GS_PASSWORD='${GS_PASSWORD}' \
            opengauss:${IMAGE_TAG}
    "

    echo ""
    echo ">>> 集群部署完成！容器正在初始化，请等待约 2-3 分钟..."
    echo ">>> 使用 '$0 status' 查看集群状态"
}

# ============================================
# Step 3 (备选): 使用 host 网络模式部署
# ============================================
deploy_host_mode() {
    echo "============================================"
    echo "Step 3: 部署 openGauss CM 集群 (host 网络模式)"
    echo "============================================"

    # 清理旧容器、创建数据目录
    for host in ${PRIMARY_IP} ${STANDBY_IP}; do
        echo ">>> [${host}] 清理旧容器、准备数据目录..."
        remote_exec ${host} "
            docker rm -f opengauss-node 2>/dev/null || true
            mkdir -p ${DATA_VOLUME}
        "
    done

    # 启动 Primary 容器
    echo ">>> [${PRIMARY_IP}] 启动 Primary 容器 (host 模式)..."
    remote_exec ${PRIMARY_IP} "
        docker run -d -it \
            --net=host \
            --sysctl kernel.sem='250 6400000 1000 25600' \
            --security-opt seccomp=unconfined \
            --privileged \
            -v ${DATA_VOLUME}:/volume \
            --name opengauss-node \
            -h=${PRIMARY_NAME} \
            -e primaryhost='${PRIMARY_IP}' \
            -e primaryname='${PRIMARY_NAME}' \
            -e standbyhosts='${STANDBY_IP}' \
            -e standbynames='${STANDBY_NAME}' \
            -e GS_PASSWORD='${GS_PASSWORD}' \
            opengauss:${IMAGE_TAG}
    "

    # 启动 Standby 容器
    echo ">>> [${STANDBY_IP}] 启动 Standby 容器 (host 模式)..."
    remote_exec ${STANDBY_IP} "
        docker run -d -it \
            --net=host \
            --sysctl kernel.sem='250 6400000 1000 25600' \
            --security-opt seccomp=unconfined \
            --privileged \
            -v ${DATA_VOLUME}:/volume \
            --name opengauss-node \
            -h=${STANDBY_NAME} \
            -e primaryhost='${PRIMARY_IP}' \
            -e primaryname='${PRIMARY_NAME}' \
            -e standbyhosts='${STANDBY_IP}' \
            -e standbynames='${STANDBY_NAME}' \
            -e GS_PASSWORD='${GS_PASSWORD}' \
            opengauss:${IMAGE_TAG}
    "

    echo ""
    echo ">>> 集群部署完成！容器正在初始化，请等待约 2-3 分钟..."
    echo ">>> 使用 '$0 status' 查看集群状态"
}

# ============================================
# 查看集群状态
# ============================================
check_status() {
    echo "============================================"
    echo "集群状态检查"
    echo "============================================"

    for host in ${PRIMARY_IP} ${STANDBY_IP}; do
        echo ""
        echo "--- [${host}] ---"
        echo ">>> Docker 容器状态:"
        remote_exec ${host} "docker ps --filter 'name=opengauss' --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'"
        echo ""
        echo ">>> 容器日志 (最近 20 行):"
        remote_exec ${host} "docker logs --tail 20 \$(docker ps -q --filter 'name=opengauss' | head -1) 2>&1 || echo '无运行中的容器'"
    done

    echo ""
    echo ">>> [${PRIMARY_IP}] CM 集群状态:"
    remote_exec ${PRIMARY_IP} "docker exec \$(docker ps -q --filter 'name=opengauss' | head -1) su - omm -c 'cm_ctl query -Cvid' 2>&1 || echo '集群尚未就绪'"
}

# ============================================
# 清理
# ============================================
clean_cluster() {
    echo "============================================"
    echo "清理集群"
    echo "============================================"

    read -p "确认清理所有容器和网络？数据卷 ${DATA_VOLUME} 将保留。[y/N]: " confirmed
    if [ "${confirmed}" != "y" ] && [ "${confirmed}" != "Y" ]; then
        echo "取消操作"
        exit 0
    fi

    for host in ${PRIMARY_IP} ${STANDBY_IP}; do
        echo ">>> [${host}] 停止并删除容器..."
        remote_exec ${host} "
            docker rm -f \$(docker ps -aq --filter 'name=opengauss') 2>/dev/null || true
        "
    done

    echo ">>> [${PRIMARY_IP}] 删除网络和 consul..."
    remote_exec ${PRIMARY_IP} "
        docker network rm ${OG_NETWORK} 2>/dev/null || true
        docker rm -f consul 2>/dev/null || true
    "

    echo ">>> 清理完成（数据卷 ${DATA_VOLUME} 已保留）"
}

# ============================================
# 主入口
# ============================================
case "${1}" in
    push)
        push_image
        ;;
    pull)
        pull_image
        ;;
    deploy)
        deploy_cluster
        ;;
    deploy-host)
        deploy_host_mode
        ;;
    status)
        check_status
        ;;
    clean)
        clean_cluster
        ;;
    all)
        push_image
        pull_image
        deploy_cluster
        ;;
    *)
        usage
        exit 1
        ;;
esac
