"""Tests of the Comments page: the index of comments (launcher/comments.py),
who sees which (launcher/auth.py), and the page with what it fetches and
posts (launcher/comment_views.py).

The comments are sample folders made by make_comment() in two scratch
folders that stand for the launcher's comments folder and for vanilla RAVE's.
alice is a person in the enabled group lab, bob one in no group, carol one in
lab too; their requests are signed in and come from 203.0.113.7. The test
client's own requests come from 127.0.0.1: the owner. `rave` is the stand-in
(fake_rave.py), the action runner keeps what it is given, and no thread
starts.
"""
import hashlib
import io
import json
import os
import re
import shutil
import tempfile
import time
import zipfile
from datetime import timedelta
from pathlib import Path
from unittest import mock

from django.contrib.auth import get_user_model
from django.contrib.auth.models import Group
from django.test import Client, TestCase, override_settings
from django.utils import timezone

from launcher import actions, comments
from launcher import poller as poller_module
from launcher.actions import ActionRunner, action_toast, new_action, run_action, set_runner
from launcher.auth import can_edit_comment, owner_user, owner_username, visible_comments
from launcher.dcf import LauncherSettings
from launcher.models import (
    Action, Comment, CommentArchive, CommentCopy, Fact, GroupSettings, Profile, Session,
    Toast, UserSettings,
)
from launcher.poller import set_poller, sweep
from launcher.rave import RaveCommand
from launcher.tests.fakes import (
    COMMENT_ID, COMMENT_SESSION, DEMO_KEY, canned, link_folder, make_comment, make_fake_rave,
    page_messages,
)
from launcher.tests.test_views import FakePoller, RecordingExecutor

User = get_user_model()

REMOTE = "203.0.113.7"
LAB = "/Applications/rave/profiles/lab.dcf"
S_ALICE = COMMENT_SESSION
S_OWNER = "session-261221-090000-EST-OWNR"
S_BOB = "session-261220-090000-EST-BOBB"
S_UNKNOWN = "session-261219-090000-EST-GONE"
C1 = COMMENT_ID
C2 = "comment-261222T103900-aaaa"
C3 = "comment-261221T100000-bbbb"
C4 = "comment-261220T100000-cccc"
V1 = "comment-261218T100000-vvvv"
# the key of another subject
OTHER_KEY = "0123456789abcdef0123456789abcdef"
NO_STATE_KEY = "db41907f4f43686fe19edc3d7eb61082"


def touch_later(path, seconds=5):
    """Move a file's modification time on, as a later write would."""
    stamp = os.stat(path).st_mtime + seconds
    os.utime(path, (stamp, stamp))


def rewrite_meta(folder, **changes):
    """Change keys of a comment's record, as a later save would."""
    path = os.path.join(folder, "meta.json")
    with open(path, encoding="utf-8") as handle:
        record = json.load(handle)
    record.update(changes)
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(record, handle)
    touch_later(path)


class CommentCase(TestCase):
    """Two scratch comment folders, the people, and alice's session (group
    lab, profile lab)."""

    def setUp(self):
        tmp = self.enterContext(tempfile.TemporaryDirectory(prefix="comments with space "))
        self.home = Path(tmp)
        self.data = self.home / "launcher data"
        self.data.mkdir()
        self.launcher = self.home / "comments"
        self.vanilla = self.home / "rave_data" / "comment_dir"
        self.launcher.mkdir()
        self.vanilla.mkdir(parents=True)
        self.enterContext(override_settings(
            DATA_DIR=self.data,
            COMMENT_DIRS={"launcher": self.launcher, "vanilla": self.vanilla}))
        self.owner = owner_user()
        self.alice = User.objects.create_user("alice", password="pw")
        self.bob = User.objects.create_user("bob", password="pw")
        self.carol = User.objects.create_user("carol", password="pw")
        self.lab = Group.objects.create(name="lab")
        GroupSettings.objects.create(group=self.lab, profile=LAB, enabled=True)
        self.alice.groups.add(self.lab)
        self.carol.groups.add(self.lab)
        Session.objects.create(id=S_ALICE, user=self.alice, group=self.lab, profile=LAB)
        # the rows whose settings could not be saved are the process's: none
        # from another test
        comments._settings_failed.clear()
        self.addCleanup(comments._settings_failed.clear)

    def row(self, ident=C1, source="launcher"):
        return Comment.objects.get(source=source, comment_id=ident)


MINE = "/Users/someone/Library/Application Support/RAVE/profiles/mine.dcf"
DEFAULT = "/Applications/rave/profiles/rave.dcf"


