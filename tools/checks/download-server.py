"""HTTP server of the downloads and hints checks: the pages directory, and

  /file.txt?name=NAME   a small attachment named NAME, file.txt without one
  /slow.bin             4 MiB that come slowly and in ranges, so that a download of
                        them can be paused and resumed; its bytes are SLOW_DATA

Usage: python3 -I download-server.py PORT PAGES_DIRECTORY
       python3 -I download-server.py --slow-data   (writes SLOW_DATA to stdout)
"""

import functools
import http.server
import re
import sys
import time
import urllib.parse

SLOW_SIZE = 4 * 1024 * 1024
SLOW_DATA = (bytes(range(251)) * (SLOW_SIZE // 251 + 1))[:SLOW_SIZE]
CHUNK = 64 * 1024
DELAY = 0.05


class Handler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        path, _, query = self.path.partition("?")
        if path == "/file.txt":
            name = urllib.parse.parse_qs(query).get("name", ["file.txt"])[0]
            body = b"hello download\n"
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", f'attachment; filename="{name}"')
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif path == "/slow.bin":
            self.send_slow()
        else:
            super().do_GET()

    def send_slow(self):
        start, end = 0, SLOW_SIZE
        match = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        if match:
            start = int(match.group(1))
            if match.group(2):
                end = min(int(match.group(2)) + 1, SLOW_SIZE)
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{end - 1}/{SLOW_SIZE}")
        else:
            self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Disposition", 'attachment; filename="slow.bin"')
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("ETag", '"slow-1"')
        self.send_header("Last-Modified", "Mon, 14 Dec 2026 12:00:00 GMT")
        self.send_header("Content-Length", str(end - start))
        self.end_headers()
        try:
            for offset in range(start, end, CHUNK):
                self.wfile.write(SLOW_DATA[offset:min(offset + CHUNK, end)])
                self.wfile.flush()
                time.sleep(DELAY)
        except (BrokenPipeError, ConnectionResetError):
            pass


def main():
    if sys.argv[1:] == ["--slow-data"]:
        sys.stdout.buffer.write(SLOW_DATA)
        return
    port, directory = int(sys.argv[1]), sys.argv[2]
    server = http.server.ThreadingHTTPServer(("127.0.0.1", port), functools.partial(Handler, directory=directory))
    server.serve_forever()


if __name__ == "__main__":
    main()
