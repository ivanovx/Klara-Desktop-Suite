#!/usr/bin/env python3
"""Talks to the skal helper as Sora does."""
import os, signal, socket, struct, subprocess, sys, tempfile, time

SKAL = sys.argv[1]


class Peer:
    def __init__(self, *cmd, env=None):
        self.p = subprocess.Popen([SKAL, "--stdio", *cmd], stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0, env=env)
        self.r, self.out, self.frames = self.p.stdout, b"", []

    def send(self, t, data):
        self.p.stdin.write(t + struct.pack(">I", len(data)) + data)

    def size(self, c, r):
        self.send(b"r", struct.pack(">HH", c, r))

    def frame(self):
        def need(n):
            b = b""
            while len(b) < n:
                x = self.r.read(n - len(b))
                assert x, "skal ended early"
                b += x
            return b
        h = need(5)
        f = (h[:1], need(struct.unpack(">I", h[1:])[0]))
        if f[0] == b"d":
            self.out += f[1]
        return f

    def until(self, what):
        """Reads until the output has `what`, or until a frame of that type."""
        while True:
            t, data = self.frame()
            if isinstance(what, str):
                if what.encode() in self.out:
                    return
            elif t == what:
                return data


signal.alarm(60)
sh = ["/bin/sh", "-c"]

# Size, environment, exit status, last output.
p = Peer(*sh, 'stty size; echo "$TERM $COLORTERM"; tty >/dev/null && echo tty; exit 7')
p.size(101, 33)
assert p.until(b"h").startswith(b"/bin/sh")
assert int(p.until(b"p")) > 0
assert p.until(b"x") == b"\x07"
assert p.out == b"33 101\r\nxterm-256color truecolor\r\ntty\r\n", p.out
assert p.p.wait() == 7

# Typing, and a new size reaches the program.
p = Peer("/bin/sh", "-c", 'trap "stty size" WINCH; echo ready; while :; do read x && echo "got $x"; done')
p.size(80, 24)
p.until("ready")
p.send(b"d", "здравей\r".encode())
p.until("got здравей")
p.size(90, 30)
p.until("30 90")

# Sora goes away: so does the program.
p.p.stdin.close()
p.p.wait()

# Ctrl+C gets through while the output is flooding and nobody reads it.
p = Peer("/bin/sh", "-c", 'yes; echo stopped')
p.size(80, 24)
p.until("y\r\n")
time.sleep(0.2)
p.send(b"d", b"\x03")
assert p.until(b"x") == bytes([128 + signal.SIGINT])

# Hang-up reaches the program.
with tempfile.TemporaryDirectory() as d:
    p = Peer("/bin/sh", "-c", f'trap "touch {d}/hup; exit" HUP; echo ready; while :; do sleep 0.05; done')
    p.size(80, 24)
    p.until("ready")
    p.p.stdin.close()
    end = time.time() + 10
    while not os.path.exists(d + "/hup"):
        assert time.time() < end, "no SIGHUP"
        time.sleep(0.02)

    # As a command it connects to Sora's socket.
    s = socket.socket(socket.AF_UNIX)
    s.bind(d + "/sock")
    s.listen(1)
    q = subprocess.Popen([SKAL, "-e", "echo", "hi"], env={**os.environ, "SKAL_SOCK": d + "/sock"})
    c, _ = s.accept()
    c.sendall(b"r" + struct.pack(">IHH", 4, 80, 24))
    data = b""
    while x := c.recv(4096):
        data += x
    assert data.startswith(b"h\0\0\0\x07echo hi") and b"hi\r\n" in data and data.endswith(b"x\0\0\0\x01\0"), data
    assert q.wait() == 0

# A missing program says so.
p = Peer("/no/such/program")
p.size(80, 24)
p.until("No such file")
assert p.until(b"x") == b"\x7f"
assert subprocess.run([SKAL], env={"SKAL_SOCK": "/nowhere"}, capture_output=True).returncode == 1
print("ok")
