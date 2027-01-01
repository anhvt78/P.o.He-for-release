"""Tên cũ của gói lõi. Toàn bộ mã nay nằm ở ``poh_cli``.

Gói này giữ cho những nơi còn gọi ``hermes_cli`` tiếp tục chạy: dịch vụ đã cài (``python -m hermes_cli.main``),
tệp cầu nối của lịch, phần bổ sung, và bộ cập nhật của bản cài cũ.

``hermes_cli.x`` và ``poh_cli.x`` là MỘT mô-đun (không nạp hai bản, không nhân đôi trạng thái).
"""

from __future__ import annotations

import importlib
import importlib.abc
import importlib.util
import os
import sys

_OLD = "hermes_cli"
_NEW = "poh_cli"


def _put_root_on_path() -> None:
    """Bản cài kiểu cũ (editable) chỉ biết các gói có lúc cài nên chưa thấy ``poh_cli``.

    Thêm thư mục cài đặt vào đường tìm, và ghi nhớ một lần trong môi trường ảo để tiến trình khác cũng thấy.
    """
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    sys.path.append(root)
    if sys.prefix == sys.base_prefix:
        return
    try:
        import sysconfig

        with open(os.path.join(sysconfig.get_paths()["purelib"], "poh_cli_root.pth"), "w", encoding="utf-8") as fh:
            fh.write(root + "\n")
    except OSError:
        pass


class _OldNameAlias(importlib.abc.MetaPathFinder, importlib.abc.Loader):
    @staticmethod
    def _new_name(name: str) -> str:
        return _NEW + name[len(_OLD):]

    def find_spec(self, name, path=None, target=None):
        if not name.startswith(_OLD + "."):
            return None
        real = importlib.util.find_spec(self._new_name(name))
        if real is None:
            return None
        is_package = real.submodule_search_locations is not None
        spec = importlib.util.spec_from_loader(name, self, origin=real.origin, is_package=is_package)
        if is_package:
            spec.submodule_search_locations = list(real.submodule_search_locations)
        return spec

    def create_module(self, spec):
        return None

    def exec_module(self, module):
        sys.modules[module.__name__] = importlib.import_module(self._new_name(module.__name__))

    def get_code(self, name):  # ``python -m hermes_cli.x``
        real = importlib.util.find_spec(self._new_name(name))
        return real.loader.get_code(real.name)


if importlib.util.find_spec(_NEW) is None:
    _put_root_on_path()
# Đứng đầu: tệp cũ còn sót trong thư mục ``hermes_cli/`` không được che mô-đun thật.
sys.meta_path.insert(0, _OldNameAlias())
sys.modules[__name__] = importlib.import_module(_NEW)
