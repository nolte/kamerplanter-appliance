# shellcheck shell=bash
# Sourced by tests/unit/*.sh that run the real age, after
# image/rootfs/usr/lib/kamerplanter/env.sh.

# age_ready: whether age, age-keygen and python3 are there, and age-keygen
# generates both types of key the recovery code reads (-pq, since age 1.3).
# Says what is missing.
age_ready() {
    local tool
    for tool in age age-keygen python3; do
        if ! command -v "$tool" >/dev/null; then
            echo "FAIL  $tool is needed (ci.yml installs age)"
            return 1
        fi
    done
    if ! age-keygen -pq >/dev/null 2>&1; then
        echo "FAIL  age $(age --version 2>&1) is too old: age-keygen does not know -pq; 1.3 or newer is needed (ci.yml installs it)"
        return 1
    fi
}

# hybrid_wrap PASSPHRASE: a new hybrid (post-quantum) identity wrapped with
# PASSPHRASE, as a later release writes it and this one only reads it (#255);
# otherwise as recovery_wrap.
hybrid_wrap() {
    { printf '%s\n' "$1"; age-keygen -pq 2>/dev/null | grep -v '^#'; } | age_passphrase -p | base64 -w0
}
