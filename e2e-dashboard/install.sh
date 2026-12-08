#!/usr/bin/env bash
set -Eeuo pipefail

# =============================================================================
# E2E Performance Dashboard — Universal Linux One-Line Installer
#
# Usage:
#   curl -fsSL https://github.com/BrianOGG/ISV-Release/releases/download/<tag>/install.sh | sudo bash
#
# Optional environment variables:
#   E2E_PORT=3000                 Listening port (default: 3000)
#   E2E_HOST=0.0.0.0              Bind host (default: 0.0.0.0)
#   E2E_VERSION=1.0.0             Install specific version (default: latest e2e-dashboard-v*)
#   GH_MIRROR=https://ghfast.top/ Optional GitHub download accelerator prefix for China servers
#   OTA_REPO=BrianOGG/ISV-Release Public release repository
#   SKIP_CHROME=0                 Set to 1 to skip installing headless Chrome/Chromium
#   E2E_BASE_DIR=/opt/e2e-dashboard
# =============================================================================

OTA_REPO="${OTA_REPO:-BrianOGG/ISV-Release}"
OTA_TAG_PREFIX="${OTA_TAG_PREFIX:-e2e-dashboard-v}"
GH_MIRROR="${GH_MIRROR:-}"
E2E_VERSION="${E2E_VERSION:-}"
E2E_PORT="${E2E_PORT:-3000}"
E2E_HOST="${E2E_HOST:-0.0.0.0}"
BASE_DIR="${E2E_BASE_DIR:-/opt/e2e-dashboard}"
SERVICE_USER="${E2E_SERVICE_USER:-e2e}"
SERVICE_NAME="${E2E_SERVICE_NAME:-e2e-dashboard.service}"
UPDATER_SERVICE="${E2E_UPDATER_SERVICE:-e2e-dashboard-updater.service}"
SKIP_CHROME="${SKIP_CHROME:-0}"

export TZ="Asia/Shanghai"

log()  { printf '\n\033[1;34m[E2E]\033[0m %s\n' "$*"; }
warn() { printf '\n\033[1;33m[WARN]\033[0m %s\n' "$*" >&2; }
fail() { printf '\n\033[1;31m[ERROR]\033[0m %s\n' "$*" >&2; exit 1; }

if [[ "$(id -u)" -ne 0 ]]; then
  fail "请使用 root 或 sudo 运行安装脚本，例如：curl -fsSL ... | sudo bash"
fi

if [[ "$(uname -s)" != "Linux" ]]; then
  fail "此一键部署脚本仅支持 Linux 服务器"
fi

if ! command -v systemctl >/dev/null 2>&1; then
  fail "未检测到 systemd，请确认目标 Linux 系统支持 systemd"
fi

detect_arch() {
  local m
  m="$(uname -m)"
  case "${m}" in
    x86_64|amd64) echo "amd64" ;;
    aarch64|arm64) echo "arm64" ;;
    *) fail "不支持的 CPU 架构：${m}（目前支持 x86_64/amd64 与 aarch64/arm64）" ;;
  esac
}

detect_pkg_mgr() {
  if command -v apt-get >/dev/null 2>&1; then
    echo "apt"
  elif command -v dnf >/dev/null 2>&1; then
    echo "dnf"
  elif command -v yum >/dev/null 2>&1; then
    echo "yum"
  else
    echo "unknown"
  fi
}

apply_mirror() {
  local url="$1"
  if [[ -z "${GH_MIRROR}" ]]; then
    echo "${url}"
    return
  fi
  local prefix="${GH_MIRROR%/}/"
  echo "${prefix}${url}"
}

ARCH="$(detect_arch)"
PKG_MGR="$(detect_pkg_mgr)"
log "检测到环境：Linux ${ARCH}（包管理器：${PKG_MGR}），目标端口：${E2E_PORT}"

# 1. Install base runtime packages
log "1/6 安装基础系统依赖（curl / tar / python3 / ca-certificates / tzdata）..."
case "${PKG_MGR}" in
  apt)
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq curl tar gzip ca-certificates python3 tzdata sudo >/dev/null
    ;;
  dnf)
    dnf install -y -q curl tar gzip ca-certificates python3 tzdata sudo >/dev/null
    ;;
  yum)
    yum install -y -q curl tar gzip ca-certificates python3 tzdata sudo >/dev/null
    ;;
  *)
    warn "未识别的包管理器，跳过自动安装基础包，检查必需命令..."
    for cmd in curl tar gzip python3; do
      command -v "${cmd}" >/dev/null 2>&1 || fail "缺少必需命令：${cmd}"
    done
    ;;
