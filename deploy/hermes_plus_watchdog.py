#!/usr/bin/env python3
"""Tên CŨ của poh_watchdog.py (trước khi đổi tên sang PoHe). Các máy cài từ trước còn trỏ bộ hẹn giờ vào tệp này;
tệp chuyển nguyên tham số sang poh_watchdog.py, và đổi tên biến môi trường cũ trong bộ hẹn giờ sang tên mới — thiếu bước
này thì bộ canh không biết sổ dữ liệu và cổng ở đâu, tức là không canh gì mà vẫn báo «OK».
Có thể xoá sau khi mọi máy đã chạy lệnh đổi tên (poh-chuyen-ten.sh)."""
import os
import sys

OLD_ENV = {"HERMES_POCLIP_DB_PATH": "POH_POCLIP_DB_PATH", "HERMES_PLUS_PORT": "POH_PORT", "HERMES_PLUS_DATA_DIR": "POH_DATA_DIR"}

for _old, _new in OLD_ENV.items():
    if os.environ.get(_old) and not os.environ.get(_new):
        os.environ[_new] = os.environ[_old]

_target = os.path.join(os.path.dirname(os.path.abspath(__file__)), "poh_watchdog.py")
os.execv(sys.executable, [sys.executable, _target, *sys.argv[1:]])
