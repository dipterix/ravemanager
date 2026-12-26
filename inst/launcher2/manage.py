#!/usr/bin/env python
"""Django's command-line utility for administrative tasks.

Run it as `python -B -E -s manage.py ...`. Before `runlauncher`, the data
folder is made and its settings.dcf gets a SecretKey and a Port when they
are missing.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def main():
    """Run administrative tasks."""
    # Python puts the script's folder on sys.path itself, but for the small
    # Python of the Windows installer (python.org's embeddable package)
    if HERE not in sys.path:
        sys.path.insert(0, HERE)
    os.environ.setdefault("DJANGO_SETTINGS_MODULE", "launcher2.settings")
    if sys.argv[1:2] == ["runlauncher"]:
        from launcher.dcf import data_dir, prepare_data_dir

        prepare_data_dir(data_dir())
    try:
        from django.core.management import execute_from_command_line
    except ImportError as exc:
        raise ImportError(
            "Couldn't import Django. Are you sure it's installed and "
            "available on your PYTHONPATH environment variable? Did you "
            "forget to activate a virtual environment?"
        ) from exc
    execute_from_command_line(sys.argv)


if __name__ == "__main__":
    main()
