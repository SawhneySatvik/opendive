"""Offline CLI smoke test. The only connected desktop is synthetic."""
import json
import os
from pathlib import Path
import select
import subprocess
import tempfile

with tempfile.TemporaryDirectory(dir=".build") as home:
    command = [".build/debug/opendive", "mcp"]
    env = dict(os.environ, OPENDIVE_HOME=str(Path(home).resolve()))
    assert subprocess.run(command, env=env, capture_output=True).returncode != 0
    with subprocess.Popen(command + ["--enable"], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0) as proc:
        def send(method, rid=None, **params):
            message = dict(jsonrpc="2.0", method=method, params=params)
            if rid is not None:
                message["id"] = rid
            proc.stdin.write((json.dumps(message) + "\n").encode())

        def read():
            assert select.select([proc.stdout], [], [], 5)[0], "MCP timeout"
            return json.loads(proc.stdout.readline())

        try:
            send("initialize", 1, protocolVersion="2025-11-25")
            assert read()["result"]["serverInfo"]["name"] == "opendive-practice"
            send("notifications/initialized")
            send("tools/list", 2)
            assert {t["name"] for t in read()["result"]["tools"]} == {"observe", "stop", "run_task"}
            send("tools/call", 3, name="run_task", arguments={"instruction": "Open Notes"})
            assert not read()["result"]["isError"]
            send("tools/call", 4, name="observe")
            assert "Frontmost app: Notes" in read()["result"]["content"][0]["text"]
            send("tools/call", 5, name="run_task", arguments={"instruction": "click Delete"})
            assert read()["result"]["isError"]
            send("tools/call", 6, name="run_task", arguments={"instruction": "Open Notes", "live": True})
            assert read()["error"]["code"] == -32602
            send("tools/call", 7, name="run_task", arguments={"instruction": "wait 8 seconds"})
            send("tools/call", 8, name="stop")
            replies = [read(), read()]
            assert any(r["id"] == 7 and r["result"]["isError"] for r in replies)
            print("MCP practice protocol passed")
        finally:
            proc.stdin.close()
            proc.wait(timeout=5)
