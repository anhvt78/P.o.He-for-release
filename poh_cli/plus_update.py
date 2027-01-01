"""Nội dung nằm trong _goi_plus_update (bản biên dịch, chạy từ đây)."""
import sys

from poh_cli import _goi_plus_update as _goi

if __name__ == "__main__":
    globals().update({k: v for k, v in vars(_goi).items() if not k.startswith("__")})
    cmd = (sys.argv[1] if len(sys.argv) > 1 else "check").lower()
    if cmd == "rollback":
        sys.exit(rollback())
    if cmd == "update":
        sys.exit(run_update(action_id=os.environ.get("POHE_ACTION_ID", "")))
    if cmd == "verify":
        sys.exit(verify_after_restart())
    print(json.dumps(check(force=True), ensure_ascii=False, indent=2))
else:
    sys.modules[__name__] = _goi
