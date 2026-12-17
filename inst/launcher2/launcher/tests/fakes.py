"""The fake rave for tests (pure Python, no Django), and page_messages()."""
import json
import os
import re
import shutil
import stat

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, "data")


class FakeRave:
    def __init__(self, tmp):
        self.dir = os.path.join(tmp, "fake-rave")
        os.makedirs(self.dir, exist_ok=True)
        self.path = os.path.join(tmp, "rave")
        self.trace = os.path.join(self.dir, "trace.txt")
        self.env = {"FAKE_RAVE_DIR": self.dir, "FAKE_RAVE_TRACE": self.trace}

    def _file(self, key, suffix):
        return os.path.join(self.dir, key + "." + suffix)

    def set(self, key, out=None, err=None, status=None):
        if out is not None:
            data = out if isinstance(out, bytes) else out.encode("utf-8")
            with open(self._file(key, "out"), "wb") as handle:
                handle.write(data)
        if err is not None:
            with open(self._file(key, "err"), "wb") as handle:
                handle.write(err.encode("utf-8"))
        if status is not None:
            with open(self._file(key, "status"), "w") as handle:
                handle.write(str(status))

    def out_text(self, key):
        with open(self._file(key, "out"), encoding="utf-8") as handle:
            return handle.read()

    def calls(self):
        if not os.path.exists(self.trace):
            return []
        with open(self.trace, encoding="utf-8") as handle:
            lines = handle.read().split("\n")
        if lines and lines[-1] == "":
            lines.pop()
        calls, current = [], []
        for line in lines:
            if line == "#end":
                calls.append(current)
                current = []
            else:
                current.append(line)
        return calls


def make_fake_rave(tmp):
    fake = FakeRave(tmp)
    shutil.copyfile(os.path.join(HERE, "fake_rave.sh"), fake.path)
    os.chmod(fake.path, 0o755)
    for name in os.listdir(DATA):
        if name.endswith(".out"):
            shutil.copyfile(os.path.join(DATA, name), os.path.join(fake.dir, name))
    return fake


def canned(key):
    with open(os.path.join(DATA, key + ".out"), encoding="utf-8") as handle:
        return json.loads(handle.read())


_MESSAGES = re.compile(r'<script id="launcher_messages" type="application/json">(.*?)</script>',
                       re.S)


def page_messages(response) -> list[dict]:
    """The toasts a page's own request brings: the [{level, text}] of its
    <script id="launcher_messages"> (none when the page has no such
    script)."""
    found = _MESSAGES.search(response.content.decode())
    return json.loads(found.group(1)) if found else []
