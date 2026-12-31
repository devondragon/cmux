#!/usr/bin/env python3
"""Tests for scripts/dmux/build-cmux-tui.sh in a throwaway repository with stand-ins
for rustup, cargo and zig. The stand-in for cargo "builds" a script that answers
remote-probe with the commit it was given, like cmux-tui does. Like the real one, it
keeps the library of ghostty until that package is cleaned."""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = "scripts/dmux/build-cmux-tui.sh"
CLIENT = "aarch64-apple-darwin"
SERVERS = ["aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl"]

CARGO = r"""#!/bin/bash
library="$CARGO_TARGET_DIR/${@: -1}/ghostty-library"
if [[ "$1" == clean ]]; then
  [[ "$*" == *"-p ghostty-vt-sys "* ]] && rm -f "$library"
  exit 0
fi
echo "$1 ${@: -1}" >>"$CALLS"
mkdir -p "${library%/*}"
[[ -f "$library" ]] || cat ../ghostty/pkg/library.c >"$library"
env >"$CALLS.env"
out="$CARGO_TARGET_DIR/${@: -1}/release"
mkdir -p "$out"
cat >"$out/cmux-tui" <<END
#!/bin/bash
echo '{"app":"cmux-tui","build_identity":"${WRONG_COMMIT:-$CMUX_TUI_BUILD_COMMIT}","npm_bootstrap_version":null}'
# ${@: -1} $CMUX_TUI_BUILD_COMMIT
# $(cat "$library")
END
"""
RUSTUP = """#!/bin/bash
case "$*" in
  "target list --installed --toolchain 1.95.0") printf '%s\\n' $RUST_TARGETS ;;
  "which --toolchain 1.95.0 rustc") echo /toolchain/rustc ;;
  "run 1.95.0 cargo "*) shift 3; RUSTUP_TOOLCHAIN=1.95.0 exec "${0%/*}/cargo" "$@" ;;
  *) exit 1 ;;
esac
"""