class IndexTests(CommentCase):
    def test_a_comment_keeps_the_profile_its_session_ran_with(self):
        make_comment(self.launcher)
        make_comment(self.launcher, session=S_OWNER, ident=C3)
        comments.scan()
        self.assertEqual(self.row(C1).profile, LAB)
        # a session the launcher never knew names none
        self.assertEqual(self.row(C3).profile, "")
        # kept: what the session says later is not taken
        Session.objects.filter(id=S_ALICE).update(profile=MINE)
        comments.scan()
        self.assertEqual(self.row(C1).profile, LAB)
        # a row without one (indexed before rows kept profiles) gets it at a
        # scan that finds nothing else new, and keeps it after the session
        Comment.objects.filter(comment_id=C1).update(profile="")
        comments.scan()
        self.assertEqual(self.row(C1).profile, MINE)
        Session.objects.filter(id=S_ALICE).delete()
        comments.scan()
        self.assertEqual(self.row(C1).profile, MINE)
        # a session found later gives its owner, group and profile at once
        Session.objects.create(id=S_OWNER, user=self.bob, profile=DEFAULT)
        comments.scan()
        self.assertEqual((self.row(C3).user, self.row(C3).profile), (self.bob, DEFAULT))

    def test_a_new_comment_gets_a_row_with_what_the_table_shows(self):
        make_comment(self.launcher, tags=["hot", "check"],
                     text="This electrode (ch14)\nlooks   hot!",
                     replies=[{"id": "reply-261222T140200-abcd", "author": "bob",
                               "created_at": "2026-12-22T14:02:00-05:00",
                               "updated_at": "2026-12-22T14:02:00-05:00", "text": "agreed"}])
        found = comments.scan()
        self.assertEqual((found["added"], found["changed"], found["removed"]), (1, 0, 0))
        self.assertEqual(found["skipped"], [])
        row = self.row()
        self.assertEqual(row.relpath, f"{S_ALICE}/{C1}")
        self.assertEqual((row.session_id, row.comment_id), (S_ALICE, C1))
        self.assertEqual((row.user, row.group), (self.alice, self.lab))
        self.assertEqual(row.author, "alice")
        self.assertEqual(row.created_at.isoformat(), "2026-12-22T16:33:32+00:00")
        self.assertEqual(row.updated_at, row.created_at)
        self.assertEqual(row.tag_list(), ["hot", "check"])
        self.assertEqual(row.tags_text, "\nhot\ncheck\n")
        self.assertEqual((row.subject, row.subject_key), ("DemoSubject", DEMO_KEY))
        self.assertEqual((row.module_id, row.module_label), ("power_explorer", "Power Explorer"))
        # one line, whatever the text's line breaks and spaces
        self.assertEqual(row.preview, "This electrode (ch14) looks hot!")
        self.assertEqual((row.figures, row.tables, row.replies), (1, 1, 1))
        self.assertTrue(row.has_settings)

    def test_a_long_text_is_cut_in_the_row(self):
        make_comment(self.launcher, text="word " * 200)
        comments.scan()
        self.assertEqual(len(self.row().preview), comments.PREVIEW_CHARS)

    def test_an_unchanged_comment_is_not_read_again(self):
        make_comment(self.launcher)
        comments.scan()
        with mock.patch.object(comments, "read_meta", wraps=comments.read_meta) as read:
            found = comments.scan()
        self.assertEqual(read.call_count, 0)
        self.assertEqual((found["added"], found["changed"], found["removed"]), (0, 0, 0))

    def test_a_changed_comment_is_read_again(self):
        folder = make_comment(self.launcher)
        comments.scan()
        first = self.row().pk
        rewrite_meta(folder, comment="Not hot after all.", tags=["checked"],
                     updated_at="2026-12-22T12:00:00-05:00")
        found = comments.scan()
        self.assertEqual((found["added"], found["changed"], found["removed"]), (0, 1, 0))
        row = self.row()
        # the same row: a person's archive mark stays on it
        self.assertEqual(row.pk, first)
        self.assertEqual(row.preview, "Not hot after all.")
        self.assertEqual(row.tag_list(), ["checked"])
        self.assertEqual(row.updated_at.isoformat(), "2026-12-22T17:00:00+00:00")

    def test_new_replies_change_the_count(self):
        folder = make_comment(self.launcher)
        comments.scan()
        self.assertEqual(self.row().replies, 0)
        with open(os.path.join(folder, "replies.json"), "w", encoding="utf-8") as handle:
            json.dump({"replies": [
                {"id": "reply-261222T140200-abcd", "author": "bob", "text": "one"},
                {"id": "reply-261222T140300-abce", "author": "alice", "text": "two"},
                {"author": "nobody", "text": "no id: not a reply"},
            ]}, handle)
        self.assertEqual(comments.scan()["changed"], 1)
        self.assertEqual(self.row().replies, 2)

    def test_a_removed_comment_loses_its_row_and_its_archive_marks(self):
        folder = make_comment(self.launcher)
        make_comment(self.launcher, ident=C2)
        comments.scan()
        CommentArchive.objects.create(user=self.alice, comment=self.row())
        shutil.rmtree(folder)
        found = comments.scan()
        self.assertEqual(found["removed"], 1)
        self.assertEqual(list(Comment.objects.values_list("comment_id", flat=True)), [C2])
        self.assertEqual(CommentArchive.objects.count(), 0)

    def test_owner_and_group_stay_after_the_session_row_is_gone(self):
        folder = make_comment(self.launcher)
        comments.scan()
        Session.objects.all().delete()
        rewrite_meta(folder, comment="changed after the session was deleted")
        comments.scan()
        row = self.row()
        self.assertEqual((row.user, row.group), (self.alice, self.lab))

    def test_a_comment_of_an_unknown_session_has_no_owner_until_the_session_is_known(self):
        make_comment(self.launcher, session=S_UNKNOWN, ident=C4)
        comments.scan()
        row = self.row(C4)
        self.assertIsNone(row.user)
        self.assertIsNone(row.group)
        Session.objects.create(id=S_UNKNOWN, user=self.bob)
        comments.scan()
        row = self.row(C4)
        self.assertEqual(row.user, self.bob)
        self.assertIsNone(row.group)

    def test_rows_stay_when_a_folder_cannot_be_reached(self):
        make_comment(self.launcher)
        make_comment(self.vanilla, session=S_OWNER, ident=C3)
        comments.scan()
        CommentArchive.objects.create(user=self.alice, comment=self.row())
        moved = self.home / "unplugged"
        os.rename(self.launcher, moved)
        found = comments.scan()
        self.assertEqual(found["skipped"], ["launcher"])
        self.assertEqual(found["removed"], 0)
        self.assertEqual(Comment.objects.count(), 2)
        self.assertEqual(CommentArchive.objects.count(), 1)
        # back again: nothing to do
        os.rename(moved, self.launcher)
        found = comments.scan()
        self.assertEqual((found["added"], found["changed"], found["removed"], found["skipped"]),
                         (0, 0, 0, []))

    def test_vanilla_comments_belong_to_the_owner(self):
        # the same session id as alice's: the vanilla folder is another place
        make_comment(self.vanilla, ident=C3, author="someone")
        comments.scan()
        row = self.row(C3, source="vanilla")
        self.assertEqual(row.user, self.owner)
        self.assertIsNone(row.group)
        self.assertEqual(row.author, "someone")

    def test_a_record_that_cannot_be_read_is_left_for_the_next_scan(self):
        folder = make_comment(self.launcher)
        path = os.path.join(folder, "meta.json")
        with open(path, encoding="utf-8") as handle:
            whole = handle.read()
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(whole[: len(whole) // 2])
        found = comments.scan()
        self.assertEqual(found["added"], 0)
        self.assertEqual(Comment.objects.count(), 0)
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(whole)
        self.assertEqual(comments.scan()["added"], 1)
        # a row whose record breaks later stays as it was
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("{")
        touch_later(path)
        found = comments.scan()
        self.assertEqual((found["changed"], found["removed"]), (0, 0))
        self.assertEqual(self.row().preview, "This electrode (ch14) looks hot!")

    def test_folders_that_are_not_comments_are_skipped(self):
        make_comment(self.launcher)
        session = self.launcher / S_ALICE
        (session / "tags.json").write_text('{"tags": ["hot"]}')
        (session / "comment-notes").mkdir()
        (session / "comment-261222T113334-ABCD").mkdir()
        (session / "comment-261222T113333-zzzz").mkdir()  # no meta.json yet
        (self.launcher / ".DS_Store").write_text("")
        (self.launcher / ".hidden").mkdir()
        self.assertEqual(comments.scan()["added"], 1)
        self.assertEqual(Comment.objects.count(), 1)

    def test_only_a_subject_modules_comment_has_a_subject(self):
        make_comment(self.launcher, ident=C1)
        # made before a subject was loaded: shidashi's key of no state
        make_comment(self.launcher, ident=C2, key=NO_STATE_KEY, subject="")
        # a group module: every comment, whatever the subject
        make_comment(self.launcher, ident=C3, key="*", subject="",
                     meta={"state_content": None}, module="project_overview",
                     label="Project Overview")
        # an older shidashi: no state_content, the code is in the saved settings
        make_comment(self.launcher, ident=C4, meta={"state_content": None})
        comments.scan()
        self.assertEqual((self.row(C1).subject, self.row(C1).subject_key), ("DemoSubject", DEMO_KEY))
        self.assertEqual((self.row(C2).subject, self.row(C2).subject_key), ("", ""))
        self.assertEqual((self.row(C3).subject, self.row(C3).subject_key), ("", ""))
        self.assertEqual((self.row(C4).subject, self.row(C4).subject_key), ("DemoSubject", DEMO_KEY))

    def test_a_comment_without_settings_or_module_cannot_be_reproduced(self):
        make_comment(self.launcher, ident=C1, settings=False)
        make_comment(self.launcher, ident=C2, module="", meta={"context": {}})
        make_comment(self.launcher, ident=C3)
        comments.scan()
        self.assertFalse(self.row(C1).has_settings)
        self.assertFalse(self.row(C2).has_settings)
        self.assertTrue(self.row(C3).has_settings)

    def test_a_time_that_cannot_be_read_comes_from_the_id(self):
        make_comment(self.launcher, meta={"created_at": "yesterday", "updated_at": None})
        comments.scan()
        row = self.row()
        # comment-261222T113332: 2026-12-22 11:33:32 on this Mac's clock
        local = timezone.localtime(row.created_at)
        self.assertEqual(local.strftime("%Y-%m-%d %H:%M:%S"), "2026-12-22 11:33:32")
        self.assertEqual(row.updated_at, row.created_at)

    def test_a_record_without_any_readable_time_takes_its_files(self):
        # neither the record nor the id names a time
        odd = "comment-000000T000000-aaaa"
        folder = make_comment(self.launcher, ident=odd,
                              meta={"created_at": "not a time", "updated_at": None})
        make_comment(self.launcher)
        self.assertEqual(comments.scan()["added"], 2)
        written = os.stat(os.path.join(folder, "meta.json")).st_mtime
        self.assertAlmostEqual(self.row(odd).created_at.timestamp(), written, delta=2)

    def test_a_time_out_of_range_is_not_a_time(self):
        # times that cannot be written in UTC: the id's time stands in
        for index, text in enumerate(("0001-01-01T00:00:00+14:00", "9999-12-31T23:59:59-12:00")):
            make_comment(self.launcher, ident=f"comment-261222T10390{index}-aaaa",
                         meta={"created_at": text, "updated_at": text})
        self.assertEqual(comments.scan()["added"], 2)
        row = self.row("comment-261222T103901-aaaa")
        local = timezone.localtime(row.created_at)
        self.assertEqual(local.strftime("%Y-%m-%d %H:%M:%S"), "2026-12-22 10:39:01")
        self.assertEqual(row.updated_at, row.created_at)

    def test_a_comment_that_cannot_be_indexed_does_not_stop_the_scan(self):
        make_comment(self.launcher)
        make_comment(self.launcher, ident=C2)
        real = comments.row_values

        def values(folder, meta, replies):
            if Path(folder).name == C2:
                raise RuntimeError("an odd record")
            return real(folder, meta, replies)

        with mock.patch.object(comments, "row_values", values), \
                self.assertLogs("launcher.comments", "WARNING") as logged:
            summary = comments.scan()
        self.assertEqual(summary["added"], 1)
        self.assertIn(C2, "".join(logged.output))
        self.assertEqual(list(Comment.objects.values_list("comment_id", flat=True)), [C1])
        # it is tried again at the next scan
        self.assertEqual(comments.scan()["added"], 1)
        # and one row read again (after an edit) stays as it was
        row = self.row(C1)
        rewrite_meta(os.path.join(self.launcher, S_ALICE, C1), comment="new text")
        with mock.patch.object(comments, "row_values", side_effect=RuntimeError("odd")), \
                self.assertLogs("launcher.comments", "WARNING"):
            self.assertEqual(comments.index_one(row).preview, "This electrode (ch14) looks hot!")

    def test_the_time_of_the_last_scan_is_kept(self):
        self.assertIsNone(comments.last_scan())
        before = timezone.now()
        comments.scan()
        self.assertGreaterEqual(comments.last_scan(), before - timedelta(seconds=1))
        self.assertLessEqual(comments.last_scan(), timezone.now())

    def test_one_row_is_read_again_after_a_change(self):
        folder = make_comment(self.launcher)
        comments.scan()
        row = self.row()
        rewrite_meta(folder, comment="Edited.")
        self.assertEqual(comments.index_one(row).preview, "Edited.")
        shutil.rmtree(folder)
        self.assertIsNone(comments.index_one(self.row()))
        self.assertEqual(Comment.objects.count(), 0)

    def test_a_comments_folder_is_built_from_checked_names_only(self):
        make_comment(self.launcher)
        comments.scan()
        row = self.row()
        self.assertEqual(comments.folder_of(row), self.launcher / S_ALICE / C1)
        for field, value in (("comment_id", "../../etc"), ("session_id", ".."),
                             ("session_id", "a/b"), ("source", "elsewhere")):
            with self.subTest(field=field):
                broken = self.row()
                setattr(broken, field, value)
                self.assertIsNone(comments.folder_of(broken))

    def test_linked_comment_and_session_folders_are_ignored(self):
        outside = self.home / "outside"
        outside.mkdir()
        target = make_comment(outside, session=S_ALICE, ident=C2)
        os.makedirs(self.launcher / S_ALICE, exist_ok=True)
        link_folder(target, self.launcher / S_ALICE / C2)
        link_folder(outside / S_ALICE, self.launcher / S_BOB)
        self.assertEqual(comments.scan()["added"], 0)
        self.assertEqual(Comment.objects.count(), 0)
        fake_row = Comment(source="launcher", relpath=f"{S_ALICE}/{C2}",
                           session_id=S_ALICE, comment_id=C2)
        self.assertIsNone(comments.folder_of(fake_row))
        fake_session_row = Comment(source="launcher", relpath=f"{S_BOB}/{C2}",
                                   session_id=S_BOB, comment_id=C2)
        self.assertIsNone(comments.folder_of(fake_session_row))

    def test_deleting_meta_json_removes_the_row_on_scan_and_index_one(self):
        folder1 = make_comment(self.launcher, ident=C1)
        folder2 = make_comment(self.launcher, ident=C2)
        comments.scan()
        os.unlink(os.path.join(folder1, "meta.json"))
        self.assertEqual(comments.scan()["removed"], 1)
        self.assertFalse(Comment.objects.filter(comment_id=C1).exists())
        os.unlink(os.path.join(folder2, "meta.json"))
        self.assertIsNone(comments.index_one(self.row(C2)))
        self.assertFalse(Comment.objects.filter(comment_id=C2).exists())

    def test_row_counts_only_valid_figures_and_tables_inside_the_folder(self):
        folder = make_comment(self.launcher)
        (Path(folder) / "figures" / "vector.svg").write_text("<svg></svg>")
        rewrite_meta(folder, files={
            "screenshot": "screenshot.png",
            "figures": [
                "figures/figure-01-power_explorer-brain_viewer.png",
                "figures/vector.svg",
                "figures/missing.png",
                "../escape.png",
            ],
            "tables": ["tables/table-01-electrodes.csv", "/etc/hosts"],
        })
        comments.scan()
        row = self.row()
        self.assertEqual((row.figures, row.tables), (1, 1))

    def test_index_one_does_not_overwrite_owner_or_reinsert_deleted_row(self):
        folder = make_comment(self.launcher, session=S_UNKNOWN, ident=C4)
        comments.scan()
        stale = self.row(C4)
        self.assertIsNone(stale.user_id)
        # another scan adopted the orphan after its session became known
        Session.objects.create(id=S_UNKNOWN, user=self.bob)
        comments.scan()
        rewrite_meta(folder, comment="edited")
        refreshed = comments.index_one(stale)
        self.assertEqual(refreshed.user, self.bob)
        self.assertEqual(refreshed.preview, "edited")
        # deleting the row concurrently must not be undone by index_one()
        Comment.objects.filter(pk=refreshed.pk).delete()
        self.assertIsNone(comments.index_one(refreshed))
        self.assertFalse(Comment.objects.filter(pk=refreshed.pk).exists())


class AccessTests(CommentCase):
    def setUp(self):
        super().setUp()
        Session.objects.create(id=S_OWNER, user=self.owner)
        Session.objects.create(id=S_BOB, user=self.bob)
        make_comment(self.launcher, ident=C1)
        make_comment(self.launcher, session=S_UNKNOWN, ident=C2)
        make_comment(self.launcher, session=S_OWNER, ident=C3)
        make_comment(self.launcher, session=S_BOB, ident=C4)
        make_comment(self.vanilla, session=S_OWNER, ident=V1)
        comments.scan()

    def seen(self, user):
        return sorted((row.source, row.comment_id) for row in visible_comments(user))

    def test_the_owner_sees_every_comment(self):
        self.assertEqual(self.seen(self.owner), sorted(
            [("launcher", C1), ("launcher", C2), ("launcher", C3), ("launcher", C4),
             ("vanilla", V1)]))

    def test_another_superuser_sees_the_launchers_comments_but_not_vanilla_ones(self):
        root = User.objects.create_superuser("root2", password="pw")
        self.assertEqual(self.seen(root), sorted(
            [("launcher", C1), ("launcher", C2), ("launcher", C3), ("launcher", C4)]))

    def test_a_person_sees_their_own_sessions_comments_and_their_groups(self):
        # alice: her session's; carol: lab's, the group of alice's session
        self.assertEqual(self.seen(self.alice), [("launcher", C1)])
        self.assertEqual(self.seen(self.carol), [("launcher", C1)])
        # bob is in no group: his own session's only
        self.assertEqual(self.seen(self.bob), [("launcher", C4)])

    def test_a_disabled_group_or_a_member_who_left_shows_nothing(self):
        GroupSettings.objects.filter(group=self.lab).update(enabled=False)
        self.assertEqual(self.seen(self.carol), [])
        self.assertEqual(self.seen(self.alice), [("launcher", C1)])
        GroupSettings.objects.filter(group=self.lab).update(enabled=True)
        self.carol.groups.remove(self.lab)
        self.assertEqual(self.seen(self.carol), [])

    def test_nobody_signed_in_sees_nothing(self):
        from django.contrib.auth.models import AnonymousUser
        self.assertEqual(self.seen(AnonymousUser()), [])

    def test_only_the_sessions_owner_and_the_launchers_owner_edit_a_comment(self):
        row = self.row(C1)
        self.assertTrue(can_edit_comment(self.alice, row))
        self.assertFalse(can_edit_comment(self.carol, row))
        self.assertFalse(can_edit_comment(self.bob, row))
        self.assertTrue(can_edit_comment(self.owner, row))
        # another administrator sees the comment, and may not change it
        root = User.objects.create_superuser("root2", password="pw")
        self.assertFalse(can_edit_comment(root, row))
        self.assertFalse(can_edit_comment(root, self.row(C2)))
        # a comment of a session the launcher never knew has no owner
        unknown = self.row(C2)
        self.assertFalse(can_edit_comment(self.alice, unknown))
        self.assertTrue(can_edit_comment(self.owner, unknown))


class PageCase(CommentCase):
    """Five comments: C1 and C2 of alice's session (group lab), C3 of the
    owner's (a group module, no settings), C4 of bob's, V1 of vanilla RAVE."""

    def setUp(self):
        super().setUp()
        self.fake = make_fake_rave(str(self.home))
        self.enterContext(mock.patch.dict(os.environ, self.fake.env))
        self.enterContext(override_settings(RAVE_COMMAND=self.fake.path))
        self.addCleanup(set_poller, poller_module._poller)
        self.addCleanup(set_runner, actions._runner)
        set_poller(FakePoller())
        self.executor = RecordingExecutor()
        set_runner(ActionRunner(executor=self.executor, on_done=lambda action: None))
        for position, item in enumerate(canned("profile-list")):
            Profile.objects.create(position=position, **item)
        Session.objects.create(id=S_OWNER, user=self.owner)
        Session.objects.create(id=S_BOB, user=self.bob)
        self.f1 = make_comment(self.launcher, ident=C1, tags=["hot", "check"],
                               created="2026-12-22T11:33:32-05:00")
        self.f2 = make_comment(self.launcher, ident=C2, tags=["hot"], subject="Other",
                               key=OTHER_KEY, created="2026-12-22T10:39:00-05:00",
                               text="Baseline window is too wide.")
        self.f3 = make_comment(self.launcher, session=S_OWNER, ident=C3, key="*", subject="",
                               module="project_overview", label="Project Overview",
                               author=owner_username(), settings=False, text="test",
                               created="2026-12-21T10:00:00-05:00",
                               meta={"state_content": None})
        self.f4 = make_comment(self.launcher, session=S_BOB, ident=C4, author="bob",
                               tags=["Hot"], created="2026-12-20T10:00:00-05:00")
        self.v1 = make_comment(self.vanilla, session=S_OWNER, ident=V1, author="someone",
                               created="2026-12-18T10:00:00-05:00")
        comments.scan()

    def remote(self, user):
        """A client signed in as `user` from another computer."""
        client = Client(REMOTE_ADDR=REMOTE)
        client.force_login(user)
        return client

    def pk(self, ident, source="launcher"):
        return self.row(ident, source).pk

    def shown(self, response):
        """The comment ids of the rows of a table answer or of the page, in
        order."""
        text = response.json()["html"] if response["Content-Type"].startswith(
            "application/json") else response.content.decode()
        ids = [int(pk) for pk in re.findall(r'<tr data-launcher-comment="(\d+)"', text)]
        names = dict(Comment.objects.values_list("pk", "comment_id"))
        return [names[pk] for pk in ids]

    def table(self, client=None, **query):
        return (client or self.client).get("/comments/table/", query)

    def words(self, response):
        """The words of the Action a 202 answer names."""
        return json.loads(Action.objects.get(pk=response.json()["action"]).words)

    def input_of(self, key):
        """What the --input file of the last `rave <key>` held."""
        with open(os.path.join(self.fake.dir, key + ".input"), encoding="utf-8") as handle:
            return json.load(handle)


class TableTests(PageCase):
    def test_comments_is_a_page_between_apps_and_configuration(self):
        response = self.client.get("/comments/")
        self.assertEqual(response.status_code, 200)
        text = response.content.decode()
        nav = re.search(r'<nav class="shidashi-header.*?</nav>', text, re.S).group(0)
        links = re.findall(r'<a href="(/[a-z-]+/)" class="nav-link', nav)
        self.assertEqual(links, ["/apps/", "/comments/", "/configuration/", "/tools/", "/about/"])
        self.assertRegex(nav, r'<a href="/comments/" class="nav-link active"')
        # the same links on another page
        self.assertContains(self.client.get("/apps/"), 'href="/comments/"')

    def test_the_owner_sees_every_comment_newest_first(self):
        response = self.client.get("/comments/")
        self.assertEqual(self.shown(response), [C1, C2, C3, C4, V1])
        text = response.content.decode()
        for column in ("Author", "Date Time", "Tags", "Subject", "Module", "Comment"):
            self.assertRegex(text, rf"<th[^>]*>{column}</th>")
        self.assertRegex(text, r'<div id="launcher_comments_table">\s*<table class="[^"]*launcher-comments')
        first = re.search(r'<tr data-launcher-comment="%d".*?</tr>' % self.pk(C1), text, re.S).group(0)
        self.assertIn('<td class="launcher-fit launcher-comment-author">alice</td>', first)
        local = timezone.localtime(self.row(C1).created_at).strftime("%Y-%m-%d %H:%M")
        self.assertIn(f'<td class="launcher-fit launcher-comment-time">{local}</td>', first)
        self.assertIn('<span class="badge text-bg-secondary">hot</span>', first)
        self.assertIn('<span class="badge text-bg-secondary">check</span>', first)
        self.assertIn('<td class="launcher-comment-subject">DemoSubject</td>', first)
        self.assertIn('<td class="launcher-comment-module">Power Explorer</td>', first)
        self.assertIn("This electrode (ch14) looks hot!</td>", first)
        # a group module's comment has no subject; a vanilla one is marked
        third = re.search(r'<tr data-launcher-comment="%d".*?</tr>' % self.pk(C3), text, re.S).group(0)
        self.assertIn('<td class="launcher-comment-subject"></td>', third)
        self.assertIn('<td class="launcher-comment-module">Project Overview</td>', third)
        last = re.search(r'<tr data-launcher-comment="%d".*?</tr>' % self.pk(V1, "vanilla"), text,
                         re.S).group(0)
        self.assertIn(">vanilla</span>", last)
        self.assertNotIn(">vanilla</span>", first)
        self.assertContains(response, "5 comments, 25 per page")
        self.assertRegex(text, r"Last updated <span data-launcher-comments-updated>\d\d:\d\d:\d\d</span>")
        # the filters offer the tags and subjects of the comments shown
        for tag in ("check", "hot", "Hot"):
            self.assertIn(f'<input type="checkbox" class="form-check-input" name="tag" value="{tag}">',
                          text)
        self.assertIn(f'<option value="{DEMO_KEY}">DemoSubject</option>', text)
        self.assertIn(f'<option value="{OTHER_KEY}">Other</option>', text)

    def test_each_person_sees_only_their_comments(self):
        self.assertEqual(self.shown(self.remote(self.alice).get("/comments/")), [C1, C2])
        self.assertEqual(self.shown(self.table(self.remote(self.carol))), [C1, C2])
        response = self.table(self.remote(self.bob))
        self.assertEqual(self.shown(response), [C4])
        # and the filters offer nothing of the others' comments
        self.assertEqual(response.json()["tags"], ["Hot"])
        self.assertEqual(response.json()["subjects"], [{"key": DEMO_KEY, "label": "DemoSubject"}])
        # nobody signed in: the sign-in page
        anonymous = Client(REMOTE_ADDR=REMOTE).get("/comments/table/")
        self.assertEqual(anonymous.status_code, 302)

    def test_the_page_says_when_there_are_no_comments(self):
        dave = User.objects.create_user("dave", password="pw")
        response = self.remote(dave).get("/comments/")
        self.assertContains(response, "No comments yet.")
        self.assertContains(response, "No comment has a tag yet.")
        response = self.table(self.remote(dave), tag="hot")
        self.assertIn("No comment matches these filters.", response.json()["html"])

    def test_the_date_filters_take_whole_days(self):
        self.assertEqual(self.shown(self.table(**{"from": "2026-12-21"})), [C1, C2, C3])
        self.assertEqual(self.shown(self.table(to="2026-12-20")), [C4, V1])
        self.assertEqual(self.shown(self.table(**{"from": "2026-12-20", "to": "2026-12-21"})),
                         [C3, C4])
        self.assertEqual(self.shown(self.table(**{"from": "2026-12-23"})), [])

    def test_the_first_and_the_last_day_there_is_take_every_comment(self):
        everything = [C1, C2, C3, C4, V1]
        self.assertEqual(self.shown(self.table(to="9999-12-31")), everything)
        self.assertEqual(self.shown(self.table(**{"from": "0001-01-01"})), everything)
        self.assertEqual(self.shown(self.table(**{"from": "9999-12-31"})), [])
        self.assertEqual(self.shown(self.table(to="0001-01-01")), [])
        # east of Greenwich the first day starts before any time there is,
        # west of it the last day ends after
        for zone in ("Pacific/Kiritimati", "Pacific/Pago_Pago"):
            with override_settings(TIME_ZONE=zone):
                self.assertEqual(self.shown(self.table(**{"from": "0001-01-01",
                                                          "to": "9999-12-31"})), everything)

    def test_the_tags_filter_wants_every_ticked_tag(self):
        self.assertEqual(self.shown(self.table(tag="hot")), [C1, C2])
        self.assertEqual(self.shown(self.table(tag=["hot", "check"])), [C1])
        # a tag is told from the same word in other letters, and from a part of it
        self.assertEqual(self.shown(self.table(tag="Hot")), [C4])
        self.assertEqual(self.shown(self.table(tag="ho")), [])
        self.assertEqual(self.shown(self.table(tag=["hot", "cold"])), [])

    def test_the_subject_filter_goes_by_the_subject_key(self):
        self.assertEqual(self.shown(self.table(subject=DEMO_KEY)), [C1, C4, V1])
        self.assertEqual(self.shown(self.table(subject=OTHER_KEY)), [C2])
        self.assertEqual(self.shown(self.table(subject=DEMO_KEY, tag="hot")), [C1])

    def test_a_filter_that_cannot_be_read_is_refused(self):
        for query, text in (({"from": "yesterday"}, "A date must be a day, as 2026-12-22."),
                            ({"to": "2026-13-45"}, "A date must be a day, as 2026-12-22."),
                            ({"subject": "DemoSubject"}, "Choose a subject from the list."),
                            ({"page": "two"}, "The page must be a number."),
                            ({"tag": [f"t{i}" for i in range(51)]}, "Choose at most 50 tags.")):
            with self.subTest(query=query):
                response = self.table(**query)
                self.assertEqual(response.status_code, 400)
                self.assertEqual(response.json()["error"], text)

    def test_admin_lists_comments_and_archives_read_only(self):
        for model in ("comment", "commentarchive"):
            self.assertEqual(self.client.get(f"/admin/launcher/{model}/").status_code, 200)
            self.assertEqual(self.client.get(f"/admin/launcher/{model}/add/").status_code, 403)

    def test_the_table_comes_in_pages_of_25(self):
        Session.objects.create(id="session-261201-090000-EST-MANY", user=self.alice)
        for number in range(30):
            make_comment(self.launcher, session="session-261201-090000-EST-MANY",
                         ident=f"comment-261201T10{number:02d}00-p{number:03d}",
                         created=f"2026-12-01T10:{number:02d}:00-05:00", author="alice")
        comments.scan()
        alice = self.remote(self.alice)
        first = self.table(alice)
        self.assertEqual(first.json()["count"], 32)
        self.assertEqual(len(self.shown(first)), 25)
        self.assertEqual(self.shown(first)[:2], [C1, C2])
        self.assertIn("32 comments, 25 per page", first.json()["html"])
        self.assertIn('data-launcher-comments-goto="2"', first.json()["html"])
        second = self.table(alice, page="2")
        self.assertEqual(len(self.shown(second)), 7)
        self.assertEqual(second.json()["page"], 2)
        self.assertEqual(self.shown(second)[-1], "comment-261201T100000-p000")
        # a page after the last one is the last one
        self.assertEqual(self.table(alice, page="9").json()["page"], 2)
        # one page: no page links
        self.assertNotIn("data-launcher-comments-goto", self.table(self.remote(self.bob)).json()["html"])

    def test_update_reads_the_folders_and_draws_the_table_again(self):
        new = "comment-261223T090000-newc"
        make_comment(self.launcher, ident=new, created="2026-12-23T09:00:00-05:00")
        self.assertEqual(self.shown(self.table())[0], C1)
        response = self.client.post("/comments/update/", {"tag": "hot"})
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data["text"], "Comments: 1 new.")
        self.assertEqual(self.shown(response), [C1, C2])
        self.assertRegex(data["updated"], r"^\d\d:\d\d:\d\d$")
        self.assertEqual(self.shown(self.table())[0], new)
        self.assertEqual(self.client.post("/comments/update/").json()["text"],
                         "The comments are up to date.")
        # GET changes nothing
        self.assertEqual(self.client.get("/comments/update/").status_code, 405)


class ArchiveTests(PageCase):
    def test_an_archived_comment_is_hidden_for_that_person_only(self):
        alice, carol = self.remote(self.alice), self.remote(self.carol)
        response = alice.post("/comments/archive/", {"ids": str(self.pk(C1)), "archive": "1"})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {"text": "Archived 1 comment.", "count": 1})
        self.assertEqual(self.shown(self.table(alice)), [C2])
        self.assertEqual(self.shown(self.table(carol)), [C1, C2])
        self.assertEqual(self.shown(self.table()), [C1, C2, C3, C4, V1])
        # Show archived: there again, marked
        response = self.table(alice, archived="1")
        self.assertEqual(self.shown(response), [C1, C2])
        html = response.json()["html"]
        row = re.search(r'<tr data-launcher-comment="%d".*?</tr>' % self.pk(C1), html, re.S).group(0)
        self.assertIn('class="launcher-comment-archived"', row)
        self.assertIn('<span class="badge text-bg-warning">archived</span>', row)
        self.assertNotIn("archived", self.table(carol, archived="1").json()["html"])
        # twice changes nothing; unarchive brings it back
        again = alice.post("/comments/archive/", {"ids": str(self.pk(C1)), "archive": "1"})
        self.assertEqual(again.json(), {"text": "Archived already.", "count": 0})
        back = alice.post("/comments/archive/", {"ids": str(self.pk(C1)), "archive": "0"})
        self.assertEqual(back.json(), {"text": "Unarchived 1 comment.", "count": 1})
        self.assertEqual(self.shown(self.table(alice)), [C1, C2])
        # nothing was written into the comment's folder
        self.assertFalse(os.path.exists(os.path.join(self.f1, "archive.json")))

    def test_select_all_takes_every_comment_that_matches_the_filters(self):
        response = self.client.post("/comments/archive/", {"all": "1", "tag": "hot"})
        self.assertEqual(response.json()["count"], 2)
        self.assertEqual(self.shown(self.table()), [C3, C4, V1])
        # and only among the comments the person sees
        bob = self.remote(self.bob)
        self.assertEqual(bob.post("/comments/archive/", {"all": "1"}).json()["count"], 1)
        self.assertEqual(self.shown(self.table()), [C3, C4, V1])
        # select all of the archived ones, to bring them back
        response = self.client.post("/comments/archive/",
                                    {"all": "1", "archived": "1", "archive": "0"})
        self.assertEqual(response.json()["count"], 2)
        self.assertEqual(self.shown(self.table()), [C1, C2, C3, C4, V1])

    def test_a_selection_of_nothing_or_of_others_comments_is_refused(self):
        bob = self.remote(self.bob)
        for fields in ({}, {"ids": ""}, {"ids": str(self.pk(C1))}, {"ids": "x"},
                       {"all": "1", "tag": "cold"}):
            with self.subTest(fields=fields):
                response = bob.post("/comments/archive/", fields)
                self.assertEqual(response.status_code, 400)
                self.assertEqual(response.json()["error"], "Tick the comments first.")
        # a filter that cannot be read never widens "all"
        response = self.client.post("/comments/archive/", {"all": "1", "from": "soon"})
        self.assertEqual(response.status_code, 400)
        self.assertEqual(CommentArchive.objects.count(), 0)


