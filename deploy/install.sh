#!/usr/bin/env bash
# =============================================================================
# deploy/install.sh — Bộ cài đặt PoHe cho Ubuntu
# Người dùng: sudo ./deploy/install.sh [--help]
# =============================================================================
set -Eeuo pipefail

# PoHe: biến môi trường TÊN CŨ (HERMES_PLUS_*, HERMES_POCLIP_*) vẫn được nhận — sao sang tên mới nếu tên mới chưa đặt.
for _legacy_v in $(compgen -e | grep -E '^(HERMES_PLUS_|HERMES_POCLIP_)' || true); do
  case "$_legacy_v" in
    HERMES_PLUS_*)   _new_v="POH_${_legacy_v#HERMES_PLUS_}" ;;
    HERMES_POCLIP_*) _new_v="POH_POCLIP_${_legacy_v#HERMES_POCLIP_}" ;;
  esac
  if [[ -z "${!_new_v:-}" ]]; then export "$_new_v=${!_legacy_v}"; fi
done
unset _legacy_v _new_v

readonly _INSTALLER_VERSION="1.0.0"
readonly _DEFAULT_REPO="https://github.com/anhvt78/PoHe.git"
readonly _DEFAULT_REF="release"      # nhánh phát hành (cây mã đã dựng sẵn giao diện); "main" = kho đầy đủ kiểu cũ
readonly _DEFAULT_INSTALL_DIR="/opt/poh"
readonly _DEFAULT_DATA_DIR="/var/lib/poh"
readonly _DEFAULT_PORT="9119"
readonly _DEFAULT_PROFILE="default"
readonly _DEFAULT_DASHBOARD_USER="President"
_POHE_SRC_SUBDIR="poh-app"      # máy cài trước khi đổi tên thư mục: xem khối «bố cục cũ» sau phần đọc tham số
_SVC_DASHBOARD="poh-dashboard"      # máy cài từ trước khi đổi tên: xem khối «bố cục cũ» sau phần đọc tham số
_SVC_GATEWAY="poh-gateway"
_SVC_WATCHDOG="poh-watchdog"
_SVC_POSTGRES="poh-postgres"        # người giữ PostgreSQL, chỉ có khi cài với --with-postgres
readonly _PY_MIN="3.11"          # Python tối thiểu — hermes-agent yêu cầu
# Gói apt tối thiểu cần có
readonly _APT_PKGS="python3-venv python3-pip python3-dev git curl ca-certificates build-essential rsync openssh-client"

# --------------------------------------------------------------------------
# Màu sắc & logging
# --------------------------------------------------------------------------
if [[ -t 1 && -t 2 ]]; then
  _R='\033[0;31m' _Y='\033[1;33m' _G='\033[0;32m'
  _C='\033[0;36m' _B='\033[1m'   _N='\033[0m'
else
  _R='' _Y='' _G='' _C='' _B='' _N=''
fi

log_info()  { printf "${_C}[INFO]${_N}  %s\n"    "$*"; }
log_warn()  { printf "${_Y}[WARN]${_N}  %s\n"    "$*" >&2; }
log_err()   { printf "${_R}[LỖI]${_N}   %s\n"    "$*" >&2; }
log_ok()    { printf "${_G}[ OK ]${_N}  %s\n"    "$*"; }
log_step()  { printf "\n${_B}══════ %s ══════${_N}\n" "$*"; }
die()       { log_err "$*"; exit 1; }

# Bắt lỗi không ngờ
trap 'log_err "Lỗi tại dòng $LINENO (lệnh: $BASH_COMMAND). Dừng."; exit 1' ERR

# --------------------------------------------------------------------------
# Tiện ích
# --------------------------------------------------------------------------
mask_secret() {
  local s="${1:-}" len="${#1}"
  if (( len == 0 )); then printf '(trống)'; return; fi
  if (( len <= 8  )); then printf '****'; return; fi
  printf '%s...%s' "${s:0:4}" "${s: -4}"
}

_gen_b64()   { python3 -c "import secrets,base64; print(base64.urlsafe_b64encode(secrets.token_bytes(${1:-32})).decode().rstrip('='))"; }
_gen_pass()  { python3 -c "import secrets,string; pool=string.ascii_letters+string.digits; print(''.join(secrets.choice(pool) for _ in range(20)))"; }

# Sinh hash mật khẩu bằng stdlib scrypt (không cần venv)
_hash_password() {
  local pw="$1"
  HASH_INPUT="$pw" python3 - <<'PYEOF'
import hashlib, secrets, base64, os
pw  = os.environ['HASH_INPUT'].encode('utf-8')
salt = secrets.token_bytes(16)
dk   = hashlib.scrypt(pw, salt=salt, n=16384, r=8, p=1, dklen=32, maxmem=0)
print(f"scrypt$16384$8$1${base64.b64encode(salt).decode()}${base64.b64encode(dk).decode()}")
PYEOF
}

# Mật khẩu bảng điều khiển do người dùng gõ: tối thiểu 10 ký tự và phải gõ lại hai lần khớp nhau.
readonly _MIN_PASSWORD_LEN=10
# $1 = lần gõ thứ nhất, $2 = lần gõ lại. rc 0 = hợp lệ, 1 = quá ngắn, 2 = hai lần không khớp.
_check_new_password() {
  [[ "${#1}" -ge "$_MIN_PASSWORD_LEN" ]] || return 1
  [[ "$1" == "$2" ]] || return 2
  return 0
}
# Hỏi tối đa 3 lần (Enter để trống = tự sinh). Hợp lệ thì gán DASHBOARD_PASSWORD; hết 3 lần mà vẫn sai thì để trống → tự sinh.
_prompt_dashboard_password() {
  local p1 p2 try rc
  for try in 1 2 3; do
    read -rsp "$(printf "${_C}[NHẬP]${_N} Mật khẩu bảng điều khiển (tối thiểu ${_MIN_PASSWORD_LEN} ký tự, Enter để tự sinh): ")" p1; echo
    [[ -z "$p1" ]] && return 0
    read -rsp "$(printf "${_C}[NHẬP]${_N} Gõ lại mật khẩu: ")" p2; echo
    rc=0; _check_new_password "$p1" "$p2" || rc=$?
    case "$rc" in
      0) DASHBOARD_PASSWORD="$p1"; return 0 ;;
      1) log_warn "Mật khẩu quá ngắn — cần tối thiểu ${_MIN_PASSWORD_LEN} ký tự. Gõ lại (lần ${try}/3)." ;;
      *) log_warn "Hai lần gõ không khớp. Gõ lại (lần ${try}/3)." ;;
    esac
  done
  log_warn "Nhập sai 3 lần — bộ cài sẽ tự sinh mật khẩu và in ra ở cuối."
  return 0
}

# ── Hãng AI: MỘT nơi khai cho bộ cài ──
# mã nhà cung cấp (đúng mã trong lõi) | tên hiển thị | tên biến chứa khoá | mô hình gợi ý | địa chỉ kiểm khoá
_AI_PROVIDERS=(
  "deepseek|DeepSeek|DEEPSEEK_API_KEY|deepseek-flash|https://api.deepseek.com/v1/models"
  "anthropic|Claude (Anthropic)|ANTHROPIC_API_KEY|claude-sonnet-5|https://api.anthropic.com/v1/models"
  "openai-api|OpenAI (GPT)|OPENAI_API_KEY|gpt-6-luna|https://api.openai.com/v1/models"
  "gemini|Google Gemini|GOOGLE_API_KEY|gemini-3.8-flash|https://generativelanguage.googleapis.com/v1beta/models"
  "openrouter|OpenRouter (một khoá, nhiều hãng)|OPENROUTER_API_KEY|anthropic/claude-sonnet-5.5|https://openrouter.ai/api/v1/key"
  "xai|Grok (xAI)|XAI_API_KEY|grok-4.6|https://api.x.ai/v1/models"
  "kimi-coding|Kimi (Moonshot)|KIMI_API_KEY|kimi-k3|"
  "zai|GLM (Z.ai)|GLM_API_KEY|glm-5.3|"
  "alibaba|Qwen (Alibaba)|DASHSCOPE_API_KEY|qwen3.7-plus|https://dashscope-intl.aliyuncs.com/compatible-mode/v1/models"
)
AI_LABEL="" AI_KEY_VAR="" AI_MODEL_HINT="" AI_CHECK_URL=""

