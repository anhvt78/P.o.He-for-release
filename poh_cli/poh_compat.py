"""PoHe — lớp tương thích với TÊN CŨ («PoHe»).

Phần riêng của PoHe đã đổi tên (plugin ``hermes-poclip`` → ``poh-poclip``, biến ``HERMES_POCLIP_*`` → ``POH_POCLIP_*``,
``HERMES_PLUS_*`` → ``POH_*``, dịch vụ ``hermes-plus-*`` → ``poh-*``). Máy đã cài trước đó vẫn mang tên cũ trong tệp ``.env``,
tệp dịch vụ systemd và cấu hình ``plugins.enabled``; mô-đun này làm cho chúng tiếp tục chạy mà không phải sửa tay:

* :func:`apply_legacy_env` — sao biến môi trường tên cũ sang tên mới (chỉ khi tên mới chưa có).
* :func:`canonical_plugin_name` — đổi tên plugin cũ trong danh sách ``plugins.enabled/disabled`` sang tên mới.
* :class:`LegacyPathAlias` — địa chỉ cũ (``/api/plugins/hermes-poclip/...``, ``/dashboard-plugins/hermes-poclip/...``) vẫn dùng được
  (đường API ghi lại thẳng; trang giao diện ``/hermes-poclip`` chuyển hướng sang ``/poh-poclip``). Bên ngoài (nhóm 3D, đường dẫn đã lưu
  trong thông báo) không bị gãy.

Mô-đun này KHÔNG import gì ngoài thư viện chuẩn và ``poh_legacy`` để gọi được từ rất sớm.
"""
from __future__ import annotations

import os
from typing import MutableMapping

LEGACY_ENV_PREFIXES = (("HERMES_POCLIP_", "POH_POCLIP_"), ("HERMES_PLUS_", "POH_"))
LEGACY_PLUGIN_PREFIX = "hermes-poclip"
NEW_PLUGIN_PREFIX = "poh-poclip"
RENAMED_PLUGINS = {"hermes-achievements": "poh-achievements"}


def apply_legacy_env(env: MutableMapping[str, str] | None = None) -> int:
    """Với mỗi biến ``HERMES_POCLIP_X`` / ``HERMES_PLUS_X`` mà ``POH_POCLIP_X`` / ``POH_X`` chưa có → đặt tên mới bằng cùng giá trị.
    Trả số biến đã sao. Không bao giờ xoá/ghi đè tên mới (tên mới luôn thắng)."""
    e = os.environ if env is None else env
    n = 0
    # ``HERMES_X`` → ``POHE_X`` (biến lõi) và ``POH_HOME`` → ``POHE_HOME``.
    from poh_legacy import adopt_env
    n += adopt_env(e)
    for k in list(e.keys()):
        for old, new in LEGACY_ENV_PREFIXES:
            if k.startswith(old):
                nk = new + k[len(old):]
                if nk not in e:
                    e[nk] = e[k]
                    n += 1
                break
    return n


def canonical_plugin_name(name):
    """``hermes-poclip[-xxx]`` → ``poh-poclip[-xxx]``; tên khác giữ nguyên."""
    if isinstance(name, str) and name.startswith(LEGACY_PLUGIN_PREFIX):
        return NEW_PLUGIN_PREFIX + name[len(LEGACY_PLUGIN_PREFIX):]
    return RENAMED_PLUGINS.get(name, name) if isinstance(name, str) else name


# ── địa chỉ cũ ───────────────────────────────────────────────────────────────
_REWRITE_PREFIXES = (
    ("/api/plugins/hermes-poclip", "/api/plugins/poh-poclip"),
    ("/dashboard-plugins/hermes-poclip", "/dashboard-plugins/poh-poclip"),
    ("/api/plugins/hermes-achievements", "/api/plugins/poh-achievements"),
    ("/dashboard-plugins/hermes-achievements", "/dashboard-plugins/poh-achievements"),
)
_REDIRECT_PREFIX = ("/hermes-poclip", "/poh-poclip")


def _boundary_ok(path: str, prefix: str) -> bool:
    rest = path[len(prefix):]
    return rest == "" or rest[0] in "/-"


class LegacyPathAlias:
    """Middleware ASGI thuần: ghi lại địa chỉ API/tài nguyên cũ sang mới; chuyển hướng trang giao diện cũ."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope.get("type") in ("http", "websocket"):
            path = scope.get("path", "") or ""
            for old, new in _REWRITE_PREFIXES:
                if path.startswith(old) and _boundary_ok(path, old):
                    scope = dict(scope)
                    scope["path"] = new + path[len(old):]
                    if "raw_path" in scope and scope["raw_path"] is not None:
                        scope["raw_path"] = scope["path"].encode("utf-8")
                    break
            else:
                old, new = _REDIRECT_PREFIX
                if (scope["type"] == "http" and scope.get("method") in ("GET", "HEAD")
                        and path.startswith(old) and _boundary_ok(path, old)):
                    target = new + path[len(old):]
                    qs = scope.get("query_string") or b""
                    if qs:
                        target += "?" + qs.decode("latin-1")
                    await send({"type": "http.response.start", "status": 308,
                                "headers": [(b"location", target.encode("utf-8")), (b"content-length", b"0")]})
                    await send({"type": "http.response.body", "body": b""})
                    return
        await self.app(scope, receive, send)
