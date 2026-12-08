"""Exercise update failures and recovery using disposable fake guest generations."""

import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

SPEC = importlib.util.spec_from_file_location(
    "generation", Path(__file__).parents[1] / "scripts/generation.py"
)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class GenerationTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.store = self.root / "store"
        self.previous = self.make_generation("a")
        self.candidate = self.make_generation("b")
        self.current = self.root / "current"
        self.profile = self.root / "profile"
        self.current.symlink_to(self.previous)
        self.profile.symlink_to(self.previous)
        self.calls = []
        self.fail = None

        def run(args, check, timeout):
            self.assertIs(check, True)
            self.assertLessEqual(timeout, 120)
            self.calls.append(args)
            if self.fail and self.fail(args):
                raise subprocess.CalledProcessError(1, args)
            if args[-1] == "test":
                self.current.unlink()
                self.current.symlink_to(Path(args[-2]).parents[1])

        self.tx = MODULE.Transaction(
            state=self.root,
            roots=self.root / "roots",
            store=self.store,
            current=self.current,
            profile=self.profile,
            run=run,
        )

    def make_generation(self, prefix, service="foundation"):
        path = self.store / (prefix * 32 + "-nixos-system-guest-test")
        (path / "bin").mkdir(parents=True)
        (path / "bin/switch-to-configuration").write_text("fixture")
        directory = path / "etc/kubevirt-guest"
        directory.mkdir(parents=True)
        (directory / "service-id").write_text(service + "\n")
        (directory / "update-protocol").write_text("1\n")
        return path

    def test_stage_arms_deadline_before_activation_and_keeps_old_boot_profile(self):
        self.tx.stage(self.candidate)
        self.assertEqual(
            self.calls[0], ["systemctl", "restart", "kubevirt-guest-rollback.timer"]
        )
        self.assertEqual(self.calls[1][-1], "test")
        self.assertIn("--property=RuntimeMaxSec=90s", self.calls[1])
        self.assertIn("--property=KillMode=control-group", self.calls[1])
        self.assertEqual(self.profile.resolve(), self.previous)
        self.assertEqual((self.tx.roots / "previous").resolve(), self.previous)
        self.assertEqual((self.tx.roots / "candidate").resolve(), self.candidate)

    def test_confirmation_commits_exact_candidate_and_cancels_deadline(self):
        self.tx.stage(self.candidate)
        self.tx.confirm()
        self.assertIn(
            ["nix-env", "--profile", str(self.profile), "--set", str(self.candidate)],
            self.calls,
        )
        self.assertIn(
            [str(self.candidate / "bin/switch-to-configuration"), "boot"], self.calls
        )
        self.assertIsNone(self.tx.read())
        self.assertFalse((self.tx.roots / "previous").exists())

    def test_activation_failure_rolls_back_and_is_reported(self):
        self.fail = lambda args: args[-1] == "test"
        with self.assertRaises(subprocess.CalledProcessError):
            self.tx.stage(self.candidate)
        self.assertIn(
            [str(self.previous / "bin/switch-to-configuration"), "switch"], self.calls
        )
        self.assertIsNone(self.tx.read())

    def test_activation_timeout_rolls_back_and_preserves_the_error(self):
        original = self.tx.run

        def timeout(args, **kwargs):
            if args[-1] == "test":
                raise subprocess.TimeoutExpired(args, 120)
            return original(args, **kwargs)

        self.tx.run = timeout
        with self.assertRaises(subprocess.TimeoutExpired):
            self.tx.stage(self.candidate)
        self.assertIsNone(self.tx.read())
        self.assertIn(
            [str(self.previous / "bin/switch-to-configuration"), "switch"], self.calls
        )

    def test_deadline_cancels_activation_before_waiting_for_its_lock(self):
        events = []

        def run(args, **kwargs):
            events.append("cancel")
            self.assertEqual(
                args, ["systemctl", "stop", "kubevirt-guest-activation.service"]
            )

        def lock(*args):
            events.append("lock")
            self.assertEqual(events, ["cancel", "lock"])

        with (
            mock.patch.object(MODULE, "Transaction", return_value=self.tx),
            mock.patch.object(MODULE.os, "geteuid", return_value=0),
            mock.patch.object(MODULE.os, "umask"),
            mock.patch.object(sys, "argv", ["guest-generation", "rollback"]),
            mock.patch.object(self.tx, "run", side_effect=run),
            mock.patch.object(MODULE.fcntl, "flock", side_effect=lock),
        ):
            MODULE.main()
        self.assertEqual(events, ["cancel", "lock"])

    def test_bootloader_failure_rolls_back(self):
        self.tx.stage(self.candidate)
        self.fail = lambda args: args[-1] == "boot"
        with self.assertRaises(subprocess.CalledProcessError):
            self.tx.confirm()
        self.assertIn(
            [str(self.previous / "bin/switch-to-configuration"), "switch"], self.calls
        )
        self.assertIsNone(self.tx.read())

    def test_confirmation_after_the_deadline_rolls_back(self):
        self.tx.stage(self.candidate)
        deadline = self.tx.read()["deadline"]
        self.tx.now = lambda: deadline + 1
        with self.assertRaisesRegex(ValueError, "deadline expired"):
            self.tx.confirm()
        self.assertIsNone(self.tx.read())
        self.assertNotIn(
            [str(self.candidate / "bin/switch-to-configuration"), "boot"], self.calls
        )

    def test_deadline_expiring_during_commit_still_rolls_back(self):
        self.tx.stage(self.candidate)
        deadline = self.tx.read()["deadline"]
        original = self.tx.run

        def run(args, **kwargs):
            result = original(args, **kwargs)
            if args[-1] == "boot":
                self.tx.now = lambda: deadline + 1
            return result

        self.tx.run = run
        with self.assertRaisesRegex(ValueError, "deadline expired"):
            self.tx.confirm()
        self.assertIsNone(self.tx.read())
        self.assertIn(
            [str(self.previous / "bin/switch-to-configuration"), "switch"], self.calls
        )

    def test_failed_rollback_keeps_recovery_state_and_both_gc_roots(self):
        self.tx.stage(self.candidate)
        self.fail = lambda args: args[-1] == "switch"
        with self.assertRaises(subprocess.CalledProcessError):
            self.tx.rollback()
        self.assertIsNotNone(self.tx.read())
        self.assertEqual((self.tx.roots / "previous").resolve(), self.previous)

    def test_reboot_recovery_does_not_depend_on_the_old_python_process(self):
        self.tx.stage(self.candidate)
        recovered = MODULE.Transaction(
            state=self.root,
            roots=self.tx.roots,
            store=self.store,
            current=self.current,
            profile=self.profile,
            run=self.tx.run,
        )
        recovered.rollback()
        self.assertIsNone(recovered.read())

    def test_duplicate_stage_refuses_to_replace_pending_transaction(self):
        self.tx.stage(self.candidate)
        original = self.tx.pending.read_bytes()
        with self.assertRaises(ValueError):
            self.tx.stage(self.previous)
        self.assertEqual(self.tx.pending.read_bytes(), original)

    def test_wrong_service_or_protocol_is_rejected_before_activation(self):
        wrong = self.make_generation("c", "other-service")
        with self.assertRaises(ValueError):
            self.tx.stage(wrong)
        (wrong / "etc/kubevirt-guest/service-id").write_text("foundation\n")
        (wrong / "etc/kubevirt-guest/update-protocol").write_text("2\n")
        with self.assertRaises(ValueError):
            self.tx.stage(wrong)
        self.assertFalse(self.calls)

    def test_non_store_paths_and_symlink_toplevels_are_rejected(self):
        for value in (self.root, self.store / "not-a-system"):
            with self.assertRaises(ValueError):
                self.tx.stage(value)
        link = self.store / ("d" * 32 + "-nixos-system-guest-test")
        link.symlink_to(self.candidate)
        with self.assertRaises(ValueError):
            self.tx.stage(link)
        self.assertFalse(self.calls)

    def test_confirm_requires_the_candidate_to_be_active(self):
        self.tx.stage(self.candidate)
        self.current.unlink()
        self.current.symlink_to(self.previous)
        with self.assertRaises(ValueError):
            self.tx.confirm()
        self.assertIsNotNone(self.tx.read())

    def test_malformed_pending_state_is_preserved_for_inspection(self):
        self.tx.pending.write_text(json.dumps({"unexpected": "value"}))
        with self.assertRaises(ValueError):
            self.tx.rollback()
        self.assertTrue(self.tx.pending.exists())


if __name__ == "__main__":
    unittest.main()