# Hãng ngoài bảng (máy chủ tương thích OpenAI): mã «custom:<tên>» + địa chỉ AI_BASE_URL, ghi vào mục «providers:» của config.yaml
_ai_custom_ok() { [[ "$1" =~ ^custom:[a-z][a-z0-9-]{0,30}$ && "$2" =~ ^https?://[A-Za-z0-9][A-Za-z0-9._:/%~-]*$ ]]; }
_ai_clean_url() { local u="${1//[[:space:]]/}"; u="${u%/}"; u="${u%/chat/completions}"; printf '%s' "${u%/}"; }

# Nạp thông tin một hãng vào các biến AI_*; trả 1 nếu không có trong bảng
_ai_load() {
  local row id
  if _ai_custom_ok "$1" "${AI_BASE_URL:-}"; then
    AI_PROVIDER="$1" AI_LABEL="${1#custom:}" AI_MODEL_HINT="" AI_CHECK_URL="${AI_BASE_URL}/chat/completions"
    AI_KEY_VAR="${AI_LABEL^^}"; AI_KEY_VAR="${AI_KEY_VAR//-/_}_API_KEY"
    return 0
  fi
  for row in "${_AI_PROVIDERS[@]}"; do
    IFS='|' read -r id AI_LABEL AI_KEY_VAR AI_MODEL_HINT AI_CHECK_URL <<< "$row"
    if [[ "$id" == "$1" ]]; then AI_PROVIDER="$id"; return 0; fi
  done
  AI_LABEL="$1" AI_KEY_VAR="" AI_MODEL_HINT="" AI_CHECK_URL=""
  return 1
}

# Nhà cung cấp / mô hình đang đặt trong config.yaml (khối «model:»)
_cfg_model_field() {
  awk -v f="$2" '/^model:/{m=1;next} /^[^ #]/{m=0} m && $1==f":"{gsub(/["\047]/,"",$2);print $2;exit}' "$1" 2>/dev/null || true
}

_prompt_ai_provider() {
  local i=0 row id label rest choice
  printf '\n%s[CHỌN]%s Hãng AI cho nhân viên (đổi hoặc thêm hãng khác sau trong bảng điều khiển):\n' "$_C" "$_N"
  for row in "${_AI_PROVIDERS[@]}"; do
    i=$(( i + 1 )); IFS='|' read -r id label rest <<< "$row"; printf '   %d) %s\n' "$i" "$label"
  done
  i=$(( i + 1 )); printf '   %d) %s\n' "$i" "Hãng khác — tự nhập địa chỉ (ví dụ FPT: https://token-api.fpt.ai/v1)"
  while true; do
    read -rp "$(printf "${_C}[NHẬP]${_N} Chọn 1-${i} (Enter = 1): ")" choice || choice=""
    choice="${choice:-1}"
    if [[ "$choice" =~ ^[0-9]{1,2}$ ]] && (( 10#$choice >= 1 && 10#$choice <= i )); then break; fi
    log_warn "Hãy gõ một số từ 1 đến ${i}."
  done
  AI_BASE_URL=""
  if (( 10#$choice == i )); then _prompt_ai_custom; return; fi
  IFS='|' read -r id rest <<< "${_AI_PROVIDERS[$(( 10#$choice - 1 ))]}"
  _ai_load "$id"
}

# Hãng ngoài bảng: hỏi tên ngắn, địa chỉ, tên mô hình. Hết đầu vào thì dừng hẳn, không lặp vô tận.
_prompt_ai_custom() {
  local name="" url="" model=""
  while true; do
    read -rp "$(printf "${_C}[NHẬP]${_N} Tên ngắn của hãng, chữ thường không dấu (ví dụ fpt): ")" name || die "Chưa nhập tên hãng AI."
    name="${name,,}"; if _ai_custom_ok "custom:${name}" "https://x"; then break; fi
    log_warn "Tên chỉ gồm chữ thường không dấu, số, dấu gạch ngang và bắt đầu bằng chữ."
  done
  while true; do
    read -rp "$(printf "${_C}[NHẬP]${_N} Địa chỉ API (thường kết thúc bằng /v1): ")" url || die "Chưa nhập địa chỉ API của hãng AI."
    url=$(_ai_clean_url "$url"); if _ai_custom_ok "custom:${name}" "$url"; then break; fi
    log_warn "Địa chỉ phải bắt đầu bằng https:// (hoặc http:// với máy chủ nội bộ)."
  done
  while true; do
    read -rp "$(printf "${_C}[NHẬP]${_N} Tên mô hình, đúng như hãng ghi (ví dụ VN:DeepSeek-V4.1-Flash): ")" model || die "Chưa nhập tên mô hình."
    if _ai_model_ok "$model"; then break; fi
    log_warn "Tên mô hình chỉ gồm chữ, số và . _ : / @ + -"
  done
  AI_BASE_URL="$url"; AI_MODEL="$model"; _ai_load "custom:${name}"
}

# Danh mục mô hình lấy từ chính mã vừa cài, để không phải chép tên mô hình vào bộ cài
_ai_models() {
  local h; h=$(mktemp -d /tmp/poh_mdl_XXXXXXXX)
  POHE_HOME="$h" HOME="$h" PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$POHE_SRC_DIR" timeout 60 "$VENV_PYTHON" - "$1" 2>/dev/null <<'PYEOF' || true
import sys
from poh_cli.models import _PROVIDER_MODELS
from poh_cli.models_catalog_static import OPENROUTER_MODELS
pid = sys.argv[1]
names = [m for m, _ in OPENROUTER_MODELS] if pid == "openrouter" else list(_PROVIDER_MODELS.get(pid) or [])
print("\n".join(names))
PYEOF
  rm -rf "$h"
}

_prompt_ai_model() {
  local -a list=("$AI_MODEL_HINT"); local m i=0 choice
  while IFS= read -r m; do
    if [[ -n "$m" && "$m" != "$AI_MODEL_HINT" && ${#list[@]} -lt 9 ]]; then list+=("$m"); fi
  done <<< "$(_ai_models "$AI_PROVIDER")"
  printf '\n%s[CHỌN]%s Mô hình %s:\n' "$_C" "$_N" "$AI_LABEL"
  for m in "${list[@]}"; do i=$(( i + 1 )); printf '   %d) %s%s\n' "$i" "$m" "$( [[ $i -eq 1 ]] && printf ' (gợi ý)' || true )"; done
  while true; do
    read -rp "$(printf "${_C}[NHẬP]${_N} Chọn số, hoặc gõ tên mô hình khác (Enter = 1): ")" choice || choice=""
    choice="${choice:-1}"
    if [[ "$choice" =~ ^[0-9]+$ ]]; then
      if (( ${#choice} <= 2 && 10#$choice >= 1 && 10#$choice <= i )); then AI_MODEL="${list[$(( 10#$choice - 1 ))]}"; return 0; fi
    elif _ai_model_ok "$choice"; then AI_MODEL="$choice"; return 0; fi
    log_warn "Hãy gõ số từ 1 đến ${i}, hoặc tên mô hình chỉ gồm chữ, số và . _ : / @ + -"
  done
}
_ai_model_ok() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._:/@+-]{0,127}$ ]]; }

# Khoá Claude dạng sk-ant-oat… là token Claude Code: phải nằm ở biến riêng, để ở ANTHROPIC_API_KEY thì bị từ chối
_ai_key_var_for() {
  if [[ "$AI_PROVIDER" == "anthropic" && "$1" == sk-ant-oat* ]]; then printf 'CLAUDE_CODE_OAUTH_TOKEN'; else printf '%s' "$AI_KEY_VAR"; fi
}

# In mã HTTP khi hỏi thử nhà cung cấp; khoá đi qua đầu vào chuẩn nên không lộ trong danh sách tiến trình
_ai_check_key() {
  local head="Authorization: Bearer $1"
  case "$AI_PROVIDER" in
    anthropic) head="x-api-key: $1" ;;
    gemini)    head="x-goog-api-key: $1" ;;
  esac
  if [[ "$AI_PROVIDER" == custom:* ]]; then          # hãng tự khai: hỏi thử đúng mô hình một câu rất ngắn, vì có nơi mở danh sách mô hình mà không cần khoá
    curl -s -o /dev/null -w '%{http_code}' --connect-timeout 10 --max-time 40 -H 'Content-Type: application/json' -H @- \
      -d "{\"model\":\"${AI_MODEL}\",\"max_tokens\":16,\"messages\":[{\"role\":\"user\",\"content\":\"ping\"}]}" "$AI_CHECK_URL" 2>/dev/null <<< "$head" || printf 'ERR'
    return 0
  fi
  curl -s -o /dev/null -w '%{http_code}' --connect-timeout 10 --max-time 10 -H 'anthropic-version: 2023-06-01' -H @- "$AI_CHECK_URL" 2>/dev/null <<< "$head" || printf 'ERR'
}

_prompt_ai_key() { read -rsp "$(printf "${_C}[NHẬP]${_N} Khoá API %s (Enter để thêm sau): " "$AI_LABEL")" API_KEY || API_KEY=""; echo; }

# Thử khoá ngay khi vừa có. Khoá bị từ chối: có người ngồi máy thì cho dán lại hoặc chọn hãng khác, không thì chỉ cảnh báo.
_ai_verify_key() {
  local http again hint
  while [[ -n "$API_KEY" && -n "$AI_CHECK_URL" && "$API_KEY" != sk-ant-oat* ]]; do
    log_info "Đang kiểm tra khoá ${AI_LABEL} ($(mask_secret "$API_KEY")) ..."
    http=$(_ai_check_key "$API_KEY")
    if [[ "$http" == "200" ]]; then log_ok "Khoá API hợp lệ (HTTP 200)."; return 0; fi
    if [[ "$http" =~ ^(400|401|403)$ ]]; then
      log_warn "${AI_LABEL} TỪ CHỐI khoá này (HTTP ${http}). Khoá sai, hoặc là khoá của hãng khác."
    elif [[ "$http" == "404" && "$AI_PROVIDER" == custom:* ]]; then
      log_warn "Địa chỉ ${AI_BASE_URL} không có dịch vụ hoặc không có mô hình ${AI_MODEL} (HTTP 404)."
    else
      log_info "Không kiểm tra được khoá API (HTTP ${http}: mạng hoặc hãng đang bận) — bỏ qua."; return 0
    fi
    if [[ "$INTERACTIVE" != "true" ]]; then
      log_warn "Cài đặt vẫn hoàn tất nhưng nhân viên AI sẽ không làm việc được — kiểm tra lại khoá, tên mô hình và hãng ${AI_LABEL}."
      return 0
    fi
    hint=""; [[ -f "$CONFIG_FILE" ]] || hint=", gõ «doi» để chọn hãng khác"
    read -rsp "$(printf "${_C}[NHẬP]${_N} Dán lại khoá${hint}, hoặc Enter để cài tiếp và thêm khoá sau: ")" again || again=""; echo
    if [[ -z "$again" ]]; then API_KEY=""; return 0; fi
    if [[ "${again,,}" == "doi" && -n "$hint" ]]; then
      AI_MODEL=""; _prompt_ai_provider; _prompt_ai_key
      if [[ -z "$AI_MODEL" ]]; then _prompt_ai_model; fi
    else
      API_KEY="$again"; _AI_KEY_RETYPED="true"
    fi
  done
}

# Thay (hoặc thêm) một khoá trong .env, giữ nguyên quyền và chủ tệp
_replace_env_key() {
  local rest; rest=$(grep -vE "^${1}=" "$ENV_DATA_FILE" || true)
  printf '%s\n%s=%s\n' "$rest" "$1" "$2" > "$ENV_DATA_FILE"
}

# Thêm khoá vào .env nếu chưa có — idempotent (chạy 2 lần không đổi tệp)
_ensure_env_key() {
  local key="$1" val="$2"
  grep -qE "^${key}=" "$ENV_DATA_FILE" 2>/dev/null && return 0
  printf '%s=%s\n' "$key" "$val" >> "$ENV_DATA_FILE"
}

check_port_free() {
  local port="$1"
  if ss -ltn 2>/dev/null | grep -qE ":${port}[[:space:]]"; then
    local pid="" proc="?" _cmdline=""
    pid=$(ss -ltnp 2>/dev/null | grep ":${port} " | grep -oP 'pid=\K[0-9]+' | head -1 || true)
    [[ -n "$pid" ]] && proc=$(ps -p "$pid" -o comm= 2>/dev/null || echo "?")
    [[ -n "$pid" ]] && _cmdline=$(tr '\0' ' ' < "/proc/${pid}/cmdline" 2>/dev/null || true)
    # Nếu cổng do chính dịch vụ PoHe của bản cài này đang chiếm → bỏ qua (idempotent)
    if systemctl is-active --quiet "${_SVC_DASHBOARD}" 2>/dev/null \
       && printf '%s' "$_cmdline" | grep -qF "${VENV_DIR}/bin/python" 2>/dev/null \
       && printf '%s' "$_cmdline" | grep -qE "(poh|hermes)_cli\.main" 2>/dev/null; then
      log_info "Cổng ${port} đang do dịch vụ PoHe của bản cài này dùng — bỏ qua kiểm tra."
      return 0
    fi
    log_err "Cổng ${port} đang bị chiếm (PID=${pid:-?}, tiến trình=${proc})."
    log_info "Gợi ý: đổi cổng bằng --port <cổng_khác> (ví dụ: --port 9120)"
    return 1
  fi
  return 0
}

# Trả về 0 nếu $1 >= $2 (so sánh phiên bản semver bằng sort -V, không so sánh chuỗi)
version_ge() {
  printf '%s\n%s\n' "$2" "$1" | sort -V -C
}

# Kiểm tra npm thoả điều kiện "<11.10.0 || >=11.17.0"
npm_version_ok() {
  local v="$1"
  if version_ge "$v" "11.17.0"; then
    return 0
  elif ! version_ge "$v" "11.10.0"; then
    return 0
  else
    return 1
  fi
}

# Kiểm tra trực tiếp xem deb.nodesource.com có đạt được không.
# Không dùng HAS_INTERNET làm điều kiện duy nhất vì chế độ --source bỏ qua
# phép thử internet ở preflight (giả định offline), nhưng máy vẫn có thể
# thực sự có internet — và khi đó ta vẫn nên thử cài Node từ NodeSource.
_probe_node_source() {
  curl -fsS --connect-timeout 8 --max-time 20 \
       -o /dev/null https://deb.nodesource.com/setup_22.x 2>/dev/null
}

wait_for_http() {
  local url="$1" header="${2:-}" max_sec="${3:-60}" elapsed=0
  log_info "Chờ dịch vụ khởi động (tối đa ${max_sec}s): $url"
  while (( elapsed < max_sec )); do
    local code
    if [[ -n "$header" ]]; then
      code=$(curl -s -o /dev/null -w '%{http_code}' -H "$header" --connect-timeout 3 "$url" 2>/dev/null || true)
    else
      code=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 3 "$url" 2>/dev/null || true)
    fi
    [[ "$code" == "200" ]] && return 0
    sleep 2; (( elapsed += 2 ))
  done
  return 1
}

# Probe internet thực sự (không phụ thuộc vào HAS_INTERNET/--source logic)
probe_internet() {
  curl -fsSL --connect-timeout 5 --max-time 10 https://pypi.org/ >/dev/null 2>&1 && return 0
  curl -fsSL --connect-timeout 5 --max-time 10 https://astral.sh/ >/dev/null 2>&1 && return 0
  return 1
}

# Kiểm tra Python hệ thống so với _PY_REQ (>=lower[,<upper]).
# Tham số tuỳ chọn $1 = version test (mặc định: python3 hệ thống).
# Trả: 0 hợp lệ | 1 quá cũ (< cận dưới) | 2 quá mới (>= cận trên).
python_minor_ok() {
  local _cur="${1:-}"
  [[ -z "$_cur" ]] && _cur=$(python3 -c 'import sys;print("%d.%d"%sys.version_info[:2])' 2>/dev/null || echo "0.0")
  local _lo _hi _hi_ver
  _lo=$(printf '%s' "${_PY_REQ}" | grep -oE '>=[0-9]+\.[0-9]+' | head -1 | sed 's/^>=//')
  [[ -z "$_lo" ]] && _lo="${_PY_MIN}"
  if ! printf '%s\n%s\n' "$_lo" "$_cur" | sort -V -C; then
    return 1
  fi
  _hi=$(printf '%s' "${_PY_REQ}" | grep -oE '<[=]?[0-9]+\.[0-9]+' | head -1)
  if [[ -n "$_hi" ]]; then
    if [[ "${_hi:0:2}" == "<=" ]]; then
      _hi_ver="${_hi#<=}"
      if ! printf '%s\n%s\n' "$_cur" "$_hi_ver" | sort -V -C; then
        return 2
      fi
    else
      _hi_ver="${_hi#<}"
      if printf '%s\n%s\n' "$_hi_ver" "$_cur" | sort -V -C; then
        return 2
      fi
    fi
  fi
  return 0
}

# Matcher cdrom dùng chung — cả fix_apt_cdrom_sources lẫn --self-test đều gọi hàm này
_cdrom_line_matches() {
  printf '%s' "$1" | grep -qiE \
    '^[[:space:]]*deb(-src)?([[:space:]]+\[[^]]*\])?[[:space:]]+((file:/+[^[:space:]]*cdrom)|cdrom:)'
}

# Đọc requires-python từ pyproject.toml của dự án; trả về chuỗi như ">=3.11,<3.14".
# Thử POHE_SRC_DIR trước, rồi SOURCE_DIR subpath; fallback: ">=${_PY_MIN}".
_project_python_requires() {
  local _pyproj="${POHE_SRC_DIR}/pyproject.toml"
  if [[ -n "${SOURCE_DIR:-}" && ! -f "$_pyproj" ]]; then
    _pyproj="${SOURCE_DIR}/${_POHE_SRC_SUBDIR}/pyproject.toml"
  fi
  _python_requires_of "$_pyproj"
}

# requires-python khai trong tệp pyproject.toml đã cho; không có thì trả ">=${_PY_MIN}"
_python_requires_of() {
  local _pyproj="$1" _raw
  [[ -f "$_pyproj" ]] || { printf '>=%s' "${_PY_MIN}"; return; }
  _raw=$(grep -m1 -oE 'requires-python[[:space:]]*=[[:space:]]*"[^"]+"' "$_pyproj" 2>/dev/null \
    | sed 's/requires-python[[:space:]]*=[[:space:]]*"\([^"]*\)"/\1/' || true)
  [[ -n "$_raw" ]] && printf '%s' "$_raw" || printf '>=%s' "${_PY_MIN}"
}

# --------------------------------------------------------------------------
# Vô hiệu hoá nguồn apt trỏ vào cdrom/file:/cdrom (tránh lỗi "no Release file")
# Nhận: đường dẫn tệp .list; bỏ qua dòng đã comment; sao lưu trước khi sửa.
# --------------------------------------------------------------------------
_disable_cdrom_in_list_file() {
  local _file="$1"
  [[ -f "$_file" ]] || return 0
  # Kiểm tra có dòng active cdrom không (bỏ qua dòng đã comment)
  local _has_active=false
  while IFS= read -r _ln || [[ -n "$_ln" ]]; do
    [[ -z "$_ln" || "$_ln" =~ ^[[:space:]]*# ]] && continue
    _cdrom_line_matches "$_ln" && { _has_active=true; break; }
  done < "$_file"
  "$_has_active" || return 0
  # Sao lưu vào thư mục riêng (tránh apt cảnh báo invalid filename extension)
  local _bak_dir="/etc/apt/backups-hermes-plus"
  mkdir -p "$_bak_dir" 2>/dev/null || _bak_dir="/tmp/hermes-plus-apt-bak"
  mkdir -p "$_bak_dir" 2>/dev/null || true
  local _bak="${_bak_dir}/$(basename "$_file").bak-$(date +%Y%m%d-%H%M%S)"
  cp -a "$_file" "$_bak"
  log_info "  Sao lưu: $_bak"
  local _tmp _count=0
  _tmp=$(mktemp)
  while IFS= read -r _ln || [[ -n "$_ln" ]]; do
    if [[ -z "$_ln" || "$_ln" =~ ^[[:space:]]*# ]]; then
      printf '%s\n' "$_ln" >> "$_tmp"; continue
    fi
    if _cdrom_line_matches "$_ln"; then
      log_warn "  [VÔ HIỆU] $_file: $_ln"
      printf '# [hermes-plus] %s\n' "$_ln" >> "$_tmp"
      _count=$(( _count + 1 ))
    else
      printf '%s\n' "$_ln" >> "$_tmp"
    fi
  done < "$_file"
  cat "$_tmp" > "$_file"; rm -f "$_tmp"
  log_info "  Đã vô hiệu hoá $_count dòng trong: $_file"
}

# Quét /etc/apt/sources.list + sources.list.d/*.list + *.sources;
# vô hiệu hoá mọi nguồn cdrom active; ghi _CDROM_SOURCES_CLEANED=true nếu có.
fix_apt_cdrom_sources() {
  if [[ "$KEEP_CDROM_SOURCE" == "true" ]]; then
    log_warn "--keep-cdrom-source: giữ nguyên nguồn cdrom — apt-get update rất có thể sẽ hỏng nếu nguồn cdrom vẫn còn."
    return 0
  fi
  if [[ "$(id -u)" -ne 0 ]]; then
    log_warn "Không phải root — KHÔNG thể tự dọn nguồn apt cdrom. Nếu apt-get update lỗi 'no longer has a Release file', hãy chạy lại bộ cài bằng sudo hoặc tự comment dòng 'deb … cdrom …' trong /etc/apt/sources.list."
    return 0
  fi
  # Di chuyển file sao lưu cũ ra khỏi sources.list.d (apt cảnh báo invalid filename extension)
  local _bak_mv_dir="/etc/apt/backups-hermes-plus"
  mkdir -p "$_bak_mv_dir" 2>/dev/null || _bak_mv_dir="/tmp/hermes-plus-apt-bak"
  mkdir -p "$_bak_mv_dir" 2>/dev/null || true
  local _bak_mv_count=0 _bak_mv_f
  for _bak_mv_f in /etc/apt/sources.list.d/*.bak-hermes-plus-*; do
    [[ -f "$_bak_mv_f" ]] || continue
    mv "$_bak_mv_f" "${_bak_mv_dir}/" 2>/dev/null && _bak_mv_count=$(( _bak_mv_count + 1 )) || true
  done
  if (( _bak_mv_count > 0 )); then
    log_info "Đã chuyển ${_bak_mv_count} file sao lưu cũ khỏi /etc/apt/sources.list.d/ sang ${_bak_mv_dir}"
  fi

  log_info "Kiểm tra nguồn apt cdrom (tự vô hiệu hoá nếu có)..."
  local _any=false _f _scanned=("/etc/apt/sources.list")
  local _ln _found

  # Kiểm tra /etc/apt/sources.list
  if [[ -f "/etc/apt/sources.list" ]]; then
    _found=false
    while IFS= read -r _ln || [[ -n "$_ln" ]]; do
      [[ -z "$_ln" || "$_ln" =~ ^[[:space:]]*# ]] && continue
      _cdrom_line_matches "$_ln" && { _found=true; break; }
    done < "/etc/apt/sources.list"
    if "$_found"; then _any=true; _disable_cdrom_in_list_file /etc/apt/sources.list; fi
  fi

  for _f in /etc/apt/sources.list.d/*.list; do
    [[ -f "$_f" ]] || continue
    _scanned+=("$_f")
    _found=false
    while IFS= read -r _ln || [[ -n "$_ln" ]]; do
      [[ -z "$_ln" || "$_ln" =~ ^[[:space:]]*# ]] && continue
      _cdrom_line_matches "$_ln" && { _found=true; break; }
    done < "$_f"
    if "$_found"; then _any=true; _disable_cdrom_in_list_file "$_f"; fi
  done

  for _f in /etc/apt/sources.list.d/*.sources; do
    [[ -f "$_f" ]] || continue
    _scanned+=("$_f")
    if grep -qiE '^[[:space:]]*URIs:.*cdrom' "$_f" 2>/dev/null; then
      _any=true
      local _bak_dir2="/etc/apt/backups-hermes-plus"
      mkdir -p "$_bak_dir2" 2>/dev/null || _bak_dir2="/tmp/hermes-plus-apt-bak"
      mkdir -p "$_bak_dir2" 2>/dev/null || true
      local _bak2="${_bak_dir2}/$(basename "$_f").bak-$(date +%Y%m%d-%H%M%S)"
      local _dis="${_f}.disabled"
      cp -a "$_f" "$_bak2"; mv "$_f" "$_dis"
      log_warn "  [VÔ HIỆU] $_f → $_dis  (sao lưu: $_bak2)"
    fi
  done

  log_info "Đã quét ${#_scanned[@]} file nguồn apt: ${_scanned[*]}"
  if [[ "$_any" == "true" ]]; then
    _CDROM_SOURCES_CLEANED="true"
    log_ok "Nguồn cdrom đã được vô hiệu hoá — apt-get update có thể tiến hành."
  else
    log_info "Không có nguồn cdrom — không cần xử lý."
  fi
}

# Quét lại nguồn apt để chỉ ra dòng cdrom còn sót sau khi dọn.
# Nhận args tuỳ chọn: danh sách file cần quét (dùng cho self-test);
# không có args → quét /etc/apt/sources.list + sources.list.d/*.list + *.sources.
_report_cdrom_leftovers() {
  local -a _scan_files=()
  if [[ $# -gt 0 ]]; then
    _scan_files=("$@")
  else
    [[ -f "/etc/apt/sources.list" ]] && _scan_files+=("/etc/apt/sources.list")
    local _f
    for _f in /etc/apt/sources.list.d/*.list; do [[ -f "$_f" ]] && _scan_files+=("$_f"); done
    for _f in /etc/apt/sources.list.d/*.sources; do
      [[ -f "$_f" ]] && grep -qiE '^[[:space:]]*URIs:.*cdrom' "$_f" 2>/dev/null && _scan_files+=("$_f")
    done
  fi
  local _found_any=false _fn _ln _lnum
  if [[ ${#_scan_files[@]} -gt 0 ]]; then
    for _fn in "${_scan_files[@]}"; do
      [[ -f "$_fn" ]] || continue
      _lnum=0
      while IFS= read -r _ln || [[ -n "$_ln" ]]; do
        _lnum=$(( _lnum + 1 ))
        [[ -z "$_ln" || "$_ln" =~ ^[[:space:]]*# ]] && continue
        if _cdrom_line_matches "$_ln"; then
          printf '  %s:%d: %s\n' "$_fn" "$_lnum" "$_ln"
          _found_any=true
        fi
      done < "$_fn"
    done
  fi
  if ! "$_found_any"; then
    printf '  (không còn dòng cdrom nào khớp — nguyên nhân nhiều khả năng ở nguồn apt khác, xem 20 dòng lỗi ở trên)\n'
  fi
}

# Trả về 0 (GIỮ) nếu constitution.yaml tại $1 chứa tên do người dùng đặt (QĐ-2).
# Luật: marker "user" → GIỮ; marker "seed" → không giữ;
# không marker: GIỮ nếu company_name không rỗng, != "Hermes+",
# != "Hermes SME Studio", và không bắt đầu bằng "REPLACE".
_should_preserve_company_name() {
  local _yaml="${1:-}"
  [[ -f "$_yaml" ]] || return 1
  if grep -Eq '^[[:space:]]*company_name_source:[[:space:]]*"?user"?' "$_yaml"; then
    return 0
  fi
  if grep -q 'company_name_source:' "$_yaml"; then
    return 1
  fi
  local _name
  _name=$(grep -m1 'company_name:' "$_yaml" \
    | sed 's/.*company_name:[[:space:]]*//' \
    | sed "s/^[\"']\(.*\)[\"']$/\1/" \
    | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  [[ -z "$_name" ]] && return 1
  [[ "$_name" == "Hermes+" || "$_name" == "P.O.H" || "$_name" == "PoHe" ]] && return 1
  [[ "$_name" == "Hermes SME Studio" ]] && return 1
  [[ "$_name" == REPLACE* ]] && return 1
  return 0
}

# Trả về 0 nếu thư mục $1 là một BẢN PHÁT HÀNH PoHe (cây mã nằm thẳng ở gốc, có RELEASE.json) — khác với kho đầy đủ có thư mục poh-app/
_release_field() {   # <RELEASE.json> <tên ô>: giá trị chữ của ô, rỗng nếu không có
  grep -o "\"$2\": *\"[^\"]*\"" "$1" 2>/dev/null | head -1 | cut -d'"' -f4 || true
}

_is_release_tree() {
  local _d="${1:-}"
  [[ -n "$_d" && -f "${_d}/RELEASE.json" && -d "${_d}/hermes_cli" && ! -d "${_d}/poh-app" && ! -d "${_d}/hermes-agent-main" ]]
}

# --------------------------------------------------------------------------
# Lệnh `poh`: giao diện hướng dẫn gõ `poh …` (vd `poh auth add`), nên lệnh phải gõ được ở mọi cửa sổ dòng lệnh và luôn trỏ đúng
# bản đang chạy, đúng thư mục dữ liệu, đúng tài khoản dịch vụ (chạy bằng tài khoản khác thì khoá lưu nhầm chỗ, dịch vụ không đọc được).
# --------------------------------------------------------------------------
readonly _POH_CMD_MARK="Lệnh của PoHe, do bộ cài tạo"

_write_poh_command() {   # <tệp lệnh> <thư mục venv> <thư mục dữ liệu> <tài khoản dịch vụ>; trả 1 nếu tên này đang là của phần mềm khác hoặc không ghi được
  local _file="$1" _tmp
  if [[ -e "$_file" || -L "$_file" ]] && ! grep -q "$_POH_CMD_MARK" "$_file" 2>/dev/null; then return 1; fi
  mkdir -p "$(dirname "$_file")" 2>/dev/null || return 1
  _tmp=$(mktemp "${_file}.XXXXXX" 2>/dev/null) || return 1
  {
    printf '#!/usr/bin/env bash\n# %s. Chạy lại bộ cài sẽ ghi đè tệp này.\n' "$_POH_CMD_MARK"
    printf '_self=%q _venv=%q _data=%q _user=%q\n' "$_file" "$2" "$3" "$4"
    cat <<'POHCMD'
if [ "$(id -un)" != "$_user" ]; then
  if [ "$(id -u)" = 0 ] && command -v runuser >/dev/null 2>&1; then
    exec runuser -u "$_user" -- env HOME="$(getent passwd "$_user" | cut -d: -f6)" "$_self" "$@"
  elif command -v sudo >/dev/null 2>&1; then
    exec sudo -H -u "$_user" -- "$_self" "$@"
  fi
  echo "Hãy chạy lệnh này bằng tài khoản $_user." >&2
  exit 1
fi
unset PYTHONPATH PYTHONHOME
# Nhân viên AI gọi lệnh này đã có sẵn thư mục riêng của mình thì giữ nguyên
if [ -z "${POHE_HOME:-}${POH_HOME:-}${HERMES_HOME:-}" ]; then
  export POHE_HOME="$_data" POH_HOME="$_data"
  export POH_POCLIP_DB_PATH="${POH_POCLIP_DB_PATH:-$_data/poclip.db}"
fi
exec "$_venv/bin/poh" "$@"
POHCMD
  } > "$_tmp" && chmod 755 "$_tmp" && mv -f "$_tmp" "$_file" || { rm -f "$_tmp"; return 1; }
}

# Chạy lệnh bằng tài khoản dịch vụ (đã xác định ở SERVICE_USER)
_run_as_svc() {
  if [[ "$SERVICE_USER" != "root" ]] && command -v runuser >/dev/null 2>&1; then
    runuser -u "$SERVICE_USER" -- "$@"
  else
    "$@"
  fi
}

# Cập nhật bản phát hành: ghi nhận với bộ giám sát mã TRƯỚC khi dịch vụ chạy lại, để Chủ tịch nhận một dòng «phần mềm đã cập nhật» chứ không phải báo động.
# Chạy bằng tài khoản dịch vụ (chạy bằng root sẽ để lại tệp sổ mà dịch vụ không ghi được). Lỗi ở đây không làm hỏng lần cài.
_note_update_for_code_watch() {   # <thư mục mã> <python> <thư mục dữ liệu>
  local _cmd="$1/plugins/poh-poclip/scripts/declare_install.py" _db="$3/poclip.db" _rid _out
  [[ -f "$_cmd" ]] || return 0
  _rid=$(grep -o '"release_id": *"[^"]*"' "$1/RELEASE.json" 2>/dev/null | head -1 | cut -d'"' -f4 || true)
  if _out=$(_run_as_svc env POHE_HOME="$3" POH_HOME="$3" POH_POCLIP_DB_PATH="$_db" PYTHONUTF8=1 "$2" "$_cmd" \
              --update-to "${_rid:-không rõ số hiệu}" --by "Người quản trị máy chủ, chạy bộ cài" --db "$_db" 2>&1); then
    log_ok "Bộ giám sát mã: $(tail -n 1 <<< "$_out")"
  elif [[ -e "$_db" ]]; then       # chưa có sổ công ty = cài lần đầu, không có gì để ghi nhận
    log_warn "Chưa ghi nhận được lần cập nhật với bộ giám sát mã — Chủ tịch có thể nhận một cảnh báo «vừa đổi bản phát hành», bấm «Đã xem» là được."
  fi
  return 0
}

# --------------------------------------------------------------------------
# Giá trị mặc định (ưu tiên: biến môi trường → cờ dòng lệnh → mặc định)
# --------------------------------------------------------------------------
SOURCE_DIR="${POH_SOURCE:-}"
REPO="${POH_REPO:-$_DEFAULT_REPO}"
REF="${POH_REF:-$_DEFAULT_REF}"
INSTALL_DIR="${POH_INSTALL_DIR:-$_DEFAULT_INSTALL_DIR}"
DATA_DIR="${POH_DATA_DIR:-$_DEFAULT_DATA_DIR}"
PORT="${POH_PORT:-$_DEFAULT_PORT}"
PROFILE="${POH_PROFILE:-$_DEFAULT_PROFILE}"
DASHBOARD_USER="${POH_DASHBOARD_USER:-$_DEFAULT_DASHBOARD_USER}"
ENV_FILE="${POH_ENV_FILE:-}"
INSTALL_DEPS="${POH_INSTALL_DEPS:-true}"
USE_SYSTEMD="${POH_SYSTEMD:-true}"
INTERACTIVE="${POH_INTERACTIVE:-true}"
SKIP_BUILD="${POH_SKIP_BUILD:-false}"
DRY_RUN="${POH_DRY_RUN:-false}"
UPGRADE_MODE="${POH_UPGRADE:-false}"
GIT_TOKEN="${POH_GIT_TOKEN:-}"
API_KEY="${POH_API_KEY:-}"                      # trống thì lấy từ biến riêng của hãng (DEEPSEEK_API_KEY, ANTHROPIC_API_KEY…) ở Bước 5
AI_PROVIDER="${POH_AI_PROVIDER:-}"              # mã hãng AI, xem bảng _AI_PROVIDERS; trống = hỏi (hoặc deepseek khi không hỏi)
AI_MODEL="${POH_AI_MODEL:-}"
AI_BASE_URL="${POH_AI_BASE_URL:-}"              # chỉ dùng với hãng ngoài bảng: --ai-provider custom:<tên>
_AI_KEY_RETYPED="false"
TELEGRAM_TOKEN="${TELEGRAM_BOT_TOKEN:-}"
DASHBOARD_PASSWORD="${POH_DASHBOARD_PASSWORD:-}"
POCLIP_3D_KEYS="${POH_POCLIP_3D_KEYS:-}"
HC_WAIT="${POH_HC_WAIT:-240}"
KEEP_CDROM_SOURCE="${POH_KEEP_CDROM_SOURCE:-false}"
WITH_POSTGRES="${POH_WITH_POSTGRES:-false}"
POSTGRES_VERSION="${POH_POSTGRES_VERSION:-}"
KEEP_PASSWORD="${POH_KEEP_PASSWORD:-false}"
SELF_TEST="${POH_SELF_TEST:-false}"
_POH_CMD="${POH_COMMAND_PATH:-/usr/local/bin/poh}"   # lệnh `poh` gõ được ở mọi cửa sổ dòng lệnh
LICENSE_FILE_ARG="${POH_LICENSE_INSTALL:-}"     # tệp giấy phép cài ngay trong lúc cài đặt (= --license)
readonly _SOURCE_UPDATE_REPO="git@github.com:anhvt78/PoHe.git"      # kho mã nguồn (riêng tư)
UPDATE_REPO="${POH_UPDATE_REPO:-$_SOURCE_UPDATE_REPO}"   # nơi máy tự lấy bản cập nhật (nút «Cập nhật PoHe»)
UPDATE_BRANCH="${POH_UPDATE_BRANCH:-release}"
RELEASE_LAYOUT="false"           # true khi cài từ bản phát hành (xem _is_release_tree)
_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_CDROM_SOURCES_CLEANED="false"   # cập nhật bởi fix_apt_cdrom_sources()
HAS_NET="false"                  # cập nhật bởi probe_internet() trong preflight
_PY_REQ=">=${_PY_MIN}"          # cập nhật bởi _project_python_requires() trước khi tạo venv

# Thư mục Python dùng chung — tránh venv trỏ vào /root/.local (Permission denied ở user dịch vụ)
_uv_python_dir_candidates=(
  "${POH_UV_PYTHON_DIR:-/opt/uv-python}"
  "/usr/local/share/uv-python"
  "${HOME}/.local/share/hermes-plus-uv-python"
)
UV_PYTHON_DIR="${_uv_python_dir_candidates[0]}"
for _d in "${_uv_python_dir_candidates[@]}"; do
  if mkdir -p "$_d" 2>/dev/null && touch "$_d/.poh_probe" 2>/dev/null; then
    rm -f "$_d/.poh_probe"
    UV_PYTHON_DIR="$_d"
    break
  fi
done
unset _d _uv_python_dir_candidates

# --------------------------------------------------------------------------
# Trợ giúp
# --------------------------------------------------------------------------
usage() {
  cat <<'HELP'
PoHe Installer — Cài đặt PoHe lên máy Ubuntu mới

CÁCH DÙNG:
  sudo ./deploy/install.sh [tuỳ-chọn]

CÁC CỜ:
  --source <thư-mục>        Dùng mã nguồn có sẵn trên đĩa (không cần internet)
  --repo <url>              Địa chỉ git để clone  (mặc định: github.com/anhvt78/PoHe.git)
  --ref <nhánh|tag>         Nhánh/tag cần lấy       (mặc định: release = bản phát hành; "main" = kho đầy đủ kiểu cũ)
  --license <tệp>           Cài giấy phép PoHe ngay khi cài đặt (xem mục Giấy phép trong README)
  --update-repo <url>       Nơi máy lấy bản cập nhật  (mặc định: git@github.com:anhvt78/PoHe.git)
  --install-dir <đường-dẫn> Nơi đặt mã nguồn      (mặc định: /opt/poh)
  --data-dir <đường-dẫn>    Thư mục dữ liệu PoHe (mặc định: /var/lib/poh)
  --port <số>               Cổng bảng điều khiển  (mặc định: 9119)
  --profile <tên>           Hồ sơ chính            (mặc định: default)
  --dashboard-user <tên>    Tài khoản đăng nhập    (mặc định: President)
  --ai-provider <mã>        Hãng AI: deepseek | anthropic | openai-api | gemini | openrouter | xai | kimi-coding | zai | alibaba
                            (bỏ trống: hỏi khi cài; không hỏi thì theo khoá truyền vào, mặc định deepseek)
  --ai-model <tên>          Tên mô hình của hãng đó  (bỏ trống: hỏi khi cài, hoặc dùng mô hình gợi ý)
                            Hãng ngoài danh sách: --ai-provider custom:<tên> kèm --ai-base-url và --ai-model
  --ai-base-url <địa chỉ>   Địa chỉ API tương thích OpenAI của hãng ngoài danh sách (ví dụ https://token-api.fpt.ai/v1)
  --env-file <tệp>          Đọc bí mật từ tệp .env (không hỏi)
  --with-postgres           Cài thêm PostgreSQL (mức Doanh nghiệp: nhiều nhân viên AI ghi cùng lúc, chạy nhiều máy). PoHe tự dựng và tự trông,
                            không đụng tới PostgreSQL có sẵn trên máy. Mọi máy giữ dữ liệu trong một cụm phải cùng đời
  --postgres-version <số>   Đời PostgreSQL cần cài   (mặc định: đời mới nhất của kho Ubuntu/Debian)
  --install-deps            Tự cài gói apt còn thiếu  (mặc định: có)
  --no-install-deps         Bỏ qua bước cài gói apt
  --systemd                 Tạo dịch vụ systemd    (mặc định: có)
  --no-systemd              Không tạo dịch vụ systemd
  --non-interactive         Không hỏi, dùng cờ/biến môi trường
  --skip-build              Bỏ qua bước dựng giao diện web
  --dry-run                 In kế hoạch rồi thoát, KHÔNG thay đổi hệ thống
  --upgrade                 Cập nhật mã + phụ thuộc + giao diện + dịch vụ
  --keep-cdrom-source       KHÔNG tự vô hiệu hoá nguồn apt cdrom (mặc định: tự sửa)
  --keep-password           Giữ mật khẩu cũ trong config.yaml, bỏ qua mật khẩu mới truyền vào
  --self-test               Chạy kiểm tra tích hợp (không cần root/mạng, không ghi hệ thống); exit 1 nếu có ca hỏng
  --help                    In trợ giúp này

BIẾN MÔI TRƯỜNG:
  POH_SOURCE              Thư mục mã nguồn    (= --source)
  POH_REPO                Địa chỉ git         (= --repo)
  POH_REF                 Nhánh/tag           (= --ref)
  POH_INSTALL_DIR         Thư mục cài         (= --install-dir)
  POH_DATA_DIR            Thư mục dữ liệu     (= --data-dir)
  POH_PORT                Cổng web            (= --port)
  POH_PROFILE             Hồ sơ               (= --profile)
  POH_DASHBOARD_USER      Tên đăng nhập       (= --dashboard-user)
  POH_ENV_FILE            Tệp bí mật          (= --env-file)
  POH_INSTALL_DEPS        true/false          (= --[no-]install-deps)
  POH_SYSTEMD             true/false          (= --[no-]systemd)
  POH_INTERACTIVE         true/false  (false = --non-interactive)
  POH_SKIP_BUILD          true/false          (= --skip-build)
  POH_DRY_RUN             true/false          (= --dry-run)
  POH_GIT_TOKEN           Token GitHub clone repo riêng tư
  POH_AI_PROVIDER         Hãng AI             (= --ai-provider)
  POH_AI_MODEL            Tên mô hình         (= --ai-model)
  POH_AI_BASE_URL         Địa chỉ API của hãng ngoài danh sách (= --ai-base-url)
  POH_API_KEY             Khoá API của hãng AI đã chọn
  DEEPSEEK_API_KEY, ANTHROPIC_API_KEY, OPENAI_API_KEY, GOOGLE_API_KEY…  Khoá theo tên riêng của từng hãng (thay cho POH_API_KEY)
  TELEGRAM_BOT_TOKEN              Token Telegram Bot  (tuỳ chọn)
  POH_DASHBOARD_PASSWORD  Mật khẩu bảng điều khiển
  POH_POCLIP_3D_KEYS           Khoá cho ứng dụng ngoài gọi API-3D (tuỳ chọn, KHÔNG tự sinh; bỏ trống = cửa đóng,
                                  tạo sau ở tab «Khoá kết nối»)
  POH_HC_WAIT             Ngưỡng chờ HC-1 (giây, mặc định 240; máy yếu đặt 600)
  POH_KEEP_CDROM_SOURCE   true = giữ nguồn cdrom (= --keep-cdrom-source)
  POH_WITH_POSTGRES       true/false          (= --with-postgres)
  POH_POSTGRES_VERSION    Đời PostgreSQL      (= --postgres-version)
  POH_KEEP_PASSWORD       true = giữ mật khẩu cũ dù người dùng truyền mới (= --keep-password)
  POH_LICENSE_INSTALL     Tệp giấy phép cần cài   (= --license)
  POH_COMMAND_PATH        Nơi đặt lệnh «poh»       (mặc định: /usr/local/bin/poh)
  POH_UPDATE_REPO         Nơi lấy bản cập nhật    (= --update-repo)
  POH_UPDATE_BRANCH       Nhánh cập nhật          (mặc định: release)
  POH_UV_PYTHON_DIR       Thư mục Python dùng chung (mặc định: /opt/uv-python)

VÍ DỤ:
  # Cài từ GitHub (cần token):
  sudo POH_GIT_TOKEN=ghp_xxx \
       POH_API_KEY=sk-xxx \
       POH_DASHBOARD_PASSWORD=MatKhau123 \
       ./deploy/install.sh

  # Cài từ thư mục có sẵn (không cần internet):
  sudo POH_API_KEY=sk-xxx \
       ./deploy/install.sh --source /media/usb/hermes_plus --no-install-deps

  # Kiểm tra không làm gì thực tế:
  ./deploy/install.sh --dry-run --source /path/to/src \
       --install-dir /tmp/probe/opt --data-dir /tmp/probe/data --port 9219

  # Cập nhật phiên bản:
  sudo ./deploy/install.sh --upgrade

  # Cài không có systemd (chạy thủ công):
  sudo ./deploy/install.sh --source /opt/poh --port 9120 --no-systemd

GHI CHÚ:
  • Gói apt (Bước 1) KHÔNG bao gồm nodejs/npm của Ubuntu.
    Node.js 22 được cài riêng từ NodeSource (cần internet) ở Bước 4 khi cần.
    Máy đã có Node >=22.22.0 thì bỏ qua bước cài NodeSource.
  • Chạy lại script nhiều lần (idempotent) an toàn — Node.js không bị cài lại
    nếu phiên bản đã đạt yêu cầu.
  • Kiểm tra nhanh bộ cài (không cần root, không cần mạng):
      bash ./deploy/install.sh --self-test
    In [ OK ]/[FAIL] cho từng ca kiểm tra; exit 1 nếu có ca hỏng.

HELP
  exit 0
}

# --------------------------------------------------------------------------
# Phân tích tham số dòng lệnh
# --------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --source)           SOURCE_DIR="$2";        shift 2 ;;
    --repo)             REPO="$2";              shift 2 ;;
    --ref)              REF="$2";               shift 2 ;;
    --license)          LICENSE_FILE_ARG="$2";  shift 2 ;;
    --update-repo)      UPDATE_REPO="$2";       shift 2 ;;
    --install-dir)      INSTALL_DIR="$2";       shift 2 ;;
    --data-dir)         DATA_DIR="$2";          shift 2 ;;
    --port)             PORT="$2";              shift 2 ;;
    --profile)          PROFILE="$2";           shift 2 ;;
    --dashboard-user)   DASHBOARD_USER="$2";    shift 2 ;;
    --env-file)         ENV_FILE="$2";          shift 2 ;;
    --ai-provider)      AI_PROVIDER="$2";       shift 2 ;;
    --ai-model)         AI_MODEL="$2";          shift 2 ;;
    --ai-base-url)      AI_BASE_URL="$2";       shift 2 ;;
    --install-deps)     INSTALL_DEPS="true" ;   shift   ;;
    --no-install-deps)  INSTALL_DEPS="false";   shift   ;;
    --systemd)          USE_SYSTEMD="true";     shift   ;;
    --no-systemd)       USE_SYSTEMD="false";    shift   ;;
    --non-interactive)  INTERACTIVE="false";    shift   ;;
    --skip-build)       SKIP_BUILD="true";      shift   ;;
    --dry-run)          DRY_RUN="true";         shift   ;;
    --upgrade)          UPGRADE_MODE="true";    shift   ;;
    --keep-cdrom-source) KEEP_CDROM_SOURCE="true"; shift ;;
    --with-postgres)    WITH_POSTGRES="true"; shift ;;
    --postgres-version) POSTGRES_VERSION="${2:-}"; WITH_POSTGRES="true"; shift 2 ;;
    --keep-password)    KEEP_PASSWORD="true";      shift ;;
    --self-test)        SELF_TEST="true";          shift ;;
    --help|-h)          usage ;;
    *)  die "Tuỳ chọn không nhận ra: '$1'  (dùng --help để xem trợ giúp)" ;;
  esac
