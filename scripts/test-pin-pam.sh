#!/usr/bin/env bash
# Runs INSIDE the built image (scripts/validate-image.sh feeds it to
# `podman run -i ... bash -s`): drives the real cosmic-greeter-unlock PAM
# stack with a throwaway user, the way the lock screen does. ADR 0007.
set -euo pipefail

useradd -m mojopintest
echo 'mojopintest:Corr3ct-horse-battery' | chpasswd

# Set a PIN as the user (pin-auth set reads it with getpass; stub that).
su mojopintest -c "python3 -I -c '
import getpass, runpy, sys
answers = iter([\"593817\", \"593817\"])
getpass.getpass = lambda prompt=\"\": next(answers)
sys.argv = [\"pin-auth\", \"set\"]
runpy.run_path(\"/usr/libexec/fedora-mojo/pin-auth\", run_name=\"__main__\")
'"

cat > /tmp/pamauth.py <<'EOF'
# pamauth.py <service> <secret>: pam_authenticate + pam_acct_mgmt as the
# current user, answering every secret prompt with <secret>. Exit 0 = ok.
import ctypes, ctypes.util, getpass, sys

libpam = ctypes.CDLL(ctypes.util.find_library("pam"))
libc = ctypes.CDLL(ctypes.util.find_library("c"))
libc.calloc.restype = ctypes.c_void_p
libc.strdup.restype = ctypes.c_void_p
libc.strdup.argtypes = [ctypes.c_char_p]

class Message(ctypes.Structure):
    _fields_ = [("msg_style", ctypes.c_int), ("msg", ctypes.c_char_p)]

class Response(ctypes.Structure):
    _fields_ = [("resp", ctypes.c_void_p), ("resp_retcode", ctypes.c_int)]

CONV = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_int, ctypes.POINTER(ctypes.POINTER(Message)),
                        ctypes.POINTER(ctypes.POINTER(Response)), ctypes.c_void_p)

class Conv(ctypes.Structure):
    _fields_ = [("conv", CONV), ("appdata_ptr", ctypes.c_void_p)]

service, secret = sys.argv[1], sys.argv[2].encode()

@CONV
def conv(n, msgs, resp, _):
    arr = libc.calloc(n, ctypes.sizeof(Response))
    out = ctypes.cast(arr, ctypes.POINTER(Response))
    for i in range(n):
        if msgs[i].contents.msg_style in (1, 2):  # PAM_PROMPT_ECHO_OFF/ON
            out[i].resp = libc.strdup(secret)
    resp[0] = out
    return 0

handle = ctypes.c_void_p()
c = Conv(conv, None)
rc = libpam.pam_start(service.encode(), getpass.getuser().encode(), ctypes.byref(c), ctypes.byref(handle))
assert rc == 0, rc
rc = libpam.pam_authenticate(handle, 0)
if rc == 0:
    rc = libpam.pam_acct_mgmt(handle, 0)
libpam.pam_end(handle, rc)
sys.exit(0 if rc == 0 else 1)
EOF

# If authselect's with-faillock is on, the misses below also count as
# password failures there; clear that before each password check so this
# tests our PIN lockout, not pam_faillock's.
clear_faillock() { if command -v faillock > /dev/null; then faillock --user mojopintest --reset; fi; }

try() { su mojopintest -c "python3 -I /tmp/pamauth.py cosmic-greeter-unlock '$1'"; }
expect_ok() { try "$1" || { echo "expected '$1' to unlock: $2"; exit 1; }; echo "ok: $2"; }
expect_no() { if try "$1"; then echo "expected '$1' to be refused: $2"; exit 1; fi; echo "ok: $2"; }

expect_ok 593817 "PIN unlocks"
expect_ok Corr3ct-horse-battery "password still unlocks"
expect_no 593818 "wrong PIN is refused"
expect_no wrong-password "wrong password is refused"
clear_faillock
for _ in 1 2 3 4 5; do try 111112 || true; done
expect_no 593817 "PIN is locked after 5 wrong PINs"
clear_faillock
expect_ok Corr3ct-horse-battery "password unlocks while the PIN is locked"
expect_ok 593817 "PIN works again after a password unlock"

# The PIN must not work anywhere else, e.g. su (system-auth).
if su mojopintest -c "python3 -I /tmp/pamauth.py su 593817"; then
  echo "PIN was accepted by su"; exit 1
fi
echo "ok: PIN is refused by su"