class DetailTests(PageCase):
    def detail(self, client, ident, source="launcher"):
        return client.get(f"/comments/{self.pk(ident, source)}/")

    def test_the_panel_shows_the_comment_and_its_details(self):
        with open(os.path.join(self.f1, "replies.json"), "w", encoding="utf-8") as handle:
            json.dump({"replies": [{"id": "reply-261222T140200-abcd", "author": "carol",
                                    "created_at": "2026-12-22T14:02:00-05:00",
                                    "updated_at": "2026-12-22T14:02:00-05:00",
                                    "text": "agreed, <b>ch15</b> too"}]}, handle)
        response = self.detail(self.remote(self.alice), C1)
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["id"], self.pk(C1))
        html = response.json()["html"]
        self.assertIn('data-launcher-comment-title="Power Explorer - DemoSubject"', html)
        self.assertIn("This electrode (ch14) looks hot!", html)
        self.assertIn(f'src="/comments/{self.pk(C1)}/file/screenshot.png"', html)
        self.assertIn(
            f'src="/comments/{self.pk(C1)}/file/figures/figure-01-power_explorer-brain_viewer.png"',
            html)
        # a reply's text is text, never markup
        self.assertIn("agreed, &lt;b&gt;ch15&lt;/b&gt; too", html)
        self.assertIn("<strong>carol</strong>", html)
        # the details at the end: the area, key inputs and outputs, the settings
        self.assertIn("<dt>Commented area</dt><dd>Brain Viewers</dd>", html)
        self.assertIn("<dt>Project</dt><dd>demo</dd>", html)
        self.assertIn("1 figure, 1 table", html)
        self.assertIn("<td>Active tab of the &#x27;Brain Viewers&#x27; card</td><td>Results Viewer</td>",
                      html)
        self.assertIn("<td>electrode_text</td><td>13-16, 24</td>", html)
        # an output's state is shidashi's: ready, recalculating or error,
        # never where the output sat (its `relation`)
        self.assertIn("<td>threeBrain::renderBrain({ &lt;b&gt;x&lt;/b&gt; })</td><td>ready</td>",
                      html)
        self.assertIn("<td>over_time</td><td>error</td>", html)
        self.assertEqual(comments.output_state({"relation": "contains"}), "ready")
        self.assertEqual(comments.output_state({"recalculating": True}), "recalculating")
        self.assertEqual(comments.output_state({"recalculating": True, "has_error": True}),
                         "error")
        self.assertEqual(comments.output_state({"has_error": "yes"}), "ready")
        self.assertIn("subject_code: DemoSubject", html)
        self.assertIn("<th>Electrode</th><th>Label</th>", html)
        self.assertIn("<td>20</td><td>ch|20</td>", html)
        self.assertNotIn("<td>21</td>", html)
        self.assertIn("The first 20 rows", html)
        self.assertIn(S_ALICE, html)
        self.assertIn(C1, html)

    def test_who_may_edit_what_shows_in_the_panel(self):
        with open(os.path.join(self.f1, "replies.json"), "w", encoding="utf-8") as handle:
            json.dump({"replies": [{"id": "reply-261222T140200-abcd", "author": "carol",
                                    "created_at": "2026-12-22T14:02:00-05:00",
                                    "updated_at": "2026-12-22T15:00:00-05:00",
                                    "text": "agreed"}]}, handle)
        own = self.detail(self.remote(self.alice), C1).json()["html"]
        other = self.detail(self.remote(self.carol), C1).json()["html"]
        # alice owns the session: she edits the comment, not carol's reply
        self.assertIn('data-launcher-comment-form="edit"', own)
        self.assertNotIn('name="reply" value="reply-261222T140200-abcd"', own)
        # carol replies and edits her own reply, not the comment
        self.assertNotIn('data-launcher-comment-form="edit"', other)
        self.assertIn('name="reply" value="reply-261222T140200-abcd"', other)
        self.assertIn("(changed)", other)
        self.assertEqual(other.count('data-launcher-comment-form="reply"'), 2)
        # a comment without saved settings cannot be reproduced
        html = self.detail(self.client, C3).json()["html"]
        self.assertRegex(html, r'data-launcher-comment-do="reproduce" aria-disabled="true"')
        self.assertNotRegex(own, r'data-launcher-comment-do="reproduce" aria-disabled="true"')
        self.assertIn('data-launcher-comment-title="Project Overview"', html)

    def test_a_comment_a_person_may_not_see_is_not_there(self):
        bob = self.remote(self.bob)
        for path in ("", "file/screenshot.png"):
            response = bob.get(f"/comments/{self.pk(C1)}/{path}")
            self.assertEqual(response.status_code, 404)
        self.assertEqual(self.client.get("/comments/999999/").status_code, 404)
        # vanilla RAVE's comments: the owner's only
        root = User.objects.create_superuser("root2", password="pw")
        self.assertEqual(self.detail(self.remote(root), V1, "vanilla").status_code, 404)
        self.assertEqual(self.detail(self.client, V1, "vanilla").status_code, 200)

    def test_a_comment_whose_files_are_gone_says_so_and_loses_its_row(self):
        shutil.rmtree(self.f2)
        response = self.detail(self.client, C2)
        self.assertEqual(response.status_code, 404)
        self.assertEqual(response.json()["error"],
                         "This comment's files are no longer there. Update the table.")
        self.assertFalse(Comment.objects.filter(comment_id=C2).exists())

    def test_only_the_images_a_record_lists_are_served(self):
        alice = self.remote(self.alice)
        base = f"/comments/{self.pk(C1)}/file/"
        response = alice.get(base + "screenshot.png")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response["Content-Type"], "image/png")
        self.assertEqual(response["X-Content-Type-Options"], "nosniff")
        self.assertEqual(b"".join(response.streaming_content)[:4], b"\x89PNG")
        figure = alice.get(base + "figures/figure-01-power_explorer-brain_viewer.png")
        self.assertEqual(figure.status_code, 200)
        figure.close()
        for name in ("meta.json", "pipeline-settings.yaml", "tables/table-01-electrodes.csv",
                     "figures/other.png", "../" + C2 + "/screenshot.png",
                     "%2e%2e/" + C2 + "/screenshot.png", "figures/../screenshot.png"):
            with self.subTest(name=name):
                self.assertEqual(alice.get(base + name).status_code, 404)
        # a record that lists a file outside the folder, or one that is no image
        rewrite_meta(self.f1, files={"screenshot": "../" + C2 + "/screenshot.png",
                                     "figures": ["meta.json", "/etc/hosts"]})
        html = self.detail(alice, C1).json()["html"]
        self.assertNotIn("<img", html)
        self.assertEqual(alice.get(base + "meta.json").status_code, 404)