done

# Bố cục CŨ (máy cài trước khi đổi tên «Hermes+» → «PoHe»): nếu thư mục/dịch vụ tên mới chưa có mà tên cũ đang có,
# giữ tên cũ để --upgrade nâng cấp ĐÚNG máy đang chạy (không dựng cài đặt thứ hai). Đổi sang tên mới: deploy/poh-chuyen-ten.sh.
if [[ "$INSTALL_DIR" == "$_DEFAULT_INSTALL_DIR" && ! -d /opt/poh && -d /opt/hermes-plus ]]; then
  INSTALL_DIR="/opt/hermes-plus"; log_info "Phát hiện bố cục cũ: dùng thư mục cài $INSTALL_DIR (đổi tên bằng deploy/poh-chuyen-ten.sh)"
fi
if [[ "$DATA_DIR" == "$_DEFAULT_DATA_DIR" && ! -d /var/lib/poh && -d /var/lib/hermes-plus ]]; then
  DATA_DIR="/var/lib/hermes-plus"; log_info "Phát hiện bố cục cũ: dùng thư mục dữ liệu $DATA_DIR"
fi
# Thư mục mã bên trong: máy cũ đặt tên «hermes-agent-main», máy mới «poh-app». Máy đang chạy giữ tên cũ (bộ cập nhật không phụ thuộc tên).
if [[ "$_POHE_SRC_SUBDIR" == "poh-app" && -d "${INSTALL_DIR}/hermes-agent-main" && ! -d "${INSTALL_DIR}/poh-app" ]]; then
  _POHE_SRC_SUBDIR="hermes-agent-main"; log_info "Phát hiện bố cục cũ: thư mục mã là ${INSTALL_DIR}/hermes-agent-main (đổi tên bằng deploy/poh-chuyen-ten.sh)"
fi
if [[ -f /etc/systemd/system/hermes-plus-dashboard.service && ! -f /etc/systemd/system/poh-dashboard.service ]]; then
  _SVC_DASHBOARD="hermes-plus-dashboard"; _SVC_GATEWAY="hermes-plus-gateway"; _SVC_WATCHDOG="hermes-plus-watchdog"
  log_info "Phát hiện dịch vụ tên cũ: dùng ${_SVC_DASHBOARD}/${_SVC_GATEWAY}"
fi

# Đường dẫn dẫn xuất
POHE_SRC_DIR="${INSTALL_DIR}/${_POHE_SRC_SUBDIR}"
VENV_DIR="${POHE_SRC_DIR}/venv"
VENV_PYTHON="${VENV_DIR}/bin/python"
CONFIG_FILE="${DATA_DIR}/config.yaml"
ENV_DATA_FILE="${DATA_DIR}/.env"

# Bản phát hành (nhánh `release` hoặc thư mục có RELEASE.json) khác kho đầy đủ: cây mã nằm thẳng ở gốc và giao diện đã dựng sẵn
if [[ -n "$SOURCE_DIR" ]]; then
  _is_release_tree "$SOURCE_DIR" && RELEASE_LAYOUT="true"
elif [[ "$REF" == "release" ]]; then
  RELEASE_LAYOUT="true"
fi

# Bản đã biên dịch tự khai kho phát hành của nó (RELEASE.json): dùng kho đó để cập nhật và để cài lại, trừ khi người cài chỉ định kho khác
for _rel_json in "${SOURCE_DIR:-/khong-co}/RELEASE.json" "${POHE_SRC_DIR}/RELEASE.json"; do
  [[ -f "$_rel_json" ]] || continue
  _own_repo=$(_release_field "$_rel_json" update_repo); _own_branch=$(_release_field "$_rel_json" update_branch)
  if [[ -n "$_own_repo" ]]; then
    if [[ "$UPDATE_REPO" == "$_SOURCE_UPDATE_REPO" ]]; then UPDATE_REPO="$_own_repo"; UPDATE_BRANCH="${_own_branch:-main}"; fi
    if [[ -z "$SOURCE_DIR" && "$REPO" == "$_DEFAULT_REPO" && "$REF" == "$_DEFAULT_REF" ]]; then REPO="$_own_repo"; REF="${_own_branch:-main}"; fi
  fi
  break
done
unset _rel_json _own_repo _own_branch

# --------------------------------------------------------------------------
# DRY-RUN: in kế hoạch rồi thoát
# --------------------------------------------------------------------------
if [[ "$DRY_RUN" == "true" ]]; then
  cat <<DRYPLAN
${_Y}${_B}══════════ CHẾ ĐỘ DRY-RUN — KHÔNG thay đổi hệ thống ══════════${_N}

Cấu hình sẽ dùng:
  --install-dir  = $INSTALL_DIR
  --data-dir     = $DATA_DIR
  --port         = $PORT
  --profile      = $PROFILE
  --dashboard-user = $DASHBOARD_USER
  --source       = ${SOURCE_DIR:-(sẽ git clone từ $REPO)}
  --skip-build   = $SKIP_BUILD
  --systemd      = $USE_SYSTEMD
  --install-deps = $INSTALL_DEPS

Các bước sẽ thực hiện:
  1. Kiểm tra trước: OS Ubuntu/Debian, quyền root, dung lượng đĩa (≥5 GB),
     kết nối internet (bỏ qua nếu --source), cổng $PORT rảnh.

  2. Vô hiệu hoá nguồn apt cdrom$(if [[ "$KEEP_CDROM_SOURCE" == "true" ]]; then printf ' (BỎ QUA vì --keep-cdrom-source)'; else printf ' (nếu có)'; fi), rồi cài gói apt (nếu --install-deps):
     $_APT_PKGS

  3. Lấy mã nguồn:
$(if [[ "$RELEASE_LAYOUT" == "true" ]]; then
  if [[ -n "$SOURCE_DIR" ]]; then echo "     (bản phát hành) rsync \"$SOURCE_DIR/\" → \"$POHE_SRC_DIR/\""; else echo "     (bản phát hành) git clone --depth 1 --branch \"$REF\" \"$REPO\" rồi chép vào \"$POHE_SRC_DIR/\""; fi
  echo "     Giao diện đã dựng sẵn trong bản phát hành → bỏ qua bước dựng giao diện (không cần Node.js)."
  echo "     Phụ thuộc Python: uv pip install -r requirements-release.txt (+ cài mã ở chế độ editable)."
  echo "     Cấu hình cập nhật: \$POH_UPDATE_REPO=$UPDATE_REPO (nhánh $UPDATE_BRANCH) + tạo khoá truy cập chỉ-đọc cho máy."
  echo "     Giấy phép: tạo tệp yêu cầu giấy phép${LICENSE_FILE_ARG:+; cài giấy phép $LICENSE_FILE_ARG}."
elif [[ -n "$SOURCE_DIR" ]]; then
  echo "     rsync -a --exclude '/poh-docs-tests/' --exclude '/poh-app/docs/' --exclude '/poh-app/tests/' --exclude '/poh-app/plugins/poh-poclip/docs/' --exclude '/poh-app/plugins/poh-poclip/tests/' \"$SOURCE_DIR/\" \"$INSTALL_DIR/\""
else
  echo "     git clone \"$REPO\" \"$INSTALL_DIR\""
  echo "     git -C \"$INSTALL_DIR\" checkout \"$REF\""
fi)

  4. Thiết lập Python venv: $VENV_DIR
$(if [[ "$RELEASE_LAYOUT" == "true" ]]; then
  echo "     Cài phụ thuộc: uv pip install -r requirements-release.txt  (danh sách đi kèm bản phát hành)"
  echo "                    rồi cài mã ở chế độ editable (--no-deps)"
else
  echo "     Cài phụ thuộc: uv sync --extra all --locked  (ưu tiên)"
  echo "                    hoặc pip install -e '.[all]'  (dự phòng)"
fi)

  5. Dựng giao diện$(if [[ "$RELEASE_LAYOUT" == "true" ]]; then echo " (BỎ QUA vì bản phát hành đã dựng sẵn)"; elif [[ "$SKIP_BUILD" == "true" ]]; then echo " (BỎ QUA vì --skip-build)"; else echo ":"; fi)
$(if [[ "$SKIP_BUILD" != "true" && "$RELEASE_LAYOUT" != "true" ]]; then
  echo "     npm install --workspace web && npm run build -w web"
  echo "     Quét động: plugins/*/dashboard/package.json → npm ci (3 tầng) + node build.mjs"
  echo "     Tự kiểm: xác nhận dist/index.js mỗi plugin; in lỗi + liệt kê cuối nếu thiếu."
fi)

  6. Khởi tạo dữ liệu TRẮNG:
     mkdir -p $DATA_DIR  (quyền 700)
     $CONFIG_FILE        (quyền 600) — scrypt hash từ mật khẩu nhập
     $ENV_DATA_FILE      (quyền 600) — API key, token
     $_POH_CMD   lệnh «poh» cho cửa sổ dòng lệnh

  7. Nhận bí mật: API key, Telegram token, mật khẩu bảng điều khiển, khoá API-3D (tuỳ chọn).
     Mật khẩu được TỰ SINH nếu không được cung cấp; khoá API-3D KHÔNG tự sinh (cửa gọi từ ngoài đóng).

  8. Tạo dịch vụ systemd$(if [[ "$USE_SYSTEMD" == "false" ]]; then echo " (BỎ QUA vì --no-systemd)"; else echo ":"; fi)
$(if [[ "$USE_SYSTEMD" != "false" ]]; then
  echo "     /etc/systemd/system/${_SVC_DASHBOARD}.service"
  echo "     /etc/systemd/system/${_SVC_GATEWAY}.service"
  echo "     /etc/systemd/system/${_SVC_WATCHDOG}.service"
  echo "     /etc/systemd/system/${_SVC_WATCHDOG}.timer"
  echo "     systemctl enable $_SVC_DASHBOARD $_SVC_GATEWAY ${_SVC_WATCHDOG}.timer"
fi)

  9. Health check: GET http://localhost:${PORT}/login → 200
     API check:   GET /api/plugins/poh-poclip/api/v1/org/tree → 200

 10. In tóm tắt cài đặt.

${_Y}Dry-run hoàn tất — không có gì được thay đổi.${_N}
DRYPLAN
  exit 0
fi

