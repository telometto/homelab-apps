"""Check the built scratch disk archive; never run or publish the container."""

import argparse
import json
import tarfile


def check(path):
    with tarfile.open(path) as archive:
        manifest = json.load(archive.extractfile("manifest.json"))
        if len(manifest) != 1 or len(manifest[0]["Layers"]) != 1:
            raise ValueError("expected exactly one scratch image and one disk layer")
        configuration = json.load(archive.extractfile(manifest[0]["Config"]))
        if configuration["config"]["User"] != "107":
            raise ValueError("container disk must use UID 107")
        with tarfile.open(
            fileobj=archive.extractfile(manifest[0]["Layers"][0])
        ) as layer:
            entries = {m.name.removeprefix("./"): m for m in layer.getmembers()}
            files = {name for name, member in entries.items() if not member.isdir()}
            if files != {"disk/disk.qcow2"}:
                raise ValueError("outer image must contain only the guest disk")
            disk = entries["disk/disk.qcow2"]
            if not disk.isfile() or (disk.uid, disk.gid, disk.mode) != (
                107,
                107,
                0o444,
            ):
                raise ValueError(
                    "disk must be a read-only regular file owned by 107:107"
                )
            with layer.extractfile(disk) as source:
                if source.read(4) != b"QFI\xfb":
                    raise ValueError("disk does not contain a qcow2 image")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive")
    check(parser.parse_args().archive)
