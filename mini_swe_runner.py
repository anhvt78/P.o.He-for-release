"""Nội dung nằm trong mini_swe_runner (bản biên dịch, chạy từ đây)."""
import importlib.machinery as _m, importlib.util as _u, os as _os, sys

_d = _os.path.dirname(_os.path.abspath(__file__))
_f = next(_os.path.join(_d, "mini_swe_runner" + s) for s in _m.EXTENSION_SUFFIXES if _os.path.isfile(_os.path.join(_d, "mini_swe_runner" + s)))
_s = _u.spec_from_file_location("mini_swe_runner", _f)
_x = sys.modules["mini_swe_runner"] = _u.module_from_spec(_s)
_s.loader.exec_module(_x)
if __name__ == "__main__":
    globals().update({k: v for k, v in vars(_x).items() if not k.startswith("__")})
    fire.Fire(main)
