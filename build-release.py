#!/usr/bin/env python3
"""Build the standalone installer from the repository's source files."""

from pathlib import Path
import re
import hashlib

ROOT = Path(__file__).resolve().parent
PAYLOAD = ROOT / "payload"
FILES = (
    "admin-kdf.sh", "manage.sh", "odu-api.sh", "radio-probe.sh",
    "radio-worker.sh", "reset-password.sh", "start.sh", "usage-worker.sh",
    "index.html", "aod-panel-api.cgi", "cert.cnf", "lighttpd.conf",
)
MARKER = "NOKIA_CONSOLE_PAYLOAD_END"


def main() -> None:
    source = (ROOT / "install.sh").read_text(encoding="utf-8")
    loader = ["stage_payload() {"]
    for name in FILES:
        content = (PAYLOAD / name).read_text(encoding="utf-8")
        if MARKER in content.splitlines():
            raise ValueError(f"Heredoc delimiter collision: {name}")
        loader.append(f'    cat > "$T/{name}" <<\'{MARKER}\'')
        loader.append(content.rstrip("\n"))
        loader.append(MARKER)
    loader.append("}")
    result, count = re.subn(
        r"# BEGIN PAYLOAD LOADER\n.*?\n# END PAYLOAD LOADER",
        lambda _: "\n".join(loader), source, flags=re.S,
    )
    if count != 1:
        raise RuntimeError("Expected one payload loader")
    output = ROOT / "aod-console-v1.sh"
    output.parent.mkdir(exist_ok=True)
    output.write_text(result, encoding="utf-8", newline="\n")
    output.chmod(0o755)
    checksum = hashlib.sha256(output.read_bytes()).hexdigest()
    (ROOT / "SHA256SUMS").write_text(f"{checksum}  {output.name}\n", encoding="ascii", newline="\n")
    print(output)


if __name__ == "__main__":
    main()