class WriteTests(PageCase):
    def test_edit_gives_the_text_and_tags_to_rave_in_a_file(self):
        alice = self.remote(self.alice)
        # what `rave comment edit` would write, so that the row is read again
        rewrite_meta(self.f1, comment="Not hot --after all\n\"really\"", tags=["cold", "two words"])
        response = alice.post(f"/comments/{self.pk(C1)}/edit/", {
            "comment": "  Not hot --after all\r\n\"really\"  ", "tags": "cold, two   words,,cold"})
        self.assertEqual(response.status_code, 200, response.content)
        calls = self.fake.calls()
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][:3], ["comment", "edit", self.f1])
        self.assertRegex(calls[0][3], r"^--input=.*input\.json$")
        self.assertEqual(calls[0][4:], ["--json"])
        # the text never travels on the command line
        self.assertNotIn("Not hot", "\n".join(calls[0]))
        self.assertEqual(self.input_of("comment-edit"),
                         {"comment": "Not hot --after all\n\"really\"", "tags": ["cold", "two words"]})
        self.assertFalse(os.path.exists(calls[0][3][len("--input="):]))
        data = response.json()
        self.assertEqual(data["text"], "Saved the comment.")
        self.assertIn("Not hot --after all", data["html"])
        row = self.row(C1)
        self.assertEqual(row.tag_list(), ["cold", "two words"])
        self.assertEqual(row.preview, 'Not hot --after all "really"')

    def test_only_the_sessions_owner_and_the_launchers_owner_edit(self):
        path = f"/comments/{self.pk(C1)}/edit/"
        response = self.remote(self.carol).post(path, {"comment": "mine now"})
        self.assertEqual(response.status_code, 403)
        self.assertIn("Only the owner of the session", response.json()["error"])
        # another administrator: sees it, with no Edit, and is refused
        root = self.remote(User.objects.create_superuser("root2", password="pw"))
        self.assertNotIn('data-launcher-comment-form="edit"',
                         root.get(f"/comments/{self.pk(C1)}/").json()["html"])
        self.assertEqual(root.post(path, {"comment": "an admin's"}).status_code, 403)
        self.assertEqual(self.remote(self.bob).post(path, {"comment": "x"}).status_code, 404)
        self.assertEqual(self.fake.calls(), [])
        self.assertEqual(self.client.post(path, {"comment": "the owner may"}).status_code, 200)
        self.assertEqual(len(self.fake.calls()), 1)
        self.assertEqual(self.input_of("comment-edit"), {"comment": "the owner may", "tags": []})

    def test_an_empty_text_or_a_failing_rave_changes_nothing(self):
        alice = self.remote(self.alice)
        path = f"/comments/{self.pk(C1)}/edit/"
        response = alice.post(path, {"comment": "  \n ", "tags": "x"})
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json()["error"], "The comment is empty: type some text first.")
        self.assertEqual(self.fake.calls(), [])
        old = ("This RAVE cannot change comments: its shidashi package is too old. Update RAVE "
               "(rave update), then try again.")
        self.fake.set("comment-edit", err=old + "\n", status=1)
        response = alice.post(path, {"comment": "new text"})
        self.assertEqual(response.status_code, 502)
        self.assertEqual(response.json()["error"], old)
        self.assertEqual(self.row(C1).preview, "This electrode (ch14) looks hot!")

    def test_a_rave_that_wrote_and_then_failed_shows_what_is_on_disk(self):
        # the files changed, but what rave printed could not be read
        self.fake.set("comment-edit", out="not json\n")
        rewrite_meta(self.f1, comment="changed on disk")
        response = self.remote(self.alice).post(f"/comments/{self.pk(C1)}/edit/",
                                                {"comment": "changed on disk"})
        self.assertEqual(response.status_code, 502)
        self.assertEqual(self.row(C1).preview, "changed on disk")
        self.fake.set("comment-reply", out="not json\n")
        with open(os.path.join(self.f1, "replies.json"), "w", encoding="utf-8") as handle:
            json.dump({"replies": [{"id": "reply-261222T140200-abcd", "author": "alice",
                                    "created_at": "2026-12-22T14:02:00-05:00",
                                    "updated_at": "2026-12-22T14:02:00-05:00",
                                    "text": "on disk"}]}, handle)
        response = self.remote(self.alice).post(f"/comments/{self.pk(C1)}/reply/",
                                                {"text": "on disk"})
        self.assertEqual(response.status_code, 502)
        self.assertEqual(self.row(C1).replies, 1)

    def test_anyone_who_sees_a_comment_replies_under_their_own_name(self):
        carol = self.remote(self.carol)
        response = carol.post(f"/comments/{self.pk(C1)}/reply/",
                              {"text": "agreed,\r\nch15 too", "author": "alice"})
        self.assertEqual(response.status_code, 200, response.content)
        calls = self.fake.calls()
        self.assertEqual(calls[0][:3], ["comment", "reply", self.f1])
        self.assertEqual(calls[0][4:], ["--json"])
        self.assertEqual(self.input_of("comment-reply"),
                         {"author": "carol", "text": "agreed,\nch15 too"})
        self.assertEqual(response.json()["text"], "Added the reply.")
        # bob does not see the comment; an empty reply is refused
        self.assertEqual(self.remote(self.bob).post(
            f"/comments/{self.pk(C1)}/reply/", {"text": "hi"}).status_code, 404)
        response = carol.post(f"/comments/{self.pk(C1)}/reply/", {"text": " "})
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json()["error"], "The reply is empty: type some text first.")
        self.assertEqual(len(self.fake.calls()), 1)

    def test_a_reply_is_changed_by_its_author_only(self):
        reply = "reply-261222T140200-abcd"
        with open(os.path.join(self.f1, "replies.json"), "w", encoding="utf-8") as handle:
            json.dump({"replies": [{"id": reply, "author": "carol", "text": "agreed",
                                    "created_at": "2026-12-22T14:02:00-05:00",
                                    "updated_at": "2026-12-22T14:02:00-05:00"}]}, handle)
        path = f"/comments/{self.pk(C1)}/reply/"
        # alice owns the session, but the reply is carol's; so is it for the owner
        for client in (self.remote(self.alice), self.client):
            response = client.post(path, {"text": "changed", "reply": reply})
            self.assertEqual(response.status_code, 403)
            self.assertEqual(response.json()["error"], "Only carol can change this reply.")
        for ident, status in (("reply-261222T140200-zzzz", 404), ("../../x", 400)):
            response = self.remote(self.carol).post(path, {"text": "changed", "reply": ident})
            self.assertEqual(response.status_code, status)
            self.assertEqual(response.json()["error"], "There is no such reply.")
        self.assertEqual(self.fake.calls(), [])
        response = self.remote(self.carol).post(path, {"text": "agreed, mostly", "reply": reply})
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(self.input_of("comment-reply"),
                         {"author": "carol", "text": "agreed, mostly", "id": reply})
        self.assertEqual(response.json()["text"], "Saved the reply.")
        # the row counts the replies as the file has them
        self.assertEqual(self.row(C1).replies, 1)


