"""Nội dung nằm trong _goi_windows_app (bản biên dịch, chạy từ đây)."""
import sys

from poh_cli import _goi_windows_app as _goi

if __name__ == "__main__":
    globals().update({k: v for k, v in vars(_goi).items() if not k.startswith("__")})
    sys.exit(main(sys.argv[1:]))
else:
    sys.modules[__name__] = _goi
