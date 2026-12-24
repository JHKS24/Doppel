#!/usr/bin/env python3
from pathlib import Path
import argparse,hashlib,json,sys

def inventory(root: Path) -> dict[str,str]:
    files=[]
    for sub in ["app/src","server/src"]:
        files.extend(p for p in (root/sub).rglob("*") if p.is_file())
    for sub in ["meson.build","meson_options.txt","app/meson.build","server/meson.build","build.gradle","server/build.gradle"]:
        p=root/sub
        if p.is_file(): files.append(p)
    return {p.relative_to(root).as_posix():hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(files)}

def verify(root: Path):
    data=json.loads((root/"CONTINUITY_SOURCE.json").read_text())
    if data.get("format") != 1 or data.get("files") != inventory(root):
        raise ValueError("Integrated engine source differs from its build-input manifest; review changes and regenerate explicitly, do not use a stale engine.")
    print(f"Verified integrated native source: {len(data['files'])} files")

def main():
    parser=argparse.ArgumentParser();parser.add_argument("operation",choices=["create","verify"]);parser.add_argument("source",type=Path);args=parser.parse_args()
    if args.operation=="create":
        value={"format":1,"upstream":"2926c06c5dc3064ae6d8db706f1a98a37cfcf3f0","note":"Unsigned input fingerprint, not an upstream release or executable verification", "files":inventory(args.source)}
        (args.source/"CONTINUITY_SOURCE.json").write_text(json.dumps(value,indent=2)+"\n")
    else: verify(args.source)
if __name__=="__main__":
    try: main()
    except (OSError,ValueError,KeyError) as error: print(str(error),file=sys.stderr);sys.exit(1)
