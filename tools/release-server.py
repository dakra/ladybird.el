#!/usr/bin/env python3
"""Bring the server zweipunkt to a newer release of Ladybird, and build and test a release of it.

It runs on a Mac and publishes nothing. DIRECTORY is the checkout of the server, with its branch zweipunkt. HOST is a
machine with Linux on x86_64 and Docker that ssh reaches without a password; ZWEIPUNKT_LINUX_HOST names it too. A step
can be repeated. In this order:

  status        what the server is based on, what Ladybird has released, and the steps done for the files as they are
  rebase [TAG]  the branch onto TAG, by default the newest release of Ladybird; a branch backup/... keeps the old one
  build         the development build of the checkout
  test          the tests of Ladybird, the checks of this repository and the live scenarios with that build
  package       the archives of the release from the last commit, on this Mac and on HOST at the same time
  test-package  the checks and the live scenarios with the unpacked archives, on both machines
  publish       print the commands that publish the release
  clean         delete what the builds and the tests leave behind on both machines, but not the last archives

The output of every command is in a log, which a failure names.
"""

import argparse
import concurrent.futures
import datetime
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
UPSTREAM = "https://github.com/LadybirdBrowser/ladybird"
REPOSITORY = "dakra/zweipunkt"
BRANCH = "zweipunkt"
WORK = Path("/private/tmp/zweipunkt-release")
# The programs of a release contain this path.
BUILD = Path("/private/tmp/zweipunkt")
AWAY = BUILD.with_name("zweipunkt-away")
RUSTUP = Path("/opt/homebrew/opt/rustup/bin")
# The directories on the Linux machine, in the home directory there.
REMOTE_BUILD, REMOTE_TEST = "zweipunkt-release", "zweipunkt-test"
# The steps of UI/Zweipunkt/RELEASING.md.
PACKAGE = """set -e
./Meta/ladybird.py vcpkg --preset Distribution
cmake --preset Distribution -C UI/Zweipunkt/standalone.cmake "$@"
nice ninja -C Build/distribution zweipunkt third_party_sources
./Meta/package-zweipunkt.py --sources Build/distribution Build
"""
# Upstream's tests that use the whole machine.
LONG_TESTS = ["LibWeb", "RustWasmEngine", "Flap"]
# What these checks measure suffers from others beside them.
QUIET_CHECKS = "eval bands"
CHECKS = [
    "control",
    "t4 reattach t5 t6 t7 t8 t9 mock install",
    "hints elements downloads source dark blocking history authentication views popups background activation",
]
# This one needs a system that plays sound.
SOUND_CHECK = "sound"
# These scenarios use the clipboard of the machine.
QUIET_SCENARIOS = ["live-events.json", "live-keyboard.json", "live-mouse.json"]
# For containers on the Linux machine, whose other work goes first.
LIMITS = """--cpu-shares 256 --cpus $(($(nproc) * 4 / 5)) \
    --memory $(($(awk '/^MemTotal/ { print $2 }' /proc/meminfo) * 3 / 5))k"""


class Failed(Exception):
    pass