# ==========================================================================
# --self-test: kiểm tra tích hợp thuần tuý (không ghi hệ thống, không cần root)
# ==========================================================================
if [[ "$SELF_TEST" == "true" ]]; then
  _st_pass=0 _st_fail=0
  _st_ok()   { printf '[ OK ]  %s\n' "$*"; (( _st_pass += 1 )); }
  _st_fail() { printf '[FAIL]  %s\n' "$*" >&2; (( _st_fail += 1 )); }

  # ── CA 1–10: matcher cdrom ────────────────────────────────────────────
  _cdrom_expect_match() {
    local _desc="$1" _line="$2"
    if _cdrom_line_matches "$_line"; then
      _st_ok  "cdrom MATCH: $_desc"
    else
      _st_fail "cdrom MATCH thất bại (kỳ vọng: MATCH): $_desc"
    fi
  }
  _cdrom_expect_no_match() {
    local _desc="$1" _line="$2"
    if ! _cdrom_line_matches "$_line"; then
      _st_ok  "cdrom NO-MATCH: $_desc"
    else
      _st_fail "cdrom NO-MATCH thất bại (kỳ vọng: không match): $_desc"
    fi
  }

  _cdrom_expect_match  "deb file:///cdrom chuẩn" \
    'deb [check-date=no] file:///cdrom jammy main restricted'
  _cdrom_expect_match  "deb-src file:///cdrom" \
    'deb-src [check-date=no] file:///cdrom jammy main restricted'
  _cdrom_expect_match  "deb file:/cdrom (1 slash)" \
    'deb [check-date=no] file:/cdrom jammy main restricted'
  _cdrom_expect_match  "deb file:///cdrom/ (trailing slash)" \
    'deb [check-date=no] file:///cdrom/ jammy main restricted'
  _cdrom_expect_match  "deb [trusted=yes] file:///cdrom + comment" \
    'deb [check-date=no,trusted=yes] file:///cdrom jammy main restricted # comment'
  _cdrom_expect_match  "deb cdrom: ISO" \
    'deb cdrom:[Ubuntu-Server 22.04.3 LTS _Jammy Jellyfish_ - Release amd64]/ jammy main restricted'
  _cdrom_expect_match  "deb file:/media/cdrom" \
    'deb file:/media/cdrom jammy main restricted'
  _cdrom_expect_match  "thụt đầu dòng (space)" \
    '   deb [check-date=no] file:///cdrom jammy main restricted'
  _cdrom_expect_match  "thụt đầu dòng (tab)" \
    "$(printf '\tdeb [check-date=no] file:///cdrom jammy main restricted')"
  _cdrom_expect_match  "DEB hoa" \
    'DEB [check-date=no] file:///cdrom jammy main restricted'

  # Ca không match (âm)
  _cdrom_expect_no_match "deb http bình thường" \
    'deb http://archive.ubuntu.com/ubuntu jammy main'
  _cdrom_expect_no_match "dòng đã comment sẵn" \
    '# deb file:///cdrom jammy main'

  # ── CA 11–13: so sánh phiên bản Python ───────────────────────────────
  _py_cmp_ge() {
    printf '%s\n%s\n' "$2" "$1" | sort -V -C
  }
  if ! _py_cmp_ge "3.10" "3.11"; then
    _st_ok  "python_cmp: 3.10 < 3.11 (lt)"
  else
    _st_fail "python_cmp: 3.10 < 3.11 — sort -V sai"
  fi
  if _py_cmp_ge "3.11" "3.11"; then
    _st_ok  "python_cmp: 3.11 >= 3.11 (ge)"
  else
    _st_fail "python_cmp: 3.11 >= 3.11 — sort -V sai"
  fi
  if _py_cmp_ge "3.12" "3.11"; then
    _st_ok  "python_cmp: 3.12 >= 3.11 (ge)"
  else
    _st_fail "python_cmp: 3.12 >= 3.11 — sort -V sai"
  fi

  # ── CA 14–16: phân loại lỗi pip ──────────────────────────────────────
  _pip_classify_test() {
    local _log="$1"
    if printf '%s' "$_log" | grep -qE \
        'requires a different Python|not in .+<3|does not support the current Python'; then
      # Phân biệt quá mới / quá cũ bằng cách phân tích log
      local _pv _up _pm
      _pv=$(printf '%s' "$_log" | grep -oE 'requires a different Python: [0-9]+\.[0-9]+\.[0-9]+' \
        | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
      _up=$(printf '%s' "$_log" | grep -oE '<[0-9]+\.[0-9]+' | head -1 | sed 's/<//' || true)
      if [[ -n "$_pv" && -n "$_up" ]]; then
        _pm=$(printf '%s' "$_pv" | grep -oE '^[0-9]+\.[0-9]+')
        if printf '%s\n%s\n' "$_up" "$_pm" | sort -V -C; then
          echo "python_too_new"; return
        fi
      fi
      echo "python_old"
    elif printf '%s' "$_log" | grep -qE \
        'Temporary failure in name resolution|Could not resolve host|Connection refused|Network is unreachable|Failed to establish a new connection|Max retries exceeded|Could not find a version that satisfies the requirement'; then
      echo "no_internet"
    else
      echo "other"
    fi
  }
  _r1=$(_pip_classify_test "ERROR: Package 'hermes-agent' requires a different Python: 3.10.12 not in '<3.14,>=3.11'")
  if [[ "$_r1" == "python_old" ]]; then
    _st_ok  "pip classify: Python quá cũ (3.10.12) → python_old"
  else
    _st_fail "pip classify: Python quá cũ (3.10.12) → kỳ vọng python_old, nhận '$_r1'"
  fi
  _r2=$(_pip_classify_test "ERROR: Could not find a version that satisfies the requirement hermes-agent")
  if [[ "$_r2" == "no_internet" ]]; then
    _st_ok  "pip classify: không tìm thấy package → no_internet"
  else
    _st_fail "pip classify: không tìm thấy package → kỳ vọng no_internet, nhận '$_r2'"
  fi
  _r3=$(_pip_classify_test "ERROR: Something else went wrong here")
  if [[ "$_r3" == "other" ]]; then
    _st_ok  "pip classify: lỗi khác → other"
  else
    _st_fail "pip classify: lỗi khác → kỳ vọng other, nhận '$_r3'"
  fi

  # ── CA 17–19: cập nhật password_hash trong config.yaml mẫu ──────────
  _ST_TMP=$(mktemp -d /tmp/poh_st_XXXXXXXX)

  _st_update_pw_hash() {
    local _cfg="$1" _newhash="$2"
    HP_CONFIG="$_cfg" HP_HASH="$_newhash" \
    python3 - <<'PYEOF'
import os, re
cfg_path = os.environ['HP_CONFIG']
new_hash = os.environ['HP_HASH']
with open(cfg_path, 'r', encoding='utf-8') as f:
    lines = f.readlines()
new_lines = []
in_basic_auth = False
pw_hash_replaced = False
pw_hash_insert_after = -1
for i, line in enumerate(lines):
    stripped = line.rstrip('\n')
    if re.match(r'\s*basic_auth\s*:', stripped):
        in_basic_auth = True
        pw_hash_insert_after = i
        new_lines.append(line)
        continue
    if in_basic_auth:
        if re.match(r'\s*password_hash\s*:', stripped):
            indent = re.match(r'(\s*)', stripped).group(1)
            new_lines.append(f"{indent}password_hash: '{new_hash}'\n")
            pw_hash_replaced = True
            in_basic_auth = False
            continue
        if stripped and not stripped.startswith(' ') and not stripped.startswith('\t'):
            in_basic_auth = False
        if re.match(r'\s*password\s*:', stripped) and not re.match(r'\s*password_hash', stripped):
            indent = re.match(r'(\s*)', stripped).group(1)
            new_lines.append(f"{indent}password: ''\n")
            continue
    new_lines.append(line)
if not pw_hash_replaced and pw_hash_insert_after >= 0:
    ba_line = lines[pw_hash_insert_after]
    indent = re.match(r'(\s*)', ba_line).group(1) + '    '
    new_lines.insert(pw_hash_insert_after + 1, f"{indent}password_hash: '{new_hash}'\n")
with open(cfg_path, 'w', encoding='utf-8') as f:
    f.writelines(new_lines)
PYEOF
  }

  # CA 17: config đã có password_hash — đổi được, giữ username/secret
  _ST_CFG="${_ST_TMP}/config.yaml"
  cat > "$_ST_CFG" <<'YAML'
model:
  default: deepseek-chat
agent:
  max_turns: 150
dashboard:
  basic_auth:
    username: chu_tich
    password_hash: 'scrypt$16384$8$1$AAAA$BBBB'
    secret: my-session-secret
gateway:
  enabled: false
YAML
  _ST_NEWHASH='scrypt$16384$8$1$CCCC$DDDD'
  _st_update_pw_hash "$_ST_CFG" "$_ST_NEWHASH"
  _new_in_file=$(grep 'password_hash:' "$_ST_CFG" | head -1 | sed "s/.*password_hash: '//;s/'.*//")
  if [[ "$_new_in_file" == "$_ST_NEWHASH" ]]; then
    _st_ok  "config.yaml update: password_hash đã đổi"
  else
    _st_fail "config.yaml update: password_hash KHÔNG đổi (thực: '$_new_in_file')"
  fi
  _u_ok=$(grep 'username:' "$_ST_CFG" | grep -c 'chu_tich' || true)
  _s_ok=$(grep 'secret:' "$_ST_CFG" | grep -c 'my-session-secret' || true)
  if [[ "$_u_ok" -ge 1 && "$_s_ok" -ge 1 ]]; then
    _st_ok  "config.yaml update: username và secret giữ nguyên"
  else
    _st_fail "config.yaml update: username/secret bị mất (u=$_u_ok s=$_s_ok)"
  fi

  # CA 18: diff để xác nhận chỉ đúng dòng password_hash thay đổi
  _diff_lines=$(diff "$_ST_TMP/config.yaml" /dev/stdin <<'YAML' | grep -c '^[<>]' || true
model:
  default: deepseek-chat
agent:
  max_turns: 150
dashboard:
  basic_auth:
    username: chu_tich
    password_hash: 'scrypt$16384$8$1$CCCC$DDDD'
    secret: my-session-secret
gateway:
  enabled: false
YAML
  )
  if [[ "$_diff_lines" -eq 0 ]]; then
    _st_ok  "config.yaml update: diff = 0 (chỉ đúng dòng password_hash thay đổi)"
  else
    _st_fail "config.yaml update: diff = $_diff_lines dòng (có thay đổi ngoài dự kiến)"
  fi

  # CA 19: config CHƯA có password_hash → chèn được
  _ST_CFG2="${_ST_TMP}/config_no_hash.yaml"
  cat > "$_ST_CFG2" <<'YAML'
dashboard:
  basic_auth:
    username: admin
    secret: test-secret
YAML
  _st_update_pw_hash "$_ST_CFG2" 'scrypt$16384$8$1$XXXX$YYYY'
  if grep -q 'password_hash:' "$_ST_CFG2"; then
    _st_ok  "config.yaml insert: password_hash được chèn khi chưa có"
  else
    _st_fail "config.yaml insert: password_hash KHÔNG được chèn"
  fi

  rm -rf "$_ST_TMP"

  # ── CA 20–23: python_minor_ok với _PY_REQ có cận trên ────────────────
  _st_py_req_saved="${_PY_REQ}"
  _PY_REQ=">=3.11,<3.14"
  _st_rc=0; python_minor_ok "3.10" || _st_rc=$?
  if [[ "$_st_rc" -eq 1 ]]; then
    _st_ok  "python_minor_ok 3.10 với >=3.11,<3.14: quá cũ (rc=1)"
  else
    _st_fail "python_minor_ok 3.10 với >=3.11,<3.14: kỳ vọng rc=1, nhận rc=$_st_rc"
  fi
  _st_rc=0; python_minor_ok "3.11" || _st_rc=$?
  if [[ "$_st_rc" -eq 0 ]]; then
    _st_ok  "python_minor_ok 3.11 với >=3.11,<3.14: hợp lệ (rc=0)"
  else
    _st_fail "python_minor_ok 3.11 với >=3.11,<3.14: kỳ vọng rc=0, nhận rc=$_st_rc"
  fi
  _st_rc=0; python_minor_ok "3.13" || _st_rc=$?
  if [[ "$_st_rc" -eq 0 ]]; then
    _st_ok  "python_minor_ok 3.13 với >=3.11,<3.14: hợp lệ (rc=0)"
  else
    _st_fail "python_minor_ok 3.13 với >=3.11,<3.14: kỳ vọng rc=0, nhận rc=$_st_rc"
  fi
  _st_rc=0; python_minor_ok "3.14" || _st_rc=$?
  if [[ "$_st_rc" -eq 2 ]]; then
    _st_ok  "python_minor_ok 3.14 với >=3.11,<3.14: quá mới (rc=2)"
  else
    _st_fail "python_minor_ok 3.14 với >=3.11,<3.14: kỳ vọng rc=2, nhận rc=$_st_rc"
  fi
  _PY_REQ="$_st_py_req_saved"

  # ── CA 23: _project_python_requires đọc pyproject.toml mẫu ──────────
  _ST_TMP3=$(mktemp -d /tmp/poh_st3_XXXXXXXX)
  mkdir -p "${_ST_TMP3}/${_POHE_SRC_SUBDIR}"
  cat > "${_ST_TMP3}/${_POHE_SRC_SUBDIR}/pyproject.toml" <<'TOML'
[project]
name = "hermes-agent"
requires-python = ">=3.11,<3.14"
TOML
  _st_hsrc_saved="${POHE_SRC_DIR}"
  POHE_SRC_DIR="${_ST_TMP3}/${_POHE_SRC_SUBDIR}"
  _st_req=$(_project_python_requires)
  POHE_SRC_DIR="$_st_hsrc_saved"
  if [[ "$_st_req" == ">=3.11,<3.14" ]]; then
    _st_ok  "_project_python_requires: đọc đúng '>=3.11,<3.14' từ pyproject.toml"
  else
    _st_fail "_project_python_requires: kỳ vọng '>=3.11,<3.14', nhận '$_st_req'"
  fi
  rm -rf "$_ST_TMP3"

  # ── CA 24: pip classify Python 3.14.7 quá mới → python_too_new ───────
  _r_new=$(_pip_classify_test "ERROR: Package 'hermes-agent' requires a different Python: 3.14.7 not in '<3.14,>=3.11'")
  if [[ "$_r_new" == "python_too_new" ]]; then
    _st_ok  "pip classify: Python quá mới (3.14.7) → python_too_new"
  else
    _st_fail "pip classify: Python quá mới (3.14.7) → kỳ vọng python_too_new, nhận '$_r_new'"
  fi

  # ── CA 25: _report_cdrom_leftovers trên file tạm ─────────────────────
  _ST_APT_TMP=$(mktemp -d /tmp/poh_apt_st_XXXXXXXX)
  printf 'deb [check-date=no] file:///cdrom jammy main\n' > "${_ST_APT_TMP}/has_cdrom.list"
  printf 'deb http://archive.ubuntu.com/ubuntu jammy main\n' > "${_ST_APT_TMP}/clean.list"
  _st_rpt=$(_report_cdrom_leftovers "${_ST_APT_TMP}/has_cdrom.list" "${_ST_APT_TMP}/clean.list")
  if printf '%s\n' "$_st_rpt" | grep -qF "has_cdrom.list"; then
    _st_ok  "_report_cdrom_leftovers: tìm thấy đúng 1 file có cdrom"
  else
    _st_fail "_report_cdrom_leftovers: không thấy has_cdrom.list trong kết quả"
  fi
  # Xác nhận file sạch không bị báo lỗi
  if printf '%s\n' "$_st_rpt" | grep -qF "clean.list"; then
    _st_fail "_report_cdrom_leftovers: file sạch bị báo nhầm là cdrom"
  else
    _st_ok  "_report_cdrom_leftovers: file sạch không bị báo lỗi"
  fi
  rm -rf "$_ST_APT_TMP"

  # ── INFO: Python hệ thống (không ảnh hưởng kết quả self-test) ────────
  _SYS_PY_VER=$(python3 -c 'import sys;print("%d.%d.%d"%sys.version_info[:3])' 2>/dev/null || echo "?")
  printf '[INFO]  Python hệ thống đang chạy test: %s (không ảnh hưởng kết quả self-test)\n' "$_SYS_PY_VER"

  # ── CA 31: python_minor_ok với _PY_REQ không cận trên ────────────────
  _st_py_req_saved2="${_PY_REQ}"
  _PY_REQ=">=3.11"
  _st_rc=0; python_minor_ok "3.20" || _st_rc=$?
  if [[ "$_st_rc" -eq 0 ]]; then
    _st_ok  "python_minor_ok 3.20 với >=3.11 (không cận trên): hợp lệ (rc=0)"
  else
    _st_fail "python_minor_ok 3.20 với >=3.11 (không cận trên): kỳ vọng rc=0, nhận rc=$_st_rc"
  fi
  _PY_REQ="$_st_py_req_saved2"

  # ── CA 32: _DEFAULT_DASHBOARD_USER mặc định là President ─────────────
  if [[ "$_DEFAULT_DASHBOARD_USER" == "President" ]]; then
    _st_ok  "_DEFAULT_DASHBOARD_USER mặc định là 'President'"
  else
    _st_fail "_DEFAULT_DASHBOARD_USER kỳ vọng 'President', nhận '$_DEFAULT_DASHBOARD_USER'"
  fi

  # ── CA 33–36: _should_preserve_company_name ───────────────────────────
  _st_tmpdir=$(mktemp -d)
  # CA 33: marker user → GIỮ
  _st_f33="${_st_tmpdir}/c33.yaml"
  printf 'company_name: "Cong ty ABC"\ncompany_name_source: "user"\n' > "$_st_f33"
  if _should_preserve_company_name "$_st_f33"; then
    _st_ok  "CA 33 _should_preserve_company_name marker user → GIỮ"
  else
    _st_fail "CA 33 _should_preserve_company_name marker user: kỳ vọng GIỮ (rc=0)"
  fi
  # CA 34: marker seed → KHÔNG giữ
  _st_f34="${_st_tmpdir}/c34.yaml"
  printf 'company_name: "Cong ty ABC"\ncompany_name_source: "seed"\n' > "$_st_f34"
  if ! _should_preserve_company_name "$_st_f34"; then
    _st_ok  "CA 34 _should_preserve_company_name marker seed → KHÔNG giữ"
  else
    _st_fail "CA 34 _should_preserve_company_name marker seed: kỳ vọng KHÔNG giữ (rc!=0)"
  fi
  # CA 35: không marker, tên "Cong ty ABC" → GIỮ  (ca đang hỏng)
  _st_f35="${_st_tmpdir}/c35.yaml"
  printf 'company_name: "Cong ty ABC"\n' > "$_st_f35"
  if _should_preserve_company_name "$_st_f35"; then
    _st_ok  "CA 35 _should_preserve_company_name không marker tên lạ → GIỮ"
  else
    _st_fail "CA 35 _should_preserve_company_name không marker tên lạ: kỳ vọng GIỮ (rc=0)"
  fi
  # CA 36: không marker, tên "Hermes SME Studio" → KHÔNG giữ
  _st_f36="${_st_tmpdir}/c36.yaml"
  printf 'company_name: "Hermes SME Studio"\n' > "$_st_f36"
  if ! _should_preserve_company_name "$_st_f36"; then
    _st_ok  "CA 36 _should_preserve_company_name không marker tên mặc định → KHÔNG giữ"
  else
    _st_fail "CA 36 _should_preserve_company_name không marker tên mặc định: kỳ vọng KHÔNG giữ (rc!=0)"
  fi
  # CA 37: marker user KHÔNG nháy → GIỮ
  _st_f37="${_st_tmpdir}/c37.yaml"
  printf 'company_name: "Cong ty ABC"\ncompany_name_source: user\n' > "$_st_f37"
  if _should_preserve_company_name "$_st_f37"; then
    _st_ok  "CA 37 _should_preserve_company_name marker user (không nháy) → GIỮ"
  else
    _st_fail "CA 37 _should_preserve_company_name marker user (không nháy): kỳ vọng GIỮ (rc=0)"
  fi
  rm -rf "$_st_tmpdir"

  # ── CA 38–41: _is_release_tree ────────────────────────────────────────
  _st_rt=$(mktemp -d)
  mkdir -p "${_st_rt}/rel/hermes_cli" "${_st_rt}/mono/poh-app" "${_st_rt}/empty"
  printf '{}' > "${_st_rt}/rel/RELEASE.json"
  if _is_release_tree "${_st_rt}/rel"; then _st_ok "CA 38 _is_release_tree: thư mục có RELEASE.json + hermes_cli → bản phát hành"; else _st_fail "CA 38 _is_release_tree: kỳ vọng bản phát hành"; fi
  if ! _is_release_tree "${_st_rt}/mono"; then _st_ok "CA 39 _is_release_tree: kho đầy đủ (poh-app/) → không phải"; else _st_fail "CA 39 _is_release_tree: kỳ vọng KHÔNG phải"; fi
  mkdir -p "${_st_rt}/mono_old/hermes_cli" "${_st_rt}/mono_old/hermes-agent-main"; printf '{}' > "${_st_rt}/mono_old/RELEASE.json"
  if ! _is_release_tree "${_st_rt}/mono_old"; then _st_ok "CA 39b _is_release_tree: kho đầy đủ kiểu cũ (hermes-agent-main/) → không phải"; else _st_fail "CA 39b _is_release_tree: kỳ vọng KHÔNG phải"; fi
  if ! _is_release_tree "${_st_rt}/empty"; then _st_ok "CA 40 _is_release_tree: thư mục trống → không phải"; else _st_fail "CA 40 _is_release_tree: kỳ vọng KHÔNG phải"; fi
  if ! _is_release_tree ""; then _st_ok "CA 41 _is_release_tree: chuỗi rỗng → không phải"; else _st_fail "CA 41 _is_release_tree: kỳ vọng KHÔNG phải"; fi
  if [[ "$_DEFAULT_REF" == "release" ]]; then _st_ok "CA 42 nhánh mặc định là 'release'"; else _st_fail "CA 42 nhánh mặc định kỳ vọng 'release', nhận '$_DEFAULT_REF'"; fi

  # ── CA 43–48: mật khẩu bảng điều khiển do người dùng gõ (tối thiểu 10 ký tự, gõ lại hai lần) ──
  _st_rc=0; _check_new_password "abcdefghij" "abcdefghij" || _st_rc=$?
  if [[ "$_st_rc" -eq 0 ]]; then _st_ok "CA 43 mật khẩu đúng 10 ký tự, gõ lại khớp → hợp lệ"; else _st_fail "CA 43 kỳ vọng rc=0, nhận rc=$_st_rc"; fi
  _st_rc=0; _check_new_password "abcdefghi" "abcdefghi" || _st_rc=$?
  if [[ "$_st_rc" -eq 1 ]]; then _st_ok "CA 44 mật khẩu 9 ký tự → quá ngắn (rc=1)"; else _st_fail "CA 44 kỳ vọng rc=1, nhận rc=$_st_rc"; fi
  _st_rc=0; _check_new_password "abcdefghij" "abcdefghik" || _st_rc=$?
  if [[ "$_st_rc" -eq 2 ]]; then _st_ok "CA 45 gõ lại không khớp → rc=2"; else _st_fail "CA 45 kỳ vọng rc=2, nhận rc=$_st_rc"; fi
  _st_rc=0; _check_new_password "" "" || _st_rc=$?
  if [[ "$_st_rc" -eq 1 ]]; then _st_ok "CA 46 mật khẩu rỗng không qua kiểm tra độ dài (rc=1)"; else _st_fail "CA 46 kỳ vọng rc=1, nhận rc=$_st_rc"; fi
  _st_pw_saved="${DASHBOARD_PASSWORD:-}"; DASHBOARD_PASSWORD=""
  # here-string (không dùng pipe) để hàm chạy trong shell hiện tại và gán được DASHBOARD_PASSWORD
  _prompt_dashboard_password >/dev/null 2>&1 <<< $'ngan\nngan\nMatKhauDai123\nMatKhauDai999\nMatKhauDai123\nMatKhauDai123'
  if [[ "$DASHBOARD_PASSWORD" == "MatKhauDai123" ]]; then _st_ok "CA 47 hỏi lại đến khi hợp lệ (ngắn → không khớp → khớp)"; else _st_fail "CA 47 kỳ vọng 'MatKhauDai123', nhận '$DASHBOARD_PASSWORD'"; fi
  DASHBOARD_PASSWORD=""
  _prompt_dashboard_password >/dev/null 2>&1 <<< ''
  if [[ -z "$DASHBOARD_PASSWORD" ]]; then _st_ok "CA 48 Enter để trống → giữ rỗng (bộ cài sẽ tự sinh)"; else _st_fail "CA 48 kỳ vọng rỗng, nhận '$DASHBOARD_PASSWORD'"; fi
  DASHBOARD_PASSWORD="$_st_pw_saved"

  # ── CA 49–54: chọn hãng AI và mô hình ──
  _st_ai="${AI_PROVIDER}|${AI_MODEL}"; _ai_models() { printf 'mo-hinh-a\nmo-hinh-b\n'; }
  AI_PROVIDER=""; _prompt_ai_provider >/dev/null 2>&1 <<< $'99\nabc\n2'
  if [[ "$AI_PROVIDER|$AI_KEY_VAR" == "anthropic|ANTHROPIC_API_KEY" ]]; then _st_ok "CA 49 chọn hãng: gõ sai hỏi lại, số 2 → Claude"; else _st_fail "CA 49 nhận '$AI_PROVIDER|$AI_KEY_VAR'"; fi
  AI_MODEL=""; _prompt_ai_model >/dev/null 2>&1 <<< $'0\n3'
  if [[ "$AI_MODEL" == "mo-hinh-b" ]]; then _st_ok "CA 50 chọn mô hình theo số"; else _st_fail "CA 50 nhận '$AI_MODEL'"; fi
  AI_MODEL=""; _prompt_ai_model >/dev/null 2>&1 <<< $'ten sai "\nhang/mo-hinh:moi'
  if [[ "$AI_MODEL" == "hang/mo-hinh:moi" ]]; then _st_ok "CA 51 gõ tên mô hình khác; tên có ký tự lạ bị từ chối"; else _st_fail "CA 51 nhận '$AI_MODEL'"; fi
  if [[ "$(_ai_key_var_for sk-ant-oat01-x) $(_ai_key_var_for sk-ant-api03-x)" == "CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY" ]]; then _st_ok "CA 52 token Claude Code và khoá Claude vào đúng biến"; else _st_fail "CA 52 sai tên biến khoá Claude"; fi
  _prompt_ai_provider >/dev/null 2>&1 <<< ''
  if [[ "$AI_PROVIDER" == "deepseek" ]] && ! _ai_load khong-co; then _st_ok "CA 53 Enter → deepseek; hãng lạ bị từ chối"; else _st_fail "CA 53 nhận '$AI_PROVIDER'"; fi
  printf 'agent:\n  provider: sai\nmodel:\n  default: "gpt-x"\n  provider: openai-api\ngateway:\n  default: sai\n' > "${_st_rt}/c.yaml"
  if [[ "$(_cfg_model_field "${_st_rt}/c.yaml" provider)|$(_cfg_model_field "${_st_rt}/c.yaml" default)" == "openai-api|gpt-x" ]]; then _st_ok "CA 54 đọc đúng hãng và mô hình trong config.yaml"; else _st_fail "CA 54 đọc sai config.yaml"; fi

  # ── CA 55–61: hãng ngoài bảng và khoá bị từ chối ──
  AI_MODEL=""; _prompt_ai_provider >/dev/null 2>&1 <<< $'10\nTên sai\nFPT\nftp://x\nhttps://ai.vi-du.vn/v1/chat/completions/\nVN:Mo-hinh-1'
  if [[ "$AI_PROVIDER|$AI_KEY_VAR|$AI_BASE_URL|$AI_MODEL|$AI_CHECK_URL" == "custom:fpt|FPT_API_KEY|https://ai.vi-du.vn/v1|VN:Mo-hinh-1|https://ai.vi-du.vn/v1/chat/completions" ]]; then _st_ok "CA 55 Hãng khác: hỏi lại chỗ sai, địa chỉ được dọn gọn"; else _st_fail "CA 55 nhận '$AI_PROVIDER|$AI_KEY_VAR|$AI_BASE_URL|$AI_MODEL|$AI_CHECK_URL'"; fi
  if ! _ai_custom_ok 'custom:a b' 'https://x' && ! _ai_custom_ok 'custom:fpt' '' && ! _ai_custom_ok 'custom:fpt' $'https://x\n  hack: 1'; then _st_ok "CA 56 hãng khác thiếu địa chỉ hoặc có ký tự lạ bị từ chối"; else _st_fail "CA 56 nhận nhầm giá trị sai"; fi
  eval "_st_real_check() $(declare -f _ai_check_key | tail -n +2)"
  _ai_check_key() { if [[ "$AI_PROVIDER|$1" == "custom:fpt|dung" || "$AI_PROVIDER|$1" == "deepseek|ds" ]]; then printf 200; else printf 401; fi; }
  _st_int="$INTERACTIVE"; _st_key="$API_KEY"; _st_cfgf="$CONFIG_FILE"; CONFIG_FILE="${_st_rt}/khong-co.yaml"; INTERACTIVE="true"
  API_KEY="sai"; _ai_verify_key >/dev/null 2>&1 <<< $'van-sai\ndung'
  if [[ "$API_KEY|$_AI_KEY_RETYPED" == "dung|true" ]]; then _st_ok "CA 57 khoá bị từ chối → dán lại đến khi đúng"; else _st_fail "CA 57 nhận '$API_KEY|$_AI_KEY_RETYPED'"; fi
  API_KEY="sai"; _ai_verify_key >/dev/null 2>&1 <<< $'doi\n1\nds\n1'
  if [[ "$API_KEY|$AI_PROVIDER|$AI_BASE_URL|$AI_MODEL" == "ds|deepseek||deepseek-flash" ]]; then _st_ok "CA 58 gõ «doi» → chọn lại hãng, khoá, mô hình"; else _st_fail "CA 58 nhận '$API_KEY|$AI_PROVIDER|$AI_BASE_URL|$AI_MODEL'"; fi
  API_KEY="sai"; _ai_verify_key >/dev/null 2>&1 <<< ''
  if [[ -z "$API_KEY" ]]; then _st_ok "CA 59 Enter → cài tiếp, không lưu khoá sai"; else _st_fail "CA 59 còn giữ khoá sai"; fi
  INTERACTIVE="false"; API_KEY="sai"; _ai_verify_key >/dev/null 2>&1 < /dev/null
  if [[ "$API_KEY" == "sai" ]]; then _st_ok "CA 60 không có người ngồi máy → chỉ cảnh báo, không hỏi"; else _st_fail "CA 60 nhận '$API_KEY'"; fi
  eval "_ai_check_key() $(declare -f _st_real_check | tail -n +2)"
  _st_envf="$ENV_DATA_FILE"; ENV_DATA_FILE="${_st_rt}/env"; printf 'A=1\nFPT_API_KEY=cu\nB=2\n' > "$ENV_DATA_FILE"
  _replace_env_key FPT_API_KEY moi
  if [[ "$(tr '\n' ' ' < "$ENV_DATA_FILE")" == "A=1 B=2 FPT_API_KEY=moi " ]]; then _st_ok "CA 61 thay khoá cũ trong .env, dòng khác giữ nguyên"; else _st_fail "CA 61 .env sai sau khi thay khoá"; fi
  ENV_DATA_FILE="$_st_envf"; CONFIG_FILE="$_st_cfgf"; INTERACTIVE="$_st_int"; API_KEY="$_st_key"; _AI_KEY_RETYPED="false"; AI_BASE_URL=""
  AI_PROVIDER="${_st_ai%%|*}"; AI_MODEL="${_st_ai#*|}"
  # ── CA 62–66: lệnh `poh` ──
  _st_cmd="${_st_rt}/bin co cach/poh"; mkdir -p "${_st_rt}/v/bin" "${_st_rt}/gia"
  printf '#!/usr/bin/env bash\nprintf "%%s|%%s|%%s|%%s" "$POHE_HOME" "$POH_POCLIP_DB_PATH" "$#" "$2"\n' > "${_st_rt}/v/bin/poh"; chmod +x "${_st_rt}/v/bin/poh"
  _st_out=$(_write_poh_command "$_st_cmd" "${_st_rt}/v" "/du lieu/poh" "$(id -un)" && env -u POHE_HOME -u POH_HOME -u HERMES_HOME -u POH_POCLIP_DB_PATH "$_st_cmd" auth 'hai chu' || true)
  if [[ "$_st_out" == "/du lieu/poh|/du lieu/poh/poclip.db|2|hai chu" ]]; then _st_ok "CA 62 lệnh poh trỏ đúng thư mục dữ liệu, giữ nguyên tham số"; else _st_fail "CA 62 nhận '$_st_out'"; fi
  _st_out=$(env -u POH_HOME -u POH_POCLIP_DB_PATH POHE_HOME=/rieng "$_st_cmd" a b || true)
  if [[ "$_st_out" == "/rieng||2|b" ]]; then _st_ok "CA 63 nhân viên AI đã có thư mục riêng → giữ nguyên"; else _st_fail "CA 63 nhận '$_st_out'"; fi
  for _f in runuser sudo; do printf '#!/usr/bin/env bash\necho "%s $*"\n' "$_f" > "${_st_rt}/gia/$_f"; chmod +x "${_st_rt}/gia/$_f"; done
  _st_out=$(_write_poh_command "$_st_cmd" "${_st_rt}/v" "/du-lieu" "tai-khoan-dich-vu" && PATH="${_st_rt}/gia:$PATH" "$_st_cmd" auth list 2>&1 || true)
  if [[ "$_st_out" =~ ^(runuser|sudo)\ .*-u\ tai-khoan-dich-vu\ --\ .*/poh\ auth\ list$ ]]; then _st_ok "CA 64 gõ bằng tài khoản khác → chuyển sang tài khoản dịch vụ"; else _st_fail "CA 64 nhận '$_st_out'"; fi
  echo 'phan mem khac' > "${_st_rt}/khac"
  if ! _write_poh_command "${_st_rt}/khac" "${_st_rt}/v" /d "$(id -un)" && [[ "$(cat "${_st_rt}/khac")" == "phan mem khac" ]]; then _st_ok "CA 65 không ghi đè lệnh cùng tên của phần mềm khác"; else _st_fail "CA 65 đã ghi đè tệp không phải của mình"; fi
  if ! _write_poh_command "${_st_rt}/khac/poh" "${_st_rt}/v" /d "$(id -un)" && ! compgen -G "${_st_rt}/bin co cach/poh.*" >/dev/null; then _st_ok "CA 66 không ghi được thì báo lại, không để tệp dở"; else _st_fail "CA 66 sai khi không ghi được"; fi
  # ── CA 67–69: ghi nhận lần cập nhật với bộ giám sát mã ──
  _st_svc="${SERVICE_USER:-}"; SERVICE_USER="root"
  mkdir -p "${_st_rt}/ma/plugins/poh-poclip/scripts" "${_st_rt}/so"; touch "${_st_rt}/ma/plugins/poh-poclip/scripts/declare_install.py"
  echo '{"release_id": "2026.12.30-1"}' > "${_st_rt}/ma/RELEASE.json"
  printf '#!/usr/bin/env bash\nshift; echo "$POH_POCLIP_DB_PATH|$*"; exit "${_ST_MA:-0}"\n' > "${_st_rt}/py"; chmod +x "${_st_rt}/py"
  _st_out=$(_note_update_for_code_watch "${_st_rt}/ma" "${_st_rt}/py" "${_st_rt}/so" 2>&1 || true)
  if [[ "$_st_out" == *"${_st_rt}/so/poclip.db|--update-to 2026.12.30-1 --by Người quản trị máy chủ, chạy bộ cài --db ${_st_rt}/so/poclip.db"* ]]; then _st_ok "CA 67 khai đúng số hiệu bản, đúng sổ công ty"; else _st_fail "CA 67 nhận '$_st_out'"; fi
  _st_out=$(export _ST_MA=2; _note_update_for_code_watch "${_st_rt}/ma" "${_st_rt}/py" "${_st_rt}/so" 2>&1 && echo tiep)
  if [[ "$_st_out" == "tiep" ]]; then _st_ok "CA 68 cài lần đầu chưa có sổ → không cảnh báo thừa"; else _st_fail "CA 68 nhận '$_st_out'"; fi
  touch "${_st_rt}/so/poclip.db"
  _st_out=$(export _ST_MA=1; _note_update_for_code_watch "${_st_rt}/ma" "${_st_rt}/py" "${_st_rt}/so" 2>&1 && echo tiep)
  if [[ "$_st_out" == *"Chưa ghi nhận được"*tiep ]]; then _st_ok "CA 69 khai hỏng → chỉ cảnh báo, vẫn cài tiếp"; else _st_fail "CA 69 nhận '$_st_out'"; fi
  SERVICE_USER="$_st_svc"
  rm -rf "$_st_rt"

  # ── Kết quả ──────────────────────────────────────────────────────────
  printf '\nSelf-test: %d/%d ca [ OK ]  /  %d ca [FAIL]\n' \
    "$_st_pass" "$(( _st_pass + _st_fail ))" "$_st_fail"
  if (( _st_fail > 0 )); then exit 1; else exit 0; fi
fi

# ==========================================================================
# BẮT ĐẦU CÀI ĐẶT THỰC
# ==========================================================================

# Xác định tài khoản chạy dịch vụ (phải biết TRƯỚC Bước 3 để kiểm chứng venv)
if [[ -n "${SUDO_USER:-}" ]] && [[ "$SUDO_USER" != "root" ]]; then
  SERVICE_USER="$SUDO_USER"
else
  SERVICE_USER="root"
fi
log_info "Tài khoản dịch vụ: $SERVICE_USER"

# --------------------------------------------------------------------------
# Bước 0: Kiểm tra trước (preflight)
# --------------------------------------------------------------------------
log_step "Bước 0: Kiểm tra trước (preflight)"

# Kiểm tra quyền root: bắt buộc khi cài apt / tạo systemd / ghi vào thư mục hệ thống
_need_root="false"
[[ "$INSTALL_DEPS" == "true" ]] && _need_root="true"
[[ "$USE_SYSTEMD"  == "true" ]] && _need_root="true"
# Ghi ra thư mục hệ thống (không phải /tmp, /home, ...)
for _sysdir in /opt /usr /var /etc /srv; do
  if [[ "$INSTALL_DIR" == "${_sysdir}/"* ]] || [[ "$DATA_DIR" == "${_sysdir}/"* ]]; then
    _need_root="true"; break
  fi
done

if [[ "$_need_root" == "true" ]] && [[ "$(id -u)" -ne 0 ]]; then
  log_err "Cần quyền root (hoặc sudo) vì:"
  [[ "$INSTALL_DEPS" == "true" ]] && log_info "  • --install-deps: cần apt-get"
  [[ "$USE_SYSTEMD"  == "true" ]] && log_info "  • --systemd: cần ghi /etc/systemd/system/"
  for _sysdir in /opt /usr /var /etc /srv; do
    if [[ "$INSTALL_DIR" == "${_sysdir}/"* ]] || [[ "$DATA_DIR" == "${_sysdir}/"* ]]; then
      log_info "  • --install-dir/--data-dir nằm trong ${_sysdir}/"
    fi
  done
  log_info "Chạy lại với sudo: sudo ${BASH_SOURCE[0]} $*"
  exit 1
fi

if [[ "$(id -u)" -eq 0 ]]; then
  log_ok "Đang chạy bằng root."
else
  log_info "Chạy không phải root — chỉ ghi vào thư mục được phép ($([ -n "$SOURCE_DIR" ] && echo "--source + ")/tmp)."
fi

# Hệ điều hành Ubuntu/Debian
if grep -qiE 'ubuntu|debian' /etc/os-release 2>/dev/null; then
  OS_NAME=$(grep '^NAME=' /etc/os-release | cut -d= -f2 | tr -d '"' || echo "Linux")
  log_ok "Hệ điều hành: $OS_NAME"
else
  log_warn "Không phát hiện Ubuntu/Debian. Script đã được kiểm tra trên Ubuntu 24.04."
fi

# Kiểm tra dung lượng đĩa (≥5 GB)
_check_disk_dir="${INSTALL_DIR%/*}"
[[ -d "$_check_disk_dir" ]] || _check_disk_dir="/"
_avail_kb=$(df -k "$_check_disk_dir" 2>/dev/null | awk 'NR==2{print $4}' || echo 0)
if (( _avail_kb < 5242880 )); then
  log_warn "Dung lượng đĩa còn lại: $(( _avail_kb / 1024 )) MB. Khuyến nghị tối thiểu 5 GB."
  log_warn "Nếu thiếu dung lượng: df -h  →  xóa file thừa hoặc thêm dung lượng."
fi

# Probe internet thực sự — luôn chạy kể cả chế độ --source
if probe_internet; then
  HAS_NET="true"
  log_ok "Kết nối internet: OK (probe pypi.org/astral.sh)"
else
  HAS_NET="false"
  log_info "Không có kết nối internet (probe pypi.org và astral.sh đều thất bại)."
fi

# Công ty trên máy này đang lưu ở PostgreSQL do PoHe trông: lần cài sau nào cũng phải giữ đủ chương trình của đúng đời đó.
if [[ -f "${DATA_DIR}/postgres/du-lieu/PG_VERSION" ]]; then
  WITH_POSTGRES="true"
  POSTGRES_VERSION="$(tr -dc '0-9' < "${DATA_DIR}/postgres/du-lieu/PG_VERSION")"
  log_ok "Dữ liệu công ty đang ở PostgreSQL ${POSTGRES_VERSION}."
fi

# HAS_INTERNET — dùng cho các nhánh cũ cần biết internet theo ngữ cảnh --source
HAS_INTERNET="false"
if [[ -n "$SOURCE_DIR" ]]; then
  log_info "Chế độ --source: tiếp tục cài mã nguồn từ đĩa (HAS_NET=${HAS_NET})."
  if [[ "$HAS_NET" == "false" ]]; then
    log_warn "Chế độ --source: tiếp tục cài mã nguồn từ đĩa (không có internet)."
  fi
elif [[ "$HAS_NET" == "true" ]]; then
  HAS_INTERNET="true"
else
  log_err "Không có kết nối internet."
  log_info "Giải pháp: dùng --source /đường-dẫn/mã-nguồn để cài offline."
  exit 1
fi

# Kiểm tra cổng
check_port_free "$PORT"
log_ok "Cổng $PORT: rảnh."

# Chỉ cài chương trình. Gói của Ubuntu/Debian quen tự dựng và chạy một máy chủ riêng ở cổng 5432: chặn việc đó, PoHe tự dựng máy chủ của mình.
_install_postgres() {
  local _v="$POSTGRES_VERSION"
  if [[ -n "$_v" ]] && [[ -x "/usr/lib/postgresql/${_v}/bin/initdb" ]] || [[ -z "$_v" ]] && ls /usr/lib/postgresql/*/bin/initdb >/dev/null 2>&1; then
    log_ok "PostgreSQL đã có trên máy."
    return 0
  fi
  if [[ ! -e /etc/postgresql-common/createcluster.conf ]]; then
    mkdir -p /etc/postgresql-common
    echo "create_main_cluster = false" > /etc/postgresql-common/createcluster.conf
  fi
  apt-get update -qq >/dev/null 2>&1 || true
  if [[ -z "$_v" ]]; then
    _v="$(apt-cache depends postgresql 2>/dev/null | sed -n 's/.*Depends: postgresql-\([0-9][0-9]*\)$/\1/p' | head -1)"
  fi
  if [[ -n "$_v" ]] && DEBIAN_FRONTEND=noninteractive apt-get install -y -q -o Dpkg::Options::=--force-confold "postgresql-${_v}"; then
    log_ok "Đã cài PostgreSQL ${_v}."
  else
    log_warn "Chưa cài được PostgreSQL${_v:+ ${_v}}. Phần mềm vẫn chạy bằng SQLite; muốn dùng PostgreSQL hoặc chạy nhiều máy thì cài lại với --with-postgres."
    WITH_POSTGRES="false"
  fi
}

# --------------------------------------------------------------------------
# Bước 1: Cài gói hệ thống còn thiếu
# --------------------------------------------------------------------------
log_step "Bước 1: Cài gói hệ thống"

# Dọn nguồn apt cdrom trước mọi lần chạy apt (áp dụng cả cho NodeSource ở Bước 4)
fix_apt_cdrom_sources

if [[ "$INSTALL_DEPS" == "true" ]]; then
  MISSING_PKGS=()
  for _pkg in $_APT_PKGS; do
    dpkg -l "$_pkg" 2>/dev/null | grep -q '^ii' || MISSING_PKGS+=("$_pkg")
  done
  if (( ${#MISSING_PKGS[@]} > 0 )); then
    log_info "Cài gói còn thiếu: ${MISSING_PKGS[*]}"
    _APT_UPD_LOG=$(mktemp /tmp/poh_apt_upd_XXXXXXXX.log)
    if ! apt-get update -qq >"$_APT_UPD_LOG" 2>&1; then
      log_err "apt-get update THẤT BẠI (đã dọn nguồn cdrom: ${_CDROM_SOURCES_CLEANED})."
      log_err "=== 20 dòng lỗi cuối của apt ==="
      tail -20 "$_APT_UPD_LOG" >&2
      rm -f "$_APT_UPD_LOG"
      log_info "Nguồn cdrom đã được dọn: ${_CDROM_SOURCES_CLEANED}. Quét lại dòng còn sót:"
      _report_cdrom_leftovers
      if [[ "$KEEP_CDROM_SOURCE" == "true" ]]; then
        log_warn "  Lưu ý: --keep-cdrom-source đang bật — bỏ cờ này rồi chạy lại để tự dọn."
      fi
      log_info "Hướng dẫn:"
      log_info "  1. Kiểm tra nguồn apt: sudo nano /etc/apt/sources.list"
      log_info "  2. Nếu máy đã đủ phụ thuộc: thêm cờ --no-install-deps"
      log_info "  3. Cài Node thủ công nếu cần build giao diện:"
      log_info "     curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -"
      log_info "     sudo apt-get install -y nodejs"
      exit 1
    fi
    rm -f "$_APT_UPD_LOG"
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q "${MISSING_PKGS[@]}"
    log_ok "Đã cài: ${MISSING_PKGS[*]}"
  else
    log_ok "Tất cả gói hệ thống đã có."
  fi
  [[ "$WITH_POSTGRES" == "true" ]] && _install_postgres
else
  log_info "--no-install-deps: bỏ qua cài gói apt."
  # Kiểm tra tối thiểu
  command -v python3 >/dev/null 2>&1 || die "python3 không tìm thấy. Cài: sudo apt-get install -y python3-venv python3-pip python3-dev"
  command -v git >/dev/null 2>&1 || [[ -n "$SOURCE_DIR" ]] || die "git không tìm thấy. Cài: sudo apt-get install -y git"
fi

# Export UV_PYTHON_INSTALL_DIR trước mọi lệnh uv (Python tải vào thư mục dùng chung)
export UV_PYTHON_INSTALL_DIR="$UV_PYTHON_DIR"
log_info "UV_PYTHON_INSTALL_DIR=${UV_PYTHON_INSTALL_DIR}"

# Cài uv — dùng HAS_NET (không phải HAS_INTERNET, vì --source không probe internet)
UV_BIN=""
if command -v uv >/dev/null 2>&1; then
  UV_BIN="$(command -v uv)"
  log_ok "uv đã có: $UV_BIN"
elif [[ -x "/usr/local/bin/uv" ]]; then
  UV_BIN="/usr/local/bin/uv"
  log_ok "uv đã có: $UV_BIN"
elif [[ "$HAS_NET" == "true" ]]; then
  _uv_install_dir="/usr/local/bin"
  if [[ "$(id -u)" -ne 0 ]]; then
    _uv_install_dir="${HOME}/.local/bin"
    mkdir -p "$_uv_install_dir"
  fi
  log_info "Đang cài uv vào ${_uv_install_dir} ..."
  if curl -LsSf https://astral.sh/uv/install.sh | UV_INSTALL_DIR="$_uv_install_dir" sh 2>&1 | tail -5; then
    if command -v uv >/dev/null 2>&1; then
      UV_BIN="$(command -v uv)"
    elif [[ -x "${_uv_install_dir}/uv" ]]; then
      UV_BIN="${_uv_install_dir}/uv"
      export PATH="${_uv_install_dir}:${PATH}"
    fi
    if [[ -n "$UV_BIN" ]]; then
      log_ok "Đã cài uv: $UV_BIN"
    else
      log_warn "Cài uv không tìm thấy binary sau khi cài. Sẽ dùng pip thay thế."
    fi
  else
    log_warn "Cài uv thất bại. Sẽ dùng pip thay thế."
  fi
else
  log_info "Không có internet và không có uv — sẽ dùng pip thay thế."
fi

# Thử đọc requires-python sớm (nếu source đã có sẵn trước Bước 2)
_PY_REQ=$(_project_python_requires)
# Cài từ gói: đọc đúng yêu cầu của gói và lấy Python TRƯỚC khi chép mã, để không tải được thì máy vẫn nguyên như cũ
if [[ "$RELEASE_LAYOUT" == "true" ]] && [[ -n "$SOURCE_DIR" ]]; then
  _PY_REQ=$(_python_requires_of "${SOURCE_DIR}/pyproject.toml")
  if ! python_minor_ok; then
    if [[ -n "$UV_BIN" ]]; then
      "$UV_BIN" python find --no-project "$_PY_REQ" >/dev/null 2>&1 || "$UV_BIN" python install "$_PY_REQ" \
        || die "Chưa lấy được Python ${_PY_REQ} (cần Internet). Chưa có gì trên máy bị thay đổi, hãy kiểm tra mạng rồi chạy lại."
    elif [[ "$HAS_NET" == "true" ]]; then
      die "Bản này cần Python ${_PY_REQ} nhưng chưa cài được công cụ uv để tải. Chưa có gì trên máy bị thay đổi, hãy kiểm tra mạng rồi chạy lại."
    fi
  fi
fi

# Kiểm tra sớm: Python hệ thống không hợp lệ + không có uv + không có internet → die ngay
_py_die_rc=0
python_minor_ok || _py_die_rc=$?
if [[ "$_py_die_rc" -ne 0 ]] && [[ -z "$UV_BIN" ]] && [[ "$HAS_NET" == "false" ]]; then
  _PY_VER=$(python3 -c 'import sys;print("%d.%d.%d"%sys.version_info[:3])' 2>/dev/null || echo "unknown")
  if [[ "$_py_die_rc" -eq 2 ]]; then
    _hi_bound=$(printf '%s' "${_PY_REQ}" | grep -oE '<[=]?[0-9]+\.[0-9]+' | head -1)
    log_err "Python hệ thống ${_PY_VER} QUÁ MỚI: dự án yêu cầu ${_hi_bound} (dải hợp lệ: ${_PY_REQ})."
    log_err "Không có uv và không có internet nên bộ cài không tự tải được Python phù hợp."
    log_info "Cách xử lý (chọn 1):"
    log_info "  1) Dùng uv để cài Python trong dải: UV_PYTHON_INSTALL_DIR=${UV_PYTHON_DIR} uv python install 3.13"
    log_info "     (hoặc bản khác trong dải ${_PY_REQ})"
    log_info "  2) Cài Python hợp lệ từ deadsnakes PPA rồi chạy lại bộ cài"
  else
    log_err "Python hệ thống ${_PY_VER} QUÁ CŨ: hermes-agent yêu cầu Python >= ${_PY_MIN} (hiện có ${_PY_VER})."
    log_err "Không có uv và không có internet nên bộ cài không tự tải được Python mới."
    log_info "Cách xử lý (chọn 1):"
    log_info "  1) Máy có internet: chạy lại bộ cài (bộ cài sẽ tự cài uv + tải Python >= ${_PY_MIN} vào ${UV_PYTHON_DIR}),"
    log_info "     hoặc: sudo apt-get install -y python3.11 python3.11-venv   (nếu repo có)"
    log_info "  2) Cài offline: trên máy có internet chạy"
    log_info "       UV_PYTHON_INSTALL_DIR=${UV_PYTHON_DIR} uv python install ${_PY_MIN}"
    log_info "     rồi chép cả ${UV_PYTHON_DIR} sang máy này (hoặc dùng --source kèm wheels)"
  fi
  exit 1
fi

# --------------------------------------------------------------------------
# Bước 2: Lấy mã nguồn
# --------------------------------------------------------------------------
log_step "Bước 2: Lấy mã nguồn"

_do_clone() {
  local clone_url="$REPO"
  if [[ -n "$GIT_TOKEN" ]]; then
    clone_url="${REPO/https:\/\//https:\/\/${GIT_TOKEN}@}"
    log_info "Clone repo (token: $(mask_secret "$GIT_TOKEN"))..."
  else
    log_info "Clone repo: $REPO"
  fi

  mkdir -p "$(dirname "$INSTALL_DIR")"
  if ! git clone "$clone_url" "$INSTALL_DIR"; then
    log_err "Clone repo thất bại."
    log_info "Lý do thường gặp:"
    log_info "  1. Repo riêng tư → đặt: export POH_GIT_TOKEN=ghp_xxx"
    log_info "  2. Không có internet → dùng: --source /đường-dẫn/mã-nguồn"
    log_info "  3. URL sai → kiểm tra: --repo <url>"
    log_info "  4. Tạo deploy key: ssh-keygen -t ed25519 -f ~/.ssh/hermes_deploy"
    exit 1
  fi
}

# Bản phát hành: chép cây mã vào ${INSTALL_DIR}/poh-app (giữ venv, dữ liệu, tên công ty đã đặt) + chép thư mục deploy/ của bộ cài
_install_release_tree() {
  local _tmp _rel _rid _f _const_yaml _const_bak=""
  _tmp=$(mktemp -d /tmp/poh_rel_XXXXXXXX)
  if [[ -n "$SOURCE_DIR" ]]; then
    _rel="$SOURCE_DIR"
    log_info "Bản phát hành lấy từ thư mục: $_rel"
  else
    local clone_url="$REPO"
    if [[ -n "$GIT_TOKEN" ]]; then
      clone_url="${REPO/https:\/\//https:\/\/${GIT_TOKEN}@}"
      log_info "Tải nhánh phát hành '$REF' (token: $(mask_secret "$GIT_TOKEN"))..."
    else
      log_info "Tải nhánh phát hành '$REF' từ $REPO ..."
    fi
    if ! git clone --quiet --depth 1 --branch "$REF" "$clone_url" "${_tmp}/rel"; then
      rm -rf "$_tmp"
      log_err "Không tải được nhánh phát hành '$REF'."
      log_info "Lý do thường gặp:"
      log_info "  1. Kho riêng tư → đặt: export POH_GIT_TOKEN=ghp_xxx   (hoặc dùng --repo git@github.com:... với khoá truy cập SSH)"
      log_info "  2. Không có internet → dùng: --source /đường-dẫn/thư-mục-bản-phát-hành"
      log_info "  3. Tên nhánh sai → kiểm tra: --ref release"
      exit 1
    fi
    _rel="${_tmp}/rel"
  fi
  if ! _is_release_tree "$_rel"; then
    rm -rf "$_tmp"
    die "Thư mục $_rel không phải bản phát hành PoHe (thiếu RELEASE.json hoặc hermes_cli/)."
  fi
  _rid=$(grep -o '"release_id": *"[^"]*"' "${_rel}/RELEASE.json" 2>/dev/null | head -1 | cut -d'"' -f4 || true)
  log_info "Bản phát hành: ${_rid:-không rõ}"
  mkdir -p "$POHE_SRC_DIR"
  # Giữ nguyên tên công ty nếu Chủ tịch đã đặt (QĐ-2)
  _const_yaml="${POHE_SRC_DIR}/plugins/poh-poclip/config/constitution.yaml"
  if _should_preserve_company_name "$_const_yaml"; then
    _const_bak=$(mktemp)
    cp "$_const_yaml" "$_const_bak"
    log_info "Giữ nguyên tên công ty do người dùng đã đặt."
  fi
  rsync -a --delete --exclude=venv --exclude=.venv --exclude=node_modules --exclude=.git --exclude=__pycache__ \
        --exclude='*.pyc' --exclude='*.db' --exclude='*.db-shm' --exclude='*.db-wal' --exclude=hermes_agent.egg-info \
        "${_rel}/" "${POHE_SRC_DIR}/"
  if [[ -n "$_const_bak" ]] && [[ -f "$_const_bak" ]]; then
    mv "$_const_bak" "$_const_yaml"
  fi
  # Thư mục deploy/ (người canh, công cụ kiểm tra) lấy từ chính bộ cài đang chạy
  mkdir -p "${INSTALL_DIR}/deploy"
  if [[ "$_SCRIPT_DIR" != "${INSTALL_DIR}/deploy" ]]; then
    for _f in poh_watchdog.py poh-check README-WATCHDOG.md README.md install.sh; do
      if [[ -f "${_SCRIPT_DIR}/${_f}" ]]; then cp -f "${_SCRIPT_DIR}/${_f}" "${INSTALL_DIR}/deploy/${_f}"; fi
    done
  fi
  chmod +x "${INSTALL_DIR}/deploy/install.sh" "${INSTALL_DIR}/deploy/poh-check" 2>/dev/null || true
  rm -rf "$_tmp"
  log_ok "Bản phát hành đã chép vào ${POHE_SRC_DIR}."
}

if [[ "$RELEASE_LAYOUT" == "true" ]]; then
  _install_release_tree
  if [[ -f "${POHE_SRC_DIR}/poh_cli/web_dist/index.html" ]]; then
    SKIP_BUILD="true"
    log_info "Bản phát hành đã dựng sẵn giao diện — bỏ qua bước dựng (không cần Node.js)."
  else
    log_warn "Bản phát hành thiếu poh_cli/web_dist — bộ cài sẽ thử dựng giao diện."
  fi

elif [[ "$UPGRADE_MODE" == "true" ]] && [[ -d "${INSTALL_DIR}/.git" ]]; then
  # ── Chế độ --upgrade: cập nhật git repo ──────────────────────────────
  log_info "Chế độ --upgrade: cập nhật mã nguồn..."
  _STASHED="false"
  if [[ -n "$(git -C "$INSTALL_DIR" status --porcelain 2>/dev/null)" ]]; then
    log_info "Phát hiện thay đổi cục bộ → stash trước khi cập nhật..."
    git -C "$INSTALL_DIR" stash push -m "hermes-plus-upgrade-$(date +%Y%m%d_%H%M%S)"
    _STASHED="true"
  fi
  git -C "$INSTALL_DIR" fetch origin
  git -C "$INSTALL_DIR" checkout "$REF" 2>/dev/null || true
  git -C "$INSTALL_DIR" pull --ff-only "origin" "$REF" 2>/dev/null \
    || git -C "$INSTALL_DIR" merge --ff-only "origin/$REF" 2>/dev/null \
    || log_warn "Không thể fast-forward. Kiểm tra xung đột thủ công."
  if [[ "$_STASHED" == "true" ]]; then
    git -C "$INSTALL_DIR" stash pop 2>/dev/null \
      || log_warn "git stash pop thất bại — kiểm tra: git -C '$INSTALL_DIR' stash show"
  fi
  log_ok "Mã nguồn đã cập nhật."

elif [[ -n "$SOURCE_DIR" ]]; then
  # ── Chế độ --source: sao chép từ thư mục có sẵn ─────────────────────
  [[ -d "$SOURCE_DIR" ]] || die "Thư mục --source không tồn tại: $SOURCE_DIR"
  _SRC_REPO_SUBDIR=""
  for _cand in poh-app hermes-agent-main; do
    [[ -d "${SOURCE_DIR}/${_cand}" ]] && { _SRC_REPO_SUBDIR="$_cand"; break; }
  done
  [[ -n "$_SRC_REPO_SUBDIR" ]] \
    || die "Không tìm thấy 'poh-app/' (hoặc 'hermes-agent-main/' của kho cũ) trong $SOURCE_DIR. Kiểm tra --source."
  [[ "$_SRC_REPO_SUBDIR" == "$_POHE_SRC_SUBDIR" ]] \
    || die "Thư mục mã của nguồn là '${_SRC_REPO_SUBDIR}/' nhưng máy này đang dùng '${_POHE_SRC_SUBDIR}/'. Chạy deploy/poh-chuyen-ten.sh trước (hoặc cập nhật bằng bản phát hành)."
  log_info "Sao chép mã nguồn: $SOURCE_DIR → $INSTALL_DIR ..."
  mkdir -p "$INSTALL_DIR"
  _src_real=$(realpath -m "$SOURCE_DIR" 2>/dev/null || true)
  _dst_real=$(realpath -m "$INSTALL_DIR" 2>/dev/null || true)
  if [[ -n "$_src_real" && "$_src_real" == "$_dst_real" ]]; then
    log_warn "Nguồn trùng thư mục cài đặt ($SOURCE_DIR) — BỎ QUA bước sao chép mã nguồn (chạy lại idempotent)."
  else
    # Giữ nguyên tên công ty nếu người dùng đã đặt (QĐ-2)
    _CONST_YAML="${INSTALL_DIR}/${_POHE_SRC_SUBDIR}/plugins/poh-poclip/config/constitution.yaml"
    _CONST_BAK=""
    if _should_preserve_company_name "$_CONST_YAML"; then
      _CONST_BAK=$(mktemp)
      cp "$_CONST_YAML" "$_CONST_BAK"
      log_info "Giữ nguyên tên công ty do người dùng đã đặt."
    fi
    # Dùng rsync thay cp -a để loại trừ tài liệu nội bộ và bộ kiểm thử khỏi bản cài khách.
    # --exclude dùng đường dẫn tương đối tính từ SOURCE_DIR (dấu / đầu = neo gốc nguồn).
    rsync -a \
      --exclude '/poh-docs-tests/' \
      --exclude "/${_SRC_REPO_SUBDIR}/docs/" \
      --exclude "/${_SRC_REPO_SUBDIR}/tests/" \
      --exclude "/${_SRC_REPO_SUBDIR}/plugins/poh-poclip/docs/" \
      --exclude "/${_SRC_REPO_SUBDIR}/plugins/poh-poclip/tests/" \
      "${SOURCE_DIR}/" "${INSTALL_DIR}/"
    log_info "Bản cài khách: đã bỏ poh-docs-tests/, poh-app/docs/, poh-app/tests/, plugins/poh-poclip/{docs,tests}/ (tài liệu nội bộ + bộ kiểm thử)."
    log_ok "Mã nguồn đã sao chép."
    if [[ -n "$_CONST_BAK" ]] && [[ -f "$_CONST_BAK" ]]; then
      mv "$_CONST_BAK" "$_CONST_YAML"
    fi
  fi

else
  # ── Chế độ mặc định: git clone ───────────────────────────────────────
  if [[ -d "$INSTALL_DIR" ]] && [[ -d "${INSTALL_DIR}/${_POHE_SRC_SUBDIR}" ]]; then
    log_info "Thư mục $INSTALL_DIR đã tồn tại và có ${_POHE_SRC_SUBDIR}/. Bỏ qua clone."
  else
    _do_clone
    cd "$INSTALL_DIR"
    git checkout "$REF" 2>/dev/null || log_warn "Không thể checkout $REF — dùng nhánh hiện tại."
  fi
fi

[[ -d "$POHE_SRC_DIR" ]] \
  || die "Không tìm thấy ${POHE_SRC_DIR}. Kiểm tra --install-dir và cấu trúc repo."
log_ok "Mã nguồn tại: $POHE_SRC_DIR"

# --------------------------------------------------------------------------
# Bước 3: Python venv + phụ thuộc
# --------------------------------------------------------------------------
log_step "Bước 3: Thiết lập Python venv"

# Dừng dịch vụ trước khi cài lại phụ thuộc (tránh tiến trình cũ chạy trên venv bị thay)
if [[ "$USE_SYSTEMD" == "true" ]] && [[ -f "/etc/systemd/system/${_SVC_DASHBOARD}.service" ]]; then
  log_info "Tạm dừng dịch vụ PoHe để cài lại phụ thuộc an toàn (không để tiến trình chạy trên venv bị thay)..."
  systemctl stop "$_SVC_DASHBOARD" "$_SVC_GATEWAY" 2>/dev/null || true
  log_ok "Đã dừng dịch vụ (hoặc dịch vụ chưa chạy)."
fi

# Kiểm tra venv hiện có: nếu python trỏ vào thư mục riêng của root/home → tạo lại
if [[ -d "$VENV_DIR" ]]; then
  _venv_py_real=""
  if [[ -f "$VENV_PYTHON" ]]; then
    _venv_py_real=$(readlink -f "$VENV_PYTHON" 2>/dev/null || true)
  fi
  _venv_needs_rebuild=false
  if [[ -n "$_venv_py_real" ]]; then
    case "$_venv_py_real" in
      /root/.local/*|/root/.cache/*)
        _venv_needs_rebuild=true
        log_warn "venv đang trỏ Python vào thư mục riêng của root: $_venv_py_real"
        log_warn "→ Di chứng cài lỗi cũ — sẽ tạo lại venv để tránh lỗi Permission denied."
        ;;
      /home/*/.local/*|/home/*/.cache/*)
        _venv_needs_rebuild=true
        log_warn "venv đang trỏ Python vào thư mục riêng của user: $_venv_py_real"
        log_warn "→ Di chứng cài lỗi cũ — sẽ tạo lại venv để tránh lỗi Permission denied."
        ;;
    esac
    # Bản phát hành đã biên dịch chỉ chạy đúng một phiên bản Python: máy cài từ bản cũ hơn phải dựng lại môi trường
    _PY_REQ=$(_project_python_requires)
    _venv_py_ver=$("$VENV_PYTHON" -c 'import sys;print("%d.%d"%sys.version_info[:2])' 2>/dev/null || true)
    if [[ -n "$_venv_py_ver" ]] && ! python_minor_ok "$_venv_py_ver"; then
      _venv_needs_rebuild=true
      log_info "Môi trường đang dùng Python ${_venv_py_ver}, bản này cần ${_PY_REQ} → dựng lại môi trường (dữ liệu công ty không bị đụng tới)."
    fi
  fi
  if "$_venv_needs_rebuild"; then
    rm -rf "$VENV_DIR"
    log_info "Đã xoá venv cũ. Sẽ tạo lại từ đầu..."
  fi
fi

# Đọc lại requires-python sau khi source đã có (Bước 2 đã chạy xong)
_PY_REQ=$(_project_python_requires)

# Tạo venv nếu chưa có
if [[ ! -d "$VENV_DIR" ]]; then
  log_info "Tạo venv Python tại $VENV_DIR ..."
  if [[ -n "$UV_BIN" ]]; then
    log_info "uv venv theo yêu cầu của dự án: --python '${_PY_REQ}'"
    _py_venv_rc=0
    python_minor_ok || _py_venv_rc=$?
    if [[ "$_py_venv_rc" -eq 0 ]]; then
      log_info "Python hệ thống nằm trong dải ${_PY_REQ} — uv dùng Python hệ thống."
    elif [[ "$_py_venv_rc" -eq 2 ]]; then
      log_info "Python hệ thống QUÁ MỚI so với ${_PY_REQ} — uv sẽ tải Python phù hợp vào ${UV_PYTHON_DIR} ..."
    else
      log_info "Python hệ thống < ${_PY_MIN} — uv sẽ tải CPython vào ${UV_PYTHON_DIR} ..."
    fi
    "$UV_BIN" venv --python "${_PY_REQ}" "$VENV_DIR"
  else
    python3 -m venv "$VENV_DIR"
  fi
  log_ok "venv đã tạo."
fi

# Đảm bảo UV_PYTHON_DIR có quyền đọc cho mọi user (sau khi uv tải Python về)
[[ -d "$UV_PYTHON_DIR" ]] && chmod -R a+rX "$UV_PYTHON_DIR" 2>/dev/null || true

cd "$POHE_SRC_DIR"
_PY_INSTALLED="false"

# Bản phát hành: cài đúng danh sách thư viện đi kèm (requirements-release.txt) rồi đăng ký mã ở chế độ editable.
# (Với Python 3.11-3.13, pyproject.toml của lõi P.O.H mới không khai báo thư viện lõi, nên KHÔNG dùng `pip install -e .[all]`.)
if [[ "$RELEASE_LAYOUT" == "true" ]] && [[ -f "${POHE_SRC_DIR}/requirements-release.txt" ]]; then
  log_info "Cài phụ thuộc Python theo danh sách của bản phát hành (requirements-release.txt) ..."
  _REL_LOG=$(mktemp /tmp/poh_relreq_XXXXXXXX.log)
  _REL_OK="false"
  if [[ -n "$UV_BIN" ]]; then
    if "$UV_BIN" pip install --python "$VENV_PYTHON" -r requirements-release.txt >"$_REL_LOG" 2>&1 \
       && "$UV_BIN" pip install --python "$VENV_PYTHON" --no-deps -e . >>"$_REL_LOG" 2>&1; then
      _REL_OK="true"
    fi
  else
    if "${VENV_DIR}/bin/pip" install --upgrade pip -q >"$_REL_LOG" 2>&1 \
       && "${VENV_DIR}/bin/pip" install -r requirements-release.txt >>"$_REL_LOG" 2>&1 \
       && "${VENV_DIR}/bin/pip" install --no-deps -e . >>"$_REL_LOG" 2>&1; then
      _REL_OK="true"
    fi
  fi
  if [[ "$_REL_OK" == "true" ]]; then
    _PY_INSTALLED="true"
    rm -f "$_REL_LOG"
    log_ok "Phụ thuộc Python đã cài (theo bản phát hành)."
  else
    log_err "Cài phụ thuộc Python theo bản phát hành THẤT BẠI — 20 dòng cuối:"
    tail -20 "$_REL_LOG" >&2
    rm -f "$_REL_LOG"
    log_info "Kiểm tra: kết nối internet tới pypi.org; Python trong dải ${_PY_REQ}; chạy lại bộ cài sau khi khắc phục."
    exit 1
  fi
fi

# Thử uv sync --locked (hash-verified, nhanh khi deps đã có)
if [[ "$_PY_INSTALLED" == "false" ]] && [[ -n "$UV_BIN" ]] && [[ -f "${POHE_SRC_DIR}/uv.lock" ]]; then
  log_info "Cài phụ thuộc Python (uv sync --locked) ..."
  _UV_SYNC_LOG=$(mktemp /tmp/poh_uv_XXXXXXXX.log)
  if UV_PROJECT_ENVIRONMENT="$VENV_DIR" "$UV_BIN" sync --extra all --locked >"$_UV_SYNC_LOG" 2>&1; then
    _PY_INSTALLED="true"
    rm -f "$_UV_SYNC_LOG"
    log_ok "Phụ thuộc Python đã cài (uv sync --locked)."
  else
    log_warn "uv sync thất bại — 20 dòng cuối:"
    tail -20 "$_UV_SYNC_LOG" >&2
    rm -f "$_UV_SYNC_LOG"
    log_warn "Thử pip thay thế ..."
  fi
fi

# Fallback: pip install với phân loại lỗi đúng
if [[ "$_PY_INSTALLED" == "false" ]]; then
  log_info "Nâng cấp pip ..."
  "${VENV_DIR}/bin/pip" install --upgrade pip -q
  log_info "Cài phụ thuộc Python (pip install -e '[all]') ..."
  _PIP_LOG=$(mktemp /tmp/poh_pip_XXXXXXXX.log)
  if "${VENV_DIR}/bin/pip" install -e ".[all]" -q >"$_PIP_LOG" 2>&1; then
    _PY_INSTALLED="true"
    rm -f "$_PIP_LOG"
    log_ok "Phụ thuộc Python đã cài (pip)."
  else
    _pip_log_content=$(cat "$_PIP_LOG" 2>/dev/null || true)
    rm -f "$_PIP_LOG"
    _PY_VER_REAL=$(python3 -c 'import sys;print("%d.%d.%d"%sys.version_info[:3])' 2>/dev/null || echo "?")
    if printf '%s' "$_pip_log_content" | grep -qE \
        'requires a different Python|not in .+<3|does not support the current Python'; then
      # Phân biệt quá mới / quá cũ: phân tích log pip để lấy version + cận trên
      _pip_py_ver_log=$(printf '%s' "$_pip_log_content" \
        | grep -oE 'requires a different Python: [0-9]+\.[0-9]+\.[0-9]+' \
        | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
      _pip_upper_log=$(printf '%s' "$_pip_log_content" \
        | grep -oE '<[0-9]+\.[0-9]+' | head -1 | sed 's/<//' || true)
      [[ -z "$_pip_upper_log" ]] && _pip_upper_log=$(printf '%s' "${_PY_REQ}" \
        | grep -oE '<[=]?[0-9]+\.[0-9]+' | head -1 | sed 's/<[=]*//' || true)
      _pip_too_new="false"
      if [[ -n "$_pip_py_ver_log" && -n "$_pip_upper_log" ]]; then
        _pip_py_minor_log=$(printf '%s' "$_pip_py_ver_log" | grep -oE '^[0-9]+\.[0-9]+')
        if printf '%s\n%s\n' "$_pip_upper_log" "$_pip_py_minor_log" | sort -V -C; then
          _pip_too_new="true"
        fi
      fi
      if [[ "$_pip_too_new" == "true" ]]; then
        log_err "Cài pip thất bại vì Python ${_PY_VER_REAL} QUÁ MỚI (yêu cầu <${_pip_upper_log}; dải hợp lệ: ${_PY_REQ}) — KHÔNG phải lỗi internet."
        log_info "Cách xử lý (chọn 1):"
        log_info "  1) Dùng uv: UV_PYTHON_INSTALL_DIR=${UV_PYTHON_DIR} uv python install 3.13"
        log_info "     (hoặc bản khác trong dải ${_PY_REQ})"
        log_info "  2) Chỉ định interpreter khác trong dải hoặc cài từ deadsnakes PPA"
      else
        log_err "Cài pip thất bại vì Python ${_PY_VER_REAL} quá cũ (cần >= ${_PY_MIN}) — KHÔNG phải lỗi internet."
        log_info "Cách xử lý (chọn 1):"
        log_info "  1) Máy có internet: chạy lại bộ cài (bộ cài sẽ tự cài uv + tải Python >= ${_PY_MIN} vào ${UV_PYTHON_DIR}),"
        log_info "     hoặc: sudo apt-get install -y python3.11 python3.11-venv"
        log_info "  2) Cài offline: UV_PYTHON_INSTALL_DIR=${UV_PYTHON_DIR} uv python install ${_PY_MIN}"
      fi
    elif printf '%s' "$_pip_log_content" | grep -qE \
        'Temporary failure in name resolution|Could not resolve host|Connection refused|Network is unreachable|Failed to establish a new connection|Max retries exceeded|Could not find a version that satisfies the requirement' \
      || { [[ "$HAS_NET" == "false" ]] && python_minor_ok; }; then
      log_err "Cài pip thất bại (không có internet)."
      log_info "Chuẩn bị wheel offline (trên máy có internet):"
      log_info "  pip download -e '.[all]' -d /tmp/wheels"
      log_info "  # Sao chép /tmp/wheels sang máy mới, rồi:"
      log_info "  pip install --no-index --find-links=/tmp/wheels -e '.[all]'"
    else
      log_err "Cài pip thất bại. Xem log bên trên."
    fi
    log_err "=== 20 dòng cuối pip ==="
    printf '%s\n' "$_pip_log_content" | tail -20 >&2
    exit 1
  fi
fi

# Đăng ký lại editable install theo đường dẫn mới (quan trọng khi copy venv)
if [[ "$RELEASE_LAYOUT" == "true" ]]; then
  [[ -x "${VENV_DIR}/bin/pip" ]] && "${VENV_DIR}/bin/pip" install --no-deps -e "." -q 2>/dev/null || true
else
  "${VENV_DIR}/bin/pip" install -e "." -q 2>/dev/null || true
fi

# Sau khi cài, đảm bảo UV_PYTHON_DIR có quyền đọc cho mọi user
[[ -d "$UV_PYTHON_DIR" ]] && chmod -R a+rX "$UV_PYTHON_DIR" 2>/dev/null || true

# Smoke test: xác nhận venv thật sự dùng được trước khi khởi động dịch vụ
log_info "Kiểm tra venv (import các gói cốt lõi) ..."
if "$VENV_PYTHON" -c "import anyio, starlette, fastapi, uvicorn, hermes_cli" 2>/dev/null; then
  log_ok "venv OK: import anyio/starlette/fastapi/uvicorn/hermes_cli thành công."
  log_info "Python venv: $("$VENV_PYTHON" --version 2>&1 || true) | thực: $(readlink -f "$VENV_PYTHON" 2>/dev/null || true)"
else
  die "venv KHÔNG dùng được sau khi cài phụ thuộc (import anyio/starlette/fastapi/uvicorn/hermes_cli thất bại) — KHÔNG khởi động dịch vụ với venv hỏng. Xem log phía trên (uv sync) hoặc chạy lại với --skip-build/không --locked."
fi

# Kiểm chứng venv bằng đúng user dịch vụ (bắt buộc — tránh Permission denied ở systemd)
if [[ "$SERVICE_USER" != "root" ]]; then
  _SU_CMD=""
  command -v sudo >/dev/null 2>&1 && _SU_CMD="sudo -u $SERVICE_USER"
  if command -v runuser >/dev/null 2>&1 && [[ -z "$_SU_CMD" ]]; then
    _SU_CMD="runuser -u $SERVICE_USER --"
  fi
  if [[ -n "$_SU_CMD" ]]; then
    log_info "Kiểm chứng venv bằng user dịch vụ: $SERVICE_USER ..."
    _SU_OUT=$($_SU_CMD "$VENV_PYTHON" -c \
      'import sys,anyio,starlette,fastapi,uvicorn,hermes_cli;print(sys.version.split()[0])' 2>&1) || true
    if printf '%s' "$_SU_OUT" | grep -qE '^[0-9]+\.[0-9]'; then
      log_ok "venv chạy được bằng user dịch vụ $SERVICE_USER: Python $_SU_OUT"
      log_info "Python thực: $(readlink -f "$VENV_PYTHON" 2>/dev/null || true)"
    else
      _venv_real=$(readlink -f "$VENV_PYTHON" 2>/dev/null || echo "$VENV_PYTHON")
      log_err "venv KHÔNG chạy được bằng user dịch vụ $SERVICE_USER:"
      log_err "  Lỗi: $_SU_OUT"
      log_err "  Python thực tại: $_venv_real"
      log_err "Cách xử lý:"
      log_err "  a) Chạy lại bộ cài (sẽ tải Python vào ${UV_PYTHON_DIR} dùng chung)"
      log_err "  b) POH_UV_PYTHON_DIR=<thư-mục-dùng-chung> rồi chạy lại"
      log_err "  c) chmod -R a+rX $_venv_real"
      die "Dừng — venv không dùng được bằng user dịch vụ $SERVICE_USER."
    fi
  else
    log_warn "Không có sudo/runuser — KHÔNG kiểm chứng được quyền của user dịch vụ $SERVICE_USER."
  fi
fi

# --------------------------------------------------------------------------
# Bước 3b: Thư viện nối PostgreSQL (bản phát hành đã có sẵn trong danh sách; kho đầy đủ thì cài thêm)
# --------------------------------------------------------------------------
# --no-config: luật «gói phải ra mắt đủ 14 ngày» trong pyproject.toml từ chối đúng bản đã chọn này; phiên bản ở đây ghi cố định.
if [[ "$WITH_POSTGRES" == "true" ]] && ! "$VENV_PYTHON" -c "import psycopg" >/dev/null 2>&1; then
  if { [[ -n "$UV_BIN" ]] && "$UV_BIN" pip install -q --no-config --python "$VENV_PYTHON" "psycopg[binary]==3.3.10"; } \
     || "$VENV_PYTHON" -m pip install -q "psycopg[binary]==3.3.10"; then
    log_ok "Đã cài thư viện nối PostgreSQL."
  else
    log_warn "Chưa cài được thư viện nối PostgreSQL (psycopg). Màn hình «Nơi lưu dữ liệu công ty» sẽ báo máy chưa sẵn sàng."
  fi
fi

# --------------------------------------------------------------------------
# Bước 4: Dựng giao diện web
# --------------------------------------------------------------------------
log_step "Bước 4: Dựng giao diện web"

_DASH_TOTAL=0
_DASH_BUILT=0
_DASH_FAILED=()

if [[ "$RELEASE_LAYOUT" == "true" && "$SKIP_BUILD" == "true" ]]; then
  log_ok "Giao diện đã dựng sẵn trong bản phát hành — không cần dựng."
elif [[ "$SKIP_BUILD" == "true" ]]; then
  log_warn "--skip-build: bỏ qua. Giao diện sẽ không hiển thị nếu chưa được build sẵn!"
else
  # ── Kiểm tra phiên bản Node.js / npm ──────────────────────────────────
  _node_ver=$(node --version 2>/dev/null | sed 's/^v//' || echo "0.0.0")
  _npm_ver=$(npm --version 2>/dev/null || echo "0.0.0")

  _need_node_upgrade="false"
  if ! command -v node >/dev/null 2>&1 || ! command -v npm >/dev/null 2>&1; then
    log_info "node hoặc npm chưa được cài — sẽ cài từ NodeSource."
    _need_node_upgrade="true"
  else
    log_info "Node.js: v${_node_ver}  npm: ${_npm_ver}"
    version_ge "$_node_ver" "22.22.0" || _need_node_upgrade="true"
    npm_version_ok "$_npm_ver"        || _need_node_upgrade="true"
  fi

  if [[ "$_need_node_upgrade" == "true" ]]; then
    log_info "Node.js/npm không đủ phiên bản hoặc chưa được cài (cần node >=22.22.0 từ NodeSource)."
    # HAS_INTERNET="false" khi dùng --source (preflight bỏ qua kiểm tra mạng),
    # nên tự thử kết nối trực tiếp để không bỏ lỡ máy thực sự có internet.
    if [[ "$HAS_INTERNET" == "true" ]] || _probe_node_source; then
      # Dọn trạng thái gói apt bị lỗi (gói rc hoặc broken deps) trước khi thêm repo
      if dpkg -l npm 2>/dev/null | grep -q "^rc" || ! apt-get check -qq 2>/dev/null; then
        log_info "Phát hiện trạng thái gói apt bị lỗi — chạy apt-get -f install để dọn ..."
        DEBIAN_FRONTEND=noninteractive apt-get -f install -y -q
      fi
      log_info "Đang tải script cài NodeSource Node.js 22 ..."
      if curl -fsSL --connect-timeout 15 --max-time 90 \
             https://deb.nodesource.com/setup_22.x -o /tmp/nodesource_setup.sh; then
        [[ "$KEEP_CDROM_SOURCE" == "true" ]] && \
          log_warn "Lưu ý: --keep-cdrom-source đang bật — nếu nodesource_setup.sh thất bại do nguồn cdrom, hãy bỏ cờ này."
        bash /tmp/nodesource_setup.sh
        rm -f /tmp/nodesource_setup.sh
        if ! DEBIAN_FRONTEND=noninteractive apt-get install -y nodejs; then
          log_warn "apt-get install nodejs thất bại lần 1 — chạy apt-get -f install rồi thử lại ..."
          DEBIAN_FRONTEND=noninteractive apt-get -f install -y -q
          if ! DEBIAN_FRONTEND=noninteractive apt-get install -y nodejs; then
            log_err "Không thể cài nodejs từ NodeSource sau 2 lần thử."
            log_err "  (Đã dọn nguồn cdrom apt: ${_CDROM_SOURCES_CLEANED} | --keep-cdrom-source: ${KEEP_CDROM_SOURCE})"
            log_info "Xử lý thủ công:"
            log_info "  sudo apt-get remove -y nodejs npm   # gỡ gói Debian/Ubuntu nếu còn"
            log_info "  curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -"
            log_info "  sudo apt-get install -y nodejs"
            exit 1
          fi
        fi
        _node_ver=$(node --version 2>/dev/null | sed 's/^v//' || echo "0.0.0")
        _npm_ver=$(npm --version 2>/dev/null || echo "0.0.0")
        log_info "Sau cài NodeSource — Node.js: v${_node_ver}  npm: ${_npm_ver}"
        if ! version_ge "$_node_ver" "22.22.0"; then
          log_err "Node.js vẫn chưa đủ phiên bản (v${_node_ver} < 22.22.0) sau khi cài NodeSource."
          log_info "Giải pháp thay thế:"
          log_info "  1. Cài Node 22 thủ công rồi chạy lại script"
          log_info "  2. Dùng bản dist có sẵn: ${BASH_SOURCE[0]} --skip-build"
          exit 1
        fi
        if ! npm_version_ok "$_npm_ver"; then
          log_err "npm ${_npm_ver} không thoả điều kiện (<11.10.0 hoặc >=11.17.0)."
          log_info "Cập nhật npm: npm install -g npm@latest"
          exit 1
        fi
        log_ok "Node.js v${_node_ver} + npm ${_npm_ver}: đạt yêu cầu."
      else
        log_err "Không tải được script NodeSource (lỗi mạng hoặc timeout)."
        log_info "Giải pháp thay thế:"
        log_info "  1. Cài Node 22 thủ công rồi chạy lại script"
        log_info "  2. Dùng bản dist có sẵn: ${BASH_SOURCE[0]} --skip-build"
        exit 1
      fi
    else
      log_err "Node.js/npm không đủ phiên bản hoặc chưa được cài (cần >=22.22.0) và không có internet để cài từ NodeSource."
      log_info "Giải pháp:"
      log_info "  1. Cài Node 22 thủ công trước khi chạy lại script"
      log_info "  2. Dùng --skip-build nếu dist/ đã có sẵn trong mã nguồn"
      exit 1
    fi
  else
    log_ok "Node.js v${_node_ver} + npm ${_npm_ver}: đạt yêu cầu."
  fi

  # ── Dựng giao diện chính (Vite → poh_cli/web_dist/) ────────────────
  WEB_DIST="${POHE_SRC_DIR}/poh_cli/web_dist"
  if [[ ! -f "${WEB_DIST}/index.html" ]]; then
    log_info "Dựng giao diện chính (web/ → poh_cli/web_dist/) ..."
    cd "$POHE_SRC_DIR"
    _t0=$(date +%s)
    if ! npm ci --workspace web -q; then
      log_warn "web: npm ci thất bại (package-lock.json lệch hoặc thiếu) — fallback npm install..."
      npm install --workspace web --prefer-offline -q
    fi
    npm run build -w web
    _t1=$(date +%s)
    if [[ ! -f "${WEB_DIST}/index.html" ]]; then
      log_err "Dựng giao diện chính THẤT BẠI — không tìm thấy: ${WEB_DIST}/index.html"
      exit 1
    fi
    _sz=$(du -sh "${WEB_DIST}" 2>/dev/null | cut -f1 || echo "?")
    log_ok "Giao diện chính đã dựng (${_sz}, $(( _t1 - _t0 ))s)."
  else
    log_ok "Giao diện chính đã có (${WEB_DIST}/index.html)."
  fi

  # ── Dựng dashboard mọi plugin (quét động plugins/*/dashboard) ─────────
  while IFS= read -r -d '' _PKG_JSON; do
    _DASH="$(dirname "$_PKG_JSON")"
    _PLUGIN="$(basename "$(dirname "$_DASH")")"
    _DASH_TOTAL=$(( _DASH_TOTAL + 1 ))
    if [[ ! -f "${_DASH}/dist/index.js" ]]; then
      log_info "Dựng plugin dashboard: ${_PLUGIN} ..."
      cd "$_DASH"
      _t0=$(date +%s)
      _INSTALLED="false"
      # Tầng 1: npm ci (ưu tiên — nhanh, hash-verified)
      if npm ci -q; then
        _INSTALLED="true"
      else
        log_warn "${_PLUGIN}: [tầng 1] npm ci thất bại (package-lock.json lệch hoặc thiếu)."
        # Tầng 2: npm install (giữ lock hiện có)
        if npm install --no-audit --prefer-offline -q; then
          _INSTALLED="true"
          log_info "${_PLUGIN}: [tầng 2] npm install OK."
        else
          # Tầng 3: lock sinh trên Windows thiếu entry @esbuild/<linux-x64>
          # → node install.js của esbuild tìm ngược lên thư mục cha, nhặt sai phiên bản.
          log_warn "${_PLUGIN}: [tầng 2] npm install vẫn thất bại."
          log_warn "${_PLUGIN}: package-lock.json có thể KHÔNG đầy đủ cho Linux — thiếu gói nền tảng @esbuild/<nền-tảng>; cài lại KHÔNG dùng lock."
          log_info "${_PLUGIN}: [tầng 3] Xoá package-lock.json + node_modules, cài từ package.json..."
          rm -f package-lock.json
          rm -rf node_modules
          if npm install -q; then
            _INSTALLED="true"
            log_info "${_PLUGIN}: [tầng 3] npm install OK."
          fi
        fi
      fi
      if [[ "$_INSTALLED" == "false" ]]; then
        log_err "${_PLUGIN}: cài phụ thuộc THẤT BẠI sau 3 tầng. Thư mục: ${_DASH}"
        log_err "  Xử lý: cd ${_DASH} && rm -f package-lock.json && rm -rf node_modules && npm install && node build.mjs"
        _DASH_FAILED+=("${_PLUGIN}")
        cd "$POHE_SRC_DIR"; continue
      fi
      if ! node build.mjs; then
        log_err "${_PLUGIN}: node build.mjs THẤT BẠI. Thư mục: ${_DASH}"
        _DASH_FAILED+=("${_PLUGIN}")
        cd "$POHE_SRC_DIR"; continue
      fi
      _t1=$(date +%s)
      if [[ ! -f "${_DASH}/dist/index.js" ]]; then
        log_err "Plugin ${_PLUGIN}: dựng xong nhưng THIẾU dist/index.js: ${_DASH}/dist/index.js"
        _DASH_FAILED+=("${_PLUGIN}")
        cd "$POHE_SRC_DIR"; continue
      fi
      _sz=$(du -sh "${_DASH}/dist" 2>/dev/null | cut -f1 || echo "?")
      log_ok "Plugin ${_PLUGIN}: đã dựng (${_sz}, $(( _t1 - _t0 ))s)."
      _DASH_BUILT=$(( _DASH_BUILT + 1 ))
    else
      log_ok "Plugin ${_PLUGIN}: dist/index.js đã có."
      _DASH_BUILT=$(( _DASH_BUILT + 1 ))
    fi
    cd "$POHE_SRC_DIR"
  done < <(find "${POHE_SRC_DIR}/plugins" -mindepth 3 -maxdepth 3 \
             -path "*/dashboard/package.json" -print0 2>/dev/null | sort -z)
  cd "$POHE_SRC_DIR"

  # Tự kiểm: xác nhận mọi dist/index.js tồn tại
  if (( ${#_DASH_FAILED[@]} > 0 )); then
    log_err "═══ Dashboard build THẤT BẠI: ${#_DASH_FAILED[@]}/${_DASH_TOTAL} plugin ═══"
    for _fp in "${_DASH_FAILED[@]}"; do
      log_err "  [THIẾU] ${POHE_SRC_DIR}/plugins/${_fp}/dashboard/dist/index.js"
    done
    exit 1
  fi
  log_ok "Bước 4 / Dashboard plugin: ${_DASH_BUILT}/${_DASH_TOTAL} đã dựng thành công."
fi

# SERVICE_USER đã được xác định trước Bước 0 (xem phía trên)

# --------------------------------------------------------------------------
# Bước 5: Nhận bí mật
# --------------------------------------------------------------------------
log_step "Bước 5: Nhận bí mật"

# Đọc từ --env-file nếu có
if [[ -n "$ENV_FILE" ]]; then
  [[ -f "$ENV_FILE" ]] || die "Tệp --env-file không tồn tại: $ENV_FILE"
  log_info "Đọc bí mật từ: $ENV_FILE"
  while IFS= read -r _line || [[ -n "$_line" ]]; do
    [[ "$_line" =~ ^[[:space:]]*# ]] && continue
    [[ -z "$_line" ]] && continue
    _key="${_line%%=*}"; _val="${_line#*=}"
    case "$_key" in
      POH_API_KEY)     API_KEY="$_val" ;;
      POH_AI_PROVIDER) AI_PROVIDER="${AI_PROVIDER:-$_val}" ;;
      POH_AI_MODEL)    AI_MODEL="${AI_MODEL:-$_val}" ;;
      POH_AI_BASE_URL) AI_BASE_URL="${AI_BASE_URL:-$_val}" ;;
      DEEPSEEK_API_KEY|ANTHROPIC_API_KEY|CLAUDE_CODE_OAUTH_TOKEN|OPENAI_API_KEY|GOOGLE_API_KEY|OPENROUTER_API_KEY|XAI_API_KEY|KIMI_API_KEY|GLM_API_KEY|DASHSCOPE_API_KEY)
        printf -v "$_key" '%s' "$_val" ;;
      TELEGRAM_BOT_TOKEN)                   TELEGRAM_TOKEN="$_val" ;;
      POH_DASHBOARD_PASSWORD)       DASHBOARD_PASSWORD="$_val" ;;
      POH_POCLIP_3D_KEYS)               POCLIP_3D_KEYS="$_val" ;;
    esac
  done < "$ENV_FILE"
