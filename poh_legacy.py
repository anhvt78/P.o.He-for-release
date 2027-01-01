"""Nhận TÊN CŨ của phần lõi: biến môi trường ``HERMES_*`` và mô-đun ``hermes_*``.

Mã nay chỉ dùng ``POHE_*`` (biến lõi; ``POH_*`` là của phần riêng PoHe) và ``poh_*``. Máy cài từ trước vẫn còn tên cũ trong ``.env``, tệp dịch vụ, móc nối và kỹ năng
do người dùng tự viết, nên:

* :func:`adopt_env` chạy đầu mỗi tiến trình: đổi biến tên cũ sang tên mới rồi bỏ tên cũ.
* :func:`export_env` thêm lại vài tên cũ KHÔNG bí mật cho lệnh của người dùng, kèm dấu để tiến trình con biết đó chỉ là bản sao.
* :func:`install_import_alias` cho ``import hermes_constants`` trả về đúng mô-đun ``poh_constants`` (một bản duy nhất).

Khi cả hai tên cùng có: tên cũ là bản sao do ta thêm thì bỏ qua; còn lại là do ai đó vừa đặt nên tên cũ thắng.
Riêng ``HERMES_HOME`` chỉ thắng khi có dấu của ta (người dùng gõ đè trong lệnh do PoHe mở); không có dấu thì ``POHE_HOME`` thắng.
Chỉ dùng thư viện chuẩn vì được nạp trước mọi thứ khác.
"""
from __future__ import annotations

import hashlib
import importlib
import importlib.abc
import importlib.util
import os
import sys

OLD_ENV, NEW_ENV = "HERMES_", "POHE_"
MARK = "POHE_LEGACY_ALIASES"
EXPORTED = ("HERMES_HOME", "HERMES_PROFILE", "HERMES_SESSION_ID", "HERMES_SESSION_PLATFORM", "HERMES_KANBAN_TASK",
            "HERMES_KANBAN_BOARD", "HERMES_KANBAN_DB", "HERMES_KANBAN_WORKSPACE")


# kỹ năng đi kèm đã đổi tên: tên cũ → tên mới
RENAMED_SKILLS = {"hermes-agent": "poh-agent", "hermes-agent-skill-authoring": "poh-agent-skill-authoring",
                  "inspecting-hermes-desktop-dom": "inspecting-poh-desktop-dom",
                  "hermes-s6-container-supervision": "poh-s6-container-supervision"}


def new_env_name(name: str) -> str:
    """Tên mới của một biến; tên không phải tên cũ thì trả nguyên."""
    for old, new in (("HERMES_PLUS_", "POH_"), ("HERMES_POCLIP_", "POH_POCLIP_"), ("_HERMES_", "_POHE_")):
        if name.startswith(old):
            return new + name[len(old):]
    return NEW_ENV + name[len(OLD_ENV):] if name.startswith(OLD_ENV) else name


def _digest(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8", "surrogatepass")).hexdigest()[:16]


def adopt_env(env=None) -> int:
    """Đổi ``HERMES_X`` thành ``POHE_X`` ngay trong *env*. Trả số biến đã đổi."""
    e = os.environ if env is None else env
    copies = dict(p.split("=", 1) for p in str(e.pop(MARK, "") or "").split(",") if "=" in p)
    changed = 0
    # HERMES_PLUS_*, HERMES_POCLIP_* thuộc phần riêng, do poh_cli/poh_compat.py lo.
    for old in [k for k in list(e) if k.startswith((OLD_ENV, "_" + OLD_ENV)) and not k.startswith(("HERMES_PLUS_", "HERMES_POCLIP_"))]:
        value, new = e[old], new_env_name(old)
        is_copy = copies.get(old) == _digest(value)
        if old == "HERMES_HOME" and not copies:
            is_copy = True      # không do ta xuất ra: biến của bản Hermes khác cài trên máy, không được kéo PoHe sang dữ liệu của bản đó
        if new not in e or not (is_copy or not str(value).strip()):
            e[new] = value
            changed += 1
        del e[old]
    if str(e.get("POH_HOME", "") or "").strip() and not str(e.get("POHE_HOME", "") or "").strip():
        e["POHE_HOME"] = str(e["POH_HOME"]).strip()      # tên ngắn trong tài liệu cài đặt
        changed += 1
    return changed


def canonical_mapping(values: dict) -> dict:
    """Các dòng của MỘT tệp ``.env``: tên cũ thành tên mới; có cả hai thì tên mới thắng (giao diện chỉ ghi tên mới)."""
    out = {}
    for name, value in values.items():
        new = new_env_name(name)
        if new == name or new not in values:
            out[new] = value
    return out


def export_env(env) -> None:
    """Thêm tên cũ không bí mật vào môi trường của lệnh người dùng."""
    marks = []
    for old in EXPORTED:
        value = env.get(new_env_name(old))
        if value is not None:
            env[old] = value
            marks.append(f"{old}={_digest(value)}")
    if marks:
        env[MARK] = ",".join(marks)


class _OldModuleName(importlib.abc.MetaPathFinder, importlib.abc.Loader):
    def find_spec(self, name, path=None, target=None):
        if not name.startswith("hermes_") or name.split(".")[0] == "hermes_cli":
            return None
        real = importlib.util.find_spec("poh_" + name[len("hermes_"):])
        if real is None:
            return None
        package = real.submodule_search_locations is not None
        spec = importlib.util.spec_from_loader(name, self, origin=real.origin, is_package=package)
        if package:
            spec.submodule_search_locations = list(real.submodule_search_locations)
        return spec

    def create_module(self, spec):
        return None

    def exec_module(self, module):
        real = importlib.import_module("poh_" + module.__name__[len("hermes_"):])
        sys.modules[module.__name__] = real
        if "hermes" in module.__name__ and "." not in module.__name__:
            _old_attributes(real)


def _old_attributes(module) -> None:
    """``hermes_constants.get_hermes_home`` → ``poh_constants.get_poh_home``."""
    if getattr(module, "_poh_old_names", False):
        return
    before = getattr(module, "__getattr__", None)

    def __getattr__(name):
        if "hermes" in name.lower():
            new = name.replace("hermes", "poh").replace("Hermes", "Poh").replace("HERMES", "POH")
            if new in vars(module):
                return vars(module)[new]
        if before is not None:
            return before(name)
        raise AttributeError(f"module {module.__name__!r} has no attribute {name!r}")

    module.__getattr__ = __getattr__
    module._poh_old_names = True


def install_import_alias() -> None:
    if not any(isinstance(f, _OldModuleName) for f in sys.meta_path):
        sys.meta_path.insert(0, _OldModuleName())
