"""Run over SSH on an exclusive Windows test desktop, in an isolated copy."""
import base64
from pathlib import Path
import subprocess
import threading
import time
import uuid


def powershell(command):
    subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command",
                    "$ErrorActionPreference='Stop';" + command], check=True, timeout=24)


def fixture(action):
    Path("cmd").write_text(action, encoding="ascii")
    expected = "pass" if action == "verify" else action
    for _ in range(90):
        time.sleep(.1)
        try:
            if Path("ready").read_text(encoding="ascii") == expected:
                return
        except (FileNotFoundError, PermissionError):
            pass
    raise RuntimeError("WPF did not acknowledge " + action)


def encoded(text):
    return base64.b64encode(text.encode()).decode("ascii")


def run_checks(relay):
    def receive():
        line = relay.stdout.readline()
        if not line:
            raise EOFError("relay disconnected")
        return line.strip().decode("ascii")

    def check(command, expected):
        fixture("focus" + uuid.uuid4().hex)
        relay.stdin.write((command + "\n").encode("ascii"))
        relay.stdin.flush()
        result = receive()
        print(command.split()[0], result.split()[0], flush=True)
        if result != expected:
            raise AssertionError("expected " + expected.split()[0])

    if not receive().startswith("READY "):
        raise AssertionError("no handshake")
    original = "TEXT " + encoded("林晨下午三点见")
    check("GET a", original)
    check("CHECK a", "SAME")
    fixture("empty")
    check("CHECK a", "STALE")
    check("GET b", "EMPTY")
    fixture("again")
    check("GET c", original)
    fixture("moved")
    check("SET c " + encoded("错误"), "STALE")
    fixture("reset")
    check("GET d", original)
    fixture("changed")
    check("SET d " + encoded("错误"), "STALE")
    check("GET e", original)
    check("SET e " + encoded("坏\n输入"), "STALE")
    check("GET f", original)
    check("SET f " + encoded("林辰下午五点见"), "POSTED")
    check("SET f " + encoded("重复"), "STALE")
    time.sleep(.4)
    fixture("verify")
    print("14 passed 0 failed 0 skipped", flush=True)


def main():
    if any(Path(name).exists() for name in ("cmd", "stop", "ready", "boot")):
        raise RuntimeError("Use a fresh test directory")
    powershell("if (Get-Process NBSelection -ErrorAction SilentlyContinue) { throw 'Helper in use' }")
    name = "NBSelectionTest-" + uuid.uuid4().hex
    powershell("""
        $a = New-ScheduledTaskAction -Execute (Resolve-Path '.\\Fixture.exe').Path
        $p = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
        $opts = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        Register-ScheduledTask -Settings $opts -TaskName '%s' -Action $a -Principal $p | Out-Null
    """ % name)
    try:
        powershell("Start-ScheduledTask -TaskName '%s'" % name)
        time.sleep(1)
        fixture("start")
        with subprocess.Popen([str(Path("NBSelection.exe").resolve()), "--relay"],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as relay:
            timeout = threading.Timer(40, relay.kill)
            timeout.start()
            try:
                run_checks(relay)
            finally:
                relay.stdin.close()
                try:
                    relay.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    relay.kill()
                timeout.cancel()
    finally:
        Path("stop").touch()
        time.sleep(.6)
        powershell("Unregister-ScheduledTask -TaskName '%s' -Confirm:$false" % name)


if __name__ == "__main__":
    main()