esac

# Configure Beijing timezone if timedatectl is available
if command -v timedatectl >/dev/null 2>&1; then
  timedatectl set-timezone Asia/Shanghai 2>/dev/null || true
fi

# 2. Install headless Chrome / Chromium for cloud auto-login (compatible across distros)
install_browser() {
  if [[ "${SKIP_CHROME}" == "1" ]]; then
    log "2/6 已设置 SKIP_CHROME=1，跳过浏览器安装"
    return 0
  fi
  if command -v google-chrome-stable >/dev/null 2>&1 || command -v google-chrome >/dev/null 2>&1 || command -v chromium >/dev/null 2>&1 || command -v chromium-browser >/dev/null 2>&1; then
    log "2/6 已检测到本机 Chrome/Chromium，跳过重复安装"
    return 0
  fi
  log "2/6 安装无头浏览器与中文字体（用于云端自动登录）..."
  case "${PKG_MGR}" in
    apt)
      apt-get install -y -qq \
        libnss3 libatk1.0-0 libatk-bridge2.0-0 libcups2 libdrm2 libxkbcommon0 \
        libxcomposite1 libxdamage1 libxfixes3 libxrandr2 libgbm1 libasound2 \
        libpango-1.0-0 libcairo2 fonts-noto-cjk 2>/dev/null || true
      if [[ "${ARCH}" == "amd64" ]]; then
        local deb="/tmp/google-chrome-stable_current_amd64.deb"
        if curl -fsSL --connect-timeout 15 --max-time 180 -o "${deb}" "https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb"; then
          apt-get install -y -qq "${deb}" >/dev/null || apt-get install -f -y -qq >/dev/null
          rm -f "${deb}"
        else
          warn "Google Chrome 官方源访问失败，回退安装系统 Chromium..."
          apt-get install -y -qq chromium || apt-get install -y -qq chromium-browser || warn "Chromium 安装失败，可稍后手动安装或改用手动贴 Cookie"
        fi
      else
        apt-get install -y -qq chromium || apt-get install -y -qq chromium-browser || warn "ARM64 Chromium 安装失败，可稍后手动安装或改用手动贴 Cookie"
      fi
      ;;
    dnf|yum)
      "${PKG_MGR}" install -y -q \
        nss atk at-spi2-atk cups-libs libdrm libxkbcommon libXcomposite \
        libXdamage libXfixes libXrandr mesa-libgbm alsa-lib pango cairo \
        google-noto-sans-cjk-sc-fonts 2>/dev/null || true
      if [[ "${ARCH}" == "amd64" ]]; then
        local rpm="/tmp/google-chrome-stable_current_x86_64.rpm"
        if curl -fsSL --connect-timeout 15 --max-time 180 -o "${rpm}" "https://dl.google.com/linux/direct/google-chrome-stable_current_x86_64.rpm"; then
          "${PKG_MGR}" install -y -q "${rpm}" >/dev/null || warn "Google Chrome RPM 安装失败，尝试 Chromium..."
          rm -f "${rpm}"
        fi
      fi
      if ! command -v google-chrome-stable >/dev/null 2>&1 && ! command -v google-chrome >/dev/null 2>&1; then
        "${PKG_MGR}" install -y -q epel-release 2>/dev/null || true
        "${PKG_MGR}" install -y -q chromium || warn "Chromium 安装失败，可稍后手动安装或改用手动贴 Cookie"
      fi
      ;;
    *)
      warn "请手动安装 google-chrome-stable 或 chromium 以启用云端自动登录"
      ;;
  esac
}
install_browser

# 3. Create service user & persistent directory layout
log "3/6 初始化运行目录：${BASE_DIR}"
if ! id -u "${SERVICE_USER}" >/dev/null 2>&1; then
  useradd --system --home-dir "${BASE_DIR}" --shell /usr/sbin/nologin "${SERVICE_USER}" 2>/dev/null \
    || useradd --system --home-dir "${BASE_DIR}" --shell /sbin/nologin "${SERVICE_USER}"
fi
mkdir -p \
  "${BASE_DIR}/releases" \
  "${BASE_DIR}/bin" \
  "${BASE_DIR}/data/crawler" \
  "${BASE_DIR}/data/crawler/home/.config" \
  "${BASE_DIR}/data/crawler/home/.cache" \
  "${BASE_DIR}/data/crawler/home/.local/share" \
  "${BASE_DIR}/data/backups"