fi

AI_BASE_URL=$(_ai_clean_url "$AI_BASE_URL")
# Chọn hãng AI: tham số/biến → config.yaml của máy đã cài → suy từ khoá riêng của hãng → hỏi → deepseek
if [[ -f "$CONFIG_FILE" ]]; then
  _cfg_provider=$(_cfg_model_field "$CONFIG_FILE" provider)
  if [[ -n "$AI_PROVIDER" && -n "$_cfg_provider" && "$AI_PROVIDER" != "$_cfg_provider" ]]; then
    log_warn "Máy đã cài với hãng AI «${_cfg_provider}» — bộ cài giữ nguyên. Muốn đổi, vào mục Mô hình trong bảng điều khiển."
  fi
  AI_BASE_URL=""                                 # địa chỉ hãng tự khai đã nằm trong config.yaml, bộ cài không đụng tới
  AI_PROVIDER="${_cfg_provider:-deepseek}"; AI_MODEL=$(_cfg_model_field "$CONFIG_FILE" default)
elif [[ -z "$AI_PROVIDER" && -z "$API_KEY" ]]; then
  for _row in "${_AI_PROVIDERS[@]}"; do
    IFS='|' read -r _pid _ _pvar _ <<< "$_row"
    if [[ -n "${!_pvar:-}" ]]; then AI_PROVIDER="$_pid"; break; fi
  done
  if [[ -z "$AI_PROVIDER" && -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]]; then AI_PROVIDER="anthropic"; fi