class ExportTests(PageCase):
    def names(self, response):
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response["Content-Type"], "application/zip")
        self.assertRegex(response["Content-Disposition"],
                         r'^attachment; filename="rave-comments-\d{8}-\d{6}\.zip"$')
        data = b"".join(response.streaming_content)
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            self.assertIsNone(archive.testzip())
            return sorted(archive.namelist())

    def test_export_zips_the_folders_as_they_are(self):
        with open(os.path.join(self.f1, "replies.json"), "w", encoding="utf-8") as handle:
            json.dump({"replies": []}, handle)
        for name in ("replies.json.lock", "meta.json.tmp", ".DS_Store"):
            with open(os.path.join(self.f1, name), "w") as handle:
                handle.write("x")
        lock_dir = os.path.join(self.f1, "edit.lock")
        os.mkdir(lock_dir)
        with open(os.path.join(lock_dir, "pid"), "w") as handle:
            handle.write("1234")
        outside = self.home / "outside"
        outside.mkdir()
        (outside / "secret.png").write_bytes(b"x")
        link_folder(outside, os.path.join(self.f1, "linked"))
        try:
            os.symlink(outside / "secret.png", os.path.join(self.f1, "figures", "secret.png"))
        except OSError:
            pass    # Windows: an account that is no administrator makes no link to a file
        response = self.remote(self.alice).get("/comments/export/", {"ids": str(self.pk(C1))})
        prefix = f"{S_ALICE}/{C1}/"
        self.assertEqual(self.names(response), sorted(prefix + name for name in (
            "context.md", "figures/figure-01-power_explorer-brain_viewer.png", "meta.json",
            "pipeline-settings.yaml", "replies.json", "screenshot.png",
            "tables/table-01-electrodes.csv")))

    def test_export_takes_ticked_rows_or_all_that_match(self):
        ids = ",".join(str(pk) for pk in (self.pk(C1), self.pk(C4), self.pk(V1, "vanilla")))
        names = self.names(self.client.get("/comments/export/", {"ids": ids}))
        folders = sorted({name.rsplit("/", 1)[0] for name in names if name.endswith("meta.json")})
        self.assertEqual(folders, sorted([f"{S_ALICE}/{C1}", f"{S_BOB}/{C4}",
                                          f"vanilla/{S_OWNER}/{V1}"]))
        names = self.names(self.client.get("/comments/export/", {"all": "1", "tag": "hot"}))
        self.assertEqual(sorted(name for name in names if name.endswith("meta.json")),
                         sorted([f"{S_ALICE}/{C1}/meta.json", f"{S_ALICE}/{C2}/meta.json"]))
        # of what a person ticked, only what they see
        names = self.names(self.remote(self.bob).get("/comments/export/", {"ids": ids}))
        self.assertEqual({name.split("/")[0] for name in names}, {S_BOB})

    def test_an_export_of_nothing_goes_back_to_the_page_with_the_reason(self):
        bob = self.remote(self.bob)
        response = bob.get("/comments/export/", {"ids": str(self.pk(C1))})
        self.assertRedirects(response, "/comments/", fetch_redirect_response=False)
        self.assertEqual(page_messages(bob.get("/comments/")),
                         [{"level": "danger", "text": "Tick the comments first."}])


