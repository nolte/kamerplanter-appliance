# Runs age with a passphrase that comes on standard input, for the recovery
# passphrase of the data disk (spec/distribution-requirements/ E19; called
# through age_passphrase in /usr/lib/kamerplanter/env.sh):
#
#   python3 -I /usr/lib/kamerplanter/age-passphrase.py age ARGS...
#
# age reads a passphrase only from its terminal (/dev/tty), never from a
# file, an argument or the environment. So the first line of standard input
# is the passphrase; this reads exactly that line, then runs age ARGS on a
# pseudo-terminal of its own as the controlling terminal, and types the
# passphrase there each time age asks for it (twice when it encrypts with
# -p, once when it decrypts). Standard input, now past that line, standard
# output and standard error stay those of the caller, so what age encrypts or
# decrypts travels through the caller's pipes and never through the
# terminal. Echo is off on the terminal from the start, and what age writes
# to it (its prompts) is read and dropped, never shown. The passphrase never
# reaches a file, an argument, the environment, or any output.
#
# Exits with age's status; 2 when the passphrase line is missing or longer
# than allowed, or age asks more often than it does for a passphrase; 3 when
# age does not finish in time.
import errno
import fcntl
import os
import pty
import re
import select
import signal
import sys
import termios
import time

# Longer than the 1024 characters a passphrase may have (env.sh), in bytes of
# UTF-8; the line discipline of a terminal takes a line of up to 4095.
MAX_BYTES = 4000
# age asks for the passphrase on its terminal with a line that holds the word
# and ends with a colon: "Enter passphrase (leave empty to autogenerate a
# secure one):", "Confirm passphrase:", "Enter passphrase:".
PROMPT = re.compile(rb"passphrase[^\r\n]*:", re.IGNORECASE)
MAX_ANSWERS = 2
# age's scrypt takes about a second; a slow device is given plenty.
TIMEOUT = 300


def fail(code, message):
    sys.stderr.write("age-passphrase: " + message + "\n")
    sys.exit(code)


def passphrase_line():
    """The first line of standard input, read byte by byte so that nothing
    after it is consumed: that rest is age's input."""
    line = bytearray()
    while True:
        byte = os.read(0, 1)
        if not byte:
            fail(2, "no passphrase line on standard input")
        if byte == b"\n":
            break
        line += byte
        if len(line) > MAX_BYTES:
            fail(2, "the passphrase line is too long")
    if line.endswith(b"\r"):
        del line[-1]
    return bytes(line)


def child(slave, master, argv):
    """In the forked child: a session of its own with the pseudo-terminal as
    its controlling terminal, then age. The terminal stays open in age as
    well (an inherited descriptor), so that it is never without an opener
    until age exits: the parent takes the end of output (EIO on the master)
    for age's exit."""
    try:
        os.close(master)
        os.setsid()
        fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
        os.set_inheritable(slave, True)
        signal.signal(signal.SIGPIPE, signal.SIG_DFL)
        os.execvp(argv[0], argv)
    except BaseException:
        pass
    os._exit(127)


def main():
    argv = sys.argv[1:]
    if not argv:
        fail(2, "usage: age-passphrase.py age ARGS...")
    secret = passphrase_line()
    master, slave = pty.openpty()
    attrs = termios.tcgetattr(slave)
    attrs[3] &= ~(termios.ECHO | termios.ECHONL)
    termios.tcsetattr(slave, termios.TCSANOW, attrs)
    pid = os.fork()
    if pid == 0:
        child(slave, master, argv)
    os.close(slave)
    # age's input is the caller's: this process reads no more of it.
    os.close(0)
    seen = b""
    answers = 0
    deadline = time.monotonic() + TIMEOUT
    while True:
        left = deadline - time.monotonic()
        if left <= 0:
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
            fail(3, "age did not finish within %d seconds" % TIMEOUT)
        ready, _, _ = select.select([master], [], [], left)
        if not ready:
            continue
        try:
            chunk = os.read(master, 4096)
        except OSError as err:
            # EIO: age has exited and closed the terminal.
            if err.errno == errno.EIO:
                break
            raise
        if not chunk:
            break
        seen += chunk
        while True:
            match = PROMPT.search(seen)
            if match is None:
                break
            seen = seen[match.end():]
            answers += 1
            if answers > MAX_ANSWERS:
                os.kill(pid, signal.SIGKILL)
                os.waitpid(pid, 0)
                fail(2, "age asked for a passphrase more than %d times" % MAX_ANSWERS)
            os.write(master, secret + b"\n")
        # Only the tail can hold the start of a prompt not complete yet.
        seen = seen[-512:]
    os.close(master)
    _, status = os.waitpid(pid, 0)
    code = os.waitstatus_to_exitcode(status)
    # A signal ends it as a shell reports one: 128 and its number.
    sys.exit(code if code >= 0 else 128 - code)


if __name__ == "__main__":
    main()
