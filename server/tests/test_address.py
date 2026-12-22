"""When LiveKit is restarted for a new public address, and how that address is read. No network needed."""
import importlib.util
import struct
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path

LOADER = SourceFileLoader("address", str(Path(__file__).resolve().parents[1] / "bin/novrin-talk-address"))
address = importlib.util.module_from_spec(importlib.util.spec_from_loader("address", LOADER))
LOADER.exec_module(address)
OLD, NEW = "192.0.2.1", "198.51.100.77"


class Decide(unittest.TestCase):
    def test_nothing_new_asks_nobody(self):
        ask = lambda: self.fail("LiveKit was asked")
        self.assertEqual(address.decide({"address": OLD}, OLD, ask, 0), (False, {"address": OLD}))
        self.assertEqual(address.decide({"address": OLD}, None, ask, 0), (False, {"address": OLD}))  # offline

    def test_new_address_without_a_call(self):
        self.assertEqual(address.decide({"address": OLD}, NEW, lambda: 0, 0), (True, {"address": NEW}))

    def test_livekit_started_without_a_connection(self):
        self.assertTrue(address.decide({"address": None}, NEW, lambda: 0, 0)[0])

    def test_a_call_is_waited_for_but_not_for_ever(self):
        restart, state = address.decide({"address": OLD}, NEW, lambda: 2, 1000)
        self.assertEqual((restart, state), (False, {"address": OLD, "since": 1000}))
        self.assertFalse(address.decide(state, NEW, lambda: 2, 1000 + address.WAIT - 1)[0])
        self.assertTrue(address.decide(state, NEW, lambda: 0, 1001)[0])
        self.assertEqual(address.decide(state, NEW, lambda: 2, 1000 + address.WAIT), (True, {"address": NEW}))

    def test_the_old_address_comes_back(self):
        self.assertEqual(address.decide({"address": OLD, "since": 5}, OLD, lambda: 2, 6), (False, {"address": OLD}))


class Stun(unittest.TestCase):
    ASK = struct.pack("!HHI", 1, 0, 0x2112A442) + b"twelve bytes"

    def answer(self, ask):
        mapped = bytes(a ^ b for a, b in zip((198, 51, 100, 77), ask[4:8]))
        body = struct.pack("!HH5s3x", 0x8022, 5, b"other") + struct.pack("!HHBBH", 0x20, 8, 0, 1, 1234) + mapped
        return struct.pack("!HH", 0x0101, len(body)) + ask[4:20] + body

    def test_reads_the_address(self):
        self.assertEqual(address.parse_stun(self.answer(self.ASK), self.ASK), NEW)

    def test_ignores_what_is_not_the_answer(self):
        good = self.answer(self.ASK)
        for bad in (b"", good[:19], good[:30], b"\x01\x11" + good[2:], self.answer(self.ASK[:8] + b"other bytes!")):
            self.assertIsNone(address.parse_stun(bad, self.ASK))


if __name__ == "__main__":
    unittest.main()