# 4. Query release metadata & download binary tarball
log "4/6 从 ${OTA_REPO} 获取最新发行版（前缀：${OTA_TAG_PREFIX}，架构：linux-${ARCH}）..."
TMP_DIR="$(mktemp -d /tmp/e2e-install-XXXXXX)"
trap 'rm -rf "${TMP_DIR}"' EXIT

META_ENV="$(python3 - "${OTA_REPO}" "${OTA_TAG_PREFIX}" "${ARCH}" "${E2E_VERSION}" "${GH_MIRROR}" <<'PY'
import json, re, shlex, sys, urllib.request

repo, prefix, arch, want_ver, mirror = sys.argv[1:6]
want_ver = want_ver.lstrip("v").strip()

def fetch_json(url):
    req = urllib.request.Request(url, headers={
        "Accept": "application/vnd.github+json",
        "User-Agent": "E2E-Dashboard-Installer/1.0",
    })
    with urllib.request.urlopen(req, timeout=25) as resp:
        return json.loads(resp.read().decode("utf-8"))

def with_mirror(url):
    m = mirror.strip()
    if not m:
        return url
    return m.rstrip("/") + "/" + url

def semver_key(ver):
    m = re.match(r"^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?$", ver.strip())
    if not m:
        return None
    maj, mn, pt = int(m.group(1)), int(m.group(2)), int(m.group(3))
    pre = m.group(4)
    if not pre:
        return (maj, mn, pt, 1, ())
    return (maj, mn, pt, 0, tuple((0, int(x)) if x.isdigit() else (1, x) for x in pre.split(".")))

releases = fetch_json(f"https://api.github.com/repos/{repo}/releases?per_page=30")
candidates = []
for rel in releases:
    if rel.get("draft"):
        continue
    tag = str(rel.get("tag_name") or "").strip()
    if not tag.startswith(prefix):
        continue
    ver = tag[len(prefix):].lstrip("v")
    if want_ver and ver != want_ver:
        continue
    sk = semver_key(ver)
    if sk is None:
        continue
    candidates.append((sk, ver, tag, rel))

if not candidates:
    sys.stderr.write(f"未在 {repo} 找到匹配的发行版（前缀={prefix} 版本={want_ver or 'latest'}）\n")
    sys.exit(2)

candidates.sort(key=lambda item: item[0], reverse=True)
_, version, tag, rel = candidates[0]
assets = rel.get("assets") or []

manifest = None
for a in assets:
    if a.get("name") == "e2e-dashboard-manifest.json":
        raw_url = a.get("browser_download_url", "")
        try:
            manifest = fetch_json(with_mirror(raw_url))
        except Exception:
            manifest = fetch_json(raw_url)
        break

plat_key = f"linux-{arch}"
dl_url = ""
sha256 = ""
if isinstance(manifest, dict):
    entry = (manifest.get("assets") or {}).get(plat_key)
    if isinstance(entry, dict):
        dl_url = str(entry.get("url") or "")
        sha256 = str(entry.get("sha256") or "").lower()

if not dl_url:
    for a in assets:
        name = str(a.get("name") or "")
        if name.startswith(f"e2e-dashboard-{plat_key}-") and name.endswith(".tar.gz"):
            dl_url = str(a.get("browser_download_url") or "")
            break

if not dl_url:
    sys.stderr.write(f"版本 v{version} 不包含 {plat_key} 安装包\n")
    sys.exit(3)

print(f"RESOLVED_VERSION={shlex.quote(version)}")
print(f"RESOLVED_TAG={shlex.quote(tag)}")
print(f"RESOLVED_URL={shlex.quote(dl_url)}")
print(f"RESOLVED_SHA256={shlex.quote(sha256)}")
PY
)"
eval "${META_ENV}"

TARBALL="${TMP_DIR}/e2e-dashboard.tar.gz"
MIRRORED_URL="$(apply_mirror "${RESOLVED_URL}")"
log "正在下载 v${RESOLVED_VERSION}（linux-${ARCH}）..."
if ! curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 --max-time 600 -o "${TARBALL}" "${MIRRORED_URL}"; then
  if [[ "${MIRRORED_URL}" != "${RESOLVED_URL}" ]]; then
    warn "镜像下载失败，回退直连 GitHub Release..."
    curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 --max-time 600 -o "${TARBALL}" "${RESOLVED_URL}"
  else
    fail "下载失败：${RESOLVED_URL}（如为国内服务器，可传 GH_MIRROR=https://ghfast.top/ 重试）"
  fi
