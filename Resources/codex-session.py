#!/usr/bin/env python3
"""Attach Codex's TUI through a private, per-session configuration proxy.

Uses only the Python standard library. The private Unix socket carries the
app-server's WebSocket JSON-RPC protocol; no TCP port or new Codex daemon is created.
"""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import socket
import signal
import struct
import subprocess
import sys
import tempfile
import time
import threading
import uuid


class RPC:
    def __init__(self, path, initialize=True):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(45)
        self.sock.connect(str(path))
        self.buffer = bytearray()
        self.next_id = 0
        self.mask_frames = True
        self.write_lock = threading.Lock()
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall(("GET /rpc HTTP/1.1\r\nHost: localhost\r\n"
                           "Upgrade: websocket\r\nConnection: Upgrade\r\n"
                           "Sec-WebSocket-Version: 13\r\n"
                           f"Sec-WebSocket-Key: {key}\r\n\r\n").encode())
        while b"\r\n\r\n" not in self.buffer:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise RuntimeError("Codex closed the WebSocket handshake")
            self.buffer.extend(chunk)
            if len(self.buffer) > 65536:
                raise RuntimeError("Oversized WebSocket handshake")
        header, remainder = self.buffer.split(b"\r\n\r\n", 1)
        self.buffer = bytearray(remainder)
        lines = header.decode().split("\r\n")
        headers = dict(line.split(":", 1) for line in lines[1:])
        headers = {k.lower(): v.strip() for k, v in headers.items()}
        accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        if lines[0].split()[1] != "101" or headers.get("sec-websocket-accept") != accept:
            raise RuntimeError("Codex rejected the WebSocket handshake")
        if initialize:
            self.call("initialize", {"clientInfo": {"name": "nexus", "version": "1.0"},
                                     "capabilities": {"experimentalApi": True}})
            self.send({"method": "initialized"})

    @classmethod
    def accept(cls, sock):
        self = cls.__new__(cls)
        self.sock, self.buffer, self.next_id = sock, bytearray(), 0
        self.mask_frames, self.write_lock = False, threading.Lock()
        sock.settimeout(45)
        while b"\r\n\r\n" not in self.buffer:
            chunk = sock.recv(4096)
            if not chunk:
                raise RuntimeError("TUI disconnected during handshake")
            self.buffer.extend(chunk)
            if len(self.buffer) > 65536:
                raise RuntimeError("Oversized TUI handshake")
        header, remainder = self.buffer.split(b"\r\n\r\n", 1)
        self.buffer = bytearray(remainder)
        headers = {k.lower(): v.strip() for k, v in (line.split(":", 1) for line in header.decode().split("\r\n")[1:])}
        key = headers["sec-websocket-key"]
        accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        sock.sendall(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                      f"Sec-WebSocket-Accept: {accept}\r\n\r\n").encode())
        return self

    def read(self, count):
        while len(self.buffer) < count:
            chunk = self.sock.recv(max(4096, count - len(self.buffer)))
            if not chunk:
                raise RuntimeError("Codex connection closed")
            self.buffer.extend(chunk)
        result = bytes(self.buffer[:count])
        del self.buffer[:count]
        return result

    def frame(self, data, opcode=1):
        length = len(data)
        prefix = bytes([0x80 | opcode])
        flag = 0x80 if self.mask_frames else 0
        if length < 126:
            prefix += bytes([flag | length])
        elif length < 65536:
            prefix += bytes([flag | 126]) + struct.pack("!H", length)
        else:
            prefix += bytes([flag | 127]) + struct.pack("!Q", length)
        mask = os.urandom(4) if self.mask_frames else b""
        with self.write_lock:
            self.sock.sendall(prefix + mask + (bytes(v ^ mask[i % 4] for i, v in enumerate(data)) if mask else data))

    def send(self, value):
        self.frame(json.dumps(value).encode())

    def receive(self):
        chunks = bytearray()
        while True:
            first, second = self.read(2)
            size = second & 127
            if size == 126:
                size = struct.unpack("!H", self.read(2))[0]
            elif size == 127:
                size = struct.unpack("!Q", self.read(8))[0]
            if size + len(chunks) > 64 * 1024 * 1024:
                raise RuntimeError("Oversized Codex response")
            mask = self.read(4) if second & 128 else None
            data = self.read(size)
            if mask:
                data = bytes(v ^ mask[i % 4] for i, v in enumerate(data))
            opcode = first & 15
            if opcode == 8:
                raise RuntimeError("Codex closed the WebSocket")
            if opcode == 9:
                self.frame(data, 10)
                continue
            if opcode == 10:
                continue
            if opcode not in (0, 1):
                raise RuntimeError("Unexpected Codex WebSocket frame")
            chunks.extend(data)
            if first & 128:
                return json.loads(chunks)

    def call(self, method, params):
        self.next_id += 1
        request_id = self.next_id
        self.send({"id": request_id, "method": method, "params": params})
        deadline = time.monotonic() + 90
        while time.monotonic() < deadline:
            message = self.receive()
            if message.get("id") == request_id and "method" not in message:
                if "error" in message:
                    raise RuntimeError(message["error"].get("message", "Codex request failed"))
                return message["result"]
            if "id" in message and "method" in message:
                # This launcher cannot approve actions on behalf of the user.
                self.send({"id": message["id"], "error": {"code": -32601, "message": "Use the interactive client for this request"}})
        raise RuntimeError(f"Timed out waiting for {method}")

    def close(self):
        try:
            self.sock.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        self.sock.close()


