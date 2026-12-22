#!/usr/bin/env python3
"""What the Python package zweipunkt does once uv has built and installed it, with a server that the check makes up."""

import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.realpath(os.path.join(os.path.dirname(__file__), "..", ".."))
SKILL = os.path.join(ROOT, "skills", "zweipunkt", "SKILL.md")
with open(os.path.join(ROOT, "tools", "zweipunkt.py")) as source:
    VERSION = re.search(r'^SERVER_VERSION = "(.+)"$', source.read(), re.MULTILINE)[1]


def check(work):
    """Check the package in the empty directory WORK."""
    home, project, below = (os.path.join(work, name) for name in ("home", "home/project", "home/project/a/b"))
    os.makedirs(below)
    os.mkdir(os.path.join(project, ".git"))
    link, nothing = os.path.join(work, "link"), os.path.join(work, "nothing")
    os.symlink(home, link)
    os.mkdir(nothing)

    def uv(*arguments):
        subprocess.run(["uv", *arguments], cwd=work, check=True, stdout=subprocess.DEVNULL)

    # The wheel is built from the source archive.
    uv("build", "--quiet", "--out-dir", "dist", ROOT)
    wheel, = (name for name in os.listdir(os.path.join(work, "dist")) if name.endswith(".whl"))
    assert re.match(rf"zweipunkt-{re.escape(VERSION)}(\.post\d+)?-", wheel), wheel
    tools = {}
    for name, package in (("installed", [f"dist/{wheel}"]), ("linked", ["--editable", ROOT])):
        uv("venv", "--quiet", name)
        uv("pip", "install", "--quiet", "--no-cache", "--python", f"{name}/bin/python", *package)
        tools[name] = os.path.join(work, name, "bin", "zweipunkt")
    # An editable one runs the file of the checkout.
    module = subprocess.run([os.path.join(work, "linked", "bin", "python"), "-c",
                             "import zweipunkt; print(zweipunkt.__file__)"],
                            cwd=work, capture_output=True, text=True).stdout.strip()
    assert os.path.realpath(module) == os.path.join(ROOT, "tools", "zweipunkt.py"), module

    def run(tool, *arguments, cwd=below, text="", stdin=None, path="/usr/bin:/bin", **changes):
        """Run TOOL with ARGUMENTS in CWD, with STDIN or TEXT for input, and return its status and what it printed."""
        given = {"stdin": stdin} if stdin else {"input": text}
        ended = subprocess.run([tools[tool], *arguments], cwd=cwd, **given, capture_output=True, text=True, timeout=60,
                               env={"HOME": home, "PATH": path,
                                                "ZWEIPUNKT_RELEASES": f"file://{work}/none", **changes})
        return ended.returncode, ended.stdout, ended.stderr

    def skills():
        """Return the skills in HOME and remove them."""
        found = [os.path.relpath(os.path.join(directory, name), home)
                 for directory, _, names in os.walk(home) for name in names if name == "SKILL.md"]
        for name in found:
            with open(os.path.join(home, name)) as copy, open(SKILL) as skill:
                assert copy.read() == skill.read(), name
            shutil.rmtree(os.path.dirname(os.path.join(home, name)))
        return sorted(os.path.dirname(os.path.dirname(name)) for name in found)

    server = os.path.join(work, "server")
    with open(server, "w") as file:
        file.write('#!/bin/sh\nprintf "<%s>" "$@"; cat\n')
    os.chmod(server, 0o755)
    for tool in tools:
        # The server gets all that is not for the tool, and its input.
        for arguments in ((), ("--server-default-socket", "--server-background"), ("--profile", "a b"), ("--version",)):
            said = run(tool, *arguments, text="\0input", LADYBIRD=server)
            assert said == (0, "".join(f"<{argument}>" for argument in arguments or [""]) + "\0input", ""), said
        for arguments in (("-",), ("--name=a",), ("--socket", f"{work}/none.sock"), ("{}",)):
            status, said, errors = run(tool, *arguments, LADYBIRD=server, TMPDIR=work)
            assert status == 1 and not said and "cannot connect to the server" in errors, (arguments, said, errors)
        terminal, typed = os.openpty()
        for arguments, changes in ((("--help",), {}), ((), {"stdin": typed})):
            status, said, errors = run(tool, *arguments, LADYBIRD=server, **changes)
            assert status == 0 and "zweipunkt install [AGENT...]" in said, (said, errors)
        os.close(typed)
        os.close(terminal)
        for arguments in ((), ("--profile", "a")):
            status, said, errors = run(tool, *arguments)
            assert status == 1 and not said and errors.startswith("zweipunkt: no server to start: "), (said, errors)
        assert "cannot run /none: " in run(tool, LADYBIRD="/none")[2]
        assert run(tool, LADYBIRD=tools[tool])[2].startswith("zweipunkt: no server to start: ")

        # Nothing is installed for an agent that is not known or not here, or without a server.
        for arguments, error in ((("emacs",), "no agent emacs"), ((), "no agent is here")):
            status, said, errors = run(tool, "install", *arguments, LADYBIRD=server, path=nothing)
            assert status == 2 and not said and error in errors, (said, errors)
        status, said, errors = run(tool, "install", "claude")
        assert status == 1 and not said and errors.startswith("zweipunkt: "), (said, errors)
        status, said, errors = run(tool, "install", "claude", LADYBIRD="/none")
        assert status == 1 and not said and "LADYBIRD names no program: /none" in errors, (said, errors)
        assert run(tool, "--global", "install", LADYBIRD=server)[0] == 2
        assert skills() == []
        # An installed server is as good as a new one.
        for data in ("Library/Application Support", ".local/share"):
            os.makedirs(os.path.join(home, data, "zweipunkt", VERSION, "bin"))
            shutil.copy(server, os.path.join(home, data, "zweipunkt", VERSION, "bin", "zweipunkt"))
        status, said, errors = run(tool, "install", "claude")
        assert status == 0 and f"/zweipunkt/{VERSION}/bin/zweipunkt\n" in said, (said, errors)
        assert skills() == ["project/.claude/skills"]
        assert run(tool, "--profile", "a")[:2] == (0, "<--profile><a>")

        # The skill goes to each agent that is named or here, in the project or for all of them.
        def install(*arguments, **changes):
            status, said, errors = run(tool, "install", *arguments, **{"LADYBIRD": server, "path": nothing, **changes})
            assert status == 0 and not errors, (said, errors)
            return skills()

        assert install("codex", "antigravity", "pi") == ["project/.agents/skills", "project/.pi/skills"]
        assert install("codex", "antigravity", "pi", "--global") == [
            ".agents/skills", ".gemini/skills", ".pi/agent/skills"]
        assert install("claude", "opencode", cwd=home) == [".claude/skills", ".config/opencode/skills"]
        assert install("pi", cwd=home, HOME=link) == [".pi/agent/skills"]
        assert install("claude", "opencode", "--global", CLAUDE_CONFIG_DIR=f"{home}/other",
                       XDG_CONFIG_HOME="~/config") == ["config/opencode/skills", "other/skills"]
        assert install("claude", cwd=os.path.join(home, "Library")) == ["Library/.claude/skills"]
        programs = os.path.join(work, tool, "programs")
        os.makedirs(programs)
        os.symlink(server, os.path.join(programs, "antigravity"))
        os.mkdir(os.path.join(home, ".codex"))
        assert install("--global", path=programs) == [
            ".agents/skills", ".claude/skills", ".config/opencode/skills", ".gemini/skills", ".pi/agent/skills"]
        # A link to a skill elsewhere, or to its file, gives way to the skill, and what it leads to stays.
        elsewhere = os.path.join(work, tool, "elsewhere")
        skill = os.path.join(project, ".claude", "skills", "zweipunkt")
        os.makedirs(elsewhere)
        os.symlink(elsewhere, skill)
        assert install("claude") == ["project/.claude/skills"] and os.listdir(elsewhere) == []
        os.mkdir(skill)
        os.symlink(os.path.join(elsewhere, "SKILL.md"), os.path.join(skill, "SKILL.md"))
        assert install("claude") == ["project/.claude/skills"] and os.listdir(elsewhere) == []
        # A skill that cannot be written is an error.
        os.symlink("nowhere", os.path.join(work, tool, "skills"))
        os.rmdir(os.path.dirname(skill))
        os.symlink(os.path.join(work, tool, "skills"), os.path.dirname(skill))
        status, said, errors = run(tool, "install", "claude", LADYBIRD=server)
        assert status == 1 and errors.startswith("zweipunkt: cannot install the skill: "), (said, errors)

        for name in os.listdir(home):
            shutil.rmtree(os.path.join(home, name))
        os.makedirs(below)
        os.mkdir(os.path.join(project, ".git"))


if not shutil.which("uv"):
    sys.exit("package: uv is not installed")
with tempfile.TemporaryDirectory() as directory:
    check(os.path.realpath(directory))
print("package: ok")
