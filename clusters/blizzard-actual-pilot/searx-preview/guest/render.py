"""Render public-key provisioning only; NixOS owns all software and units."""

import json
from pathlib import Path


def render():
    return (
        "#cloud-config\n"
        + json.dumps(
            {
                "disable_root": True,
                "ssh_pwauth": False,
                "users": [
                    {
                        "name": "guest-admin",
                        "lock_passwd": True,
                        "ssh_authorized_keys": [],
                    }
                ],
            },
            indent=2,
        )
        + "\n"
    )


if __name__ == "__main__":
    (Path(__file__).parents[1] / "app/user-data.yaml").write_text(render())