fi
if [[ -z "$AI_PROVIDER" && "$INTERACTIVE" == "true" && -z "$API_KEY" ]]; then
  _prompt_ai_provider
fi
AI_PROVIDER="${AI_PROVIDER:-deepseek}"
if [[ "$AI_PROVIDER" == custom:* && ! -f "$CONFIG_FILE" ]]; then
  _ai_custom_ok "$AI_PROVIDER" "$AI_BASE_URL" || die "Hãng AI «$AI_PROVIDER» cần --ai-base-url https://… hợp lệ, và tên chỉ gồm chữ thường không dấu, số, gạch ngang."
  [[ -n "$AI_MODEL" ]] || die "Hãng AI «$AI_PROVIDER» cần --ai-model <tên mô hình>."
fi
if ! _ai_load "$AI_PROVIDER"; then
  [[ -f "$CONFIG_FILE" ]] || die "Không biết hãng AI «$AI_PROVIDER». Dùng --help để xem các mã hãng."
  log_info "Hãng AI «$AI_PROVIDER» do công ty tự khai — bộ cài không hỏi khoá."
fi
if [[ -n "$AI_MODEL" && ! -f "$CONFIG_FILE" ]] && ! _ai_model_ok "$AI_MODEL"; then die "Tên mô hình không hợp lệ: $AI_MODEL"; fi
if [[ -z "$API_KEY" && -n "$AI_KEY_VAR" ]]; then
  API_KEY="${!AI_KEY_VAR:-}"
  if [[ -z "$API_KEY" && "$AI_PROVIDER" == "anthropic" ]]; then API_KEY="${CLAUDE_CODE_OAUTH_TOKEN:-}"; fi
