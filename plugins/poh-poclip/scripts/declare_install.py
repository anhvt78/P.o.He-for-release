#!/usr/bin/env python3
"""Khai trước một đợt cài tay (Chủ tịch đã cho cài) để hệ thống không báo động nhầm «mã phần mềm bị đổi mà không có phiếu duyệt».

Chạy TRƯỚC khi chép tệp. Gói cài là một thư mục xếp y như thư mục phần mềm (ví dụ <gói>/plugins/poh-poclip/app.py). Hệ thống chỉ bỏ qua tệp đổi ĐÚNG như gói
trong 24 giờ; tệp khác nội dung hoặc ngoài danh sách vẫn báo động. Chỉ người cài dùng, nhân viên AI bị chặn gọi lệnh này.

    python plugins/poh-poclip/scripts/declare_install.py --from <gói> --by "Kỹ thuật" --reason "Sửa lỗi …" [--delete plugins/…/cu.py] [--db <poclip.db>]

Bộ cập nhật và hai bộ cài (Linux, Windows) gọi cùng lệnh này khi người quản trị cho cập nhật cả bản phát hành:

    … declare_install.py --update-to 2026.12.29-3 --by "President, bấm nút «Cập nhật» trên trang" [--tree <cây mã của bản sắp chép vào>] [--back]
"""
from __future__ import annotations

import argparse
import importlib.util
import os
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT.parent.parent) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT.parent.parent))          # thư mục phần mềm: để nạp được phần lõi
if "poh_poclip" not in sys.modules:
    _spec = importlib.util.spec_from_file_location("poh_poclip", REPO_ROOT / "__init__.py", submodule_search_locations=[str(REPO_ROOT)])
    _module = importlib.util.module_from_spec(_spec)
    sys.modules["poh_poclip"] = _module
    _spec.loader.exec_module(_module)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Khai trước một đợt cài tay để hệ thống không báo động nhầm.")
    ap.add_argument("--from", dest="folder", help="Thư mục gói cài, xếp y như thư mục phần mềm")
    ap.add_argument("--delete", action="append", default=[], help="Tệp sẽ bị xoá (đường dẫn trong thư mục phần mềm); lặp lại được")
    ap.add_argument("--by", required=True, help="Ai cài")
    ap.add_argument("--reason", default="", help="Cài gì, một câu dễ hiểu (Chủ tịch sẽ đọc)")
    ap.add_argument("--update-to", dest="release", help="Cập nhật cả bản phát hành: số hiệu bản mới")
    ap.add_argument("--tree", help="Cây mã của bản phát hành sắp chép vào; bỏ trống khi bản mới đã nằm trong thư mục phần mềm")
    ap.add_argument("--root", help="Thư mục phần mềm đang chạy (mặc định: thư mục chứa lệnh này)")
    ap.add_argument("--back", action="store_true", help="Đang quay về bản cũ vì bản mới không chạy được")
    ap.add_argument("--db", help="Tệp poclip.db của công ty (mặc định: công ty đang chạy theo POHE_HOME)")
    a = ap.parse_args(argv)
    if os.environ.get("POHE_KANBAN_TASK") or os.environ.get("POH_KANBAN_TASK"):
        print("Lệnh này chỉ dành cho người cài phần mềm.", file=sys.stderr)
        return 2
    from poh_poclip.db.connection import target_for
    from poh_poclip.monitoring import code_integrity
    from poh_poclip.policies.tool_policy import _db_path

    db = a.db or _db_path()
    if not Path(db).is_file() and target_for(db) is None:    # đừng tạo một sổ trống ở chỗ sai (sổ trên PostgreSQL thì chỉ cần tệp chỉ đường)
        print(f"Không thấy sổ của công ty: {db}", file=sys.stderr)
        return 2
    for folder in filter(None, (a.folder, a.tree)):
        if not Path(folder).is_dir():
            print(f"Không thấy thư mục gói cài: {folder}", file=sys.stderr)
            return 2
    if a.release:
        rec = code_integrity.declare_update(db, a.by, a.release, tree=a.tree, root=a.root, back=a.back)
        print(f"Đã ghi nhận bản {a.release}: {len(rec['files'])} tệp mã đổi." if rec else "Không có tệp mã nào đổi so với lần kiểm trước, không cần ghi nhận.")
        return 0
    files: dict[str, str | None] = dict(code_integrity.package_files(a.folder)) if a.folder else {}
    files.update({d.replace("\\", "/").strip("/"): None for d in a.delete})
    try:
        rec = code_integrity.declare_install(db, files, a.by, a.reason)
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 2
    print(f"Đã khai đợt cài {rec['id']}: {len(files)} tệp, có hiệu lực {code_integrity.INSTALL_HOURS} giờ. Giờ hãy chép tệp.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
