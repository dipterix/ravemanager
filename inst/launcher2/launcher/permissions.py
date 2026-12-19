"""Who may see and do what on the pages: Unix-like modes on named items.

An item is a card of a page and what its buttons run (ITEMS). A mode has
three octal digits, owner / group / other; each digit holds r (READ, 4: see
the card), w (WRITE, 2: change) and x (RUN, 1: run).

Three tables, edited in the admin pages; no row means the default:

- ItemPermission(item, owner, group, mode): the item's owner (default none:
  only superusers), its group (default none) and its mode (default the
  item's own in ITEMS: 0755 for a normal item, 0744 for an admin item; a
  row of HIDDEN, 0700, hides the card from everyone else).
- UserPermission(user, item, mode): what the person may have; default 0777.
- GroupPermission(group, item, umask): what the group takes away; default
  0022. A person in several groups gets every group's umask (OR'ed); one in
  no group the default.

can(): superusers may do everything. For anyone else the digit is the
owner's when the person is the item's owner or has a UserPermission row for
it, the group's when they are in the item's group, else other's. They have
that digit of the item's mode AND that digit of their own mode without the
umasks; what they need must all be in it. When an admin item has no
ItemPermission row and any of the person's groups has a GroupPermission row
for it, the group's digit of their own mode without the umasks applies
directly (so a group umask such as 0000 or 0002 grants run access, while the
default 0022 stays read-only). Seeing a card needs READ; running a normal
item's buttons RUN, an admin item's WRITE and RUN.

So with no rows at all, everyone sees every card and runs the normal items;
admin items are the superusers' (and of whoever the admin pages give them
to). Admin Tools and its Launcher settings are the superusers' alone, with
no item.
"""
from dataclasses import dataclass

READ, WRITE, RUN = 4, 2, 1
NORMAL, ADMIN, HIDDEN = 0o755, 0o744, 0o700
USER_MODE = 0o777
GROUP_UMASK = 0o022
MODE_MAX = 0o777


@dataclass(frozen=True)
class Item:
    label: str
    mode: int

    @property
    def admin(self) -> bool:
        # an item that other people cannot run by default
        return not (self.mode & RUN)


ITEMS = {
    "config.subjects": Item("Configuration: Add new subjects", NORMAL),
    "config.templates": Item("Configuration: Templates (add)", NORMAL),
    "config.template_default": Item("Configuration: Templates (make a template brain the default)",
                                    ADMIN),
    "config.snippets": Item("Configuration: Code snippets", ADMIN),
    "config.r_packages": Item("Configuration: R packages (add, reinstall)", ADMIN),
    "config.python_packages": Item("Configuration: Python packages (add)", ADMIN),
    "config.update_rave": Item("Configuration: Update RAVE", ADMIN),
}


def mode_text(mode: int) -> str:
    """A mode as four octal digits, as in 0755."""
    return f"0{mode:03o}"


def run_need(item: str) -> int:
    """What running the item's buttons needs: WRITE and RUN for an admin
    item, RUN for a normal one."""
    return WRITE | RUN if ITEMS[item].admin else RUN


class Rights:
    """The rights of one person on every item, read with four queries."""

    def __init__(self, user):
        from .models import GroupPermission, ItemPermission, UserPermission

        self.user = user
        self.superuser = bool(getattr(user, "is_superuser", False))
        self.signed_in = bool(getattr(user, "is_authenticated", False))
        self.items = {row.item: row for row in ItemPermission.objects.all()}
        if not self.signed_in or self.superuser:
            self.modes, self.group_ids, self.umasks = {}, set(), {}
            return
        self.modes = {row.item: row.mode for row in UserPermission.objects.filter(user=user)}
        self.group_ids = set(user.groups.values_list("id", flat=True))
        self.umasks = {}
        for row in GroupPermission.objects.filter(group_id__in=self.group_ids):
            self.umasks.setdefault(row.item, {})[row.group_id] = row.umask

    def _umask(self, item: str) -> int:
        if not self.group_ids:
            return GROUP_UMASK
        rows = self.umasks.get(item, {})
        umask = 0
        for group_id in self.group_ids:
            umask |= rows.get(group_id, GROUP_UMASK)
        return umask

    def digit(self, item: str) -> int:
        """The bits the person has on `item` (0 to 7); 7 for a superuser."""
        if item not in ITEMS:
            raise ValueError(f"No permission item {item}.")
        if self.superuser:
            return 7
        if not self.signed_in:
            return 0
        row = self.items.get(item)
        mode = row.mode if row is not None else ITEMS[item].mode
        owner_id = row.owner_id if row is not None else None
        group_id = row.group_id if row is not None else None
        own = self.modes.get(item, USER_MODE) & ~self._umask(item)
        if (owner_id is not None and owner_id == self.user.pk) or item in self.modes:
            shift = 6
        elif group_id is not None and group_id in self.group_ids:
            shift = 3
        elif row is None and item in self.umasks and ITEMS[item].admin:
            return (own >> 3) & 7
        else:
            shift = 0
        return (mode >> shift) & (own >> shift) & 7

    def can(self, item: str, need: int) -> bool:
        return self.digit(item) & need == need

    def view(self, item: str) -> bool:
        return self.can(item, READ)

    def run(self, item: str) -> bool:
        return self.can(item, run_need(item))

    def table(self) -> dict:
        """{item: {"view": bool, "run": bool}} for the templates."""
        return {item: {"view": self.view(item), "run": self.run(item)} for item in ITEMS}


def can(user, item: str, need: int) -> bool:
    """Whether `user` has every bit of `need` on `item`."""
    return Rights(user).can(item, need)