class Release:
    def __init__(self, checkout, linux_host):
        self.checkout, self.linux_host = checkout, linux_host
        self.environment = {**os.environ, "LADYBIRD_SOURCE_DIR": str(checkout)}
        if RUSTUP.is_dir():
            self.environment["PATH"] = f"{RUSTUP}:{os.environ['PATH']}"
        self.header = checkout / "Libraries/LibWebView/ZweipunktVersion.h"
        self.program = checkout / "Build/release/bin/Ladybird.app/Contents/MacOS/zweipunkt"
        self.work = WORK / self.files()

    # Commands

    def git(self, *arguments, check=True, **env):
        result = subprocess.run(["git", "-C", self.checkout, *arguments], capture_output=True, text=True,
                                env={**os.environ, **env})
        if check and result.returncode:
            raise Failed(f"git {shlex.join(arguments)}: {result.stderr.strip()}")
        return result.stdout.strip() if check else result.returncode == 0

    def run(self, name, command, *, env=None, attempts=1, **options):
        """Run COMMAND with its output in the log NAME, up to ATTEMPTS times, each with a log of its own."""
        log = self.work / "logs" / f"{name.replace(' ', '-')}.log"
        log.parent.mkdir(parents=True, exist_ok=True)
        # run-live.sh has a log for every scenario.
        environment = {**self.environment, "LADYBIRD_LIVE_LOGS": str(log.with_suffix("")), **(env or {})}
        start = time.monotonic()
        with open(log, "wb") as output:
            status = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT,
                                    env=environment, **options).returncode
        print(f"{name}: {'ok' if status == 0 else f'exit {status}'} after {time.monotonic() - start:.0f} s", flush=True)
        if status == 0:
            return
        if attempts > 1:
            self.run(f"{name} again", command, env=env, attempts=attempts - 1, **options)
            return
        end = "\n".join(log.read_text(errors="replace").splitlines()[-15:])
        raise Failed(f"{name} failed, see {log}:\n{end}")

    def remote(self, command):
        return ["ssh", "-o", "BatchMode=yes", "-o", "ServerAliveInterval=15", self.linux_host, command]

    def remote_output(self, command):
        result = subprocess.run(self.remote(command), capture_output=True, text=True, stdin=subprocess.DEVNULL)
        if result.returncode:
            raise Failed(f"{self.linux_host}: {command}: {result.stderr.strip()}")
        return result.stdout.strip()

    # State

    def files(self):
        """Return a name for the files of the checkout as they are, which a commit of them keeps."""
        with tempfile.TemporaryDirectory() as directory:
            index = os.path.join(directory, "index")
            shutil.copy(self.checkout / self.git("rev-parse", "--git-path", "index"), index)
            self.git("add", "--all", GIT_INDEX_FILE=index)
            return self.git("write-tree", GIT_INDEX_FILE=index)[:12]

    @property
    def archives(self):
        return self.work / "archives"

    def constant(self, name):
        return re.search(rf'{name} = "(.+?)"sv', self.header.read_text())[1]

    @property
    def version(self):
        return self.constant("ZWEIPUNKT_VERSION")

    def needs(self, step):
        if not (self.work / step).exists():
            raise Failed(f"the step {step} is not done for the files as they are")

    def needs_clean_checkout(self):
        if self.git("branch", "--show-current") != BRANCH:
            raise Failed(f"{self.checkout} is not on the branch {BRANCH}; git status says if a rebase goes on")
        if changes := self.git("status", "--porcelain"):
            raise Failed(f"uncommitted changes in {self.checkout}:\n{changes}")

    def needs_space(self, gigabytes):
        free = shutil.disk_usage("/private/tmp").free / 1e9
        if free < gigabytes:
            raise Failed(f"{free:.0f} GB are free and this needs {gigabytes}; the step clean may help")

    def newest_release(self):
        listed = self.git("ls-remote", "--tags", "--refs", UPSTREAM)
        tags = re.findall(r"refs/tags/(\d{4}\.\d+\.\d+)$", listed, re.MULTILINE)
        return max(tags, key=lambda tag: [int(number) for number in tag.split(".")])

    # Steps

    def status(self):
        base, newest = self.constant("ZWEIPUNKT_LADYBIRD_VERSION"), self.newest_release()
        print(f"Ladybird:  based on {base}, newest release {newest}")
        released = self.git("ls-remote", "--tags", f"https://github.com/{REPOSITORY}", f"v{self.version}")
        print(f"zweipunkt: {self.version}, {'released' if released else 'not released'}")
        done = [step for step in STEPS if (self.work / step).exists()]
        print(f"done:      {', '.join(done) or 'nothing'}; logs in {self.work / 'logs'}")
        print(f"free:      {shutil.disk_usage('/private/tmp').free / 1e9:.0f} GB")

    def rebase(self, tag=None):
        self.needs_clean_checkout()
        base, tag = self.constant("ZWEIPUNKT_LADYBIRD_VERSION"), tag or self.newest_release()
        if base == tag:
            print(f"the branch is based on {tag} already")
            return
        self.git("fetch", "--quiet", UPSTREAM, "tag", base, "tag", tag)
        if not self.git("merge-base", "--is-ancestor", tag, BRANCH, check=False):
            backup = f"backup/{BRANCH}-{datetime.datetime.now():%Y-%m-%d-%H%M}"
            self.git("branch", backup, BRANCH)
            print(f"the branch as it was: {backup}")
            try:
                self.git("rebase", "--no-update-refs", "--onto", tag, base, BRANCH)
            except Failed as error:
                raise Failed(f"{error}\nResolve this in {self.checkout}, go on there with git rebase --continue, "
                             "and repeat this step when the rebase is over.") from None
        day = self.git("log", "-1", "--format=%cs", f"{tag}^{{commit}}")
        text = self.header.read_text()
        for name, value in (("VERSION", tag), ("DATE", day)):
            text = re.sub(rf'(ZWEIPUNKT_LADYBIRD_{name} = ").+?"', rf'\g<1>{value}"', text)
        self.header.write_text(text)
        print(f"based on {tag} of {day}, as {self.header} says now; for a release set ZWEIPUNKT_VERSION there too")
        gone = set(self.git("diff", "--diff-filter=D", "--name-only", base, tag).splitlines())
        if back := sorted(gone & set(self.git("ls-files").splitlines())):
            print("Ladybird deleted these files and the branch has them:", *back, sep="\n  ")
        if changes := self.git("diff", "--stat", base, tag, "--", ".github/workflows/build-release.yml",
                               "Meta/Docker/ci", "Meta/install-make.sh", "rust-toolchain.toml", "vcpkg.json"):
            print(f"UI/Zweipunkt/Dockerfile may have to follow these changes:\n{changes}")

    def build(self):
        programs = self.checkout / "Build/release"
        if str(programs) in subprocess.run(["ps", "-Axo", "comm"], capture_output=True, text=True).stdout:
            raise Failed(f"a server of {programs} runs; end it with M-x ladybird-stop-server")
        self.needs_space(20)
        self.forget_build()
        # NB: ninja alone does not update the libraries of vcpkg.
        self.run("build", ["./Meta/ladybird.py", "build"], cwd=self.checkout)
        self.check_version(self.program)

    def forget_build(self):
        for marker in WORK.glob("*/build"):
            marker.unlink()

    def forget(self, *steps):
        for step in steps:
            (self.work / step).unlink(missing_ok=True)

    def check_version(self, program):
        said = subprocess.run([program, "--version"], capture_output=True, text=True).stdout.strip()
        if f" {self.version} (Ladybird {self.constant('ZWEIPUNKT_LADYBIRD_VERSION')}," not in said:
            raise Failed(f"{program} --version says {said!r}")

    def test(self):
        self.needs("build")
        self.forget("test")
        tests = ["ctest", "--no-tests=error", "--output-on-failure", "--test-dir", str(self.checkout / "Build/release")]
        self.run("ctest", [*tests, "-j", "6", "-E", f"^({'|'.join(LONG_TESTS)})$"])
        for name in LONG_TESTS:
            self.run(f"ctest {name}", [*tests, "-R", f"^{name}$"])
        self.checks(self.program)
        self.scenarios("local", ["stdio", "socket"], LADYBIRD_LIVE_PROGRAM=str(self.program))

    def checks(self, program):
        """Run the checks with PROGRAM, those that take no harm from others at the same time."""
        def check(names):
            self.run(f"checks {names.split()[0]}", ["tools/checks/run.sh", *names.split()], cwd=ROOT, attempts=2,
                     env={"LADYBIRD": str(program)})
        together(*(lambda names=names: check(names) for names in [*CHECKS, SOUND_CHECK]))
        check(QUIET_CHECKS)

    def scenarios(self, where, variants, **env):
        """Run the live scenarios in VARIANTS, one process for each."""
        files = sorted(str(file) for file in (ROOT / "test/elate/live/scenarios").glob("*.json"))
        quiet = [file for file in files if os.path.basename(file) in QUIET_SCENARIOS]

        def run(variant, files, name):
            # NB: The path of a socket in this directory has to be short.
            home = Path(f"/tmp/zr-{variant}")
            try:
                self.run(f"live {where} {name}", ["test/elate/run-live.sh", "-v", variant, *files],
                         env={**env, "ELATE_HOME": str(home)}, attempts=2, cwd=ROOT)
            finally:
                shutil.rmtree(home, ignore_errors=True)
        together(*(lambda variant=variant: run(variant, [file for file in files if file not in quiet], variant)
                   for variant in variants))
        for variant in variants:
            run(variant, quiet, f"{variant} clipboard")

    def package(self):
        self.needs_clean_checkout()
        self.needs("test")
        if self.git("ls-remote", "--tags", f"https://github.com/{REPOSITORY}", f"v{self.version}"):
            raise Failed(f"{self.version} is released; set ZWEIPUNKT_VERSION in {self.header}")
        self.needs_space(25)
        if BUILD.exists() or AWAY.exists() or self.remote_output(f"ls -d {REMOTE_BUILD} 2>/dev/null || true"):
            raise Failed(f"there is a build in {BUILD}, {AWAY} or {self.linux_host}:{REMOTE_BUILD}; clean deletes it")
        self.forget("package", "test-package")
        shutil.rmtree(self.archives, ignore_errors=True)
        self.archives.mkdir(parents=True)
        # NB: The programs contain the hash of the commit, and another commit can have the same files.
        (self.archives / "COMMIT").write_text(self.git("rev-parse", BRANCH))
        together(self.package_here, self.package_on_linux)

    def package_here(self):
        # The clone shares the files of the history with the checkout.
        self.run("clone", ["git", "clone", "--quiet", "--branch", BRANCH, self.checkout, BUILD])
        rust = [f"-DRUST_{name.upper()}={RUSTUP / name}" for name in ("cargo", "rustc")] if RUSTUP.is_dir() else []
        self.run("package macos", ["bash", "-c", PACKAGE, "bash", *rust], cwd=BUILD,
                 env={"CARGO_HOME": str(BUILD / "Build/cargo")})
        for archive in (BUILD / "Build").glob("zweipunkt-*.tar*"):
            shutil.copy(archive, self.archives)

    def package_on_linux(self):
        # NB: Git makes the files there, as the file system of a Mac takes two names that differ in case for one.
        bare = self.work / "source.git"
        shutil.rmtree(bare, ignore_errors=True)
        self.run("source", ["git", "clone", "--quiet", "--bare", "--depth", "1", "--branch", BRANCH,
                            f"file://{self.checkout}", str(bare)])
        self.send("source linux", ["tar", "-C", str(self.work), "-cf", "-", bare.name], f"""set -e
            mkdir {REMOTE_BUILD}; cd {REMOTE_BUILD}; tar -xf -; git clone --quiet source.git zweipunkt; cd zweipunkt
            tar -c rust-toolchain.toml Meta/Docker/ci Meta/install-make.sh UI/Zweipunkt/Dockerfile |
                docker build --pull --no-cache -t zweipunkt-builder -f UI/Zweipunkt/Dockerfile -""")
        # The container goes on when the connection breaks.
        self.remote_output(f"""docker run -d --name zweipunkt-release {LIMITS} -u $(id -u):$(id -g) -e HOME=/tmp \
            -v ~/{REMOTE_BUILD}/zweipunkt:/zweipunkt -w /zweipunkt zweipunkt-builder bash -c {shlex.quote(PACKAGE)}""")
        wait = "docker wait zweipunkt-release"
        while subprocess.run(self.remote(wait), stdin=subprocess.DEVNULL, capture_output=True).returncode == 255:
            print(f"no connection to {self.linux_host}, the next try is in a minute", flush=True)
            time.sleep(60)
        self.run("package linux", self.remote(f"docker logs zweipunkt-release 2>&1; exit $({wait})"), attempts=2)
        self.run("fetch linux", ["scp", "-q", f"{self.linux_host}:{REMOTE_BUILD}/zweipunkt/Build/zweipunkt-*.tar*",
                                 str(self.archives)], attempts=2)

    def send(self, name, command, remote_command):
        """Run COMMAND here with its output as the input of REMOTE_COMMAND on the Linux machine."""
        pipe = f"{shlex.join(command)} | {shlex.join(self.remote(remote_command))}"
        self.run(name, ["bash", "-o", "pipefail", "-c", pipe], env={"COPYFILE_DISABLE": "1"})

    def test_package(self):
        self.needs("package")
        self.forget("test-package")
        together(self.check_archive_here, self.check_archive_on_linux)
        self.scenarios("macos archive", ["stdio", "socket"], LADYBIRD_LIVE_PROGRAM=str(self.unpacked_program))
        program = self.remote_output(f"ls -d ~/{REMOTE_TEST}/zweipunkt-*/bin/zweipunkt")
        self.scenarios("linux archive", ["ssh", "forward"], LADYBIRD_LIVE_SSH_HOST=self.linux_host,
                       LADYBIRD_LIVE_REMOTE_PROGRAM=program)

    @property
    def unpacked_program(self):
        return self.work / f"unpacked/zweipunkt-{self.version}-macos-arm64/bin/zweipunkt"

    def check_archive_here(self):
        # Without the directory of the build, whose files the programs must not need.
        if BUILD.exists():
            BUILD.rename(AWAY)
        unpacked = self.work / "unpacked"
        shutil.rmtree(unpacked, ignore_errors=True)
        unpacked.mkdir()
        self.run("unpack", ["tar", "-xf", str(self.archives / f"zweipunkt-{self.version}-macos-arm64.tar.xz"), "-C",
                            str(unpacked)])
        self.check_version(self.unpacked_program)
        if subprocess.run(["grep", "-rqF", str(Path.home()), str(unpacked)]).returncode != 1:
            raise Failed(f"the archive has the path {Path.home()}")
        self.checks(self.unpacked_program)
        self.run("checks package", ["tools/checks/run.sh", "package"], cwd=ROOT)

    def check_archive_on_linux(self):
        name = f"zweipunkt-{self.version}-linux-x86_64"
        files = self.work / "files"
        listed = subprocess.run(["git", "-C", ROOT, "ls-files", "-z", "tools", "install-zweipunkt.sh",
                                 "lisp/ladybird-install.el"], capture_output=True, check=True).stdout
        files.write_bytes(listed)
        self.remote_output(f"rm -rf {REMOTE_TEST}; mkdir -p {REMOTE_TEST}/package")
        self.send("checks for linux", ["tar", "--no-xattrs", "--no-mac-metadata", "-C", str(ROOT), "--null", "-T",
                                       str(files), "-cf", "-"], f"tar -xf - -C {REMOTE_TEST}/package")
        self.send("archive for linux", ["cat", str(self.archives / f"{name}.tar.xz")], f"tar -xJf - -C {REMOTE_TEST}")
        # A system that has nothing but what the checks need shows whether the archive has all libraries.
        groups = "\n".join(f"tools/checks/run.sh {names} > /tmp/{number} 2>&1 || echo {number} >> /tmp/failed &"
                           for number, names in enumerate(CHECKS))
        start = f"cd /test/package; export LADYBIRD=/test/{name}/bin/zweipunkt"
        script = f"""{start}; $LADYBIRD --version; {groups}
            wait; tools/checks/run.sh {QUIET_CHECKS} > /tmp/quiet 2>&1 || echo quiet >> /tmp/failed
            cat /tmp/[0-9] /tmp/quiet; [ ! -e /tmp/failed ]"""
        # PulseAudio has a silent device where there is no other. It comes last, as it brings libraries with it.
        sound = (f"{start} XDG_RUNTIME_DIR=/tmp/runtime; mkdir -m 700 $XDG_RUNTIME_DIR && "
                 f"pulseaudio --start --exit-idle-time=-1 && tools/checks/run.sh {SOUND_CHECK}")
        self.run("checks linux", self.remote(
            f"docker rm -f zweipunkt-test >/dev/null 2>&1; docker run --rm --name zweipunkt-test {LIMITS} --init "
            f"--shm-size 2g -v ~/{REMOTE_TEST}:/test:ro ubuntu:24.04 bash -c " + shlex.quote(
                "apt-get update -qq && apt-get install -y -qq ca-certificates curl procps python3 xz-utils zstd "
                f">/dev/null && useradd -m tester && su tester -s /bin/bash -c {shlex.quote(script)} && "
                f"apt-get install -y -qq pulseaudio >/dev/null && su tester -s /bin/bash -c {shlex.quote(sound)}")),
            attempts=2)

    def publish(self):
        self.needs("test-package")
        commit = self.git("rev-parse", BRANCH)
        if (made_from := (self.archives / "COMMIT").read_text()) != commit:
            raise Failed(f"the archives are from the commit {made_from}, and {BRANCH} is at {commit}")
        names = sorted(path.name for path in self.archives.glob("zweipunkt-*.tar*"))
        if len(names) != 4:
            raise Failed(f"{self.archives} has {len(names)} archives, not 4")
        with open(self.archives / "SHA256SUMS", "wb") as sums:
            subprocess.run(["shasum", "-a", "256", *names], cwd=self.archives, stdout=sums, check=True)
        published = self.git("ls-remote", f"git@github.com:{REPOSITORY}", f"refs/heads/{BRANCH}").split()[0]
        if not self.git("cat-file", "-e", published, check=False):
            raise Failed(f"{BRANCH} of {REPOSITORY} is at {published}, which {self.checkout} does not have")
        print(f"""With the notes of the release in NOTES:

  git -C {self.checkout} push --force-with-lease={BRANCH}:{published} git@github.com:{REPOSITORY} {BRANCH}
  cd {self.archives}
  gh release create v{self.version} --repo {REPOSITORY} --target {commit} \\
      --title 'zweipunkt {self.version}' --notes-file NOTES zweipunkt-{self.version}-* SHA256SUMS""")

    def clean(self):
        free = shutil.disk_usage("/private/tmp").free
        # NB: The development build runs without the directory of cargo, which the next build fills again.
        # Its tests of Rust need that directory.
        self.forget_build()
        packaged = sorted(WORK.glob("*/package"), key=lambda marker: marker.stat().st_mtime)
        kept = [self.work, *(marker.parent for marker in packaged[-1:])]
        for path in (BUILD, AWAY, self.checkout / "Build/release/cargo", *WORK.glob("*/unpacked"),
                     *WORK.glob("*/source.git"), *(path for path in WORK.glob("*") if path not in kept)):
            shutil.rmtree(path, ignore_errors=True)
        freed = shutil.disk_usage("/private/tmp").free - free
        print(f"freed here: {freed / 1e9:.0f} GB; snapshots of Time Machine can hold more for a day")
        if self.linux_host:
            self.remote_output("{ docker rm -f zweipunkt-release zweipunkt-test; docker rmi zweipunkt-builder; } "
                               f">/dev/null 2>&1; rm -rf {REMOTE_BUILD} {REMOTE_TEST}")
            print(f"{self.linux_host}: deleted ~/{REMOTE_BUILD}, ~/{REMOTE_TEST} and the image zweipunkt-builder")


