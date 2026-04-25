#!/system/bin/sh
# Device-side Home Assistant all-in-one launcher.
# 在 adb shell 中运行: sh <LIGHT_DATA_DIR>/run-ha-allinone.sh
# 幂等执行：dockerd 未启动则启动，镜像不存在则 load，容器已运行则跳过。

set -e

IMAGE_TAG="${IMAGE_TAG:-homeassistant-allinone:latest}"
CONTAINER_NAME="${CONTAINER_NAME:-homeassistant-allinone}"
HA_TZ="${HA_TZ:-Asia/Shanghai}"
HA_MEMORY_LIMIT="${HA_MEMORY_LIMIT:-256m}"
# 容器日志滚动配置（默认 20m、3 个文件）
LOG_MAX_SIZE="${LOG_MAX_SIZE:-20m}"
LOG_MAX_FILE="${LOG_MAX_FILE:-3}"
LIGHT_DATA_DIR="${LIGHT_DATA_DIR:-/data/openclaw-light}"
# 镜像包路径，默认与脚本同目录
SCRIPT_SELF="${0}"
SCRIPT_DIR="$(cd "$(dirname "${SCRIPT_SELF}")" 2>/dev/null && pwd || echo "${LIGHT_DATA_DIR}")"
IMAGE_TAR="${IMAGE_TAR:-${SCRIPT_DIR}/homeassistant-allinone.tar.gz}"
# dockerd 等待超时（秒）
DOCKERD_TIMEOUT="${DOCKERD_TIMEOUT:-60}"
# Agent-gateway backend selection
AGENT_GATEWAY_BACKEND="${AGENT_GATEWAY_BACKEND:-openclaw-light-http}"
OPS_ENABLE_HA="${OPS_ENABLE_HA:-1}"
BACKEND_WS_HOST="${BACKEND_WS_HOST:-}"
BACKEND_WS_PORT="${BACKEND_WS_PORT:-}"
OPS_HA_BASE_URL="${OPS_HA_BASE_URL:-}"
OPS_HA_CREDENTIALS_PATH="${OPS_HA_CREDENTIALS_PATH:-}"
OPS_HA_CONFIG_DIR="${OPS_HA_CONFIG_DIR:-}"
# 开发模式：设备上的二进制目录，设置后启用 volume 挂载
ALLINONE_BIN_DIR="${ALLINONE_BIN_DIR:-}"
# 可选：宿主机 openclaw 数据目录，设置后挂载到容器内，供 websocket backend 读取 identity/token
ALLINONE_OPENCLAW_DIR="${ALLINONE_OPENCLAW_DIR:-}"
# 可选：设备上的 env 文件路径，用于注入二进制所需的环境变量
ALLINONE_ENV_FILE="${ALLINONE_ENV_FILE:-}"

# --- 1. 确保 dockerd 运行 ---
if ! docker info >/dev/null 2>&1; then
  echo "=== dockerd 未运行，正在启动 ==="
  if [ -d /var ]; then chmod 711 /var 2>/dev/null || true; fi
  if [ -d /var/run ]; then chmod 711 /var/run 2>/dev/null || true; fi
  dockerd >/dev/null 2>&1 &
  _elapsed=0
  while ! docker info >/dev/null 2>&1; do
    if [ "${_elapsed}" -ge "${DOCKERD_TIMEOUT}" ]; then
      echo "ERROR: dockerd did not become ready within ${DOCKERD_TIMEOUT}s"
      exit 1
    fi
    sleep 2
    _elapsed=$(( _elapsed + 2 ))
  done
  echo "dockerd 已就绪"
else
  if [ -d /var/run ] && [ -S /var/run/docker.sock ]; then
    chmod 666 /var/run/docker.sock 2>/dev/null || true
  fi
fi

# --- 2. 确保镜像存在 ---
if ! docker image inspect "${IMAGE_TAG}" >/dev/null 2>&1; then
  if [ ! -f "${IMAGE_TAR}" ]; then
    echo "ERROR: image not found and tar not available: ${IMAGE_TAR}"
    exit 1
  fi
  echo "=== 加载镜像: ${IMAGE_TAR} ==="
  docker load -i "${IMAGE_TAR}"
fi

# --- 3. 如果容器已在运行则跳过 ---
_status="$(docker inspect --format '{{.State.Status}}' "${CONTAINER_NAME}" 2>/dev/null || echo '')"
if [ "${_status}" = "running" ]; then
  echo "=== 容器 ${CONTAINER_NAME} 已在运行，跳过启动 ==="
  exit 0
fi

if [ -z "${ALLINONE_ENV_FILE}" ] && [ -f "${LIGHT_DATA_DIR}/.env" ]; then
  ALLINONE_ENV_FILE="${LIGHT_DATA_DIR}/.env"