fi

if [[ -n "${RESOLVED_SHA256}" ]]; then
  ACTUAL_SHA="$(sha256sum "${TARBALL}" | awk '{print tolower($1)}')"
  if [[ "${ACTUAL_SHA}" != "${RESOLVED_SHA256}" ]]; then
    fail "SHA256 校验失败！期望 ${RESOLVED_SHA256}，实际 ${ACTUAL_SHA}"
  fi
  log "SHA256 校验通过：${ACTUAL_SHA:0:16}..."
fi

STAGE_DIR="${TMP_DIR}/extract"
mkdir -p "${STAGE_DIR}"
tar -xzf "${TARBALL}" -C "${STAGE_DIR}"
SRC_DIR="${STAGE_DIR}"
if [[ ! -x "${SRC_DIR}/e2e-dashboard" ]]; then
  FOUND_BIN="$(find "${STAGE_DIR}" -maxdepth 3 -type f -name 'e2e-dashboard' | head -n 1 || true)"
  [[ -n "${FOUND_BIN}" ]] || fail "安装包内未找到 e2e-dashboard 可执行文件"
  SRC_DIR="$(dirname "${FOUND_BIN}")"
fi

TARGET_PATH="${BASE_DIR}/releases/v${RESOLVED_VERSION}"
if [[ -d "${TARGET_PATH}" ]]; then
  TARGET_PATH="${BASE_DIR}/releases/v${RESOLVED_VERSION}_$(date '+%Y%m%d%H%M%S')"
fi
mv "${SRC_DIR}" "${TARGET_PATH}"
chmod +x "${TARGET_PATH}/e2e-dashboard"

# Install OTA helper bundled inside the release package
if [[ -f "${TARGET_PATH}/bin/e2e-ota-apply" ]]; then
  install -m 0755 "${TARGET_PATH}/bin/e2e-ota-apply" "${BASE_DIR}/bin/e2e-ota-apply"
else
  warn "压缩包内未附带 bin/e2e-ota-apply，将尝试从同目录加载"
fi

ln -sfn "${TARGET_PATH}" "${BASE_DIR}/.current.next"
mv -Tf "${BASE_DIR}/.current.next" "${BASE_DIR}/current"

# 5. Create persistent .env on first install (never overwrite existing secrets)
ENV_FILE="${BASE_DIR}/.env"
if [[ ! -f "${ENV_FILE}" ]]; then
  log "5/6 首次安装：生成服务端配置 ${ENV_FILE}（默认端口 ${E2E_PORT}，北京时间）"
  AUTH_SECRET="$(python3 -c 'import secrets; print(secrets.token_hex(32))')"
  CRAWLER_KEY="$(python3 -c 'import secrets; print(secrets.token_hex(32))')"
  CHROME_DETECTED="$(command -v google-chrome-stable || command -v google-chrome || command -v chromium || command -v chromium-browser || true)"
  cat > "${ENV_FILE}" <<EOF
HOST=${E2E_HOST}
PORT=${E2E_PORT}
TZ=Asia/Shanghai
FRONTEND_ORIGIN=*
SQLITE_PATH=${BASE_DIR}/data/e2e_backup.sqlite3
WEB_ROOT=${BASE_DIR}/current/web
CRAWLER_DATA_DIR=${BASE_DIR}/data/crawler
E2E_CHROME_PATH=${CHROME_DETECTED}
AUTH_SECRET=${AUTH_SECRET}
AUTH_TOKEN_TTL_SECONDS=28800
CRAWLER_ENCRYPTION_KEY=${CRAWLER_KEY}
CRAWLER_YUNTU_POLL_INTERVAL_SECONDS=180
CRAWLER_YUNTU_POLL_MAX_SECONDS=7200
OTA_REPO=${OTA_REPO}
OTA_TAG_PREFIX=${OTA_TAG_PREFIX}
OTA_MIRROR=${GH_MIRROR}
OTA_BASE_DIR=${BASE_DIR}
OTA_UPDATER_SERVICE=${UPDATER_SERVICE}
EOF
  chmod 600 "${ENV_FILE}"
else
  log "5/6 保留现有配置文件 ${ENV_FILE}（不覆盖已有密钥与端口）"
fi

chown -R "${SERVICE_USER}:${SERVICE_USER}" "${BASE_DIR}/releases" "${BASE_DIR}/data" "${ENV_FILE}"
chown -h "${SERVICE_USER}:${SERVICE_USER}" "${BASE_DIR}/current"