fi

# Đọc giá trị cũ từ .env đã có (không ghi đè giá trị từ --env-file / biến môi trường)
if [[ -f "$ENV_DATA_FILE" ]]; then
  _renv() { grep -E "^${1}=" "$ENV_DATA_FILE" 2>/dev/null | head -1 | cut -d= -f2- || true; }
  if [[ -z "$API_KEY" && -n "$AI_KEY_VAR" ]]; then
    API_KEY=$(_renv "$AI_KEY_VAR")
    if [[ -z "$API_KEY" && "$AI_PROVIDER" == "anthropic" ]]; then API_KEY=$(_renv CLAUDE_CODE_OAUTH_TOKEN); fi
    if [[ -z "$API_KEY" && "$AI_PROVIDER" == "gemini" ]]; then API_KEY=$(_renv GEMINI_API_KEY); fi
  fi
  if [[ -z "$TELEGRAM_TOKEN" ]]; then TELEGRAM_TOKEN=$( _renv TELEGRAM_BOT_TOKEN)    ; fi
  if [[ -z "$POCLIP_3D_KEYS" ]]; then POCLIP_3D_KEYS=$( _renv POH_POCLIP_3D_KEYS); fi
  [[ -n "$API_KEY" ]] && log_info "Khoá ${AI_LABEL}: đọc từ .env cũ ($(mask_secret "$API_KEY"))." || true
  unset -f _renv
fi

# Hỏi tuần tự khi interactive
if [[ "$INTERACTIVE" == "true" ]] && [[ -z "$API_KEY" ]] && [[ -n "$AI_KEY_VAR" ]]; then
  _prompt_ai_key
fi
if [[ -z "$AI_MODEL" && ! -f "$CONFIG_FILE" ]]; then
  if [[ "$INTERACTIVE" == "true" ]]; then _prompt_ai_model; else AI_MODEL="$AI_MODEL_HINT"; fi
fi
_ai_verify_key
log_info "Hãng AI: ${AI_LABEL} — mô hình: ${AI_MODEL:-theo cấu hình đang có}"
if [[ "$INTERACTIVE" == "true" ]] && [[ -z "$TELEGRAM_TOKEN" ]]; then
  read -rsp "$(printf "${_C}[NHẬP]${_N} Token Telegram Bot (Enter để bỏ qua): ")" TELEGRAM_TOKEN; echo
fi
if [[ "$INTERACTIVE" == "true" ]] && [[ -z "$DASHBOARD_PASSWORD" ]]; then
  _prompt_dashboard_password
fi

# Cảnh báo thiếu API key
if [[ -z "$API_KEY" && -n "$AI_KEY_VAR" ]]; then
  log_warn "Khoá API AI chưa được đặt."
  log_warn "Nhân viên AI CHƯA làm việc được cho đến khi thêm khoá ở mục Khoá trong bảng điều khiển (hoặc dòng ${AI_KEY_VAR} trong ${ENV_DATA_FILE})."
fi

# Đánh dấu mật khẩu có phải do người dùng cung cấp không (kiểm tra trước khi có thể tự sinh)
_PW_FROM_USER="false"
[[ -n "$DASHBOARD_PASSWORD" ]] && _PW_FROM_USER="true"
# Mật khẩu truyền qua biến môi trường/tham số không bị chặn (tránh làm hỏng tự động hoá cũ) nhưng được nhắc nếu ngắn
if [[ "$_PW_FROM_USER" == "true" ]] && [[ "${#DASHBOARD_PASSWORD}" -lt "$_MIN_PASSWORD_LEN" ]]; then
  log_warn "Mật khẩu bảng điều khiển ngắn hơn ${_MIN_PASSWORD_LEN} ký tự — nên đặt lại mật khẩu dài hơn."
fi
# Sẽ được cập nhật thành "true" khi config.yaml được ghi (Bước 6)
_PW_APPLIED_TO_CONFIG="false"

# Tự sinh mật khẩu nếu chưa có
_PASSWORD_GENERATED="false"
if [[ -z "$DASHBOARD_PASSWORD" ]]; then
  DASHBOARD_PASSWORD=$(_gen_pass)
  _PASSWORD_GENERATED="true"
  if [[ -f "$CONFIG_FILE" ]] && [[ "$UPGRADE_MODE" == "false" ]]; then
    log_info "Không truyền mật khẩu và config.yaml đã có hash — giữ nguyên mật khẩu cũ (hash scrypt KHÔNG đọc ngược được)."
  else
    log_info "Mật khẩu bảng điều khiển đã được tự sinh (hiển thị ở cuối)."
  fi
fi

# Khoá API-3D KHÔNG tự sinh: mặc định cửa gọi từ ngoài đóng, chỉ mở khi Chủ tịch tạo khoá (tab «Khoá kết nối»)
# hoặc tự truyền POH_POCLIP_3D_KEYS. Máy đã cài bản cũ giữ nguyên khoá trong .env (không xoá ngầm kẻo ứng dụng
# đang dùng bị ngắt) — chỉ nhắc nếu đó là khoá bộ cài cũ tự sinh.
if [[ "$POCLIP_3D_KEYS" =~ (^|,)hp-[0-9a-f]{28}(,|$) ]]; then
  log_warn "Máy này còn khoá API-3D do bộ cài cũ tự sinh (dòng POH_POCLIP_3D_KEYS trong ${ENV_DATA_FILE}): cửa gọi từ ngoài đang MỞ."
  log_warn "Nếu không có ứng dụng ngoài nào dùng khoá đó, hãy xoá dòng này rồi khởi động lại dịch vụ để đóng cửa."
fi

# --------------------------------------------------------------------------
# Bước 6: Khởi tạo thư mục dữ liệu + tệp cấu hình
# --------------------------------------------------------------------------
log_step "Bước 6: Khởi tạo dữ liệu"

mkdir -p "$DATA_DIR"
chmod 700 "$DATA_DIR"
mkdir -p "${DATA_DIR}/profiles" "${DATA_DIR}/sessions" \
         "${DATA_DIR}/memories" "${DATA_DIR}/logs"
chown -R "${SERVICE_USER}:${SERVICE_USER}" "$DATA_DIR"
log_ok "Thư mục dữ liệu: $DATA_DIR (quyền 700, chủ: $SERVICE_USER)"

# ── config.yaml ──────────────────────────────────────────────────────────
if [[ -f "$CONFIG_FILE" ]] && [[ "$UPGRADE_MODE" == "false" ]]; then
  # config.yaml đã tồn tại — xem có đổi mật khẩu không
  if [[ "$_PW_FROM_USER" == "true" ]] && [[ "$KEEP_PASSWORD" != "true" ]]; then
    log_info "Cập nhật mật khẩu bảng điều khiển theo mật khẩu bạn truyền vào ..."
    PASS_HASH=$(_hash_password "$DASHBOARD_PASSWORD") \
      || die "Sinh mật khẩu hash thất bại."
    # Dùng python3 stdlib (không dùng PyYAML) để chỉnh CHỈ dòng password_hash
    # dashboard.basic_auth.secret là khoá ký token phiên (HMAC) — giữ nguyên, không liên quan đến mật khẩu
    HP_CONFIG="$CONFIG_FILE" HP_HASH="$PASS_HASH" \
    python3 - <<'PYEOF'
import os, re
cfg_path = os.environ['HP_CONFIG']
new_hash = os.environ['HP_HASH']
with open(cfg_path, 'r', encoding='utf-8') as f:
    lines = f.readlines()
new_lines = []
in_basic_auth = False
pw_hash_replaced = False
pw_hash_insert_after = -1
for i, line in enumerate(lines):
    stripped = line.rstrip('\n')
    if re.match(r'\s*basic_auth\s*:', stripped):
        in_basic_auth = True
        pw_hash_insert_after = i
        new_lines.append(line)
        continue
    if in_basic_auth:
        if re.match(r'\s*password_hash\s*:', stripped):
            indent = re.match(r'(\s*)', stripped).group(1)
            new_lines.append(f"{indent}password_hash: '{new_hash}'\n")
            pw_hash_replaced = True
            in_basic_auth = False
            continue
        if stripped and not stripped.startswith(' ') and not stripped.startswith('\t'):
            in_basic_auth = False
        if re.match(r'\s*password\s*:', stripped) and not re.match(r'\s*password_hash', stripped):
            indent = re.match(r'(\s*)', stripped).group(1)
            new_lines.append(f"{indent}password: ''\n")
            continue
    new_lines.append(line)
if not pw_hash_replaced and pw_hash_insert_after >= 0:
    ba_line = lines[pw_hash_insert_after]
    indent = re.match(r'(\s*)', ba_line).group(1) + '    '
    new_lines.insert(pw_hash_insert_after + 1, f"{indent}password_hash: '{new_hash}'\n")
import stat
with open(cfg_path, 'w', encoding='utf-8') as f:
    f.writelines(new_lines)
os.chmod(cfg_path, stat.S_IRUSR | stat.S_IWUSR)
PYEOF
    chown "${SERVICE_USER}:${SERVICE_USER}" "$CONFIG_FILE"
    _PW_APPLIED_TO_CONFIG="true"
    log_ok "Đã ĐẶT LẠI mật khẩu bảng điều khiển theo mật khẩu bạn truyền vào (config.yaml: dòng password_hash)."
  elif [[ "$_PW_FROM_USER" == "true" ]] && [[ "$KEEP_PASSWORD" == "true" ]]; then
    log_warn "--keep-password: giữ mật khẩu cũ; bỏ cờ --keep-password rồi chạy lại với mật khẩu mới nếu muốn đổi."
    log_info "config.yaml đã tồn tại — bảo toàn (không ghi đè mật khẩu)."
  else
    log_info "config.yaml đã tồn tại — bảo toàn (không ghi đè)."
  fi
else
  log_info "Sinh mật khẩu hash (scrypt) ..."
  PASS_HASH=$(_hash_password "$DASHBOARD_PASSWORD") \
    || die "Sinh mật khẩu hash thất bại."
  DASH_SECRET=$(_gen_b64 32)
  _GW_ENABLED="false"
  [[ -n "$TELEGRAM_TOKEN" ]] && _GW_ENABLED="true"

  HP_DATA_DIR="$DATA_DIR" \
  HP_USER="$DASHBOARD_USER" \
  HP_HASH="$PASS_HASH" \
  HP_SECRET="$DASH_SECRET" \
  HP_GW_ENABLED="$_GW_ENABLED" \
  HP_AI_PROVIDER="$AI_PROVIDER" HP_AI_MODEL="$AI_MODEL" HP_AI_BASE_URL="$AI_BASE_URL" HP_AI_KEY_VAR="$AI_KEY_VAR" \
  python3 - <<'PYEOF'
import os, stat
d     = os.environ['HP_DATA_DIR']
user  = os.environ['HP_USER']
phash = os.environ['HP_HASH']
sec   = os.environ['HP_SECRET']
gw    = os.environ['HP_GW_ENABLED']
prov  = os.environ['HP_AI_PROVIDER']
own   = ""
if prov.startswith("custom:"):
    own = f"providers:\n  {prov[7:]}:\n    base_url: {os.environ['HP_AI_BASE_URL']}\n    key_env: {os.environ['HP_AI_KEY_VAR']}\n"

content = (
    "model:\n"
    f"  default: {os.environ['HP_AI_MODEL']}\n"
    f"  provider: {prov}\n"
    + own +
    "agent:\n"
    "  max_turns: 150\n"
    "  verbose: false\n"
    "  reasoning_effort: medium\n"
    "terminal:\n"
    "  backend: local\n"
    "  cwd: .\n"
    "  timeout: 180\n"
    "  home_mode: auto\n"
    "dashboard:\n"
    "  basic_auth:\n"
    f"    username: {user}\n"
    f"    password_hash: '{phash}'\n"
    f"    secret: {sec}\n"
    "gateway:\n"
    f"  enabled: {gw}\n"
    "  platforms:\n"
    "    telegram:\n"
    "      bot_token_env: TELEGRAM_BOT_TOKEN\n"
)
path = os.path.join(d, 'config.yaml')
with open(path, 'w', encoding='utf-8') as f:
    f.write(content)
os.chmod(path, stat.S_IRUSR | stat.S_IWUSR)
PYEOF
  chown "${SERVICE_USER}:${SERVICE_USER}" "$CONFIG_FILE"
  _PW_APPLIED_TO_CONFIG="true"
  log_ok "config.yaml đã tạo tại $CONFIG_FILE (quyền 600)"
fi

# ── .env ─────────────────────────────────────────────────────────────────
if [[ -f "$ENV_DATA_FILE" ]]; then
  log_info ".env đã tồn tại — bảo toàn, chỉ bổ sung khoá còn thiếu ..."
  if [[ "$_AI_KEY_RETYPED" == "true" && -n "$API_KEY" ]]; then _replace_env_key "$(_ai_key_var_for "$API_KEY")" "$API_KEY"; fi
  [[ -n "$AI_KEY_VAR" ]] && _ensure_env_key "$(_ai_key_var_for "$API_KEY")" "$API_KEY" || true
  [[ -n "$TELEGRAM_TOKEN" ]] && _ensure_env_key "TELEGRAM_BOT_TOKEN" "$TELEGRAM_TOKEN" || true
  [[ -n "$POCLIP_3D_KEYS" ]] && _ensure_env_key "POH_POCLIP_3D_KEYS" "$POCLIP_3D_KEYS" || true
  _ensure_env_key "POH_POCLIP_BRIDGE"                  "cli"
  _ensure_env_key "POH_POCLIP_ALLOW_REAL_PROVISIONING" "1"
  _ensure_env_key "POH_POCLIP_DB_PATH"                 "${DATA_DIR}/poclip.db"
  log_ok ".env: khoá còn thiếu đã bổ sung tại $ENV_DATA_FILE"
else
  {
    printf '# PoHe secrets — quyền 600 — KHÔNG đưa lên git\n'
    [[ -n "$AI_KEY_VAR" ]] && printf '%s=%s\n' "$(_ai_key_var_for "$API_KEY")" "$API_KEY" || true
    [[ -n "$TELEGRAM_TOKEN" ]] && printf 'TELEGRAM_BOT_TOKEN=%s\n' "$TELEGRAM_TOKEN" || true
    [[ -n "$POCLIP_3D_KEYS" ]] && printf 'POH_POCLIP_3D_KEYS=%s\n' "$POCLIP_3D_KEYS" || true
    printf 'POH_POCLIP_BRIDGE=cli\n'
    printf 'POH_POCLIP_ALLOW_REAL_PROVISIONING=1\n'
    printf 'POH_POCLIP_DB_PATH=%s/poclip.db\n' "$DATA_DIR"
  } > "$ENV_DATA_FILE"
  chmod 600 "$ENV_DATA_FILE"
  chown "${SERVICE_USER}:${SERVICE_USER}" "$ENV_DATA_FILE"
  log_ok ".env đã tạo tại $ENV_DATA_FILE (quyền 600)"
fi

