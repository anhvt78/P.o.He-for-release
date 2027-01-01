#!/usr/bin/env bash
# =============================================================================
# deploy/poh-chuyen-ten.sh — Đổi tên bố cục cài đặt CŨ («Hermes+») sang tên MỚI («PoHe») trên máy ĐÃ CÀI
#
#   thư mục cài    /opt/hermes-plus        →  /opt/poh
#   thư mục dữ liệu /var/lib/hermes-plus   →  /var/lib/poh
#   thư mục mã bên trong  hermes-agent-main →  poh-app   (tên cũ giữ làm liên kết tượng trưng)
#   dịch vụ        hermes-plus-dashboard   →  poh-dashboard
#                  hermes-plus-gateway     →  poh-gateway
#                  hermes-plus-watchdog    →  poh-watchdog (service + timer)
#   biến .env      HERMES_PLUS_*           →  POH_*        HERMES_POCLIP_* → POH_POCLIP_*
#
# Việc KHÔNG làm: không đụng nội dung cơ sở dữ liệu; không xoá dữ liệu. Tên cũ của hai thư mục được GIỮ LẠI dưới dạng liên kết
# tượng trưng (symlink) trỏ sang tên mới, vì sổ sách đã lưu nhiều đường dẫn tuyệt đối tên cũ.
#
# Cần quyền root (sudo). Dịch vụ dừng khoảng 1–2 phút. Chạy thử không đổi gì:   ./poh-chuyen-ten.sh --dry-run
# Chạy thật:                                                                     sudo ./poh-chuyen-ten.sh
# Quay lại tên cũ (nếu cần): xem tệp ghi lại ở /root/poh-chuyen-ten-<giờ>/HOAN-TAC.txt
# Chỉ áp dụng cho máy có dịch vụ cấp HỆ THỐNG (cài bằng deploy/install.sh). Máy chạy dịch vụ cấp NGƯỜI DÙNG (systemctl --user)
# cần làm riêng.
# =============================================================================
set -Eeuo pipefail

OLD_INST=/opt/hermes-plus;  NEW_INST=/opt/poh
OLD_DATA=/var/lib/hermes-plus; NEW_DATA=/var/lib/poh
SYSD=/etc/systemd/system
SVCS=(dashboard gateway watchdog)
DRY=false
[[ "${1:-}" == "--dry-run" ]] && DRY=true

say()  { printf '%s\n' "$*"; }
run()  { if $DRY; then say "   [thử] $*"; else eval "$@"; fi; }
die()  { printf 'LỖI: %s\n' "$*" >&2; exit 1; }

$DRY || [[ $EUID -eq 0 ]] || die "cần quyền root: chạy bằng sudo (hoặc thêm --dry-run để chỉ xem)."

[[ -d $OLD_INST || -d $OLD_DATA ]] || die "không thấy $OLD_INST hay $OLD_DATA — máy này không ở bố cục cũ (đã đổi rồi, hoặc cài ở nơi khác)."
[[ -e $NEW_INST && ! -L $NEW_INST ]] && die "$NEW_INST đã tồn tại — dừng để khỏi ghi đè."
[[ -e $NEW_DATA && ! -L $NEW_DATA ]] && die "$NEW_DATA đã tồn tại — dừng để khỏi ghi đè."

TS=$(date +%Y%m%d-%H%M%S)
BK=/root/poh-chuyen-ten-$TS
say "== Kế hoạch ($($DRY && echo CHẠY THỬ || echo CHẠY THẬT)) — bản lưu cấu hình dịch vụ: $BK"

# 1. Kiểm không còn việc Kanban đang chạy (đổi tên khi AI đang làm dở sẽ làm hỏng việc đó)
if [[ -f $OLD_DATA/kanban.db ]] && command -v python3 >/dev/null; then
  RUN=$(python3 - "$OLD_DATA" <<'PY'
import sqlite3, glob, sys
d = sys.argv[1]; n = 0
for p in glob.glob(d + "/kanban.db") + glob.glob(d + "/kanban/boards/*/kanban.db"):
    try:
        c = sqlite3.connect("file:" + p + "?mode=ro", uri=True)
        n += c.execute("select count(*) from tasks where status='running'").fetchone()[0]
    except Exception:
        pass
print(n)
PY
)
  say "   việc Kanban đang chạy: $RUN"
  [[ "$RUN" == "0" ]] || { $DRY && say "   (chạy thật sẽ DỪNG ở đây cho tới khi về 0)" || die "còn $RUN việc đang chạy — chờ xong rồi chạy lại."; }
fi

# 2. Sao lưu cấu hình dịch vụ + .env
run "mkdir -p $BK"
for s in "${SVCS[@]}"; do
  for f in $SYSD/hermes-plus-$s.service $SYSD/hermes-plus-$s.timer; do [[ -f $f ]] && run "cp -a $f $BK/"; done
done
[[ -f $OLD_DATA/.env ]] && run "cp -a $OLD_DATA/.env $BK/env.truoc"