class BuildCmuxTuiTests(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()
        self.repo = self.folder / "repo"
        self.calls = self.folder / "calls"
        self.cache = self.folder / "derived" / "cmux-tui"
        tools = self.folder / "tools"
        tools.mkdir()
        for name, text in {
            "cargo": CARGO,
            "rustup": RUSTUP,
            "zig": "#!/bin/bash\necho ${ZIG_VERSION:-0.16.0}\n",
            "cargo-zigbuild": "#!/bin/bash\necho cargo-zigbuild 0.20.0\n",
        }.items():
            (tools / name).write_text(text)
            (tools / name).chmod(0o755)
        self.env = {
            "PATH": f"{tools}:/usr/bin:/bin",
            "HOME": str(self.folder),
            "CALLS": str(self.calls),
            "DMUX_DERIVED_DATA": str(self.folder / "derived"),
            "RUST_TARGETS": " ".join([CLIENT, *SERVERS]),
            "GIT_CONFIG_GLOBAL": os.devnull,
        }
        for name in (SCRIPT, "scripts/ghostty-zig-version.sh"):
            (self.repo / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / name, self.repo / name)
        self.write("cmux-tui/rust-toolchain.toml", '[toolchain]\nchannel = "1.95.0"\n')
        self.write("ghostty/build.zig.zon", '.{\n    .minimum_zig_version = "0.16.0",\n}\n')
        self.write("ghostty/pkg/library.c", "library one\n")
        self.git("init", "-q", "-b", "classic")
        self.first = self.commit("first")

    def write(self, name: str, text: str) -> None:
        (self.repo / name).parent.mkdir(parents=True, exist_ok=True)
        (self.repo / name).write_text(text)

    def git(self, *args: str) -> str:
        identity = ["-c", "user.name=T", "-c", "user.email=t@example.invalid"]
        return subprocess.check_output(["git", *identity, *args], cwd=self.repo, text=True, env=self.env).strip()

    def commit(self, message: str) -> str:
        self.git("add", "-A")
        self.git("commit", "-qm", message)
        return self.git("rev-parse", "HEAD")

    def run_script(self, *args: str, **env: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            ["bash", str(self.repo / SCRIPT), *args], capture_output=True, text=True, env={**self.env, **env}
        )

    def add_to_app(self, **env: str) -> Path:
        """Run the script for a new app, and return the app's folder of programs."""
        app = Path(tempfile.mkdtemp(dir=self.folder)) / "dmux.app"
        (app / "Contents").mkdir(parents=True)
        result = self.run_script(str(app), **env)
        self.assertEqual(result.returncode, 0, result.stderr)
        return app / "Contents/Resources/bin"

    def builds(self) -> list[str]:
        return sorted(self.calls.read_text().splitlines()) if self.calls.exists() else []

    def test_app_gets_the_client_and_the_programs_for_servers(self) -> None:
        programs = self.add_to_app()
        self.assertEqual(self.builds(), [f"build {CLIENT}", *(f"zigbuild {target}" for target in SERVERS)])
        self.assertTrue(os.access(programs / "cmux-tui", os.X_OK))
        self.assertIn(CLIENT, (programs / "cmux-tui").read_text())
        manifest = json.loads((programs / "cmux-tui-ssh/manifest.json").read_text())
        self.assertEqual(manifest["commit"], self.first)
        self.assertEqual(set(manifest["binaries"]), {f"cmux-tui-{target}" for target in [CLIENT, *SERVERS]})
        files = {path.name for path in (programs / "cmux-tui-ssh").iterdir()}
        self.assertEqual(files, {"manifest.json", *(f"cmux-tui-{target}" for target in SERVERS)})
        for target in SERVERS:
            data = (programs / f"cmux-tui-ssh/cmux-tui-{target}").read_bytes()
            self.assertIn(target.encode(), data)
            self.assertEqual(manifest["binaries"][f"cmux-tui-{target}"], hashlib.sha256(data).hexdigest())

    def test_other_changes_keep_the_programs_and_their_commit(self) -> None:
        self.add_to_app()
        self.calls.unlink()
        self.write("Sources/App.swift", "// changed\n")
        self.commit("app only")
        # Not even the Rust targets are needed.
        programs = self.add_to_app(RUST_TARGETS="")
        self.assertEqual(self.builds(), [])
        self.assertEqual(json.loads((programs / "cmux-tui-ssh/manifest.json").read_text())["commit"], self.first)

    def test_every_input_leads_to_a_new_build(self) -> None:
        self.add_to_app()
        for name in ("cmux-tui/src/main.rs", "ghostty/src/main.zig"):
            self.calls.unlink()
            self.write(name, "changed\n")
            commit = self.commit(name)
            programs = self.add_to_app()
            self.assertEqual(len(self.builds()), 3, name)
            self.assertEqual(json.loads((programs / "cmux-tui-ssh/manifest.json").read_text())["commit"], commit)
        self.calls.unlink()
        self.write(SCRIPT, (self.repo / SCRIPT).read_text() + "# another recipe\n")
        commit = self.commit("recipe")
        programs = self.add_to_app()
        self.assertEqual(len(self.builds()), 3)
        # Servers replace their program only if the commit is another one.
        self.assertEqual(json.loads((programs / "cmux-tui-ssh/manifest.json").read_text())["commit"], commit)
        kept = [path.name for path in self.cache.iterdir() if not path.name.startswith("target")]
        self.assertEqual(len(kept), 1, "programs of older inputs are deleted")

    def test_a_change_in_any_folder_of_ghostty_reaches_the_programs(self) -> None:
        """The build script of ghostty-vt-sys watches only some of them."""
        self.assertIn("library one", (self.add_to_app() / "cmux-tui").read_text())
        self.write("ghostty/pkg/library.c", "library two\n")
        self.commit("ghostty library")
        programs = self.add_to_app()
        for name in ("cmux-tui", *(f"cmux-tui-ssh/cmux-tui-{target}" for target in SERVERS)):
            self.assertIn("library two", (programs / name).read_text(), name)

    def test_another_zig_leads_to_a_new_build(self) -> None:
        self.add_to_app()
        self.calls.unlink()
        self.add_to_app(ZIG_VERSION="0.16.1")
        self.assertEqual(len(self.builds()), 3)

    def test_another_cargo_on_the_path_is_not_used(self) -> None:
        other = self.folder / "homebrew"
        other.mkdir()
        (other / "cargo").write_text("#!/bin/bash\nexit 1\n")
        (other / "cargo").chmod(0o755)
        self.add_to_app(PATH=f"{other}:{self.env['PATH']}")
        self.assertEqual(len(self.builds()), 3)

    def test_a_merge_names_a_commit_with_the_merged_sources(self) -> None:
        self.git("switch", "-qc", "side")
        self.write("cmux-tui/a.rs", "a\n")
        self.commit("side")
        self.git("switch", "-q", "classic")
        self.write("cmux-tui/b.rs", "b\n")
        self.commit("main")
        self.git("merge", "-q", "--no-edit", "side")
        manifest = json.loads((self.add_to_app() / "cmux-tui-ssh/manifest.json").read_text())
        self.assertEqual(manifest["commit"], self.git("rev-parse", "HEAD"))

    def test_an_interrupted_build_continues(self) -> None:
        self.add_to_app()
        next(self.cache.glob(f"*/cmux-tui-{SERVERS[0]}")).unlink()
        self.calls.unlink()
        self.add_to_app()
        self.assertEqual(self.builds(), [f"zigbuild {SERVERS[0]}"])

    def test_uncommitted_changes_are_refused(self) -> None:
        self.write("cmux-tui/new.rs", "new\n")
        result = self.run_script("--check")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("commit or remove your changes", result.stderr)

    def test_settings_of_the_shell_stay_out(self) -> None:
        self.add_to_app(
            RUSTUP_TOOLCHAIN="stable", RUSTFLAGS="-C target-cpu=native",
            CMUX_GHOSTTY_SRC="/elsewhere", CMUX_TUI_NPM_BOOTSTRAP_VERSION="1.0.0",
        )
        env = dict(line.split("=", 1) for line in Path(f"{self.calls}.env").read_text().splitlines() if "=" in line)
        self.assertEqual(env["RUSTUP_TOOLCHAIN"], "1.95.0")
        for name in ("RUSTFLAGS", "CMUX_GHOSTTY_SRC", "CMUX_TUI_NPM_BOOTSTRAP_VERSION"):
            self.assertNotIn(name, env)
        self.assertIn(f"--remap-path-prefix={self.repo}=/dmux", env["CARGO_ENCODED_RUSTFLAGS"])
        # Folders that all cmux-tui programs of a server would share.
        self.assertEqual(env.get("CMUX_TUI_FILE_PREFIX"), "dmux")

    def test_a_client_from_another_commit_is_refused(self) -> None:
        app = self.folder / "dmux.app"
        (app / "Contents").mkdir(parents=True)
        result = self.run_script(str(app), WRONG_COMMIT="0" * 40)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("the client says it is from", result.stderr)

    def test_check_names_what_is_missing_and_builds_nothing(self) -> None:
        self.assertEqual(self.run_script("--check").returncode, 0)
        result = self.run_script("--check", RUST_TARGETS=CLIENT)
        self.assertNotEqual(result.returncode, 0)
        for target in SERVERS:
            self.assertIn(f"-t {target}", result.stderr)
        self.assertNotIn(f"-t {CLIENT}", result.stderr)
        self.assertEqual(self.builds(), [])


if __name__ == "__main__":
    unittest.main()
