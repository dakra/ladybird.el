"""The client that checks written in Python act as."""

import json
import os
import socket
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ladybird_protocol as proto  # noqa: E402


class Client:
    """A client of the server on the socket PATH, whose hello has FIELDS too."""

    def __init__(self, path, **fields):
        self.reader, self.messages, self.requests = proto.RecordReader(), [], 0
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.connect(path)
        self.socket.settimeout(0.05)
        self.send(type="hello", protocol=proto.PROTOCOL_VERSION, **fields)
        welcome = self.waits_for("welcome")
        self.features, self.views = welcome["features"], [view["view"] for view in welcome["views"]]

    def send(self, **message):
        self.socket.sendall(proto.encode_control(message))

    def hear(self):
        try:
            data = self.socket.recv(1 << 20)
        except TimeoutError:
            return
        assert data, "the server closed the connection"
        for kind, payload in self.reader.feed(data):
            if kind == proto.KIND_FRAME:
                header, _pixels = proto.FrameHeader.parse(payload)
                self.send(type="frame_ack", view=header.view, seq=header.seq)
            else:
                self.messages.append(json.loads(payload))

    def waits_for(self, kind, **fields):
        """Return the first message of KIND with FIELDS and forget it."""
        deadline = time.monotonic() + 15
        while True:
            for message in self.messages:
                if message["type"] == kind and all(message.get(name) == value for name, value in fields.items()):
                    self.messages.remove(message)
                    return message
            assert time.monotonic() < deadline, (kind, fields, self.messages[-5:])
            self.hear()

    def ask(self, kind, answer, **fields):
        self.requests += 1
        self.send(type=kind, request=self.requests, **fields)
        return self.waits_for(answer, request=self.requests)

    def value(self, source, view):
        return self.ask("eval", "eval_result", view=view, source=source)["value"]

    def open(self, url, **fields):
        view = self.ask("create_view", "view_created", url=url, width=300, height=200, dpr=1, **fields)["view"]
        self.waits_for("load_finished", view=view, url=url)
        return view
