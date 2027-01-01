#!/usr/bin/env python3
"""What install-zweipunkt.sh does, with releases in a directory and a machine that the check makes up.

  install.py [SHELL...]

It runs with every SHELL, by default those of sh, dash and bash that are here.
"""

import hashlib
import io
import os
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import time

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "install-zweipunkt.sh")
RUNS = "#!/bin/sh\necho runs\n"
TOOLS = "sh bash dash chmod curl cut find mkdir mktemp mv perl rm sed sha256sum shasum sleep sort tail tar xz".split()


def write(path, text):
    """Write the program TEXT to PATH."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as file:
        file.write(text)
    os.chmod(path, 0o755)


def check(shell, work):
    """Check the script with SHELL in the empty directory WORK."""
    home, releases, bin_directory = (os.path.join(work, name) for name in ("a home", "releases", "bin"))
    os.makedirs(home)
    os.makedirs(bin_directory)
    # NB: Only these tools are found, so that a check can take one away.
    for tool in TOOLS:
        if path := shutil.which(tool):
            os.symlink(path, os.path.join(bin_directory, tool))

    def machine(system, kind, libc=True):
        """Have the script run on a KIND of machine with SYSTEM, and with glibc if LIBC is true."""
        write(os.path.join(bin_directory, "uname"),
              f'#!/bin/sh\ncase $1 in -s) echo {system} ;; -m) echo {kind} ;; esac\n')
        write(os.path.join(bin_directory, "getconf"), f"#!/bin/sh\nexit {0 if libc else 1}\n")

    def release(version, script=RUNS, platform="linux-x86_64"):
        """Make the release VERSION, whose program is SCRIPT, the newest one, and return its archive."""
        name = f"zweipunkt-{version}-{platform}"
        directory = os.path.join(releases, "download", f"v{version}")
        os.makedirs(directory, exist_ok=True)
        archive = os.path.join(directory, f"{name}.tar.xz")
        with tarfile.open(archive, "w:xz") as tar:
            # The program is a link, as in the releases for macOS.
            link = tarfile.TarInfo(f"{name}/bin/zweipunkt")
            link.type, link.linkname = tarfile.SYMTYPE, "../app/zweipunkt"
            tar.addfile(link)
            program = tarfile.TarInfo(f"{name}/app/zweipunkt")
            program.mode, program.size = 0o755, len(script)
            tar.addfile(program, io.BytesIO(script.encode()))
        with open(archive, "rb") as file, open(os.path.join(directory, "SHA256SUMS"), "w") as sums:
            sums.write(f"{'0' * 64}  {name}-sources.tar\n{hashlib.sha256(file.read()).hexdigest()}  {name}.tar.xz\n")
        latest = os.path.join(releases, "latest", "download")
        os.makedirs(latest, exist_ok=True)
        shutil.copy(sums.name, latest)
        return archive

    def command(*arguments, piped=False):
        return [shell, "-s", *arguments] if piped else [shell, SCRIPT, *arguments]

    def environment(**changes):
        return {"HOME": home, "PATH": bin_directory, "ZWEIPUNKT_RELEASES": f"file://{releases}", **changes}

    def install(*arguments, piped=False, **changes):
        """Run the script and return what it printed, or its last error."""
        with open(SCRIPT) as script:
            run = subprocess.run(command(*arguments, piped=piped), stdin=script if piped else subprocess.DEVNULL,
                                 env=environment(**changes), cwd=work, capture_output=True, text=True, timeout=30)
        assert (run.returncode == 0) == bool(run.stdout), run
        return run.stdout.strip() if run.returncode == 0 else f"error: {run.stderr.strip()}"

    def expect(said, *parts):
        assert said.startswith("error: ") and all(part in said for part in parts), said
        # One failure is told once.
        assert said.count("zweipunkt: ") - said.count("zweipunkt: downloading") == 1, said

    directory = os.path.join(home, ".local", "share", "zweipunkt")

    def program(version, parent=directory):
        return os.path.join(parent, version, "bin", "zweipunkt")

    # There is no release for every machine.
    for system, kind, libc in (("Darwin", "x86_64", False), ("Linux", "aarch64", True), ("Linux", "x86_64", False)):
        machine(system, kind, libc)
        for argument in ("0.9.0", "--newest"):
            expect(install(argument), "no release for this machine", "github.com/dakra/zweipunkt")

    machine("Linux", "x86_64")
    for argument in ("0.9.0", "--newest"):
        expect(install(argument), "cannot download file://")
    expect(install(), "cannot download file://")
    for argument in ("../x", "1.0/..", "-h", "0.9 ", ".", "..", ".9", "9.", "0..9"):
        expect(install(argument), "not a version")
    assert os.listdir(home) == []

    # A release is installed when its checksum is right and its program runs, and nothing is left of one that is not.
    release("0.9.0", "#!/bin/sh\necho too old a system >&2\nexit 1\n")
    expect(install("0.9.0"), "too old a system", "does not run here")
    assert os.listdir(directory) == []
    archive = release("0.9.0")
    with open(archive, "ab") as file:
        file.write(b"more")
    expect(install("0.9.0"), "checksum")
    assert os.listdir(directory) == []
    release("0.9.0", platform="macos-arm64")
    expect(install("0.9.0"), "0.9.0 has no server for linux-x86_64")
    expect(install("--newest"), "newest release has no server for linux-x86_64")
    release("0.9.0")
    os.rename(os.path.join(bin_directory, "curl"), os.path.join(bin_directory, "no-curl"))
    expect(install("0.9.0"), "curl is not installed")
    os.rename(os.path.join(bin_directory, "no-curl"), os.path.join(bin_directory, "curl"))
    # Half a script does nothing.
    with open(SCRIPT) as script:
        half = script.read().rpartition('main "$@"')[0]
    for text in (half, half[:len(half) // 2]):
        subprocess.run(command("0.9.0", piped=True), input=text, env=environment(), capture_output=True, text=True)
        assert os.listdir(directory) == []
    assert install("0.9.0", piped=True) == program("0.9.0") and os.listdir(directory) == ["0.9.0"]
    assert subprocess.run([program("0.9.0")], capture_output=True, text=True).stdout == "runs\n"
    for made in (directory, os.path.dirname(directory)):
        assert os.stat(made).st_mode & 0o777 == 0o700, made

    # Without a version it is the newest, and an older one stays.
    release("0.10.0")
    assert install("--newest") == "0.10.0" and os.listdir(directory) == ["0.9.0"]
    assert install(piped=True) == program("0.10.0") and sorted(os.listdir(directory)) == ["0.10.0", "0.9.0"]
    # What is installed is not downloaded again, and neither is an older one.
    shutil.move(releases, os.path.join(work, "gone"))
    for version in ("0.10.0", "0.9.0", "0.9.5"):
        assert install(version) == program("0.10.0"), version
    # What a killed installation left goes, and what a running one has stays, as do the profiles of the server.
    for name, minutes in (("new-old", 70), ("new-young", 50), ("Profiles", 70)):
        os.makedirs(os.path.join(directory, name, "bin"))
        os.utime(os.path.join(directory, name), (time.time() - 60 * minutes,) * 2)
    assert install("0.10.0") == program("0.10.0")
    assert sorted(os.listdir(directory)) == ["0.10.0", "0.9.0", "Profiles", "new-young"], os.listdir(directory)
    # One that cannot be deleted is left, and the directory of the servers can be a link.
    old = os.path.join(directory, "new-old")
    os.makedirs(os.path.join(old, "bin"))
    os.chmod(old, 0o500)
    elsewhere = os.path.join(work, "else\\nwhere")
    os.makedirs(elsewhere)
    os.symlink(directory, os.path.join(elsewhere, "zweipunkt"))
    for mode in (0o500, 0o700):
        os.chmod(old, mode)
        os.utime(old, (time.time() - 60 * 70,) * 2)
        assert install("0.10.0", XDG_DATA_HOME=elsewhere) == program("0.10.0", os.path.join(elsewhere, "zweipunkt"))
        assert os.path.exists(old) == (mode == 0o500 and os.getuid() != 0), mode
    shutil.move(os.path.join(work, "gone"), releases)

    # Each system has its own directory.
    for system, kind, platform, data, parent in (
            ("Darwin", "arm64", "macos-arm64", "/data", f"{home}/Library/Application Support/zweipunkt"),
            ("Linux", "x86_64", "linux-x86_64", f"{work}/data/", f"{work}/data/zweipunkt"),
            ("Linux", "x86_64", "linux-x86_64", "data", directory)):
        machine(system, kind)
        release("0.11.0", platform=platform)
        assert install("0.11.0", XDG_DATA_HOME=data) == program("0.11.0", parent), (system, data)
    shutil.rmtree(directory)

    # One that is installed while this one downloads is as good, but not one without a program.
    os.remove(os.path.join(bin_directory, "curl"))
    write(os.path.join(bin_directory, "curl"), f"""#!/bin/sh