def together(*jobs):
    """Run JOBS at the same time, wait for all of them and raise what failed."""
    with concurrent.futures.ThreadPoolExecutor(len(jobs)) as executor:
        failures = [future.exception() for future in [executor.submit(job) for job in jobs]]
    for failure in failures:
        if failure and not isinstance(failure, Failed):
            raise failure
    if messages := [str(failure) for failure in failures if failure]:
        raise Failed("\n\n".join(messages))


STEPS = ["status", "rebase", "build", "test", "package", "test-package", "publish", "clean"]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--checkout", metavar="DIRECTORY", type=Path, default=Path.home() / "src/ladybird")
    parser.add_argument("--linux-host", metavar="HOST", default=os.environ.get("ZWEIPUNKT_LINUX_HOST"))
    parser.add_argument("step", choices=STEPS)
    parser.add_argument("tag", nargs="?")
    arguments = parser.parse_args()
    if arguments.tag and arguments.step != "rebase":
        parser.error("only rebase takes a TAG")
    if arguments.step in ("package", "test-package") and not arguments.linux_host:
        parser.error("this step needs --linux-host")
    # C-c ends the commands too, and no thread has to repeat them.
    signal.signal(signal.SIGINT, lambda *_: os._exit(128 + signal.SIGINT))
    release = Release(arguments.checkout, arguments.linux_host)
    step = getattr(release, arguments.step.replace("-", "_"))
    marker = release.work / arguments.step
    try:
        if arguments.step not in ("build", "test", "package", "test-package"):
            step(*filter(None, [arguments.tag]))
            return
        step()
        # The other steps use clones and archives of the commit.
        if arguments.step in ("build", "test") and WORK / release.files() != release.work:
            raise Failed(f"the files of {release.checkout} changed meanwhile")
        marker.parent.mkdir(parents=True, exist_ok=True)
        marker.touch()
    except Failed as error:
        sys.exit(f"error: {error}")


if __name__ == "__main__":
    main()
