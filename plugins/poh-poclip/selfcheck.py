"""
Launcher cho plugin poh-poclip trên cả máy dev lẫn bản cài.

Tại sao cần file này
--------------------
poh-poclip dùng cấu trúc PHẲNG: thư mục `plugins/poh-poclip/` CHÍNH LÀ
package `poh_poclip` — không có thư mục con tên `poh_poclip/`.
App nạp package bằng spec_from_file_location(..., submodule_search_locations=[plugin_root])
(xem dashboard/plugin_api.py:33-43, conftest.py:14-25, web_server.py:17792-17803).

Hệ quả: `python -m poh_poclip.<module>` KHÔNG bao giờ chạy được ở cả máy dev
lẫn bản cài (`No module named 'poh_poclip'`) vì Python tìm thư mục tên
`poh_poclip` trong sys.path, trong khi thư mục đó không tồn tại.

File này đăng ký package vào sys.modules trước khi chạy module đích —
cùng kỹ thuật 3 nơi trên — rồi dùng runpy.run_module để chạy module.

Cú pháp
-------
  python selfcheck.py <alias|dotted> [args...]

Alias:
  quota       -> poh_poclip.monitoring.quota_watch
  backup      -> poh_poclip.monitoring.backup_verify
  ops         -> poh_poclip.monitoring.ops_probe
  migrate     -> poh_poclip.db.migrate
  org-context -> poh_poclip.org.context

Chấp nhận dạng dotted đầy đủ bắt đầu bằng "poh_poclip." để lệnh cũ
(`python -m poh_poclip.X`) chỉ cần đổi tiền tố thành `python selfcheck.py`.
"""
from __future__ import annotations

import importlib
import importlib.machinery
import importlib.util
import inspect
import runpy
import sys
from pathlib import Path

PLUGIN_ROOT = Path(__file__).resolve().parent

ALIASES: dict[str, str] = {
    "quota": "poh_poclip.monitoring.quota_watch",
    "backup": "poh_poclip.monitoring.backup_verify",
    "ops": "poh_poclip.monitoring.ops_probe",
    "migrate": "poh_poclip.db.migrate",
    "org-context": "poh_poclip.org.context",
}

_HELP = """\
Cách dùng: python selfcheck.py <alias|dotted> [args...]

Alias có sẵn:
  quota       -> poh_poclip.monitoring.quota_watch
  backup      -> poh_poclip.monitoring.backup_verify
  ops         -> poh_poclip.monitoring.ops_probe
  migrate     -> poh_poclip.db.migrate
  org-context -> poh_poclip.org.context

Cũng chấp nhận dạng dotted đầy đủ bắt đầu bằng "poh_poclip."
Ví dụ:
  python selfcheck.py quota --once --force --json --db /tmp/check/company.db
  python selfcheck.py poh_poclip.monitoring.quota_watch --once --force --json --db /tmp/check/company.db
  python selfcheck.py migrate --db /tmp/test.db --dry-run

Trên máy dev:  python plugins/poh-poclip/selfcheck.py quota ...
Trên bản cài: /opt/poh/deploy/poh-check quota ...
"""


def _bootstrap() -> None:
    """Đăng ký poh_poclip vào sys.modules nếu chưa có."""
    if "poh_poclip" not in sys.modules:
        _spec = importlib.util.spec_from_file_location(
            "poh_poclip",
            PLUGIN_ROOT / "__init__.py",
            submodule_search_locations=[str(PLUGIN_ROOT)],
        )
        _mod = importlib.util.module_from_spec(_spec)
        sys.modules["poh_poclip"] = _mod
        _spec.loader.exec_module(_mod)


def main() -> None:
    args = sys.argv[1:]

    if not args or args[0] in ("-h", "--help"):
        print(_HELP)
        sys.exit(0)

    target_arg = args[0]
    rest = args[1:]

    if target_arg in ALIASES:
        dotted = ALIASES[target_arg]
    elif target_arg.startswith("poh_poclip."):
        dotted = target_arg
    else:
        print(
            f"Lỗi: alias hoặc module '{target_arg}' không hợp lệ.\n"
            f"Alias hợp lệ: {', '.join(ALIASES)}.\n"
            f"Hoặc dùng dạng dotted bắt đầu bằng 'poh_poclip.'",
            file=sys.stderr,
        )
        sys.exit(2)

    _bootstrap()

    # Truyền nguyên argv cho module đích; sys.argv[0] = tên module để argparse hiển thị đúng
    sys.argv = [dotted] + rest

    # Bản phát hành đã biên dịch: runpy không chạy được tệp mã máy, nên nạp rồi gọi thẳng hàm chính của mô-đun
    spec = importlib.util.find_spec(dotted)
    if spec is not None and isinstance(spec.loader, importlib.machinery.ExtensionFileLoader):
        module = importlib.import_module(dotted)
        entry = getattr(module, "main", None) or getattr(module, "_main", None)
        if entry is None:
            sys.exit(f"Lỗi: '{dotted}' không chạy riêng được trên bản biên dịch.")
        sys.exit(entry(rest) if inspect.signature(entry).parameters else entry())

    runpy.run_module(dotted, run_name="__main__", alter_sys=True)


if __name__ == "__main__":
    main()
