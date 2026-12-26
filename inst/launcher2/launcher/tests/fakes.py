"""The fake rave for tests (pure Python, no Django), a sample comment
(make_comment()), a link to a folder (link_folder()), and page_messages()."""
import base64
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
        self.path = os.path.join(tmp, "rave.py")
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
    shutil.copyfile(os.path.join(HERE, "fake_rave.py"), fake.path)
    os.chmod(fake.path, 0o755)
    for name in os.listdir(DATA):
        if name.endswith(".out"):
            shutil.copyfile(os.path.join(DATA, name), os.path.join(fake.dir, name))
    return fake


def link_folder(target, link):
    """Make the folder link `link` to `target` as any account can: a symbolic
    link, on Windows a junction (a symbolic link needs an administrator)."""
    if os.name == "nt":
        import _winapi
        _winapi.CreateJunction(str(target), str(link))
    else:
        os.symlink(target, link)


def canned(key):
    with open(os.path.join(DATA, key + ".out"), encoding="utf-8") as handle:
        return json.loads(handle.read())


_MESSAGES = re.compile(r'<script id="launcher_messages" type="application/json">(.*?)</script>',
                       re.S)


# A 1 x 1 PNG
TINY_PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJg"
    "gg==")
# shidashi's digest of the subject code DemoSubject, as the comments of a
# subject module carry it
DEMO_KEY = "4272015ad3d2004fb103052eb168fcda"
COMMENT_SESSION = "session-261222-103441-EST-S6BX"
COMMENT_ID = "comment-261222T113332-bksp"


def make_comment(root, session=COMMENT_SESSION, ident=COMMENT_ID,
                 text="This electrode (ch14) looks hot!", tags=(), module="power_explorer",
                 label="Power Explorer", author="alice", subject="DemoSubject", key=DEMO_KEY,
                 created="2026-12-22T11:33:32-05:00", settings=True, replies=(), meta=None):
    """A comment's folder as a RAVE module (shidashi) saves it, in
    <root>/<session>/<ident>: meta.json, context.md, screenshot.png, a
    figure, a table of 25 rows and, with `settings`, pipeline-settings.yaml;
    with `replies` ([{id, author, created_at, updated_at, text}]),
    replies.json as `rave comment reply` writes it. `meta` replaces keys of
    the record (None takes a key away). Gives the folder."""
    folder = os.path.join(str(root), session, ident)
    os.makedirs(os.path.join(folder, "figures"))
    os.makedirs(os.path.join(folder, "tables"))
    for name in ("screenshot.png", "figures/figure-01-power_explorer-brain_viewer.png"):
        with open(os.path.join(folder, name), "wb") as handle:
            handle.write(TINY_PNG)
    with open(os.path.join(folder, "tables", "table-01-electrodes.csv"), "w",
              encoding="utf-8") as handle:
        handle.write('"Electrode","Label"\n')
        for row in range(1, 26):
            handle.write(f'{row},"ch|{row}"\n')
    record = {
        "id": ident, "author": author, "created_at": created, "updated_at": created,
        "module_id": module, "session_token": "nd20mumsotzzvwhf", "digest": key,
        "state_content": subject if subject else {},
        "comment": text, "tags": list(tags),
        "developer_context": "- **Pipeline:** power_explorer",
        "selection_preview": "Brain Viewers Results Viewer",
        "context": {"module_id": module, "module_label": label,
                    "session_token": "nd20mumsotzzvwhf", "url_search": f"?module={module}",
                    "theme": "light", "card_title": "Brain Viewers"},
        "anchor": {"mode": "element", "css_selector": 'div[data-title="Brain Viewers"]'},
        "shiny_elements": {
            "inputs": [
                {"dom_id": "power_explorer-brain_viewers", "input_id": "brain_viewers",
                 "relation": "contains", "label": "Active tab of the 'Brain Viewers' card",
                 "value": "Results Viewer"},
                {"dom_id": "power_explorer-electrodes", "input_id": "electrode_text",
                 "relation": "contains", "label": "", "value": ["13-16", "24"]},
            ],
            "outputs": [
                {"dom_id": "power_explorer-brain_viewer", "output_id": "brain_viewer",
                 "relation": "contains", "label": "threeBrain::renderBrain({ <b>x</b> })",
                 "recalculating": False, "has_error": False},
                {"dom_id": "power_explorer-over_time", "output_id": "over_time",
                 "relation": "intersects", "label": "", "recalculating": False,
                 "has_error": True},
            ],
        },
        "inputs": {"electrode_text": "13-16,24"}, "extra_root_inputs": {}, "table_previews": [],
        "files": {"meta": "meta.json", "screenshot": "screenshot.png",
                  "figures": ["figures/figure-01-power_explorer-brain_viewer.png"],
                  "tables": ["tables/table-01-electrodes.csv"]},
    }
    if settings:
        saved = {"project_name": "demo", "subject_code": subject or "DemoSubject"}
        with open(os.path.join(folder, "pipeline-settings.yaml"), "w", encoding="utf-8") as handle:
            handle.write("".join(f"{name}: {value}\n" for name, value in saved.items()))
        record["files"]["pipeline_settings"] = "pipeline-settings.yaml"
        record["pipeline_name"] = module
        record["pipeline_settings"] = saved
    for name, value in (meta or {}).items():
        if value is None:
            record.pop(name, None)
        else:
            record[name] = value
    with open(os.path.join(folder, "meta.json"), "w", encoding="utf-8") as handle:
        json.dump(record, handle, indent=2)
    with open(os.path.join(folder, "context.md"), "w", encoding="utf-8") as handle:
        handle.write(f"---\nid: {ident}\n---\n\n# Comment\n")
    if replies:
        with open(os.path.join(folder, "replies.json"), "w", encoding="utf-8") as handle:
            json.dump({"replies": list(replies)}, handle, indent=2)
    return folder


def page_messages(response) -> list[dict]:
    """The toasts a page's own request brings: the [{level, text}] of its
    <script id="launcher_messages"> (none when the page has no such
    script)."""
    found = _MESSAGES.search(response.content.decode())
    return json.loads(found.group(1)) if found else []
