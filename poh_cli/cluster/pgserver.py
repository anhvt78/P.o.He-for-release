"""Nội dung nằm trong _goi_pgserver (bản biên dịch, chạy từ đây)."""
import sys

from poh_cli.cluster import _goi_pgserver as _goi

if __name__ == "__main__":
    globals().update({k: v for k, v in vars(_goi).items() if not k.startswith("__")})
    from . import home

    sys.exit(keep(Path(sys.argv[1]) if len(sys.argv) > 1 else home()))
else:
    sys.modules[__name__] = _goi
