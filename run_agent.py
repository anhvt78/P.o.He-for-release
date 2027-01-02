"""Nội dung nằm trong run_agent (bản biên dịch, chạy từ đây)."""
import importlib.machinery as _m, importlib.util as _u, os as _os, sys

_d = _os.path.dirname(_os.path.abspath(__file__))
_f = next(_os.path.join(_d, "run_agent" + s) for s in _m.EXTENSION_SUFFIXES if _os.path.isfile(_os.path.join(_d, "run_agent" + s)))
_s = _u.spec_from_file_location("run_agent", _f)
_x = sys.modules["run_agent"] = _u.module_from_spec(_s)
_s.loader.exec_module(_x)
if __name__ == "__main__":
    globals().update({k: v for k, v in vars(_x).items() if not k.startswith("__")})
    from agent.legacy_cli import main as _legacy_cli_main

    raise SystemExit(_legacy_cli_main(run=main))