def save_state(path, value):
    path = Path(path)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    temporary = path.with_name(path.name + "." + str(uuid.uuid4()))
    fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, "w") as stream:
            json.dump(value, stream)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        if temporary.exists():
            temporary.unlink()


def relay(client_socket, spec):
    """Keep the TUI's native creation/resume flow, adding only Nexus settings."""
    client = upstream = None
    pending, internal = set(), set()
    try:
        client = RPC.accept(client_socket)
        upstream = RPC(Path.home() / ".codex/app-server-control/app-server-control.sock", initialize=False)
        client.sock.settimeout(None)
        upstream.sock.settimeout(None)
        def from_server():
            try:
                while True:
                    message = upstream.receive()
                    response_id = message.get("id")
                    if response_id in internal:
                        internal.remove(response_id)
                        continue
                    if response_id in pending and "method" not in message:
                        pending.remove(response_id)
                        thread = message.get("result", {}).get("thread")
                        if thread:
                            save_state(spec["statePath"], {"sessionId": spec["sessionId"], "threadId": thread["id"]})
                            spec["threadId"] = thread["id"]
                            name_id = "nexus-name-" + str(uuid.uuid4())
                            internal.add(name_id)
                            upstream.send({"id": name_id, "method": "thread/name/set", "params": {"threadId": thread["id"], "name": spec["title"]}})
                    client.send(message)
            except (OSError, RuntimeError, ValueError):
                client.close()
        threading.Thread(target=from_server, daemon=True).start()
        while True:
            message = client.receive()
            if message.get("method") in ("thread/start", "thread/resume"):
                params = message.setdefault("params", {})
                if (message["method"] == "thread/resume" and spec.get("threadId")
                        and params.get("threadId", "").lower() != spec["threadId"].lower()):
                    client.send({"id": message["id"], "error": {"code": -32602,
                                 "message": "Open that conversation through its own Nexus agent to preserve its MCP identity."}})
                    continue
                config = dict(params.get("config") or {})
                config.update(spec["params"]["config"])
                params.update({key: value for key, value in spec["params"].items() if key != "config"})
                params["config"] = config
                pending.add(message["id"])
            upstream.send(message)
    except (OSError, RuntimeError, ValueError, KeyError) as error:
        if not isinstance(error, OSError):
            print(f"Nexus Codex connection: {error}", file=sys.stderr)
    finally:
        if client:
            client.close()
        if upstream:
            upstream.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("spec")
    args = parser.parse_args()
    spec = json.loads(Path(args.spec).read_text())
    try:
        subprocess.run([spec["codex"], "app-server", "daemon", "start"], check=True, stdout=subprocess.DEVNULL)
        state_path = Path(spec["statePath"])
        saved = json.loads(state_path.read_text()) if state_path.exists() else {}
        thread_id = saved.get("threadId") or spec.get("resumeID")
        if saved and saved.get("sessionId", "").lower() != spec["sessionId"].lower():
            raise RuntimeError("Saved thread belongs to a different Nexus session")
        spec["threadId"] = thread_id
        os.chdir(spec["params"]["cwd"])
        # Short, private directory keeps AF_UNIX paths below macOS's limit.
        with tempfile.TemporaryDirectory(prefix="nexus-codex-", dir="/private/tmp") as directory:
            path = Path(directory) / "rpc.sock"
            listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            listener.bind(str(path))
            listener.listen(4)
            def accept_clients():
                try:
                    while True:
                        connection, _ = listener.accept()
                        threading.Thread(target=relay, args=(connection, spec), daemon=True).start()
                except OSError:
                    pass
            threading.Thread(target=accept_clients, daemon=True).start()
            command = [spec["codex"], "--remote", "unix://" + str(path)]
            if thread_id:
                command += ["resume", thread_id]
            child = subprocess.Popen(command)
            signal.signal(signal.SIGINT, signal.SIG_IGN)
            def forward(signum, _frame):
                if child.poll() is None:
                    child.send_signal(signum)
            signal.signal(signal.SIGTERM, forward)
            signal.signal(signal.SIGHUP, forward)
            try:
                sys.exit(child.wait())
            finally:
                listener.close()
    except Exception as error:
        print(f"Nexus Codex startup failed: {error}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