class ReportTests(PageCase):
    def ask(self, client=None, **fields):
        return (client or self.client).post("/comments/report/", fields)

    def test_report_is_an_action_that_gives_rave_the_folders_in_a_file(self):
        ids = ",".join(str(pk) for pk in (self.pk(C4), self.pk(C1)))
        response = self.ask(ids=ids)
        self.assertEqual(response.status_code, 202)
        data = response.json()
        action = Action.objects.get(pk=data["action"])
        self.assertEqual((action.kind, action.target, action.user), ("comment_report", "html",
                                                                     self.owner))
        self.assertEqual(data["text"], "Making a report of 2 comments...")
        self.assertEqual(data["url"], f"/comments/report/{action.pk}/")
        folder = self.data / "comment-reports" / str(action.pk)
        self.assertEqual(json.loads(action.words), [
            "comment", "report", f"--output={folder}", f"--input={folder / 'input.json'}", "--json"])
        # newest first, as the table; who asked
        with open(folder / "input.json", encoding="utf-8") as handle:
            self.assertEqual(json.load(handle), {
                "comments": [self.f1, self.f4],
                "title": "RAVE comments", "by": owner_username()})
        # queued for the runner; rave has not run
        self.assertEqual(len(self.executor.calls), 1)
        self.assertEqual(self.fake.calls(), [])

    def test_a_reports_folder_starts_empty(self):
        # left by an older report of the same number (after a new database)
        for number in range(1, 4):
            old = comments.report_dir(number) / "report_images" / "001-old"
            old.mkdir(parents=True)
            (old / "screenshot.png").write_bytes(b"someone else's")
        response = self.ask(ids=str(self.pk(C1)))
        folder = comments.report_dir(response.json()["action"])
        self.assertEqual(os.listdir(folder), ["input.json"])

    def test_reports_have_a_worker_of_their_own(self):
        # a long report never holds the workers that start and stop sessions
        quick, slow = RecordingExecutor(), RecordingExecutor()
        set_runner(ActionRunner(executor=quick, report_executor=slow,
                                on_done=lambda action: None))
        self.ask(ids=str(self.pk(C1)))
        self.assertEqual((len(quick.calls), len(slow.calls)), (0, 1))
        self.assertEqual(self.client.post(f"/comments/{self.pk(C1)}/reproduce/").status_code, 202)
        self.assertEqual((len(quick.calls), len(slow.calls)), (1, 1))
        # the launcher's own runner: one report at a time, beside the others
        runner = ActionRunner()
        self.addCleanup(runner.executor.shutdown)
        self.addCleanup(runner.report_executor.shutdown)
        self.assertIsNot(runner.report_executor, runner.executor)
        self.assertEqual(runner.report_executor._max_workers, 1)
        # a runner given one executor (the tests') keeps everything in it
        self.assertIs(ActionRunner(executor=quick).report_executor, quick)

    def test_select_all_and_the_zip_format(self):
        response = self.ask(self.remote(self.alice), all="1", tag="hot", format="zip")
        action = Action.objects.get(pk=response.json()["action"])
        self.assertEqual(action.target, "zip")
        with open(self.data / "comment-reports" / str(action.pk) / "input.json",
                  encoding="utf-8") as handle:
            given = json.load(handle)
        self.assertEqual(given["comments"], [self.f1, self.f2])
        self.assertEqual(given["by"], "alice")

    def test_a_report_of_nothing_or_in_another_format_is_refused(self):
        for fields, text in (({"ids": ""}, "Tick the comments first."),
                             ({"ids": str(self.pk(C1)), "format": "pdf"},
                              "A report is one HTML file (html), or a zip with its Markdown (zip).")):
            response = self.ask(**fields)
            self.assertEqual(response.status_code, 400)
            self.assertEqual(response.json()["error"], text)
        bob = self.remote(self.bob)
        self.assertEqual(self.ask(bob, ids=str(self.pk(C1))).status_code, 400)
        self.assertEqual(Action.objects.count(), 0)

    def made(self, client=None, **fields):
        """A report that `rave` made: the Action, run with the stand-in, and
        the files rave would have written."""
        response = self.ask(client, **fields)
        action = Action.objects.get(pk=response.json()["action"])
        folder = comments.report_dir(action.pk)
        self.fake.set("comment-report", out=json.dumps(
            {"html": str(folder / "report.html"), "markdown": str(folder / "report.md"),
             "comments": 2}))
        action = run_action(action.pk, rave=RaveCommand(self.fake.path))
        (folder / "report.html").write_text("<html>the report</html>")
        (folder / "report.md").write_text("# the report\n")
        (folder / "report_images" / "001-x").mkdir(parents=True)
        (folder / "report_images" / "001-x" / "screenshot.png").write_bytes(b"png")
        return action

    def test_the_toast_says_the_report_is_ready(self):
        action = self.made(ids=f"{self.pk(C1)},{self.pk(C2)}")
        self.assertEqual(action.status, "done")
        self.assertEqual(self.fake.calls()[0][:2], ["comment", "report"])
        toast = Toast.objects.get(action=action)
        self.assertEqual((toast.level, toast.text, toast.user),
                         ("success", "The report of 2 comments is ready.", self.owner))
        # a report that failed says why
        failed = Action.objects.create(user=self.owner, kind="comment_report", status="failed",
                                       output="pandoc was not found, so the report is only Markdown")
        self.assertEqual(action_toast(failed),
                         ("danger", "pandoc was not found, so the report is only Markdown"))

    def test_the_person_who_asked_downloads_the_report(self):
        alice = self.remote(self.alice)
        action = self.made(alice, ids=str(self.pk(C1)))
        response = alice.get(f"/comments/report/{action.pk}/")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response["Content-Type"], "text/html")
        self.assertEqual(response["X-Content-Type-Options"], "nosniff")
        self.assertRegex(response["Content-Disposition"],
                         r'^attachment; filename="rave-comments-report-\d{8}-\d{6}\.html"$')
        self.assertEqual(b"".join(response.streaming_content), b"<html>the report</html>")
        # the page offers it again, for a day; nobody else gets it
        self.assertContains(alice.get("/comments/"),
                            f'href="/comments/report/{action.pk}/" data-launcher-comments-last-report')
        self.assertEqual(self.table(alice).json()["last_report"], f"/comments/report/{action.pk}/")
        self.assertEqual(self.table().json()["last_report"], "")
        other = self.client.get(f"/comments/report/{action.pk}/")
        self.assertRedirects(other, "/comments/", fetch_redirect_response=False)
        self.assertEqual(page_messages(self.client.get("/comments/")),
                         [{"level": "danger", "text": "That report is no longer kept. Make it again."}])

    def test_a_zip_report_holds_the_html_its_markdown_and_the_images(self):
        action = self.made(ids=str(self.pk(C1)), format="zip")
        response = self.client.get(f"/comments/report/{action.pk}/")
        self.assertRegex(response["Content-Disposition"],
                         r'filename="rave-comments-report-\d{8}-\d{6}\.zip"')
        with zipfile.ZipFile(io.BytesIO(b"".join(response.streaming_content))) as archive:
            self.assertEqual(sorted(archive.namelist()),
                             ["report.html", "report.md", "report_images/001-x/screenshot.png"])
            self.assertEqual(archive.read("report.html"), b"<html>the report</html>")

    def test_reports_older_than_a_day_are_removed_with_the_sweep(self):
        old = self.made(ids=str(self.pk(C1)))
        new = self.made(ids=str(self.pk(C2)))
        stamp = time.time() - 2 * 86400
        os.utime(comments.report_dir(old.pk), (stamp, stamp))
        (comments.reports_dir() / "notes").mkdir()
        os.utime(comments.reports_dir() / "notes", (stamp, stamp))
        sweep(RaveCommand(self.fake.path), LauncherSettings(self.data).load())
        self.assertFalse(comments.report_dir(old.pk).exists())
        self.assertTrue((comments.report_dir(new.pk) / "report.html").is_file())
        # only the folders the launcher made
        self.assertTrue((comments.reports_dir() / "notes").is_dir())
        self.assertRedirects(self.client.get(f"/comments/report/{old.pk}/"), "/comments/",
                             fetch_redirect_response=False)
        # a report made more than a day ago is not offered, even when its file stays
        Action.objects.filter(pk=new.pk).update(created=timezone.now() - timedelta(days=2))
        self.assertEqual(self.table().json()["last_report"], "")


