"""Tests of launcher/permissions.py: the modes, their defaults and the rule
of can(), and the admin's octal fields (launcher/admin.py).

The rule: a superuser may do everything. For anyone else the digit is the
owner's when they are the item's owner or have a UserPermission row for it,
the group's when they are in the item's group, else other's; they have that
digit of the item's mode AND that digit of their own mode without their
groups' umasks (OR'ed). When an admin item has no ItemPermission row and one
of their groups has a GroupPermission row for it, the group's digit of their
own mode without the umasks applies directly.
"""
from django.contrib.auth import get_user_model
from django.contrib.auth.models import AnonymousUser, Group
from django.test import TestCase

from launcher.admin import GroupPermissionForm, ItemPermissionForm, UserPermissionForm
from launcher.models import GroupPermission, ItemPermission, UserPermission
from launcher.permissions import (
    ADMIN, HIDDEN, ITEMS, NORMAL, READ, RUN, WRITE, Rights, can, mode_text, run_need,
)

User = get_user_model()

NORMAL_ITEM = "config.subjects"
ADMIN_ITEM = "config.update_rave"
HIDDEN_ITEM = "config.snippets"  # given the mode HIDDEN by a row


class PermissionTests(TestCase):
    def setUp(self):
        self.alice = User.objects.create_user("alice", password="pw")
        self.bob = User.objects.create_user("bob", password="pw")
        self.owner = User.objects.create_superuser("owner", password="pw")
        self.lab = Group.objects.create(name="lab")
        self.alice.groups.add(self.lab)

    def rights(self, user=None):
        return Rights(user or self.alice)

    # ---- the items ------------------------------------------------------------------

    def test_the_items_and_their_default_modes(self):
        self.assertEqual({key: item.mode for key, item in ITEMS.items()}, {
            "config.subjects": NORMAL,
            "config.templates": NORMAL,
            "config.template_default": ADMIN,
            "config.snippets": ADMIN,
            "config.r_packages": ADMIN,
            "config.python_packages": ADMIN,
            "config.update_rave": ADMIN,
        })
        self.assertEqual((NORMAL, ADMIN, HIDDEN), (0o755, 0o744, 0o700))
        self.assertEqual([mode_text(mode) for mode in (NORMAL, ADMIN, HIDDEN, 0o7)],
                         ["0755", "0744", "0700", "0007"])
        # running a normal item needs x; an admin item w and x
        self.assertEqual(run_need(NORMAL_ITEM), RUN)
        self.assertEqual(run_need(ADMIN_ITEM), WRITE | RUN)

    def test_an_unknown_item_is_an_error(self):
        with self.assertRaisesRegex(ValueError, "No permission item config.nothing."):
            self.rights().digit("config.nothing")
        with self.assertRaises(ValueError):
            Rights(self.owner).view("config.nothing")

    # ---- the defaults (no rows) -----------------------------------------------------------

    def test_with_no_rows_a_person_sees_and_runs_normal_items_and_only_sees_admin_ones(self):
        for user in (self.alice, self.bob):  # in a group, and in none
            with self.subTest(user=user.username):
                rights = self.rights(user)
                # other's digit: 5 of 0755, 4 of 0744
                self.assertEqual(rights.digit(NORMAL_ITEM), 5)
                self.assertEqual(rights.digit(ADMIN_ITEM), 4)
                self.assertEqual((rights.view(NORMAL_ITEM), rights.run(NORMAL_ITEM)), (True, True))
                self.assertEqual((rights.view(ADMIN_ITEM), rights.run(ADMIN_ITEM)), (True, False))

    def test_an_item_given_the_hidden_mode_is_neither_seen_nor_run(self):
        ItemPermission.objects.create(item=HIDDEN_ITEM, mode=HIDDEN)
        for user in (self.alice, self.bob):
            with self.subTest(user=user.username):
                rights = self.rights(user)
                # other's digit: 0 of 0700
                self.assertEqual(rights.digit(HIDDEN_ITEM), 0)
                self.assertEqual((rights.view(HIDDEN_ITEM), rights.run(HIDDEN_ITEM)),
                                 (False, False))

    def test_a_superuser_may_do_everything_and_nobody_signed_in_nothing(self):
        UserPermission.objects.create(user=self.owner, item=ADMIN_ITEM, mode=0)
        ItemPermission.objects.create(item=HIDDEN_ITEM, mode=0)
        rights = Rights(self.owner)
        for item in ITEMS:
            self.assertEqual(rights.digit(item), 7, item)
            self.assertTrue(rights.run(item), item)
        rights = Rights(AnonymousUser())
        for item in ITEMS:
            self.assertEqual(rights.digit(item), 0, item)

    # ---- the owner's examples -------------------------------------------------------------

    def test_a_user_row_of_0777_lets_alice_update_rave(self):
        UserPermission.objects.create(user=self.alice, item=ADMIN_ITEM, mode=0o777)
        rights = self.rights()
        # the owner's digit: 7 of 0744, and 7 of 0777 without lab's 0022
        self.assertEqual(rights.digit(ADMIN_ITEM), 7)
        self.assertTrue(rights.run(ADMIN_ITEM))
        self.assertTrue(can(self.alice, ADMIN_ITEM, WRITE | RUN))
        # bob has no row: other's digit
        self.assertFalse(self.rights(self.bob).run(ADMIN_ITEM))

    def test_a_user_row_of_0444_only_shows_the_card(self):
        UserPermission.objects.create(user=self.alice, item=NORMAL_ITEM, mode=0o444)
        rights = self.rights()
        self.assertEqual(rights.digit(NORMAL_ITEM), 4)
        self.assertEqual((rights.view(NORMAL_ITEM), rights.run(NORMAL_ITEM)), (True, False))
        # and a row of 0 hides it
        UserPermission.objects.filter(user=self.alice).update(mode=0)
        self.assertFalse(self.rights().view(NORMAL_ITEM))

    def test_a_group_umask_of_03xx_only_shows_the_card(self):
        GroupPermission.objects.create(group=self.lab, item=ADMIN_ITEM, umask=0o322)
        UserPermission.objects.create(user=self.alice, item=ADMIN_ITEM, mode=0o777)
        rights = self.rights()
        # the owner's digit: 7 of 0744 and 4 of 0777 & ~0322
        self.assertEqual(rights.digit(ADMIN_ITEM), 4)
        self.assertEqual((rights.view(ADMIN_ITEM), rights.run(ADMIN_ITEM)), (True, False))

    def test_the_item_s_owner_gets_the_owner_digit(self):
        ItemPermission.objects.create(item=ADMIN_ITEM, owner=self.alice, mode=ADMIN)
        self.assertTrue(self.rights().run(ADMIN_ITEM))
        self.assertFalse(self.rights(self.bob).run(ADMIN_ITEM))
        # an item mode without w for its owner: not even its owner runs it
        ItemPermission.objects.filter(item=ADMIN_ITEM).update(mode=0o544)
        self.assertFalse(self.rights().run(ADMIN_ITEM))
        self.assertTrue(self.rights().view(ADMIN_ITEM))

    def test_the_item_s_group_gets_the_group_digit_with_its_umask(self):
        ItemPermission.objects.create(item=ADMIN_ITEM, group=self.lab, mode=0o774)
        # the group's digit 7, and 5 of 0777 & ~0022 (the default umask
        # takes w away): x but not w, so an admin item does not run
        self.assertEqual(self.rights().digit(ADMIN_ITEM), 5)
        self.assertFalse(self.rights().run(ADMIN_ITEM))
        # lab takes nothing away from the group digit: it runs
        GroupPermission.objects.create(group=self.lab, item=ADMIN_ITEM, umask=0o002)
        self.assertEqual(self.rights().digit(ADMIN_ITEM), 7)
        self.assertTrue(self.rights().run(ADMIN_ITEM))
        # bob is not in lab: other's digit, 4
        self.assertEqual(self.rights(self.bob).digit(ADMIN_ITEM), 4)

    def test_a_group_umask_without_an_item_row_controls_an_admin_item(self):
        perm = GroupPermission.objects.create(group=self.lab, item=ADMIN_ITEM, umask=0o000)
        self.assertEqual(self.rights().digit(ADMIN_ITEM), 7)
        self.assertTrue(self.rights().run(ADMIN_ITEM))
        self.assertEqual(self.rights(self.bob).digit(ADMIN_ITEM), 4)
        self.assertFalse(self.rights(self.bob).run(ADMIN_ITEM))
        for umask, expected_digit, can_view, can_run in (
            (0o002, 7, True, True),
            (0o022, 5, True, False),
            (0o033, 4, True, False),
            (0o077, 0, False, False),
        ):
            with self.subTest(umask=mode_text(umask)):
                GroupPermission.objects.filter(pk=perm.pk).update(umask=umask)
                rights = self.rights()
                self.assertEqual(rights.digit(ADMIN_ITEM), expected_digit)
                self.assertEqual((rights.view(ADMIN_ITEM), rights.run(ADMIN_ITEM)),
                                 (can_view, can_run))
        # a second group with no row still ORs in the default 0022
        GroupPermission.objects.filter(pk=perm.pk).update(umask=0o000)
        other = Group.objects.create(name="other")
        self.alice.groups.add(other)
        self.assertEqual(self.rights().digit(ADMIN_ITEM), 5)
        self.assertFalse(self.rights().run(ADMIN_ITEM))
        GroupPermission.objects.create(group=other, item=ADMIN_ITEM, umask=0o000)
        self.assertTrue(self.rights().run(ADMIN_ITEM))
        # an explicit UserPermission still overrides the group umask
        user_perm = UserPermission.objects.create(user=self.alice, item=ADMIN_ITEM, mode=0o444)
        self.assertEqual(self.rights().digit(ADMIN_ITEM), 4)
        self.assertFalse(self.rights().run(ADMIN_ITEM))
        user_perm.delete()
        # an explicit ItemPermission still overrides the group-umask shortcut
        item_perm = ItemPermission.objects.create(item=ADMIN_ITEM, mode=HIDDEN)
        self.assertEqual(self.rights().digit(ADMIN_ITEM), 0)
        self.assertFalse(self.rights().view(ADMIN_ITEM))
        self.alice.groups.remove(other)
        ItemPermission.objects.filter(pk=item_perm.pk).update(group=other, mode=0o774)
        self.assertEqual(self.rights().digit(ADMIN_ITEM), 4)
        self.assertFalse(self.rights().run(ADMIN_ITEM))

    def test_the_umasks_of_several_groups_are_ored(self):
        other = Group.objects.create(name="other")
        GroupPermission.objects.create(group=self.lab, item=NORMAL_ITEM, umask=0o000)
        self.assertTrue(self.rights().run(NORMAL_ITEM))
        # other takes x away from other's digit; it has no row for the
        # template item, so the default 0022 counts there
        GroupPermission.objects.create(group=other, item=NORMAL_ITEM, umask=0o001)
        self.alice.groups.add(other)
        rights = self.rights()
        self.assertEqual(rights.digit(NORMAL_ITEM), 4)
        self.assertFalse(rights.run(NORMAL_ITEM))
        self.assertTrue(rights.view(NORMAL_ITEM))
        self.assertEqual(rights._umask("config.templates"), 0o022)
        self.assertEqual(rights._umask(NORMAL_ITEM), 0o001)

    def test_rights_read_four_queries_and_table_gives_every_item(self):
        with self.assertNumQueries(4):
            rights = self.rights()
            table = rights.table()
        self.assertEqual(set(table), set(ITEMS))
        self.assertEqual(table[NORMAL_ITEM], {"view": True, "run": True})
        self.assertEqual(table[ADMIN_ITEM], {"view": True, "run": False})
        with self.assertNumQueries(1):
            Rights(self.owner).table()
        self.assertEqual(READ, 4)