# 6. Install systemd units + least-privilege sudoers rule for OTA
log "6/6 注册 systemd 服务（端口 ${E2E_PORT}）与独立 OTA 更新单元..."
cat > "/etc/systemd/system/${SERVICE_NAME}" <<EOF
[Unit]
Description=E2E Performance Dashboard & Integrated Crawler
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${SERVICE_USER}
Group=${SERVICE_USER}
WorkingDirectory=${BASE_DIR}
EnvironmentFile=${ENV_FILE}
Environment=TZ=Asia/Shanghai
Environment=PYTHONUNBUFFERED=1
Environment=HOME=${BASE_DIR}/data/crawler/home
Environment=XDG_CONFIG_HOME=${BASE_DIR}/data/crawler/home/.config
Environment=XDG_CACHE_HOME=${BASE_DIR}/data/crawler/home/.cache
Environment=XDG_DATA_HOME=${BASE_DIR}/data/crawler/home/.local/share
ExecStart=${BASE_DIR}/current/e2e-dashboard
Restart=always
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

cat > "/etc/systemd/system/${UPDATER_SERVICE}" <<EOF
[Unit]
Description=E2E Performance Dashboard Atomic OTA Updater
After=network-online.target

[Service]
Type=oneshot
User=root
Environment=TZ=Asia/Shanghai
Environment=E2E_BASE_DIR=${BASE_DIR}
Environment=E2E_SERVICE_NAME=${SERVICE_NAME}
Environment=E2E_SERVICE_USER=${SERVICE_USER}
ExecStart=${BASE_DIR}/bin/e2e-ota-apply
EOF

SUDOERS_TMP="${TMP_DIR}/e2e-dashboard-ota"
{
  printf '%s ALL=(root) NOPASSWD: /usr/bin/systemctl start --no-block %s\n' "${SERVICE_USER}" "${UPDATER_SERVICE}"
  if [[ -x /bin/systemctl ]]; then
    printf '%s ALL=(root) NOPASSWD: /bin/systemctl start --no-block %s\n' "${SERVICE_USER}" "${UPDATER_SERVICE}"
  fi
} > "${SUDOERS_TMP}"
chmod 0440 "${SUDOERS_TMP}"
if command -v visudo >/dev/null 2>&1; then
  visudo -cf "${SUDOERS_TMP}" >/dev/null || fail "sudoers 语法校验失败"
fi
install -m 0440 -o root -g root "${SUDOERS_TMP}" /etc/sudoers.d/e2e-dashboard-ota

systemctl daemon-reload
systemctl enable "${SERVICE_NAME}" >/dev/null
systemctl restart "${SERVICE_NAME}"

# Read effective PORT from .env in case of re-run
ACTIVE_PORT="$(grep -E '^PORT=' "${ENV_FILE}" | tail -n 1 | cut -d= -f2- | tr -d ' "\r' || echo "${E2E_PORT}")"
ACTIVE_PORT="${ACTIVE_PORT:-${E2E_PORT}}"

log "等待服务健康检查：http://127.0.0.1:${ACTIVE_PORT}/health"
OK=0
for _ in $(seq 1 40); do
  if curl -fsS --max-time 3 "http://127.0.0.1:${ACTIVE_PORT}/health" >/dev/null 2>&1; then
    OK=1
    break
  fi
  sleep 1
done

if [[ "${OK}" -ne 1 ]]; then
  warn "服务未在 40 秒内通过健康检查，最近日志如下："
  journalctl -u "${SERVICE_NAME}" -n 40 --no-pager || true
  exit 1
fi

HEALTH_JSON="$(curl -fsS "http://127.0.0.1:${ACTIVE_PORT}/health")"
cat <<EOF

====================================================================
  E2E Performance Dashboard 部署成功！
  - 当前版本：v${RESOLVED_VERSION} (linux-${ARCH})
  - 监听地址：http://0.0.0.0:${ACTIVE_PORT}（供你的反代转发至 127.0.0.1:${ACTIVE_PORT}）
  - 数据目录：${BASE_DIR}/data/
  - 配置文件：${ENV_FILE}
  - 健康检查：${HEALTH_JSON}
  - 服务管理：systemctl status|restart ${SERVICE_NAME}
  - 查看日志：journalctl -u ${SERVICE_NAME} -f
  - 后续更新：登录管理员账号 -> 管理面板 -> 系统更新（一键 OTA）
====================================================================
EOF
