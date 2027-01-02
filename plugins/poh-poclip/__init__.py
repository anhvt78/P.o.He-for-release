"""Nội dung nằm trong _goi_chinh (bản biên dịch)."""
import sys

sys.modules.setdefault("poh_poclip", sys.modules[__name__])

from poh_poclip import _goi_chinh as _goi

globals().update({k: v for k, v in vars(_goi).items() if k in ("__all__", "__version__") or not k.startswith("__")})
