"""Nội dung nằm trong _goi_kanban_boards_sync (bản biên dịch, chạy từ đây)."""
import sys

sys.path.insert(0, __import__('os').path.dirname(__import__('os').path.abspath(__file__)))
import _goi_kanban_boards_sync as _goi

if __name__ == "__main__":
    globals().update({k: v for k, v in vars(_goi).items() if not k.startswith("__")})
    raise SystemExit(main())
else:
    sys.modules[__name__] = _goi
