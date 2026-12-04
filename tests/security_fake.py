#!/usr/bin/env python3
"""Un `security` de macOS falso para los tests de cuentas: el llavero es un JSON en $KC_FAKE ({servicio: secreto}).
Entiende lo que usa lib/accounts.py: list-keychains, find-generic-password -a -s -w, add-generic-password -U -a -s -w,
delete-generic-password -a -s. Cada escritura queda en $KC_FAKE.log (servicio, sin el secreto). Nunca toca el real."""
import json
import os
import sys

DB = os.environ["KC_FAKE"]


def load():
    try:
        with open(DB) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def opt(args, flag):
    return args[args.index(flag) + 1] if flag in args[:-1] else None


def main(argv):
    cmd, args = (argv[0] if argv else ""), argv[1:]
    kc = load()
    if cmd == "list-keychains":
        print('    "/Users/x/Library/Keychains/login.keychain-db"')
        return 0
    svc = opt(args, "-s")
    if cmd == "find-generic-password":
        if svc not in kc:
            print("security: SecKeychainSearchCopyNext: The specified item could not be found in the keychain.", file=sys.stderr)
            return 44
        print(kc[svc])
        return 0
    if cmd == "add-generic-password":
        if svc in kc and "-U" not in args:
            return 45
        kc[svc] = opt(args, "-w")
    elif cmd == "delete-generic-password":
        if kc.pop(svc, None) is None:
            return 44
    else:
        return 1
    with open(DB, "w") as f:
        json.dump(kc, f)
    with open(DB + ".log", "a") as f:
        f.write(f"{cmd} {svc}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