class ReproduceTests(PageCase):
    def test_reproduce_starts_a_session_from_the_comment_at_once(self):
        response = self.client.post(f"/comments/{self.pk(C1)}/reproduce/")
        self.assertEqual(response.status_code, 202)
        data = response.json()
        self.assertEqual(data["text"], f"Starting a RAVE session with the settings of {C1} "
                                       "(profile: lab (Application))...")
        self.assertEqual(data["module"], "power_explorer")
        action = Action.objects.get(pk=data["action"])
        # a start like any other: its group is applied the same way
        self.assertEqual((action.kind, action.target, action.user), ("start", "", self.owner))
        # the profile of the comment's session (lab), not the owner's default
        # (default, the first listed)
        self.assertEqual(json.loads(action.words), [
            f"--profile={LAB}", "job", "start", "--type=rave_session",
            f"--owner={owner_username()}", "--client=127.0.0.1", "--host=127.0.0.1", "--open",
            f"--from-comment={self.f1}", "--json"])
        # the owner is not in lab, the group of the comment's session: private
        self.assertIsNone(action.group)
        self.assertEqual(len(self.executor.calls), 1)
        self.assertEqual(self.fake.calls(), [])

    def test_a_group_member_reproduces_in_the_comments_group(self):
        response = self.remote(self.carol).post(f"/comments/{self.pk(C1)}/reproduce/",
                                                HTTP_HOST="testserver")
        self.assertEqual(response.status_code, 202)
        action = Action.objects.get(pk=response.json()["action"])
        self.assertEqual((action.user, action.group), (self.carol, self.lab))
        words = json.loads(action.words)
        # her profile, her name, where she reached the launcher; no browser on this Mac
        self.assertEqual(words[0], f"--profile={LAB}")
        self.assertIn("--owner=carol", words)
        self.assertIn(f"--client={REMOTE}", words)
        self.assertIn("--host=0.0.0.0", words)
        self.assertNotIn("--open", words)
        self.assertEqual(words[-2:], [f"--from-comment={self.f1}", "--json"])
        # a group that is disabled now: private
        GroupSettings.objects.filter(group=self.lab).update(enabled=False)
        other = Group.objects.create(name="other")
        GroupSettings.objects.create(group=other, profile=LAB, enabled=True)
        self.alice.groups.add(other)
        response = self.remote(self.alice).post(f"/comments/{self.pk(C1)}/reproduce/")
        self.assertIsNone(Action.objects.get(pk=response.json()["action"]).group)

    def test_reproduce_is_refused_without_settings_or_without_the_right_to_start(self):
        response = self.client.post(f"/comments/{self.pk(C3)}/reproduce/")
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json()["error"],
                         f"{C3} has no saved pipeline settings, so it cannot be reproduced.")
        # bob sees his comment but is in no enabled group
        response = self.remote(self.bob).post(f"/comments/{self.pk(C4)}/reproduce/")
        self.assertEqual(response.status_code, 403)
        self.assertIn("cannot start RAVE sessions", response.json()["error"])
        # a user in an enabled group with no profile cannot start sessions either
        # (same rule as Apps' allowed_profile())
        empty_group = Group.objects.create(name="viewers")
        GroupSettings.objects.create(group=empty_group, profile="", enabled=True)
        self.bob.groups.add(empty_group)
        response = self.remote(self.bob).post(f"/comments/{self.pk(C4)}/reproduce/")
        self.assertEqual(response.status_code, 403)
        self.assertIn("cannot start RAVE sessions", response.json()["error"])
        self.bob.groups.remove(empty_group)
        self.assertEqual(self.remote(self.bob).post(
            f"/comments/{self.pk(C1)}/reproduce/").status_code, 404)
        Profile.objects.all().delete()
        response = self.client.post(f"/comments/{self.pk(C1)}/reproduce/")
        self.assertEqual(response.status_code, 403)
        self.assertEqual(response.json()["error"],
                         "No RAVE profile is listed yet, so no session can start.")
        self.assertEqual(Action.objects.count(), 0)
        self.assertEqual(self.client.get(f"/comments/{self.pk(C1)}/reproduce/").status_code, 405)

    def started_with(self, response) -> str:
        """The profile the start Action of a Reproduce answer names."""
        self.assertEqual(response.status_code, 202, response.content)
        words = json.loads(Action.objects.get(pk=response.json()["action"]).words)
        self.assertTrue(words[0].startswith("--profile="), words)
        return words[0][len("--profile="):]

    def test_the_profile_stays_with_the_comment_after_its_session_is_gone(self):
        self.assertEqual(self.row(C1).profile, LAB)
        Session.objects.filter(id=S_ALICE).delete()
        url = f"/comments/{self.pk(C1)}/reproduce/"
        self.assertEqual(self.started_with(self.client.post(url)), LAB)
        # a row that kept none takes the session's
        Comment.objects.filter(comment_id=C1).update(profile="")
        Session.objects.create(id=S_ALICE, user=self.alice, group=self.lab, profile=MINE)
        self.assertEqual(self.started_with(self.client.post(url)), MINE)

    def test_an_unknown_profile_is_chosen_from_several_or_taken_when_one(self):
        Comment.objects.filter(session_id=S_ALICE).update(profile="")
        Session.objects.filter(id=S_ALICE).update(profile="")
        url = f"/comments/{self.pk(C1)}/reproduce/"
        # the owner may take any of the three listed profiles: the page asks
        response = self.client.post(url)
        self.assertEqual(response.status_code, 409)
        self.assertEqual(response.json(), {
            "error": f"The profile {C1} was made with is not known. Choose the profile for the "
                     "new session: default, lab, mine.",
            "choices": [
                {"name": "default", "label": "default (Application)", "default": True},
                {"name": "lab", "label": "lab (Application)", "default": False},
                {"name": "mine", "label": "mine (User)", "default": False}]})
        self.assertEqual(Action.objects.count(), 0)
        # the choice starts, by its name or its label
        self.assertEqual(self.started_with(self.client.post(url, {"profile": "mine"})), MINE)
        self.assertEqual(self.started_with(
            self.client.post(url, {"profile": "lab (Application)"})), LAB)
        # one that is not among them is refused
        response = self.client.post(url, {"profile": "nope"})
        self.assertEqual(response.status_code, 403)
        self.assertEqual(response.json()["error"],
                         f"Profile 'nope' is not available for {owner_username()}.")
        # carol has one profile, her group's: it is taken without asking
        self.assertEqual(self.started_with(self.remote(self.carol).post(url)), LAB)
        # the comments of vanilla RAVE name no profile either
        response = self.client.post(f"/comments/{self.pk(V1, 'vanilla')}/reproduce/")
        self.assertEqual(response.status_code, 409)
        self.assertTrue(response.json()["error"].startswith(
            f"The profile {V1} was made with is not known."))

    def test_a_profile_the_person_may_not_use_counts_as_unknown(self):
        Comment.objects.filter(session_id=S_ALICE).update(profile=MINE)
        url = f"/comments/{self.pk(C1)}/reproduce/"
        # the owner may use every listed profile: the comment's is taken
        self.assertEqual(self.started_with(self.client.post(url)), MINE)
        # carol may use lab only, her group's: it is taken
        self.assertEqual(self.started_with(self.remote(self.carol).post(url)), LAB)
        # with a default of her own she has two: she chooses, hers selected
        UserSettings.objects.create(user=self.carol, default_profile=DEFAULT)
        response = self.remote(self.carol).post(url)
        self.assertEqual(response.status_code, 409)
        data = response.json()
        self.assertEqual(data["error"], (
            f"{C1} was made with a profile you cannot start sessions with here (it is not "
            "listed, or not one of yours). Choose the profile for the new session: default, lab."))
        self.assertEqual([(item["name"], item["default"]) for item in data["choices"]],
                         [("default", True), ("lab", False)])
        # she cannot name the comment's profile herself
        self.assertEqual(self.remote(self.carol).post(url, {"profile": "mine"}).status_code, 403)
        self.assertEqual(self.started_with(self.remote(self.carol).post(url, {"profile": "lab"})),
                         LAB)
        # a profile that is no longer listed: the owner chooses too
        Comment.objects.filter(session_id=S_ALICE).update(
            profile="/Applications/rave/profiles/gone.dcf")
        self.assertEqual(self.client.post(url).status_code, 409)

    def test_with_https_the_session_listens_on_this_mac_only(self):
        from launcher.frontend import set_frontend

        class ActiveFront:
            def https_url(self, path="/"):
                return "https://abc.local.dipterix.org" + path

            def state(self):
                return {"running": True, "url": "https://abc.local.dipterix.org/", "error": "",
                        "note": ""}

        self.addCleanup(set_frontend, None)
        set_frontend(ActiveFront())
        for client in (self.client, self.remote(self.alice)):
            response = client.post(f"/comments/{self.pk(C1)}/reproduce/")
            words = json.loads(Action.objects.get(pk=response.json()["action"]).words)
            self.assertIn("--host=127.0.0.1", words)
            self.assertNotIn("--open", words)


# ---- comments saved in a session's folder, and their pipeline settings ----------

def sha256_of(path):
    with open(path, "rb") as handle:
        return hashlib.sha256(handle.read()).hexdigest()


def settings_answer(*items):
    """What `rave comment settings --json` prints: an entry a comment, from
    (folder, pipeline, version, error)."""
    return json.dumps({"comments": [
        {"folder": str(folder), "id": os.path.basename(str(folder)), "module": "power_explorer",
         "pipeline": pipeline, "version": version, "error": error}
        for folder, pipeline, version, error in items]})


class SavingRave:
    """A stand-in RaveCommand for `rave comment settings`: it saves
    pipeline-settings.rds in each comment folder it is given, as R does for a
    module with a pipeline, and answers as R does."""

    def __init__(self):
        self.calls = []

    def json_result(self, words, timeout=None):
        self.calls.append((list(words), timeout))
        folders = words[3:-1]
        for folder in folders:
            Path(folder, "pipeline-settings.rds").write_bytes(b"RDS")
        return json.loads(settings_answer(
            *[(folder, "power_explorer", "0.0.7", None) for folder in folders]))


class SessionCommentCase(CommentCase):
    """alice's session has its folder, <home>/sessions/<id>, where RAVE saves
    its comments (comments/<comment id>) when it was given no comment folder.
    `rave` is the stand-in: `rave comment settings` answers with no comment
    unless a test says otherwise."""

    def setUp(self):
        super().setUp()
        self.fake = make_fake_rave(str(self.home))
        self.enterContext(mock.patch.dict(os.environ, self.fake.env))
        self.enterContext(override_settings(RAVE_COMMAND=self.fake.path))
        self.sessions = self.home / "sessions"
        self.session_dir = self.sessions / S_ALICE
        self.session_dir.mkdir(parents=True)
        Session.objects.filter(pk=S_ALICE).update(path=str(self.session_dir))
        self.fake.set("comment-settings", out='{"comments": []}')

    def in_session(self, ident=C1, session_dir=None, **options):
        """A comment RAVE saved in a session's folder; gives its folder."""
        return Path(make_comment(session_dir or self.session_dir, session="comments",
                                 ident=ident, **options))

    def copy_of(self, ident=C1, session=S_ALICE):
        return self.launcher / session / ident


