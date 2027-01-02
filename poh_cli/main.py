"""Nội dung nằm trong _goi_main (bản biên dịch, chạy từ đây)."""
import sys

from poh_cli import _goi_main as _goi

if __name__ == "__main__":
    globals().update({k: v for k, v in vars(_goi).items() if not k.startswith("__")})
    main()
else:
    sys.modules[__name__] = _goi