# ── Cập nhật qua nhánh phát hành (nút «Cập nhật PoHe» trong bảng điều khiển) ──
_UPDATE_PUBKEY=""
_ensure_env_key "POH_UPDATE_REPO"   "$UPDATE_REPO"
_ensure_env_key "POH_UPDATE_BRANCH" "$UPDATE_BRANCH"
if [[ "$UPDATE_REPO" == git@* || "$UPDATE_REPO" == ssh://* ]]; then
  _SVC_HOME=$(getent passwd "$SERVICE_USER" | cut -d: -f6)
  if [[ -n "$_SVC_HOME" && -d "$_SVC_HOME" ]] && command -v ssh-keygen >/dev/null 2>&1; then
    _UPD_KEY="${_SVC_HOME}/.ssh/pohe_update"   # khoá riêng: GitHub không cho một deploy key gắn vào hai kho
    mkdir -p "${_SVC_HOME}/.ssh"
    chmod 700 "${_SVC_HOME}/.ssh"
    if [[ ! -f "$_UPD_KEY" ]]; then
      ssh-keygen -q -t ed25519 -N '' -C "pohe-update@$(hostname)" -f "$_UPD_KEY"
    fi
    chmod 600 "$_UPD_KEY"
    chown -R "${SERVICE_USER}:${SERVICE_USER}" "${_SVC_HOME}/.ssh" 2>/dev/null || true
    _ensure_env_key "POH_UPDATE_KEY" "$_UPD_KEY"
    _UPDATE_PUBKEY=$(cat "${_UPD_KEY}.pub" 2>/dev/null || true)
    log_ok "Khoá truy cập kho cập nhật: ${_UPD_KEY} (công khai: ${_UPD_KEY}.pub)"
  else
    log_warn "Không tạo được khoá truy cập kho cập nhật (thiếu ssh-keygen hoặc thư mục nhà của $SERVICE_USER). Nút «Cập nhật» sẽ chưa dùng được."
  fi
fi

# Đặt quyền cho toàn bộ install dir
chown -R "${SERVICE_USER}:${SERVICE_USER}" "$INSTALL_DIR" 2>/dev/null || true

if [[ "$RELEASE_LAYOUT" == "true" ]]; then _note_update_for_code_watch "$POHE_SRC_DIR" "$VENV_PYTHON" "$DATA_DIR"; fi

# ── Giấy phép: tạo tệp yêu cầu (mã máy) và cài giấy phép nếu có ──
_LIC_REQUEST="${DATA_DIR}/yeu-cau-giay-phep.json"
_LIC_STATE="khong-ro"
if [[ -d "${POHE_SRC_DIR}/poh_cli/plus_license" ]]; then
  if _run_as_svc env POHE_HOME="$DATA_DIR" PYTHONPATH="$POHE_SRC_DIR" "$VENV_PYTHON" -m poh_cli.plus_license fingerprint >"$_LIC_REQUEST.tmp" 2>/dev/null; then
    mv -f "$_LIC_REQUEST.tmp" "$_LIC_REQUEST"
    chown "${SERVICE_USER}:${SERVICE_USER}" "$_LIC_REQUEST" 2>/dev/null || true
    log_ok "Tệp yêu cầu giấy phép (mã máy): $_LIC_REQUEST"
    if grep -q '"usable": *false' "$_LIC_REQUEST" 2>/dev/null; then
      log_warn "Máy này KHÔNG đủ thông tin phần cứng để cấp giấy phép (thường gặp trong container Docker/LXC: không có card mạng thật)."
      log_warn "Hãy cài trên máy thật hoặc máy ảo (VMware, VirtualBox, KVM, Proxmox, cloud) có card mạng."
    fi
  else
    rm -f "$_LIC_REQUEST.tmp"
    log_warn "Không tạo được tệp yêu cầu giấy phép — thử lại sau: POHE_HOME=$DATA_DIR $VENV_PYTHON -m poh_cli.plus_license fingerprint"
  fi
  if [[ -n "$LICENSE_FILE_ARG" ]]; then
    if [[ ! -f "$LICENSE_FILE_ARG" ]]; then
      log_warn "Không thấy tệp giấy phép: $LICENSE_FILE_ARG — bỏ qua."
    else
      _LIC_TMP=$(mktemp /tmp/poh_lic_XXXXXXXX.json)
      cp -f "$LICENSE_FILE_ARG" "$_LIC_TMP"
      chmod 644 "$_LIC_TMP"
      if _run_as_svc env POHE_HOME="$DATA_DIR" PYTHONPATH="$POHE_SRC_DIR" "$VENV_PYTHON" -m poh_cli.plus_license install "$_LIC_TMP" >/tmp/poh_lic_out.log 2>&1; then
        log_ok "Đã cài giấy phép."
      else
        log_warn "Không cài được giấy phép — $(tail -1 /tmp/poh_lic_out.log 2>/dev/null | sed 's/^Không cài được giấy phép: //')"
      fi
      rm -f "$_LIC_TMP" /tmp/poh_lic_out.log
    fi
  fi
  _LIC_STATE=$(_run_as_svc env POHE_HOME="$DATA_DIR" PYTHONPATH="$POHE_SRC_DIR" "$VENV_PYTHON" -m poh_cli.plus_license status 2>/dev/null \
    | grep -m1 '"state"' | sed 's/.*"state": *"\([^"]*\)".*/\1/' || true)
  [[ -n "$_LIC_STATE" ]] || _LIC_STATE="khong-ro"
  _LIC_KIND=$(_run_as_svc env POHE_HOME="$DATA_DIR" PYTHONPATH="$POHE_SRC_DIR" "$VENV_PYTHON" -m poh_cli.plus_license status 2>/dev/null \
    | grep -m1 '"kind"' | sed 's/.*"kind": *"\([^"]*\)".*/\1/' || true)
  log_info "Trạng thái giấy phép: $_LIC_STATE${_LIC_KIND:+ (loại: $_LIC_KIND)}"
fi

# ── Lệnh `poh` cho cửa sổ dòng lệnh ──
_POH_CMD_READY="false"
if [[ ! -x "${VENV_DIR}/bin/poh" ]]; then
  log_warn "Không thấy ${VENV_DIR}/bin/poh — bỏ qua việc tạo lệnh «poh»."
elif _write_poh_command "$_POH_CMD" "$VENV_DIR" "$DATA_DIR" "$SERVICE_USER"; then
  _POH_CMD_READY="true"
  log_ok "Lệnh «poh»: $_POH_CMD"
else
  log_warn "Không tạo được lệnh «poh» ở $_POH_CMD (tên này đang là của phần mềm khác, hoặc không ghi được). Phần còn lại vẫn cài bình thường; khi cần dòng lệnh, dùng: POHE_HOME=${DATA_DIR} ${VENV_DIR}/bin/poh"
fi

# --------------------------------------------------------------------------
# Bước 7: Tạo dịch vụ systemd
# --------------------------------------------------------------------------
log_step "Bước 7: Tạo dịch vụ systemd"

if [[ "$USE_SYSTEMD" == "false" ]]; then
  log_info "--no-systemd: bỏ qua. Lệnh chạy thủ công:"
  log_info "  Dashboard:"
  log_info "    POHE_HOME='${DATA_DIR}' POH_POCLIP_DB_PATH='${DATA_DIR}/poclip.db' \\"
  log_info "    '${VENV_PYTHON}' -m poh_cli.main dashboard --port ${PORT} --host 0.0.0.0 --no-open --skip-build"
  log_info "  Gateway:"
  log_info "    POHE_HOME='${DATA_DIR}' '${VENV_PYTHON}' -m poh_cli.main gateway run"
  log_info "  Người canh (thêm vào crontab bằng: crontab -e):"
  log_info "    */2 * * * * POH_POCLIP_DB_PATH=${DATA_DIR}/poclip.db POH_PORT=${PORT} POH_DATA_DIR=${DATA_DIR} /usr/bin/python3 ${INSTALL_DIR}/deploy/poh_watchdog.py --once"
  # Tự kiểm nhẹ — lỗi chỉ log_warn, KHÔNG làm hỏng bộ cài
  if /usr/bin/python3 "${INSTALL_DIR}/deploy/poh_watchdog.py" --self-test >/dev/null 2>&1; then
    log_ok "poh_watchdog.py --self-test: OK"
  else
    log_warn "poh_watchdog.py --self-test thất bại — kiểm tra thủ công: /usr/bin/python3 ${INSTALL_DIR}/deploy/poh_watchdog.py --self-test"
  fi
else
  _SYSTEMD_DIR="/etc/systemd/system"

  # Người giữ PostgreSQL: dịch vụ riêng nên khởi động lại hay cập nhật phần mềm không làm dừng dữ liệu. Chưa chuyển sang PostgreSQL thì nó chỉ ngồi chờ.
  _PG_AFTER=""
  if [[ "$WITH_POSTGRES" == "true" ]]; then
    _PG_AFTER=" ${_SVC_POSTGRES}.service"
    cat > "${_SYSTEMD_DIR}/${_SVC_POSTGRES}.service" <<SVC
[Unit]
Description=PoHe PostgreSQL
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${SERVICE_USER}
WorkingDirectory=${POHE_SRC_DIR}
Environment="POH_HOME=${DATA_DIR}"
Environment="POHE_HOME=${DATA_DIR}"
ExecStart=${VENV_PYTHON} -m poh_cli.cluster.pgserver ${DATA_DIR}
Restart=always
RestartSec=1
KillMode=mixed
TimeoutStopSec=90
OOMScoreAdjust=-500
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
SVC
  fi

  cat > "${_SYSTEMD_DIR}/${_SVC_DASHBOARD}.service" <<SVC
[Unit]
Description=PoHe Web Dashboard
After=network-online.target${_PG_AFTER}
Wants=network-online.target

[Service]
Type=simple
User=${SERVICE_USER}
WorkingDirectory=${DATA_DIR}
EnvironmentFile=${ENV_DATA_FILE}
Environment="POH_HOME=${DATA_DIR}"
Environment="POHE_HOME=${DATA_DIR}"
Environment="POH_POCLIP_DB_PATH=${DATA_DIR}/poclip.db"
Environment="VIRTUAL_ENV=${VENV_DIR}"
Environment="PATH=${VENV_DIR}/bin:${POHE_SRC_DIR}/node_modules/.bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
ExecStart=${VENV_PYTHON} -m poh_cli.main dashboard --port ${PORT} --host 0.0.0.0 --no-open --skip-build
# «always» (không phải on-failure): bảng điều khiển chứa TOÀN BỘ vòng giám sát/tự khắc phục/lịch họp/dò số dư nên không được nằm chết sau một lần tắt «sạch» (kill -TERM
# được coi là tắt sạch → on-failure không dựng lại; máy thử từng nằm chết cả ngày vì vậy). Mã 78 = từ chối cấu hình có chủ đích → không lặp vô hạn (như unit của gateway).
Restart=always
RestartSec=5
RestartPreventExitStatus=78
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
SVC

  # TimeoutStopSec phải phủ thời gian xả việc khi tắt (cron 30s + dọn 10s + dự phòng 30s = 70s). Để cứng 60 làm cổng nhắn tin cảnh báo
  # «Stale systemd unit» ở MỌI máy cài mới và có thể bị systemd SIGKILL giữa chừng. Lấy đúng công thức của lõi, cộng 20s dư; hỏng thì dùng 90.
  _GW_STOP_SEC="$(cd "${POHE_SRC_DIR}" 2>/dev/null && "${VENV_PYTHON}" -c 'from gateway.restart import resolve_systemd_timeout_stop_sec as r; print(r(0.0) + 20)' 2>/dev/null || true)"
  [[ "${_GW_STOP_SEC}" =~ ^[0-9]+$ ]] || _GW_STOP_SEC=90

  cat > "${_SYSTEMD_DIR}/${_SVC_GATEWAY}.service" <<SVC
[Unit]
Description=PoHe Gateway - Messaging Platform Integration
After=network-online.target${_PG_AFTER}
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
Type=simple
User=${SERVICE_USER}
WorkingDirectory=${DATA_DIR}
EnvironmentFile=${ENV_DATA_FILE}
Environment="POH_HOME=${DATA_DIR}"
Environment="POHE_HOME=${DATA_DIR}"
Environment="POH_POCLIP_DB_PATH=${DATA_DIR}/poclip.db"
Environment="VIRTUAL_ENV=${VENV_DIR}"
Environment="PATH=${VENV_DIR}/bin:${POHE_SRC_DIR}/node_modules/.bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
ExecStart=${VENV_PYTHON} -m poh_cli.main gateway run
Restart=always
RestartSec=5
RestartForceExitStatus=75
RestartPreventExitStatus=78
KillMode=mixed
KillSignal=SIGTERM
ExecReload=/bin/kill -USR1 \$MAINPID
ExecStopPost=-${VENV_PYTHON} -m gateway.cgroup_cleanup
TimeoutStopSec=${_GW_STOP_SEC}
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
SVC

  # Tạo thư mục log/trạng thái cho người canh
  mkdir -p "${DATA_DIR}/logs" "${DATA_DIR}/watchdog"
  chown "${SERVICE_USER}:${SERVICE_USER}" "${DATA_DIR}/logs" "${DATA_DIR}/watchdog"

  # ExecStart dùng /usr/bin/python3 (python HỆ THỐNG, KHÔNG dùng venv của sản phẩm)
  # để khi venv/dashboard hỏng, người canh vẫn sống và báo động được.
  cat > "${_SYSTEMD_DIR}/${_SVC_WATCHDOG}.service" <<SVC
[Unit]
Description=PoHe Watchdog — người canh độc lập kiểm tra nhịp tim và sức khoẻ
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=${SERVICE_USER}
WorkingDirectory=${DATA_DIR}
EnvironmentFile=${ENV_DATA_FILE}
Environment="POH_POCLIP_DB_PATH=${DATA_DIR}/poclip.db"
Environment="POH_PORT=${PORT}"
Environment="POH_DATA_DIR=${DATA_DIR}"
ExecStart=/usr/bin/python3 ${INSTALL_DIR}/deploy/poh_watchdog.py --once
StandardOutput=journal
StandardError=journal
TimeoutStartSec=120
SVC

  cat > "${_SYSTEMD_DIR}/${_SVC_WATCHDOG}.timer" <<SVC
[Unit]
Description=PoHe Watchdog Timer — kích hoạt người canh mỗi 2 phút
Requires=${_SVC_WATCHDOG}.service

[Timer]
OnCalendar=*:0/2
Persistent=true
AccuracySec=5s
RandomizedDelaySec=15
Unit=${_SVC_WATCHDOG}.service

[Install]
WantedBy=timers.target
SVC

  # Gateway chạy dưới dịch vụ HỆ THỐNG nhưng tạo «vùng chạy» cho tiến trình con (nhân viên AI làm việc qua Kanban) bằng `systemd-run --user`;
  # không có phiên người dùng thì việc bị lỗi «systemd-run --user --scope is unavailable». Bật linger để phiên người dùng luôn sẵn sàng (lõi P.O.H hướng dẫn đúng lệnh này).
  if [[ "$SERVICE_USER" != "root" ]] && command -v loginctl >/dev/null 2>&1; then
    if loginctl enable-linger "$SERVICE_USER" 2>/dev/null; then
      log_ok "Đã bật linger cho $SERVICE_USER (gateway tạo được vùng chạy cho việc Kanban)"
    else
      log_warn "Không bật được linger cho $SERVICE_USER — hãy chạy: sudo loginctl enable-linger $SERVICE_USER (nếu không, nhân viên AI có thể không chạy được việc Kanban)"
    fi
  fi

  systemctl daemon-reload
  if [[ "$WITH_POSTGRES" == "true" ]]; then
    systemctl enable "$_SVC_POSTGRES"
    systemctl start "$_SVC_POSTGRES"           # start, không restart: đang chạy thì để yên
    log_ok "Dịch vụ dữ liệu đã kích hoạt: $_SVC_POSTGRES"
  fi
  systemctl enable "$_SVC_DASHBOARD" "$_SVC_GATEWAY"
  systemctl restart "$_SVC_DASHBOARD" "$_SVC_GATEWAY"
  log_ok "Dịch vụ đã kích hoạt + KHỞI ĐỘNG LẠI: $_SVC_DASHBOARD và $_SVC_GATEWAY"

  systemctl enable "${_SVC_WATCHDOG}.timer"
  systemctl start "${_SVC_WATCHDOG}.timer"
  log_ok "Người canh đã kích hoạt + KHỞI ĐỘNG: ${_SVC_WATCHDOG}.timer"

  # Tự kiểm nhẹ — lỗi chỉ log_warn, KHÔNG làm hỏng bộ cài
  if /usr/bin/python3 "${INSTALL_DIR}/deploy/poh_watchdog.py" --self-test >/dev/null 2>&1; then
    log_ok "poh_watchdog.py --self-test: OK"
  else
    log_warn "poh_watchdog.py --self-test thất bại — kiểm tra thủ công bằng: /usr/bin/python3 ${INSTALL_DIR}/deploy/poh_watchdog.py --self-test"
  fi
fi

# --------------------------------------------------------------------------
# Bước 8: Health check (3 bước: login → đăng nhập → API)
# --------------------------------------------------------------------------
log_step "Bước 8: Kiểm tra sức khoẻ"

if [[ "$USE_SYSTEMD" == "false" ]]; then
  log_info "--no-systemd: bỏ qua health check tự động. Kiểm tra thủ công:"
  log_info "  # HC-1 — trang đăng nhập:"
  log_info "  curl -s -o /dev/null -w '%{http_code}' http://localhost:${PORT}/login"
  log_info "  # HC-2 — đăng nhập (lưu cookie):"
  log_info "  curl -c /tmp/hc.cookie -s -w '\\n' -X POST \\"
  log_info "    http://localhost:${PORT}/auth/password-login \\"
  log_info "    -H 'Content-Type: application/json' \\"
  log_info "    -d '{\"username\":\"${DASHBOARD_USER}\",\"password\":\"<mật-khẩu>\",\"provider\":\"basic\"}'"
  log_info "  # HC-3 — API org/tree (cần HTTP 200):"
  log_info "  curl -b /tmp/hc.cookie http://localhost:${PORT}/api/plugins/poh-poclip/api/v1/org/tree"
else
  _BASE="http://localhost:${PORT}"
  _API="${_BASE}/api/plugins/poh-poclip/api/v1/org/tree"

  # Tệp tạm — xoá khi thoát (kể cả exit 1)
  _HC_COOKIE_JAR=$(mktemp /tmp/poh_hc_XXXXXXXX.cookie)
  _HC_BODY_TMP=$(mktemp /tmp/poh_hc_body_XXXXXXXX.tmp)
  _HC_JSON_TMP=""
  _hc_cleanup() { rm -f "${_HC_COOKIE_JAR:-}" "${_HC_BODY_TMP:-}" "${_HC_JSON_TMP:-}" 2>/dev/null || true; }
  trap '_hc_cleanup' EXIT

  # ── HC-1: Chờ /login phản hồi ──────────────────────────────────────────
  _hc1_max="${HC_WAIT}"
  log_info "HC-1: Chờ trang đăng nhập khởi động (tối đa ${_hc1_max} giây)..."
  _hc1_elapsed=0
  _hc1_ok=false
  _hc1_last_tick=0
  while (( _hc1_elapsed < _hc1_max )); do
    _hc1_state=$(systemctl is-active "$_SVC_DASHBOARD" 2>/dev/null || true)
    if [[ "$_hc1_state" == "failed" || "$_hc1_state" == "inactive" ]]; then
      log_err "HC-1 THOÁT SỚM — dịch vụ ${_SVC_DASHBOARD} ở trạng thái: ${_hc1_state} (không chờ tiếp)"
      break
    fi
    _hc1_code=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 3 "${_BASE}/login" 2>/dev/null || true)
    [[ "$_hc1_code" == "200" ]] && { _hc1_ok=true; break; }
    sleep 2; (( _hc1_elapsed += 2 ))
    _hc1_tick=$(( _hc1_elapsed / 15 ))
    if (( _hc1_tick > _hc1_last_tick )); then
      _hc1_last_tick=$_hc1_tick
      _hc1_svc_now=$(systemctl is-active "$_SVC_DASHBOARD" 2>/dev/null || echo "unknown")
      log_info "  ... đã chờ ${_hc1_elapsed}s (dịch vụ: ${_hc1_svc_now})"
    fi
  done
  if [[ "$_hc1_ok" != "true" ]]; then
    _hc1_svc_final=$(systemctl is-active "$_SVC_DASHBOARD" 2>/dev/null || echo "unknown")
    if [[ "$_hc1_svc_final" == "failed" || "$_hc1_svc_final" == "inactive" ]]; then
      log_err "HC-1 THẤT BẠI — dịch vụ ${_SVC_DASHBOARD} đã chết (trạng thái: ${_hc1_svc_final})"
    else
      log_err "HC-1 THẤT BẠI — dịch vụ không phản hồi sau ${_hc1_max} giây tại ${_BASE}/login"
      log_err "(Tăng ngưỡng chờ: POH_HC_WAIT=600 sudo ./deploy/install.sh ...)"
    fi
    log_err "Chẩn đoán — journal ${_SVC_DASHBOARD} (80 dòng cuối):"
    journalctl -u "$_SVC_DASHBOARD" --no-pager -n 80 2>/dev/null || true
    log_info "Hướng dẫn: systemctl status ${_SVC_DASHBOARD} ; journalctl -u ${_SVC_DASHBOARD} -f"
    exit 1
  fi
  _HC_CODE1=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 "${_BASE}/login" 2>/dev/null || echo "000")
  log_ok "  HC-1 GET /login → HTTP ${_HC_CODE1}"

  # ── HC-1b: Kiểm tra tệp tĩnh (bắt lỗi "UI trắng do venv bị thay") ────────
  _WEB_DIST_IDX="${POHE_SRC_DIR}/poh_cli/web_dist/index.html"
  if [[ -f "$_WEB_DIST_IDX" ]]; then
    _HC1B_ASSET=$(grep -oE 'assets/[A-Za-z0-9._-]+\.js' "$_WEB_DIST_IDX" 2>/dev/null | head -1 || true)
    if [[ -n "$_HC1B_ASSET" ]]; then
      # curl rc=18 (partial transfer) vẫn in "0" qua -w rồi || echo "0" nối thêm => "00";
      # giá trị lạ/rỗng làm [[ -gt 0 ]] nổ lỗi số học dưới set -e.
      _HC1B_DISK_SIZE=$(stat -c %s "${POHE_SRC_DIR}/poh_cli/web_dist/${_HC1B_ASSET}" 2>/dev/null || true)
      case "$_HC1B_DISK_SIZE" in ''|*[!0-9]*) _HC1B_DISK_SIZE=0 ;; esac
      _HC1B_FETCH_SIZE=$(curl -s -o /dev/null -w '%{size_download}' \
        --connect-timeout 10 "${_BASE}/${_HC1B_ASSET}" 2>/dev/null || true)
      case "$_HC1B_FETCH_SIZE" in ''|*[!0-9]*) _HC1B_FETCH_SIZE=0 ;; esac
      if [[ "$_HC1B_FETCH_SIZE" -gt 0 && "$_HC1B_FETCH_SIZE" == "$_HC1B_DISK_SIZE" ]]; then
        log_ok "  HC-1b GET /${_HC1B_ASSET} -> ${_HC1B_FETCH_SIZE} byte (khớp đĩa)"
      else
        log_err "  HC-1b GET /${_HC1B_ASSET}: nhận ${_HC1B_FETCH_SIZE} byte, đĩa ${_HC1B_DISK_SIZE} byte — tiến trình dashboard có thể đang chạy trên venv đã bị thay."
        log_err "  Khắc phục: systemctl restart ${_SVC_DASHBOARD}"
        exit 1
      fi
    else
      log_warn "HC-1b bỏ qua — không xác định được tệp tĩnh để kiểm tra."
    fi
  else
    log_warn "HC-1b bỏ qua — không xác định được tệp tĩnh để kiểm tra."
  fi

  # ── HC-2: Đăng nhập, lấy cookie (mật khẩu qua env — không phơi trên CLI) ─
  _HC_CODE2="skip"
  _HC_RESP2=""
  if [[ "$_PW_APPLIED_TO_CONFIG" == "true" ]]; then
    # Mật khẩu vừa được ghi vào config.yaml — thử đăng nhập bình thường
    _HC_JSON_TMP=$(mktemp /tmp/poh_hc_json_XXXXXXXX.tmp)
    POHE_HC_USER="$DASHBOARD_USER" POHE_HC_PW="$DASHBOARD_PASSWORD" \
      python3 -c "
import os, json, sys
sys.stdout.write(json.dumps({'username': os.environ['POHE_HC_USER'],
  'password': os.environ['POHE_HC_PW'], 'provider': 'basic'}))" \
      > "$_HC_JSON_TMP" 2>/dev/null
    _HC_CODE2=$(curl -s -c "$_HC_COOKIE_JAR" \
      -o "$_HC_BODY_TMP" -w '%{http_code}' \
      -X POST "${_BASE}/auth/password-login" \
      -H 'Content-Type: application/json' \
      --data "@${_HC_JSON_TMP}" \
      --connect-timeout 10 2>/dev/null || echo "000")
    rm -f "$_HC_JSON_TMP"; _HC_JSON_TMP=""
    _HC_RESP2=$(head -c 200 "$_HC_BODY_TMP" 2>/dev/null | tr -cd '[:print:]' || true)
    log_ok "  HC-2 POST /auth/password-login → HTTP ${_HC_CODE2}  ${_HC_RESP2}"
  elif [[ "$_PASSWORD_GENERATED" == "true" ]]; then
    # Mật khẩu tự sinh nhưng config.yaml đã tồn tại — không biết mật khẩu đúng
    log_warn "HC-2 bỏ qua — không có mật khẩu trong tay: config.yaml chỉ lưu HASH scrypt, KHÔNG đọc ngược được."
    log_info "Muốn đặt/đổi mật khẩu: chạy lại bộ cài với POH_DASHBOARD_PASSWORD=<mật khẩu mới>."
  elif [[ "$_PW_FROM_USER" == "true" ]]; then
    # Mật khẩu do người dùng nhập nhưng config.yaml đã tồn tại — thử nhưng không lỗi nếu sai
    _HC_JSON_TMP=$(mktemp /tmp/poh_hc_json_XXXXXXXX.tmp)
    POHE_HC_USER="$DASHBOARD_USER" POHE_HC_PW="$DASHBOARD_PASSWORD" \
      python3 -c "
import os, json, sys
sys.stdout.write(json.dumps({'username': os.environ['POHE_HC_USER'],
  'password': os.environ['POHE_HC_PW'], 'provider': 'basic'}))" \
      > "$_HC_JSON_TMP" 2>/dev/null
    _HC_CODE2=$(curl -s -c "$_HC_COOKIE_JAR" \
      -o "$_HC_BODY_TMP" -w '%{http_code}' \
      -X POST "${_BASE}/auth/password-login" \
      -H 'Content-Type: application/json' \
      --data "@${_HC_JSON_TMP}" \
      --connect-timeout 10 2>/dev/null || echo "000")
    rm -f "$_HC_JSON_TMP"; _HC_JSON_TMP=""
    _HC_RESP2=$(head -c 200 "$_HC_BODY_TMP" 2>/dev/null | tr -cd '[:print:]' || true)
    if [[ "$_HC_CODE2" == "200" ]]; then
      log_ok "  HC-2 POST /auth/password-login → HTTP ${_HC_CODE2}  ${_HC_RESP2}"
    else
      log_warn "HC-2 bỏ qua — mật khẩu nhập không khớp hash trong config.yaml (config.yaml chỉ lưu HASH scrypt, KHÔNG đọc ngược — không phải lỗi cài đặt). Muốn đổi mật khẩu: chạy lại với POH_DASHBOARD_PASSWORD=<mật khẩu mới>."
      _HC_CODE2="skip"
    fi
  else
    log_warn "  HC-2 bỏ qua — POH_DASHBOARD_PASSWORD không có trong bộ nhớ."
    log_info "  Đặt biến đó rồi chạy lại nếu cần kiểm tra API."
  fi

  # ── HC-2b (fallback): trích __POHE_SESSION_TOKEN__ từ HTML /login ────
  _HC_SESSION_TOKEN=""
  if [[ "$_HC_CODE2" != "200" ]] && [[ "$_HC_CODE2" != "skip" ]]; then
    log_warn "  HC-2 thất bại (HTTP ${_HC_CODE2}) — thử trích __POHE_SESSION_TOKEN__ từ HTML /login ..."
    _HC_HTML=$(curl -s --connect-timeout 5 "${_BASE}/login" 2>/dev/null || true)
    # grep không khớp trả rc=1, `pipefail` + ERR trap sẽ giết script -> phải bọc `|| true`
    _HC_SESSION_TOKEN=$( { printf '%s' "$_HC_HTML" \
      | grep -oE '__POHE_SESSION_TOKEN__[[:space:]]*=[[:space:]]*["\x27][^"\x27]+' \
      | head -1 | sed "s/.*['\"]//" ; } 2>/dev/null || true )
    if [[ -n "$_HC_SESSION_TOKEN" ]]; then
      log_info "  HC-2b: token tìm thấy ($(mask_secret "$_HC_SESSION_TOKEN"))"
    else
      log_warn "  HC-2b: không tìm thấy __POHE_SESSION_TOKEN__ trong HTML."
    fi
  fi

  # ── HC-3: GET API org/tree → phải là HTTP 200 ───────────────────────────
  _HC_CODE3="skip"
  if [[ "$_HC_CODE2" == "200" ]]; then
    _HC_CODE3=$(curl -s -b "$_HC_COOKIE_JAR" \
      -o "$_HC_BODY_TMP" -w '%{http_code}' \
      "${_API}" --connect-timeout 15 2>/dev/null || echo "000")
  elif [[ -n "$_HC_SESSION_TOKEN" ]]; then
    _HC_CODE3=$(curl -s \
      -H "X-Poh-Session-Token: ${_HC_SESSION_TOKEN}" \
      -o "$_HC_BODY_TMP" -w '%{http_code}' \
      "${_API}" --connect-timeout 15 2>/dev/null || echo "000")
  else
    log_warn "  HC-3 bỏ qua — không có thông tin xác thực để kiểm tra API."
    log_info "  Tự kiểm: chạy HC-2 thủ công rồi: curl -b /tmp/hc.cookie ${_API}"
  fi

  if [[ "$_HC_CODE3" == "200" ]]; then
    _HC_BODY3=$(head -c 200 "$_HC_BODY_TMP" 2>/dev/null | tr -cd '[:print:]' || true)
    log_ok "  HC-3 GET /api/.../org/tree → HTTP ${_HC_CODE3}  ${_HC_BODY3}"
  elif [[ "$_HC_CODE3" != "skip" ]]; then
    _HC_BODY3=$(head -c 200 "$_HC_BODY_TMP" 2>/dev/null | tr -cd '[:print:]' || true)
    log_err "  HC-3 GET /api/.../org/tree → HTTP ${_HC_CODE3}  ${_HC_BODY3}"
    log_err "API org/tree KHÔNG trả 200 — cài đặt CÓ VẤN ĐỀ."
    log_err "Chẩn đoán — journal ${_SVC_DASHBOARD} (80 dòng cuối):"
    journalctl -u "$_SVC_DASHBOARD" --no-pager -n 80 2>/dev/null || true
    log_info "Hướng dẫn: journalctl -u ${_SVC_DASHBOARD} -f"
    exit 1
  fi
fi

# --------------------------------------------------------------------------
# Bước 9: Tóm tắt
# --------------------------------------------------------------------------
log_step "Tóm tắt cài đặt"

printf '\n%s%s══════════════════════════════════════════════════════%s\n' "$_G" "$_B" "$_N"
printf '%s%s  PoHe đã cài đặt thành công!%s\n' "$_G" "$_B" "$_N"
printf '%s%s══════════════════════════════════════════════════════%s\n\n' "$_G" "$_B" "$_N"

if [[ "$SKIP_BUILD" == "true" ]]; then
  printf '  Dashboard plugin          : (giao diện đã dựng sẵn / bỏ qua dựng)\n'
else
  printf '  Dashboard plugin đã dựng  : %d/%d\n' "$_DASH_BUILT" "$_DASH_TOTAL"
fi
printf '  Thư mục mã nguồn   : %s\n' "$INSTALL_DIR"
printf '  Thư mục dữ liệu    : %s\n' "$DATA_DIR"
printf '  Tệp cấu hình       : %s\n' "$CONFIG_FILE"
printf '  Tệp bí mật         : %s\n' "$ENV_DATA_FILE"
printf '  Cổng web           : %s\n' "$PORT"
if [[ "$_POH_CMD_READY" == "true" ]]; then printf '  Dòng lệnh          : poh --help\n'; fi
printf '  Bảng điều khiển    : http://localhost:%s\n' "$PORT"
printf '  Tài khoản          : %s\n' "$DASHBOARD_USER"

if [[ "$_PW_APPLIED_TO_CONFIG" == "true" ]] && [[ "$_PASSWORD_GENERATED" == "true" ]]; then
  printf "  %sMật khẩu (tự sinh)%s : %s%s%s  ← Lưu lại ngay!\n" \
    "$_Y" "$_N" "$_B" "$DASHBOARD_PASSWORD" "$_N"
elif [[ "$_PW_APPLIED_TO_CONFIG" == "true" ]]; then
  printf '  Mật khẩu           : (đã đặt)\n'
else
  printf '  Mật khẩu           : (KHÔNG đọc ngược được — config.yaml chỉ lưu hash scrypt). Đổi mật khẩu: chạy lại với POH_DASHBOARD_PASSWORD=<mật khẩu mới>.\n'
fi

if [[ -z "$POCLIP_3D_KEYS" ]]; then
  printf '  Ứng dụng ngoài     : cửa đóng (cần thì tạo khoá ở «Hệ thống → Khoá kết nối»)\n'
fi

if [[ "$USE_SYSTEMD" == "true" ]]; then
  cat <<SVC_INFO

Quản lý dịch vụ:
  Trạng thái  : systemctl status ${_SVC_DASHBOARD} ${_SVC_GATEWAY}
  Xem log     : journalctl -u ${_SVC_DASHBOARD} -f
  Dừng        : systemctl stop ${_SVC_DASHBOARD} ${_SVC_GATEWAY}
  Khởi động   : systemctl start ${_SVC_DASHBOARD} ${_SVC_GATEWAY}
  Tắt tự khởi : systemctl disable ${_SVC_DASHBOARD} ${_SVC_GATEWAY}
  Người canh  : systemctl list-timers ${_SVC_WATCHDOG}.timer
  Log canh    : journalctl -u ${_SVC_WATCHDOG} --since "30 min ago"
SVC_INFO
fi

cat <<NEXT

Bước tiếp theo:
  1. Mở trình duyệt: http://$(hostname -I 2>/dev/null | awk '{print $1}' || echo 'localhost'):${PORT}
  2. Đăng nhập: ${DASHBOARD_USER} / <mật-khẩu-ở-trên>
  3. Kiểm tra khu vực Công ty / Phòng họp / Chính sách

Đổi mật khẩu  : POH_DASHBOARD_PASSWORD=<mật-khẩu-mới> sudo ${BASH_SOURCE[0]} [--source ... | --upgrade]
Hãng AI       : ${AI_LABEL} — ${AI_MODEL}
Đổi hãng AI   : bảng điều khiển → Khoá (nhập khoá) rồi → Mô hình (chọn mô hình mặc định)

NEXT

# ── Giấy phép ──
printf '%sGiấy phép%s\n' "$_B" "$_N"
case "$_LIC_STATE" in
  valid|grace)
    printf '  Trạng thái: %s%s.\n\n' "$_LIC_STATE" "${_LIC_KIND:+ (loại: $_LIC_KIND)}" ;;
  disabled)
    printf '  Bản này chưa bật kiểm tra giấy phép.\n\n' ;;
  *)
    cat <<LIC_HELP
  Máy đang dùng mức MIỄN PHÍ, không hết hạn: 10 nhân viên AI, 1 người đăng nhập, 1 kênh nhắn tin.
  Xem các mức, dùng thử mức Doanh nghiệp 30 ngày hoặc nâng mức: bảng điều khiển → Tình trạng hệ thống → Giấy phép.
  Khi mua giấy phép, gửi tệp mã máy này cho nhà cung cấp:  ${_LIC_REQUEST}
  Cài giấy phép bằng dòng lệnh:  sudo -u ${SERVICE_USER} env POHE_HOME=${DATA_DIR} ${VENV_PYTHON} -m poh_cli.plus_license install /đường/dẫn/license.json

LIC_HELP
    ;;
esac

# ── Cập nhật phiên bản ──
printf '%sCập nhật phiên bản%s\n' "$_B" "$_N"
if [[ -n "$_UPDATE_PUBKEY" ]]; then
  cat <<UPD_HELP
  Máy cập nhật bằng nút «Cập nhật PoHe» (Bảng điều khiển → menu hệ thống) từ nhánh '${UPDATE_BRANCH}' của ${UPDATE_REPO}.
  Để nút hoạt động, thêm khoá công khai SAU vào kho (GitHub → Settings → Deploy keys → Add deploy key, chỉ đọc):

  ${_UPDATE_PUBKEY}

UPD_HELP
else
  printf '  Máy cập nhật bằng nút «Cập nhật PoHe» từ nhánh %s của %s.\n\n' "$UPDATE_BRANCH" "$UPDATE_REPO"
fi
