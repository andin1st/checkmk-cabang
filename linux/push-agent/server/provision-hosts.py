#!/usr/bin/env python3
"""Buat host + rule datasource + discovery + activate di Checkmk
untuk host baru dari pending-hosts.json. Jalan di server Checkmk."""
import json, subprocess, sys, uuid
from pathlib import Path
BASE = Path("/mnt/Main-disk/checkmk-data")
PENDING = BASE / "pending-hosts.json"
CONTAINER = "ix-checkmk-server-checkmk-1"
def sh(cmd):
    print("+", cmd)
    return subprocess.run(cmd, shell=True, text=True, capture_output=True)
def main():
    if not PENDING.exists():
        print("tidak ada host baru"); return
    hosts = json.loads(PENDING.read_text())
    if not hosts:
        print("tidak ada host baru"); return
    for hostname, info in list(hosts.items()):
        asset, branch = info.get("asset",""), (info.get("branch","") or "lombok").lower()
        folder = f"cabang_{branch}"
        code = f'''
import uuid
from pathlib import Path
base = Path("/opt/omd/sites/cmk/etc/check_mk/conf.d/wato/{folder}")
base.mkdir(parents=True, exist_ok=True)
hosts = base / "hosts.mk"; rules = base / "rules.mk"
h = hosts.read_text() if hosts.exists() else ""
if "'{hostname}'" not in h:
    hosts.write_text(h + """
all_hosts += ['{hostname}']
host_tags.update({{'{hostname}': {{'site': 'cmk', 'ip-v4-only': 'ip-v4-only', 'cmk-agent': 'cmk-agent', 'prod': 'prod', 'lan': 'lan'}}}})
host_attributes.update({{'{hostname}': {{'alias': '{asset}', 'ipaddress': '127.0.0.1'}}}})
ipaddresses.update({{'{hostname}': '127.0.0.1'}})
""")
r = rules.read_text() if rules.exists() else ""
if "{hostname}" not in r:
    rules.write_text(r + f"""
datasource_programs = datasource_programs + [{{'id': '{{uuid.uuid4()}}', 'value': '/opt/omd/sites/cmk/local/bin/push_datasource.sh <HOST>', 'condition': {{'host_name': ['{hostname}']}}, 'options': {{'description': 'Push agent {hostname}'}}}}] if 'datasource_programs' in dir() else [{{'id': '{{uuid.uuid4()}}', 'value': '/opt/omd/sites/cmk/local/bin/push_datasource.sh <HOST>', 'condition': {{'host_name': ['{hostname}']}}, 'options': {{'description': 'Push agent {hostname}'}}}}]
""")
print("config ok {hostname}")
'''
        r = sh(f"docker exec -i {CONTAINER} python3 - <<'PYEOF'\n{code}\nPYEOF")
        print(r.stdout, r.stderr)
        r = sh(f"docker exec -u cmk {CONTAINER} bash -lc 'cmk -v -II {hostname}; cmk -O'")
        print(r.stdout[-2000:], r.stderr[-500:])
        if r.returncode == 0:
            del hosts[hostname]
    PENDING.write_text(json.dumps(hosts, indent=2))
if __name__ == "__main__":
    main()
