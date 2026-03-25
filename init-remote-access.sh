#!/bin/bash
# init-remote-access.sh
# 集群初始化完成后执行，配置远程访问、创建远程用户、调整 max_connections
# 用法: bash init-remote-access.sh
#
# 前置条件: cm_ctl query -Cvid 显示 cluster_state: Normal

set -e

CONTAINERS=("opengauss-primary" "opengauss-standby")
DATANODE_DIR="/opengauss/cluster/datanode/dn1"
GS_PASSWORD="Xiding@2023"
REMOTE_USER="gaussdb"
MAX_CONNECTIONS=2000

# 找到当前 Datanode Primary 所在的容器
find_primary_container() {
    for c in "${CONTAINERS[@]}"; do
        role=$(docker exec "$c" su - omm -c "cm_ctl query -Cvid" 2>&1 \
            | grep "$c" -A0 | head -1)
        # 通过检查每个容器自身 datanode 状态判断
        local_role=$(docker exec "$c" su - omm -c \
            "gsql -d postgres -p 5432 -t -c \"SELECT pg_is_in_recovery();\"" 2>&1 | tr -d ' \n')
        if [ "$local_role" = "f" ]; then
            echo "$c"
            return
        fi
    done
    echo ""
}

echo ">>> 检查集群状态..."
cluster_state=$(docker exec "${CONTAINERS[0]}" su - omm -c "cm_ctl query -Cvid" 2>&1 \
    | grep "cluster_state" | awk -F: '{print $2}' | tr -d ' ')
if [ "${cluster_state}" != "Normal" ]; then
    echo "ERROR: 集群状态为 '${cluster_state}'，请等待集群完全启动后再执行。"
    exit 1
fi
echo "集群状态: Normal"

echo ">>> 检测 Datanode Primary 容器..."
PRIMARY_CONTAINER=$(find_primary_container)
if [ -z "$PRIMARY_CONTAINER" ]; then
    echo "ERROR: 未找到 Datanode Primary 容器"
    exit 1
fi
echo "Datanode Primary 容器: ${PRIMARY_CONTAINER}"

# 在所有节点上配置参数和 pg_hba
for CONTAINER in "${CONTAINERS[@]}"; do
    echo ""
    echo ">>> [${CONTAINER}] 设置 password_encryption_type=1..."
    docker exec "${CONTAINER}" su - omm -c \
        "gs_guc set -D ${DATANODE_DIR} -c \"password_encryption_type=1\""

    echo ">>> [${CONTAINER}] 设置 max_connections=${MAX_CONNECTIONS}..."
    docker exec "${CONTAINER}" su - omm -c \
        "gs_guc set -D ${DATANODE_DIR} -c \"max_connections=${MAX_CONNECTIONS}\""

    echo ">>> [${CONTAINER}] 添加远程访问 pg_hba 规则 (md5)..."
    docker exec "${CONTAINER}" su - omm -c \
        "gs_guc set -D ${DATANODE_DIR} -h \"host all all 0.0.0.0/0 md5\""
done

# 通过 CM 重启所有 datanode 使配置生效
echo ""
echo ">>> 重启所有 datanode..."
for CONTAINER in "${CONTAINERS[@]}"; do
    nodeid=$(docker exec "${CONTAINER}" su - omm -c "cm_ctl query -Cvid" 2>&1 \
        | grep "$(docker exec "$CONTAINER" hostname)" | head -1 | awk '{print $1}')
    docker exec "${CONTAINER}" su - omm -c \
        "cm_ctl stop -n ${nodeid} -D ${DATANODE_DIR}" 2>&1 || true
done
sleep 3
for CONTAINER in "${CONTAINERS[@]}"; do
    nodeid=$(docker exec "${CONTAINER}" su - omm -c "cm_ctl query -Cvid" 2>&1 \
        | grep "$(docker exec "$CONTAINER" hostname)" | head -1 | awk '{print $1}')
    docker exec "${CONTAINER}" su - omm -c \
        "cm_ctl start -n ${nodeid} -D ${DATANODE_DIR}" 2>&1 || true
done

echo ">>> 等待集群恢复..."
sleep 10

# 重新检测 Primary（重启后可能切换）
PRIMARY_CONTAINER=$(find_primary_container)
echo ">>> 当前 Datanode Primary: ${PRIMARY_CONTAINER}"

echo ">>> 创建远程用户 ${REMOTE_USER}..."
docker exec "${PRIMARY_CONTAINER}" su - omm -c \
    "gsql -d postgres -p 5432 -c \"DROP USER IF EXISTS ${REMOTE_USER}; CREATE USER ${REMOTE_USER} WITH PASSWORD '${GS_PASSWORD}'; GRANT ALL PRIVILEGES TO ${REMOTE_USER};\""

echo ""
echo ">>> 验证配置..."
docker exec "${PRIMARY_CONTAINER}" su - omm -c \
    "gsql -d postgres -p 5432 -c \"SHOW max_connections;\""
docker exec "${PRIMARY_CONTAINER}" su - omm -c "cm_ctl query -Cvid"

echo ""
echo "=== 初始化完成 ==="
echo "远程连接: psql -h <server_ip> -p <port> -U ${REMOTE_USER} -d postgres"
echo "密码: ${GS_PASSWORD}"
echo "注意: 请根据上方 Datanode Primary 所在节点选择对应端口 (primary=5432, standby=6432)"
