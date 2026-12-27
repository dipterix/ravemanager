"""Tests of launcher/logs.py: read_log(), tail_log()."""
import os
import tempfile
import unittest

from launcher.logs import read_log, tail_log


class ReadLogTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.dir = scratch.name
        self.path = os.path.join(self.dir, "a.log")

    def write(self, data, mode="wb"):
        with open(self.path, mode) as handle:
            handle.write(data)

    def test_read_log_of_a_missing_file_is_empty(self):
        self.assertEqual(read_log(self.path + ".none", 7), ("", 7, False))

    def test_read_log_continues_from_the_offset(self):
        self.write(b"one\n")
        text, offset, reset = read_log(self.path)
        self.assertEqual((text, offset, reset), ("one\n", 4, False))
        self.write(b"two\n", "ab")
        self.assertEqual(read_log(self.path, offset), ("two\n", 8, False))
        self.assertEqual(read_log(self.path, 8), ("", 8, False))

    def test_read_log_starts_a_long_file_at_a_line_near_its_end(self):
        self.write(b"aaaa\nbbbb\ncccc\n")
        text, offset, reset = read_log(self.path, 0, 8)
        self.assertEqual((text, offset, reset), ("cccc\n", 15, False))

    def test_read_log_starts_again_when_the_file_shrank(self):
        self.write(b"short\n")
        text, offset, reset = read_log(self.path, 100)
        self.assertEqual((text, offset, reset), ("short\n", 6, True))

    def test_read_log_keeps_a_cut_utf8_character_for_the_next_read(self):
        self.write(b"ab\xc3")
        text, offset, _ = read_log(self.path)
        self.assertEqual((text, offset), ("ab", 2))
        self.write(b"\xa9z", "ab")
        text, offset, _ = read_log(self.path, offset)
        self.assertEqual((text, offset), ("\u00e9z", 5))

    def test_a_log_written_on_windows_reads_as_any_other(self):
        self.write(b"one\r\ntwo\r")
        text, offset, _ = read_log(self.path)
        self.assertEqual((text, offset), ("one\ntwo", 8))
        self.write(b"\nthree\r\n", "ab")
        self.assertEqual(read_log(self.path, offset), ("\nthree\n", 17, False))
        self.assertEqual(read_log(self.path, 17), ("", 17, False))
        self.assertEqual(tail_log(self.path), ("one\ntwo\nthree\n", 3, False))
        self.assertEqual(tail_log(self.path, 2), ("two\nthree\n", 2, True))
        # a carriage return of a progress bar stays
        self.write(b"10%\r20%")
        self.assertEqual(read_log(self.path)[0], "10%\r20%")

    def test_read_log_replaces_nul_and_bad_bytes(self):
        self.write(b"a\x00b\xffc\n")
        text, offset, _ = read_log(self.path)
        self.assertEqual(text[0], "a")
        self.assertEqual(text[1], "?")
        self.assertEqual(text[2:4], "b?")
        self.assertEqual(text, "a?b?c\n")
        self.assertEqual(offset, 6)
