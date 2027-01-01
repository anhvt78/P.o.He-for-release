"""Tên cũ: cấu hình Codex đã ghi trên máy còn gọi ``python -m agent.transports.poh_tools_mcp_server``."""
from agent.transports.poh_tools_mcp_server import *  # noqa: F401,F403
from agent.transports.poh_tools_mcp_server import main

if __name__ == "__main__":
    raise SystemExit(main())