class CopyTests(SessionCommentCase):
    def test_a_comment_in_a_sessions_folder_is_copied_whole_and_listed_once(self):
        source = self.in_session(tags=["hot"])
        found = comments.scan()
        self.assertEqual((found["added"], found["changed"], found["removed"]), (1, 0, 0))
        copy = self.copy_of()
        names = sorted(str(path.relative_to(source)) for path in source.rglob("*"))
        self.assertEqual(sorted(str(path.relative_to(copy)) for path in copy.rglob("*")), names)
        for name in names:
            if (source / name).is_file():
                self.assertEqual((copy / name).read_bytes(), (source / name).read_bytes())
        # one row, of the copy, alice's as her session's
        row = Comment.objects.get(comment_id=C1)
        self.assertEqual((row.source, row.relpath), ("launcher", f"{S_ALICE}/{C1}"))
        self.assertEqual((row.user, row.group), (self.alice, self.lab))
        self.assertEqual(row.tag_list(), ["hot"])
        self.assertEqual(comments.folder_of(row), copy)
        self.assertEqual(CommentCopy.objects.get(relpath=row.relpath).digest,
                         sha256_of(source / "meta.json"))
        # nothing half made beside it
        self.assertEqual(os.listdir(self.launcher / S_ALICE), [C1])
        # the next scans find it copied
        self.assertEqual(comments.copy_from_sessions(), {"copied": 0, "updated": 0})
        found = comments.scan()
        self.assertEqual((found["added"], found["changed"], found["removed"]), (0, 0, 0))
        self.assertEqual(Comment.objects.count(), 1)

    def test_a_record_changed_in_the_session_is_copied_over_and_the_copys_own_files_stay(self):
        source = self.in_session()
        comments.scan()
        copy = self.copy_of()
        # a reply and the settings saved beside the copy; a file the session
        # no longer has
        (copy / "replies.json").write_text(json.dumps({"replies": [
            {"id": "reply-261222T140200-abcd", "author": "bob",
             "created_at": "2026-12-22T14:02:00-05:00",
             "updated_at": "2026-12-22T14:02:00-05:00", "text": "agreed"}]}), encoding="utf-8")
        (copy / "pipeline-settings.rds").write_bytes(b"RDS")
        (source / "context.md").unlink()
        # RAVE edits the comment, and a figure is added
        rewrite_meta(source, comment="Edited in RAVE", tags=["new"])
        (source / "figures" / "figure-02-power_explorer-over_time.png").write_bytes(b"PNG2")
        self.assertEqual(comments.copy_from_sessions(), {"copied": 0, "updated": 1})
        self.assertEqual((copy / "meta.json").read_bytes(), (source / "meta.json").read_bytes())
        self.assertEqual(
            (copy / "figures" / "figure-02-power_explorer-over_time.png").read_bytes(), b"PNG2")
        self.assertEqual((copy / "pipeline-settings.rds").read_bytes(), b"RDS")
        self.assertTrue((copy / "replies.json").is_file())
        self.assertTrue((copy / "context.md").is_file())
        self.assertEqual([name for name in os.listdir(copy) if name.startswith(".tmp-")], [])
        self.assertEqual(CommentCopy.objects.get().digest, sha256_of(source / "meta.json"))
        comments.scan()
        row = self.row()
        self.assertEqual((row.preview, row.tag_list(), row.replies),
                         ("Edited in RAVE", ["new"], 1))

    def test_an_edit_of_the_copy_stays_until_the_record_changes_in_the_session(self):
        source = self.in_session()
        comments.scan()
        copy = self.copy_of()
        # Edit on the Comments page: `rave comment edit` rewrites the copy's record
        rewrite_meta(copy, comment="Edited on the page")
        self.assertEqual(comments.scan()["changed"], 1)
        self.assertEqual(comments.read_meta(copy)["comment"], "Edited on the page")
        self.assertEqual(self.row().preview, "Edited on the page")
        # then in RAVE as well: RAVE's edit wins
        rewrite_meta(source, comment="Edited in RAVE")
        comments.scan()
        self.assertEqual(comments.read_meta(copy)["comment"], "Edited in RAVE")
        self.assertEqual(self.row().preview, "Edited in RAVE")

    def test_a_comment_deleted_in_the_session_or_with_its_session_keeps_its_copy(self):
        source = self.in_session()
        self.in_session(ident=C2)
        comments.scan()
        shutil.rmtree(source)
        self.assertEqual(comments.scan()["removed"], 0)
        self.assertTrue((self.copy_of() / "meta.json").is_file())
        # the session's folder goes, and the session
        shutil.rmtree(self.session_dir)
        Session.objects.filter(pk=S_ALICE).delete()
        self.assertEqual(comments.scan()["removed"], 0)
        self.assertEqual(set(Comment.objects.values_list("comment_id", flat=True)), {C1, C2})
        self.assertTrue((self.copy_of(C2) / "meta.json").is_file())

    def test_only_the_comment_folders_of_the_launchers_sessions_are_copied(self):
        # a session the launcher does not list; one listed without a folder;
        # one whose folder is not named after it
        make_comment(self.sessions / S_UNKNOWN, session="comments")
        Session.objects.create(id=S_OWNER, user=self.owner)
        make_comment(self.sessions / "elsewhere", session="comments", ident=C4)
        Session.objects.create(id=S_BOB, user=self.bob, path=str(self.sessions / "elsewhere"))
        # in alice's: a folder that is not a comment's, one without a record,
        # a link to a comment elsewhere
        (self.session_dir / "comments" / "notes").mkdir(parents=True)
        (self.session_dir / "comments" / C2).mkdir()
        (self.session_dir / "comments" / C2 / "screenshot.png").write_bytes(b"x")
        outside = make_comment(self.home / "outside", session="x", ident=C3)
        link_folder(outside, self.session_dir / "comments" / C3)
        self.assertEqual(comments.copy_from_sessions(), {"copied": 0, "updated": 0})
        self.assertEqual(os.listdir(self.launcher), [])
        self.assertEqual(os.listdir(self.vanilla), [])

    def test_without_a_kept_digest_the_copys_record_decides(self):
        # the database was made anew
        source = self.in_session()
        comments.scan()
        copy = self.copy_of()
        CommentCopy.objects.all().delete()
        # the same record: the copy stays, its digest is kept again
        self.assertEqual(comments.copy_from_sessions(), {"copied": 0, "updated": 0})
        self.assertEqual(CommentCopy.objects.get().digest, sha256_of(source / "meta.json"))
        # another record: the session's wins
        CommentCopy.objects.all().delete()
        rewrite_meta(copy, comment="Edited on the page")
        self.assertEqual(comments.copy_from_sessions(), {"copied": 0, "updated": 1})
        self.assertEqual(comments.read_meta(copy)["comment"], "This electrode (ch14) looks hot!")

    def test_a_copy_cut_short_leaves_nothing_and_is_made_whole_at_the_next_scan(self):
        self.in_session()

        def cut_short(source, target, **options):
            os.makedirs(os.path.join(target, "figures"))
            raise OSError("No space left on device")

        with mock.patch.object(comments.shutil, "copytree", cut_short), \
                self.assertLogs("launcher.comments", "WARNING"):
            self.assertEqual(comments.scan()["added"], 0)
        self.assertEqual(os.listdir(self.launcher / S_ALICE), [])
        self.assertFalse(CommentCopy.objects.exists())
        # what a launcher stopped in the middle of a copy left goes too
        temp = self.launcher / S_ALICE / (".tmp-" + C1)
        temp.mkdir()
        (temp / "meta.json").write_text("{", encoding="utf-8")
        self.assertEqual(comments.scan()["added"], 1)
        self.assertEqual(os.listdir(self.launcher / S_ALICE), [C1])


class SettingsTests(SessionCommentCase):
    def test_the_settings_are_saved_once_with_one_rave_a_session(self):
        self.in_session(ident=C1)
        self.in_session(ident=C2, module="epoch_generator", label="Epoch Generator")
        # a comment RAVE saved straight into the comment folder: its session
        # has a folder too
        owner_dir = self.sessions / S_OWNER
        owner_dir.mkdir()
        Session.objects.create(id=S_OWNER, user=self.owner, path=str(owner_dir))
        make_comment(self.launcher, session=S_OWNER, ident=C3)
        copy1, copy2 = self.copy_of(C1), self.copy_of(C2)
        copy3 = self.copy_of(C3, session=S_OWNER)
        self.fake.set("comment-settings", out=settings_answer(
            (copy1, "power_explorer", "0.0.7", None), (copy2, None, None, None),
            (copy3, "power_explorer", "0.0.6", None)))
        comments.scan()
        calls = {call[2]: call for call in self.fake.calls()}
        self.assertEqual(len(self.fake.calls()), 2)
        for session_dir, folders in ((self.session_dir, [copy1, copy2]), (owner_dir, [copy3])):
            words = calls[f"--session-path={session_dir}"]
            self.assertEqual((words[:2], words[-1]), (["comment", "settings"], "--json"))
            self.assertEqual(sorted(words[3:-1]), sorted(str(folder) for folder in folders))
        row1, row2, row3 = self.row(C1), self.row(C2), self.row(C3)
        self.assertEqual((row1.pipeline_name, row1.pipeline_version), ("power_explorer", "0.0.7"))
        self.assertEqual((row3.pipeline_name, row3.pipeline_version), ("power_explorer", "0.0.6"))
        # epoch_generator has no pipeline: nothing to keep, but it was looked at
        self.assertEqual((row2.pipeline_name, row2.pipeline_version), (None, None))
        for row in (row1, row2, row3):
            self.assertIsNotNone(row.pipeline_checked)
        # once: the next scans run no rave
        comments.scan()
        comments.scan(retry=True)
        self.assertEqual(len(self.fake.calls()), 2)

    def test_no_rave_for_a_comment_of_a_session_without_folder_of_vanilla_or_of_no_module(self):
        Session.objects.create(id=S_BOB, user=self.bob)
        make_comment(self.launcher, session=S_BOB, ident=C4)
        make_comment(self.vanilla, session=S_ALICE, ident=V1)
        make_comment(self.launcher, session=S_ALICE, ident=C1, module="")
        comments.scan()
        self.assertEqual(self.fake.calls(), [])
        for ident, source in ((C4, "launcher"), (V1, "vanilla"), (C1, "launcher")):
            row = self.row(ident, source)
            self.assertEqual((row.pipeline_name, row.pipeline_checked), (None, None))

    def test_a_failed_save_is_tried_again_at_update_or_after_a_restart(self):
        self.in_session()
        copy = self.copy_of()
        self.fake.set("comment-settings", status=1, out=settings_answer(
            (copy, None, None, "The session at x has no module power_explorer.")))
        with self.assertLogs("launcher.comments", "WARNING"):
            comments.scan()
        self.assertIsNone(self.row().pipeline_checked)
        self.assertEqual(len(self.fake.calls()), 1)
        # not again at every scan of the indexer
        comments.scan()
        self.assertEqual(len(self.fake.calls()), 1)
        # R itself failed: no answer at all
        self.fake.set("comment-settings", out="", err="Error in loadNamespace(x)", status=1)
        with self.assertLogs("launcher.comments", "WARNING"):
            comments.scan(retry=True)
        self.assertEqual(len(self.fake.calls()), 2)
        self.assertIsNone(self.row().pipeline_checked)
        # a restart forgets what failed: the first scan tries again
        comments._settings_failed.clear()
        with self.assertLogs("launcher.comments", "WARNING"):
            comments.scan()
        self.assertEqual(len(self.fake.calls()), 3)
        # Update tries again
        self.fake.set("comment-settings", status=0, err="", out=settings_answer(
            (copy, "power_explorer", "0.0.7", None)))
        response = self.client.post("/comments/update/")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(len(self.fake.calls()), 4)
        self.assertEqual(self.row().pipeline_version, "0.0.7")

    def test_settings_saved_beside_a_comment_make_it_reproducible(self):
        self.in_session(settings=False)
        comments.scan(rave=mock.Mock(json_result=mock.Mock(return_value={"comments": []})))
        self.assertFalse(self.row().has_settings)
        rave = SavingRave()
        comments.scan(retry=True, rave=rave)
        self.assertTrue((self.copy_of() / "pipeline-settings.rds").is_file())
        self.assertTrue(self.row().has_settings)
        self.assertEqual([timeout for _, timeout in rave.calls], [comments.SETTINGS_TIMEOUT])


class KeepTests(SessionCommentCase):
    """Stop and Delete of a session keep its comments."""

    def run_new(self, kind, words):
        action = new_action(self.owner, kind, S_ALICE, words)
        run_action(action.pk, RaveCommand(self.fake.path))
        action.refresh_from_db()
        return action

    def test_stop_copies_the_comments_after_the_session_stopped(self):
        self.in_session()
        copy = self.copy_of()
        self.fake.set("comment-settings", out=settings_answer(
            (copy, "power_explorer", "0.0.7", None)))
        action = self.run_new("stop", ["session", "stop", S_ALICE])
        self.assertEqual(action.status, "done")
        self.assertTrue((copy / "meta.json").is_file())
        self.assertEqual([call[:2] for call in self.fake.calls()],
                         [["session", "stop"], ["comment", "settings"]])
        self.assertEqual(self.row().pipeline_version, "0.0.7")

    def test_delete_copies_the_comments_before_the_session_goes_even_when_it_fails(self):
        self.in_session()
        copy = self.copy_of()
        self.fake.set("comment-settings", out=settings_answer(
            (copy, "power_explorer", "0.0.7", None)))
        self.fake.set("session-delete", err="rave session delete: it runs", status=1)
        action = self.run_new("delete", ["session", "delete", S_ALICE])
        self.assertEqual(action.status, "failed")
        self.assertTrue((copy / "meta.json").is_file())
        self.assertEqual([call[:2] for call in self.fake.calls()],
                         [["comment", "settings"], ["session", "delete"]])

    def test_a_failing_copy_never_fails_the_stop_or_the_delete(self):
        with mock.patch.object(comments, "scan", side_effect=RuntimeError("disk")), \
                self.assertLogs("launcher", "ERROR"):
            stopped = self.run_new("stop", ["session", "stop", S_ALICE])
            deleted = self.run_new("delete", ["session", "delete", S_ALICE])
        self.assertEqual((stopped.status, deleted.status), ("done", "done"))


class IndexerTests(TestCase):
    def test_the_indexer_scans_at_once_and_then_at_its_pace_until_stopped(self):
        import threading
        seen, twice = [], threading.Event()

        def work():
            seen.append(time.monotonic())
            if len(seen) == 1:
                raise RuntimeError("the first scan fails: the next one still runs")
            if len(seen) >= 2:
                twice.set()

        indexer = comments.CommentIndexer(every=0.05, work=work)
        with self.assertLogs("launcher.comments", level="ERROR"):
            thread = indexer.start()
            self.assertIs(indexer.start(), thread)
            self.assertTrue(twice.wait(5))
        self.assertTrue(indexer.stop())
        self.assertFalse(thread.is_alive())
        count = len(seen)
        time.sleep(0.15)
        self.assertEqual(len(seen), count)
