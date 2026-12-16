#!/usr/bin/env python3
"""离线验证签名、真正的跨进程自动升级与回退，不读取本机工作区，不启动图形客户端。
用 /usr/bin/python3 -I -B Tests/Updates/verify-update.py --codex 测试隔离目录中的 Codex 插件。
"""
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED, ZipInfo
import argparse
import json
import os
import plistlib
import shutil
import sqlite3
import stat
import subprocess
import tempfile
import time
import sys

ROOT = Path(__file__).resolve().parents[2]
SWIFT = ROOT / "Sources/Bro/Updates"
CODEX = Path("/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
OLD, NEW = "0.8.0", "0.8.1"


def run(command, env=None, want=0, cwd=None):
    result = subprocess.run(command, env=env, cwd=cwd or ROOT, capture_output=True, timeout=180)
    if result.returncode != want:
        raise AssertionError((command[0], result.returncode, result.stdout[-500:], result.stderr[-1000:]))
    return result.stdout.decode().strip()


def build_probe(target):
    parts = [SWIFT / file for file in ("Publisher.swift", "UpdateManifest.swift", "UpdateHandoff.swift")]
    run(["swiftc", "-j", "2", *parts, ROOT / "Tests/Updates/BroUpdateProbe.swift", "-o", target])


def stage(folder, binary, version, mode="ready", identifier="com.tongzhuo.workspace"):
    app = folder / "布洛.app"
    contents = app / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    (contents / "Resources").mkdir()
    shutil.copy2(binary, contents / "MacOS/Bro")
    shutil.copy2(ROOT / "Scripts/install-update.py", contents / "Resources/install-update.py")
    plist = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
    plist.update(CFBundleShortVersionString=version, CFBundleIdentifier=identifier, ProbeMode=mode)
    (contents / "Info.plist").write_bytes(plistlib.dumps(plist))
    run(["/usr/bin/codesign", "--force", "--sign", "-", app])
    run(["/usr/bin/codesign", "--verify", "--strict", "--deep", app])
    return app


def create_plugin(folder, version):
    shutil.copytree(ROOT / "Codex", folder / "Codex")
    meta = folder / "Codex/plugins/bro/plugin.json"
    data = json.loads(meta.read_bytes())
    data["version"] = version
    meta.write_text(json.dumps(data))
    (folder / "Scripts").mkdir()
    for file in ("codex-plugin.sh", "install-plugin.py"):
        shutil.copy2(ROOT / "Scripts" / file, folder / "Scripts" / file)


def make_zip(package, archive, broken=""):
    with ZipFile(archive, "w", compression=ZIP_DEFLATED) as output:
        for item in [package, *sorted(package.rglob("*"))]:
            output.write(item, arcname=item.relative_to(package.parent))
        if broken == "escape":
            output.writestr(package.name + "/../越界", "不能越界")
        elif broken == "symlink":
            alias = ZipInfo(package.name + "/别名")
            alias.external_attr = (stat.S_IFLNK | 0o700) << 16
            output.writestr(alias, "../越界")
        elif broken == "duplicate":
            output.writestr(package.name + "/CODEX/PLUGINS/BRO/plugin.json", "重复路径")


def wait_for(path, timeout=55):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.is_file():
            return
        time.sleep(.1)
    raise AssertionError("没有收到预期的更新回执")


def interrupt_switch(app, package, env, plugin):
    # 在一次性子进程中模拟断电。只在测试 HOME 有明确标记时才允许中断测试插件的切换。
    program = """
import os, runpy, sys
from pathlib import Path
home = Path.home().resolve()
assert str(home).startswith('/private/tmp/bro-verify-update.') and (home / '.bro-install-test').is_file()
app, package = map(Path, sys.argv[1:3])
assert home in app.parents and home.parent in package.parents
u = runpy.run_path('Scripts/install-update.py')
manager = u['Codex'].locate()
if manager:
    assert home in manager.previous.parents
    def interrupt(*args):
        u['run']([manager.binary, 'plugin', 'marketplace', 'remove', 'bro-local'])
        os._exit(81)
    manager.select = interrupt
else:
    u['apply'].__globals__['swap'] = lambda *_: os._exit(81)
u['apply'](app, package, manager, sys.argv[3], sys.argv[4], u['stamp'](app))
"""
    run([sys.executable, "-I", "-B", "-c", program, app, package, OLD, NEW], env=env, want=81)
    updates = Path(env["HOME"]) / "Library/Application Support/Bro/Updates"
    assert json.loads((updates / "last.json").read_bytes()) == {"state": "applying", "version": NEW}
    backup = next(updates.glob(OLD + "-*/recovery.json"))
    recovery = json.loads(backup.read_bytes())
    assert recovery["previous"] == OLD and recovery["target"] == NEW
    run(["/usr/bin/codesign", "--verify", "--strict", "--deep", backup.parent / "布洛.previous"])
    if plugin:
        assert Path(recovery["previousSource"]) == updates.parent / "Plugins" / OLD / "Codex"
    print("中断切换后保留了更新状态、旧版签名客户端和恢复记录。", flush=True)


def test(root, binary, plugin):
    home = root / "用户"
    for relative in (".codex", "tmp", "Applications", "Library/Application Support/Bro/Plugins"):
        (home / relative).mkdir(parents=True)
    (home / ".bro-install-test").touch()
    (root / ".bro-install-test").touch()
    env = {"HOME": str(home), "CODEX_HOME": str(home / ".codex"), "TMPDIR": str(home / "tmp") + "/",
           "CFFIXED_USER_HOME": str(home), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "zh_CN.UTF-8",
           "USER": os.environ["USER"], "XDG_CONFIG_HOME": str(home / ".config")}
    run(["swiftc", "-j", "2", ROOT / "Scripts/sign-update.swift", "-o", root / "signer"])
    sign = [root / "signer", "--sandbox", root]
    key = run([*sign, "generate"])
    assert run([*sign, "public"]) == key
    run([*sign, "generate"], want=1)
    assert (root / "BroPublisher/ed25519.key").stat().st_mode & 0o777 == 0o600
    support = home / "Library/Application Support"
    workspace = support / "TongZhuo/Workspace"
    workspace.mkdir(parents=True)
    db = workspace / "TongZhuo.sqlite3"
    with sqlite3.connect(db) as conn:
        conn.execute("CREATE TABLE record (id INT, kind TEXT)")
        for i, item in enumerate(("项目", "成员", "对话", "授权", "草稿")):
            conn.execute("INSERT INTO record VALUES (?, ?)", (i, item))
    conn.close()
    recorded = db.read_bytes()
    protected = workspace / "Knowledge"
    protected.mkdir()
    (protected / "文档.md").write_text("隔离测试")
    previous = support / "Bro/Plugins" / OLD
    current = stage(home / ("Applications" if plugin else "Build"), binary, OLD)
    process = current / "Contents/MacOS/Bro"
    client = [CODEX, "plugin", "list", "--marketplace", "bro-local", "--json"]

    def verify(expected):
        plist = plistlib.loads((current / "Contents/Info.plist").read_bytes())
        assert plist["CFBundleShortVersionString"] == expected
        assert db.read_bytes() == recorded and (protected / "文档.md").read_text() == "隔离测试"
        run(["/usr/bin/codesign", "--verify", "--strict", "--deep", current])
        if plugin:
            rows = json.loads(run(client, env=env, cwd=home))["installed"]
            entry = next(r for r in rows if r["pluginId"] == "bro@bro-local")
            assert entry["enabled"] and entry["version"] == expected
            assert (home / ".codex/plugins/cache/bro-local/bro" / expected / "ui/manage.js").is_file()
            other = [CODEX, "plugin", "list", "--marketplace", "bro-other", "--json"]
            unrelated = json.loads(run(other, env=env, cwd=home))["installed"]
            assert any(r["pluginId"] == "bro@bro-other" and r["enabled"] and r["version"] == OLD
                       for r in unrelated)
        else:
            assert not (home / ".codex/plugins/cache/bro-local").exists()

    if plugin:
        assert CODEX.is_file()
        create_plugin(home / "其他市场", OLD)
        unrelated = home / "其他市场/Codex"
        metadata = unrelated / ".agents/plugins/marketplace.json"
        metadata.write_text(json.dumps(dict(json.loads(metadata.read_bytes()), name="bro-other")))
        run([CODEX, "plugin", "marketplace", "add", unrelated, "--json"], env=env, cwd=home)
        run([CODEX, "plugin", "add", "bro@bro-other", "--json"], env=env, cwd=home)
        create_plugin(previous, OLD)
        run(["/bin/bash", previous / "Scripts/codex-plugin.sh", "install"], env=env, cwd=home)
    verify(OLD)
    package = root / ("布洛-" + NEW + "-内测")
    archive = root / ("Bro-" + NEW + "-macOS-arm64.zip")
    install = root / "install.md"
    create_plugin(package, NEW)
    run([sys.executable, "-I", "-B", "Scripts/prepare-plugins.py", package])
    candidate = stage(package, binary, NEW)
    status = support / "Bro/Updates/last.json"
    retry = home / ("restarted-" + OLD)

    def signed(broken=""):
        make_zip(package, archive, broken)
        header = run([*sign, "sign", NEW, archive])
        install.write_text(header + "\n# 安装布洛\n不会执行此处的任何说明。")
        return [process, install, key, archive]

    for case in ("escape", "symlink", "duplicate"):
        run([*signed(case), "install"], env=env, want=2)
        verify(OLD)
    normal = signed()
    archive.write_bytes(archive.read_bytes() + b"x")
    run([*normal, "install"], env=env, want=2)
    run([*signed(), "abort"], env=env)
    verify(OLD)
    print("已拒绝目录越界、符号链接、重复路径和包篡改，取消后原版本不变。", flush=True)

    helper = current / "Contents/Resources/install-update.py"
    stored = helper.read_bytes()
    helper.write_bytes(stored + b"\n")
    run([*normal, "install"], env=env, want=2)
    helper.write_bytes(stored)
    verify(OLD)
    manifest = package / "Codex/plugins/bro/plugin.json"
    original = manifest.read_bytes()
    manifest.write_text(json.dumps(dict(json.loads(original), version=OLD)))
    run([*signed(), "install"], env=env, want=2)
    manifest.write_bytes(original)
    shutil.rmtree(candidate)
    stage(package, binary, NEW, identifier="invalid.example")
    run([*signed(), "install"], env=env, want=2)
    verify(OLD)
    assert not status.exists()
    print("已拒绝被改动的旧版助手、版本不符的插件和错误的应用标识。", flush=True)

    shutil.rmtree(candidate)
    stage(package, binary, NEW)
    if plugin:
        market_file = previous / "Codex/.agents/plugins/marketplace.json"
        original = market_file.read_bytes()
        declared = json.loads(original)
        declared["plugins"].append(dict(declared["plugins"][0], name="another"))
        market_file.write_text(json.dumps(declared))
        run([*signed(), "install"], env=env, want=2)
        market_file.write_bytes(original)
        verify(OLD)
        print("同一市场包含其他插件时已停止更新，其他市场的同名插件未被改动。", flush=True)
    interrupt_switch(current, package, env, plugin)
    if plugin:
        run(["/bin/bash", previous / "Scripts/codex-plugin.sh", "install"], env=env, cwd=home)
    verify(OLD)

    for mode in ("failed", "crash", "ready"):
        shutil.rmtree(candidate)
        stage(package, binary, NEW, mode=mode)
        status.unlink(missing_ok=True)
        retry.unlink(missing_ok=True)
        run([*signed(), "install"], env=env)
        wait_for(status)
        end = time.monotonic() + 60
        while json.loads(status.read_bytes())["state"] == "applying" and time.monotonic() < end:
            time.sleep(.1)
        result = json.loads(status.read_bytes())
        if mode != "ready":
            wait_for(retry)
            assert result == {"state": "reverted", "version": NEW}, result
            verify(OLD)
            print("模拟启动故障后客户端和原有插件已恢复。", flush=True)
        else:
            assert result == {"state": "installed", "version": NEW}, result
            verify(NEW)
            assert not retry.exists()
            print("新版握手成功，客户端和原有插件已同步。", flush=True)
    backups = list((support / "Bro/Updates").glob("0.8.0-*/TongZhuo-TongZhuo.sqlite3"))
    assert len(backups) == 4
    for backup in backups:
        run(["/usr/bin/codesign", "--verify", "--strict", "--deep", backup.parent / "布洛.previous"])
        with sqlite3.connect(backup) as conn:
            assert conn.execute("SELECT count(*) FROM record").fetchone()[0] == 5
            assert conn.execute("PRAGMA quick_check").fetchone()[0] == "ok"
    run([*signed(), "install"], env=env, want=2)
    verify(NEW)
    print("同版更新已拒绝，用户数据和升级前数据库备份通过校验。", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--codex", action="store_true")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="bro-verify-update.") as temp:
        directory = Path(temp).resolve()
        probe = directory / "fixture"
        build_probe(probe)
        test(directory, probe, options.codex)
