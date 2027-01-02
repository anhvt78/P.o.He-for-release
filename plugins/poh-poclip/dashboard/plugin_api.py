"""Bootstrap plugin poh-poclip khi poh-agent (`poh dashboard`) khởi động.

Được host (`poh_cli/web_server.py::_mount_plugin_api_routes`) import ĐÚNG 1 LẦN
bằng `importlib.util.spec_from_file_location` lúc module-level (trước khi uvicorn
server được tạo — CHƯA có asyncio event loop chạy tại thời điểm này). Vì vậy code
ở đây chỉ làm việc đồng bộ (đăng ký package, gọi bootstrap DB, gộp router) — KHÔNG
khởi tạo bất kỳ đối tượng nào cần event loop đang sống (TimerGuard, realtime hub
tự lazy-bind `asyncio.get_running_loop()` bên trong request handler).

Thư mục plugin (`plugins/poh-poclip/`) chứa TRỰC TIẾP package `poh_poclip`
(cấu trúc phẳng — agents/, api/, app.py... nằm ngay tại đây, không lồng thêm 1 cấp
`poh_poclip/` như trước). Vì tên thư mục trên đĩa có dấu gạch ngang
(`poh-poclip`, không phải định danh Python hợp lệ), không thể `import
poh_poclip` qua `sys.path` thông thường — phải đăng ký thủ công vào
`sys.modules["poh_poclip"]` bằng `importlib.util.spec_from_file_location`
(cùng kỹ thuật mà `poh_cli/plugins.py::_load_directory_module` dùng cho các
plugin có tên gạch ngang khác). Toàn bộ ~130 file bên trong vẫn dùng nguyên
`from poh_poclip.xxx import yyy` không đổi gì.

`router` là export bắt buộc — host mount nó tại `/api/plugins/poh-poclip/...`
(fallback, luôn có). Đường dẫn CHÍNH `/api/v1/...` mà API-3D.md đã cam kết cho bộ
phận 3D được mount riêng bằng patch nhỏ ở `poh_cli/web_server.py` (xem
`docs/adr-03-patch-log.md` của poh-poclip, mục Phase 3) — patch đó gọi lại
đúng `poh_poclip.app.build_api_router()`, không định nghĩa route trùng.
"""

from __future__ import annotations

import importlib.util
import sys
import time
from pathlib import Path

_PLUGIN_ROOT = Path(__file__).resolve().parent.parent

if "poh_poclip" not in sys.modules:
    _spec = importlib.util.spec_from_file_location(
        "poh_poclip",
        _PLUGIN_ROOT / "__init__.py",
        submodule_search_locations=[str(_PLUGIN_ROOT)],
    )
    _module = importlib.util.module_from_spec(_spec)
    sys.modules["poh_poclip"] = _module
    _spec.loader.exec_module(_module)

from poh_poclip.plugin_bootstrap import ensure_bootstrapped  # noqa: E402

ensure_bootstrapped()

for _lan in range(5):      # luồng nền đang nạp cùng một tệp thì Python báo khoá chéo (RuntimeError): chờ một nhịp rồi nạp lại, đừng bỏ cả phần Công ty
    try:
        from poh_poclip.app import build_api_router  # noqa: E402
        break
    except RuntimeError as exc:
        if "deadlock" not in str(exc) or _lan == 4:
            raise
        time.sleep(0.5)

router = build_api_router(require_identity=True)  # bản dự phòng sau đăng nhập máy chủ chính: ghi phải rõ ai làm
