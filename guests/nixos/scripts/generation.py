"""Explicit two-phase NixOS generation updates on a retained guest root."""

import argparse
import fcntl
import json
import math
import os
import re
import subprocess
import time
from pathlib import Path


class Transaction:
    def __init__(
        self,
        state=Path("/var/lib/kubevirt-guest"),
        roots=Path("/nix/var/nix/gcroots/kubevirt-guest"),
        store=Path("/nix/store"),
        current=Path("/run/current-system"),
        profile=Path("/nix/var/nix/profiles/system"),
        run=subprocess.run,
        now=time.time,
    ):
        self.state, self.roots, self.store = state, roots, store
        self.current, self.profile, self.run = current, profile, run
        self.now = now
        self.pending = state / "update.json"

    def command(self, *args, timeout=30):
        self.run([str(a) for a in args], check=True, timeout=timeout)

    @staticmethod
    def sync_directory(path):
        descriptor = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(descriptor)
        finally:
            os.close(descriptor)

    def generation(self, value):
        path = Path(value)
        if (
            path.parent != self.store
            or not re.fullmatch(
                r"[0-9a-z]{32}-nixos-system-[A-Za-z0-9._+-]+", path.name
            )
            or path.is_symlink()
            or not (path / "bin/switch-to-configuration").is_file()
        ):
            raise ValueError("expected a realized NixOS toplevel in the Nix store")
        for name in ("service-id", "update-protocol"):
            here = self.current / "etc/kubevirt-guest" / name
            there = path / "etc/kubevirt-guest" / name
            if here.read_text() != there.read_text():
                raise ValueError("guest identity or update protocol mismatch")
        return path

    def read(self):
        if not self.pending.exists():
            return None
        data = json.loads(self.pending.read_text())
        if (
            set(data) != {"previous", "candidate", "deadline"}
            or type(data["deadline"]) not in (int, float)
            or not math.isfinite(data["deadline"])
        ):
            raise ValueError("invalid pending transaction")
        return {
            "previous": self.generation(data["previous"]),
            "candidate": self.generation(data["candidate"]),
            "deadline": data["deadline"],
        }

    def clear(self):
        self.pending.unlink()
        self.sync_directory(self.state)
        for name in ("previous", "candidate"):
            (self.roots / name).unlink(missing_ok=True)
        self.sync_directory(self.roots)

    def stage(self, value):
        if self.read() is not None:
            raise ValueError("confirm or roll back the existing pending update first")
        candidate = self.generation(value)
        previous = self.generation(self.current.resolve())
        if previous == candidate:
            raise ValueError("candidate is already active")
        if self.profile.resolve() != previous:
            raise ValueError("active generation differs from the boot profile")
        self.roots.mkdir(mode=0o700, parents=True, exist_ok=True)
        for name, target in (("previous", previous), ("candidate", candidate)):
            link = self.roots / name
            link.unlink(missing_ok=True)
            link.symlink_to(target)
        self.sync_directory(self.roots)
        temporary = self.pending.with_suffix(".tmp")
        with temporary.open("w") as output:
            json.dump(
                {
                    "previous": str(previous),
                    "candidate": str(candidate),
                    "deadline": self.now() + 180,
                },
                output,
            )
            output.flush()
            os.fsync(output.fileno())
        temporary.replace(self.pending)
        self.sync_directory(self.state)
        # The rollback deadline is armed before activation can affect SSH.
        try:
            self.command("systemctl", "restart", "kubevirt-guest-rollback.timer")
            self.command(
                "systemd-run",
                "--unit=kubevirt-guest-activation",
                "--wait",
                "--collect",
                "--property=RuntimeMaxSec=90s",
                "--property=TimeoutStopSec=15s",
                "--property=KillMode=control-group",
                candidate / "bin/switch-to-configuration",
                "test",
                timeout=120,
            )
        except BaseException:
            self.rollback()
            raise

    def confirm(self):
        data = self.read()
        if data is None:
            raise ValueError("there is no pending update")
        if self.now() >= data["deadline"]:
            self.rollback()
            raise ValueError("confirmation deadline expired")
        candidate = data["candidate"]
        if self.current.resolve() != candidate:
            raise ValueError("candidate is not the active generation")
        try:
            self.command("nix-env", "--profile", self.profile, "--set", candidate)
            self.command(candidate / "bin/switch-to-configuration", "boot")
            if self.now() >= data["deadline"]:
                raise ValueError("confirmation deadline expired while committing")
        except BaseException:
            self.rollback()
            raise
        self.command("systemctl", "stop", "kubevirt-guest-rollback.timer")
        self.clear()

    def rollback(self):
        data = self.read()
        if data is None:
            return
        previous = data["previous"]
        self.command("nix-env", "--profile", self.profile, "--set", previous)
        self.command(previous / "bin/switch-to-configuration", "switch")
        self.command("systemctl", "stop", "kubevirt-guest-rollback.timer")
        self.clear()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("stage").add_argument("generation")
    for name in ("confirm", "rollback", "status"):
        commands.add_parser(name)
    args = parser.parse_args()
    if os.geteuid() != 0:
        parser.error("run inside the guest as root")
    os.umask(0o077)
    transaction = Transaction()
    transaction.state.mkdir(mode=0o700, parents=True, exist_ok=True)
    if args.action == "rollback":
        # Cancel activation before waiting on its transaction lock. The deadline
        # must be able to stop the entire activation process group, even if the
        # originating SSH session or systemd-run client is stuck.
        transaction.run(
            ["systemctl", "stop", "kubevirt-guest-activation.service"],
            check=False,
            timeout=20,
        )
    with (transaction.state / "update.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if args.action == "stage":
            transaction.stage(args.generation)
        elif args.action == "status":
            print(json.dumps(transaction.read(), default=str))
        else:
            getattr(transaction, args.action)()


if __name__ == "__main__":
    main()