class OctalFieldTests(TestCase):
    def setUp(self):
        self.alice = User.objects.create_user("alice", password="pw")
        self.lab = Group.objects.create(name="lab")

    def test_modes_are_typed_and_shown_in_octal(self):
        form = ItemPermissionForm(data={"item": ADMIN_ITEM, "mode": "0750"})
        self.assertTrue(form.is_valid(), form.errors)
        row = form.save()
        self.assertEqual(row.mode, 0o750)
        self.assertIn('value="0750"', str(ItemPermissionForm(instance=row)["mode"]))
        # the inlines' forms: their user or group is the page's
        form = UserPermissionForm(data={"item": NORMAL_ITEM, "mode": "444"},
                                  instance=UserPermission(user=self.alice))
        self.assertTrue(form.is_valid(), form.errors)
        self.assertEqual(form.save().mode, 0o444)
        form = GroupPermissionForm(data={"item": NORMAL_ITEM, "umask": "022"},
                                   instance=GroupPermission(group=self.lab))
        self.assertTrue(form.is_valid(), form.errors)
        self.assertEqual(form.save().umask, 0o022)

    def test_a_mode_that_is_not_three_octal_digits_or_an_unknown_item_is_refused(self):
        for mode in ("0758", "75", "07555", "rwx", "", "0x1ff"):
            with self.subTest(mode=mode):
                form = ItemPermissionForm(data={"item": ADMIN_ITEM, "mode": mode})
                self.assertFalse(form.is_valid())
                self.assertIn("mode", form.errors)
        form = ItemPermissionForm(data={"item": "config.nothing", "mode": "0755"})
        self.assertFalse(form.is_valid())
        self.assertIn("item", form.errors)
        # a row whose item is no longer one keeps it as a choice
        row = ItemPermission.objects.create(item="config.gone", mode=0o700)
        choices = dict(ItemPermissionForm(instance=row).fields["item"].choices)
        self.assertEqual(choices["config.gone"], "config.gone (not an item)")