# 3. Dừng dịch vụ
say "== Dừng dịch vụ"
for s in "${SVCS[@]}"; do
  run "systemctl stop hermes-plus-$s.timer 2>/dev/null || true"
  run "systemctl stop hermes-plus-$s.service 2>/dev/null || true"
done

# 4. Đổi tên thư mục, giữ tên cũ làm liên kết
say "== Đổi tên thư mục (giữ tên cũ làm liên kết tượng trưng)"
if [[ -d $OLD_INST && ! -L $OLD_INST ]]; then run "mv $OLD_INST $NEW_INST && ln -s $NEW_INST $OLD_INST"; fi
if [[ -d $OLD_DATA && ! -L $OLD_DATA ]]; then run "mv $OLD_DATA $NEW_DATA && ln -s $NEW_DATA $OLD_DATA"; fi

# 4b. Thư mục mã bên trong: hermes-agent-main → poh-app (tên cũ giữ làm liên kết tương đối; venv, đường dẫn đã lưu vẫn chạy)
CODE_OLD=$NEW_INST/hermes-agent-main; CODE_NEW=$NEW_INST/poh-app
$DRY && { CODE_OLD=$OLD_INST/hermes-agent-main; CODE_NEW=$OLD_INST/poh-app; }
if [[ -d $CODE_OLD && ! -L $CODE_OLD && ! -e $CODE_NEW ]]; then
  say "== Đổi tên thư mục mã: hermes-agent-main → poh-app"
  run "mv $CODE_OLD $CODE_NEW && ln -s poh-app $CODE_OLD"
fi

# 5. Đổi tên biến trong .env (chỉ phần TÊN biến; giữ nguyên giá trị; đường dẫn tên cũ vẫn chạy nhờ liên kết)
ENVF=$NEW_DATA/.env; $DRY && ENVF=$OLD_DATA/.env
if [[ -f $ENVF ]]; then
  say "== Đổi tên biến trong .env"
  run "sed -i -E 's/^(export +)?HERMES_POCLIP_/\\1POH_POCLIP_/; s/^(export +)?HERMES_PLUS_/\\1POH_/' $ENVF"
fi

# 6. Viết lại tệp dịch vụ theo tên mới
say "== Viết lại tệp dịch vụ"
for s in "${SVCS[@]}"; do
  for ext in service timer; do
    old=$SYSD/hermes-plus-$s.$ext; new=$SYSD/poh-$s.$ext
    [[ -f $old ]] || continue
    run "sed -E 's#/opt/hermes-plus#/opt/poh#g; s#/var/lib/hermes-plus#/var/lib/poh#g; s#/hermes-agent-main#/poh-app#g; s#hermes-plus-(dashboard|gateway|watchdog)#poh-\\1#g; s#HERMES_POCLIP_#POH_POCLIP_#g; s#HERMES_PLUS_#POH_#g; s#hermes_plus_watchdog\\.py#poh_watchdog.py#g' $old > $new"
    run "systemctl disable hermes-plus-$s.$ext 2>/dev/null || true"
    run "rm -f $old"
  done
done
run "systemctl daemon-reload"

# 7. Bật lại
say "== Khởi động dịch vụ tên mới"
run "systemctl enable poh-dashboard poh-gateway"
[[ -f $SYSD/poh-watchdog.timer || $DRY == true ]] && run "systemctl enable poh-watchdog.timer"
run "systemctl start poh-gateway poh-dashboard"
[[ -f $SYSD/poh-watchdog.timer || $DRY == true ]] && run "systemctl start poh-watchdog.timer"

# 8. Kiểm tra
if ! $DRY; then
  sleep 20
  for u in poh-dashboard poh-gateway; do printf '   %s: %s\n' "$u" "$(systemctl is-active $u)"; done
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 http://127.0.0.1:9119/login || true)
  say "   trang đăng nhập trả về: $code (200 là tốt)"
  cat > $BK/HOAN-TAC.txt <<EOF
Muốn quay lại tên cũ (làm bằng sudo):
  systemctl stop poh-gateway poh-dashboard poh-watchdog.timer
  rm $OLD_INST $OLD_DATA                      # chỉ xoá hai LIÊN KẾT
  rm $NEW_INST/hermes-agent-main ; mv $NEW_INST/poh-app $NEW_INST/hermes-agent-main   # trả tên thư mục mã (xoá liên kết trước)
  mv $NEW_INST $OLD_INST ; mv $NEW_DATA $OLD_DATA
  rm $SYSD/poh-*.service $SYSD/poh-*.timer
  cp -a $BK/hermes-plus-* $SYSD/ ; cp -a $BK/env.truoc $OLD_DATA/.env
  systemctl daemon-reload ; systemctl start hermes-plus-gateway hermes-plus-dashboard
EOF
  say "== Xong. Hướng dẫn quay lại: $BK/HOAN-TAC.txt"
else
  say "== (chạy thử xong — chưa đổi gì)"
fi
