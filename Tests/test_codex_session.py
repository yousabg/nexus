"""Private proxy regression tests; no daemon, model, or user sessions needed."""
import importlib.util
import json
from pathlib import Path
import socket
import tempfile
import threading
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("codex_session", Path(__file__).parents[1] / "Resources/codex-session.py")
launcher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(launcher)


def endpoint(sock, masked):
    rpc = launcher.RPC.__new__(launcher.RPC)
    rpc.sock, rpc.buffer, rpc.next_id = sock, bytearray(), 0
    rpc.mask_frames, rpc.write_lock = masked, threading.Lock()
    sock.settimeout(3)
    return rpc


class ProxyTests(unittest.TestCase):
    def test_masked_large_frames_and_ping(self):
        a, b = socket.socketpair()
        sender, receiver = endpoint(a, True), endpoint(b, False)
        value = {"text": "hello 🌎" * 12000}
        def send():
            sender.frame(b"ping", 9)
            sender.send(value)
        worker = threading.Thread(target=send)
        worker.start()
        self.assertEqual(receiver.receive(), value)
        worker.join(3)
        sender.close()
        receiver.close()

    def test_start_resume_identity_and_approval_passthrough(self):
        for method in ("thread/start", "thread/resume"):
            with self.subTest(method=method), tempfile.TemporaryDirectory() as directory:
                a, b = socket.socketpair()
                c, d = socket.socketpair()
                tui, frontend = endpoint(a, True), endpoint(b, False)
                upstream, server = endpoint(c, True), endpoint(d, False)
                state = Path(directory) / "state.json"
                launch_spec = {"sessionId": "agent-A", "title": "Agent A", "statePath": str(state),
                               "params": {"cwd": "/project/A", "config": {"mcp_servers.nexus": {"args": ["--session", "agent-A"]}},
                                          "developerInstructions": "Identity A"}}
                with patch.object(launcher.RPC, "accept", return_value=frontend), patch.object(launcher, "RPC", side_effect=lambda *a, **k: upstream) as constructor:
                    constructor.accept.return_value = frontend
                    worker = threading.Thread(target=launcher.relay, args=(b, launch_spec))
                    worker.start()
                    tui.send({"id": 1, "method": method, "params": {"threadId": "old", "historyMode": "paginated", "config": {"other": True}}})
                    request = server.receive()
                    self.assertEqual(request["params"]["cwd"], "/project/A")
                    self.assertEqual(request["params"]["historyMode"], "paginated")
                    self.assertTrue(request["params"]["config"]["other"])
                    self.assertEqual(request["params"]["config"]["mcp_servers.nexus"]["args"][-1], "agent-A")
                    reply = {"id": 1, "result": {"thread": {"id": "thread-A"}}}
                    server.send(reply)
                    name = server.receive()
                    self.assertEqual(name["method"], "thread/name/set")
                    self.assertEqual(tui.receive(), reply)
                    server.send({"id": name["id"], "result": {}})
                    approval = {"id": "approval", "method": "item/commandExecution/requestApproval", "params": {"command": "example"}}
                    server.send(approval)
                    self.assertEqual(tui.receive(), approval)
                    answer = {"id": "approval", "result": {"decision": "decline"}}
                    tui.send(answer)
                    self.assertEqual(server.receive(), answer)
                    self.assertEqual(json.loads(state.read_text()), {"sessionId": "agent-A", "threadId": "thread-A"})
                    self.assertEqual(state.stat().st_mode & 0o777, 0o600)
                    tui.send({"id": 2, "method": "thread/resume", "params": {"threadId": "another-agent"}})
                    rejected = tui.receive()
                    self.assertEqual(rejected["id"], 2)
                    self.assertEqual(rejected["error"]["code"], -32602)
                    self.assertEqual(json.loads(state.read_text())["threadId"], "thread-A")
                    tui.close()
                    worker.join(3)
                    server.close()
                    self.assertFalse(worker.is_alive())


if __name__ == "__main__":
    unittest.main()