fi

if [ -n "${ALLINONE_BIN_DIR}" ] && [ ! -d "${ALLINONE_BIN_DIR}" ]; then
  ALLINONE_BIN_DIR=""
fi

if [ -n "${ALLINONE_BIN_DIR}" ] && \
   { [ ! -f "${ALLINONE_BIN_DIR}/agent-gateway" ] || [ ! -f "${ALLINONE_BIN_DIR}/openclaw-light" ]; }; then
  ALLINONE_BIN_DIR=""
fi

if [ -z "${ALLINONE_OPENCLAW_DIR}" ] && [ -d /data/openclaw ]; then
  ALLINONE_OPENCLAW_DIR="/data/openclaw"
fi

BIN_MOUNT_ARGS=""
if [ -n "${ALLINONE_BIN_DIR}" ]; then
  BIN_MOUNT_ARGS="-v ${ALLINONE_BIN_DIR}/agent-gateway:/usr/local/bin/agent-gateway:ro \
                  -v ${ALLINONE_BIN_DIR}/openclaw-light:/usr/local/bin/openclaw-light:ro"
fi

ENV_FILE_ARGS=""
if [ -n "${ALLINONE_ENV_FILE}" ] && [ -f "${ALLINONE_ENV_FILE}" ]; then
  ENV_FILE_ARGS="--env-file ${ALLINONE_ENV_FILE}"
fi
OPENCLAW_MOUNT_ARGS=""
if [ -n "${ALLINONE_OPENCLAW_DIR}" ] && [ -d "${ALLINONE_OPENCLAW_DIR}" ]; then
  OPENCLAW_MOUNT_ARGS="-v ${ALLINONE_OPENCLAW_DIR}:/data/openclaw"
fi

EXTRA_ENV_ARGS=""
if [ -n "${OPS_ENABLE_HA}" ]; then
  EXTRA_ENV_ARGS="${EXTRA_ENV_ARGS} -e OPS_ENABLE_HA=${OPS_ENABLE_HA}"
fi
if [ -n "${OPS_HA_BASE_URL}" ]; then
  EXTRA_ENV_ARGS="${EXTRA_ENV_ARGS} -e OPS_HA_BASE_URL=${OPS_HA_BASE_URL}"
fi
if [ -n "${OPS_HA_CREDENTIALS_PATH}" ]; then
  EXTRA_ENV_ARGS="${EXTRA_ENV_ARGS} -e OPS_HA_CREDENTIALS_PATH=${OPS_HA_CREDENTIALS_PATH}"
fi
if [ -n "${OPS_HA_CONFIG_DIR}" ]; then
  EXTRA_ENV_ARGS="${EXTRA_ENV_ARGS} -e OPS_HA_CONFIG_DIR=${OPS_HA_CONFIG_DIR}"
fi
if [ -n "${BACKEND_WS_HOST}" ]; then
  EXTRA_ENV_ARGS="${EXTRA_ENV_ARGS} -e BACKEND_WS_HOST=${BACKEND_WS_HOST}"
fi
if [ -n "${BACKEND_WS_PORT}" ]; then
  EXTRA_ENV_ARGS="${EXTRA_ENV_ARGS} -e BACKEND_WS_PORT=${BACKEND_WS_PORT}"
fi

mkdir -p /data/functionlog/agent-gateway /data/functionlog/openclaw-light

echo "=== 启动 Home Assistant all-in-one 容器 ==="
docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
# shellcheck disable=SC2086
docker run -d \
  --log-driver json-file \
  --log-opt max-size="${LOG_MAX_SIZE}" \
  --log-opt max-file="${LOG_MAX_FILE}" \
  --name "${CONTAINER_NAME}" \
  --net host \
  --restart always \
  --privileged \
  --cap-add NET_RAW \
  --cap-add NET_ADMIN \
  -v "${LIGHT_DATA_DIR}:/data/openclaw-light" \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v /data/functionlog:/data/functionlog \
  -e TZ="${HA_TZ}" \
  -e AGENT_GATEWAY_BACKEND="${AGENT_GATEWAY_BACKEND}" \
  -e DISABLE_JEMALLOC=true \
  --memory "${HA_MEMORY_LIMIT}" \
  ${EXTRA_ENV_ARGS} \
  ${OPENCLAW_MOUNT_ARGS} \
  ${BIN_MOUNT_ARGS} \
  ${ENV_FILE_ARGS} \
  "${IMAGE_TAG}"

echo ""
echo "=== Home Assistant all-in-one 容器已启动 ==="
echo "容器名: ${CONTAINER_NAME}"
echo "访问地址:"
echo "  - http://<device-ip>:8123"
echo "  - http://homeassistant.local:8123"