case "$*" in *.tar.xz) {shell} -c "$MEANWHILE" ;; esac
exec {shutil.which('curl')} "$@"
""")
    there = os.path.join(directory, "0.11.0")
    assert install("0.11.0", MEANWHILE=f"mkdir -p '{there}/bin' && printf x > '{there}/bin/zweipunkt' && "
                                       f"chmod +x '{there}/bin/zweipunkt'") == program("0.11.0")
    assert os.listdir(directory) == ["0.11.0"] and os.listdir(there) == ["bin"], os.listdir(there)
    shutil.rmtree(there)
    expect(install("0.11.0", MEANWHILE=f"mkdir -p '{there}/other'"), "cannot move")
    assert os.listdir(directory) == ["0.11.0"] and os.listdir(there) == ["other"], os.listdir(there)
    expect(install("0.11.0"), "0.11.0 has no program; delete it")
    shutil.rmtree(there)

    # One that is told to end leaves nothing.
    for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        # A shell cannot trap a signal that is ignored when it starts, as SIGINT is for a job in the background.
        signal.signal(number, signal.SIG_DFL)
        run = subprocess.Popen(command("0.11.0"), env=environment(MEANWHILE="exec sleep 20"), stdin=subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True)
        deadline = time.monotonic() + 10
        while not os.listdir(directory):
            assert time.monotonic() < deadline
            time.sleep(0.02)
        time.sleep(0.1)
        os.killpg(run.pid, number)
        said, _ = run.communicate(timeout=10)
        assert run.returncode and not said and os.listdir(directory) == [], (number, run, os.listdir(directory))


for name in sys.argv[1:] or [name for name in ("sh", "dash", "bash") if shutil.which(name)]:
    with tempfile.TemporaryDirectory() as directory:
        check(shutil.which(name), directory)
    print(f"install with {name}: ok")
