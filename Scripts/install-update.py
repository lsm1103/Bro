#!/usr/bin/env python3
"""只由已安装的旧版布洛通过匿名管道启动。禁止运行安装说明、压缩包内的安装脚本或任意下载命令。"""
import ctypes
import fcntl
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import re
import select
import shutil
import socket
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
import unicodedata
from zipfile import ZipFile, ZIP_STORED, ZIP_DEFLATED

CLIENT = "布洛.app"
LIMIT = 128 << 20
ID = "com.tongzhuo.workspace"
MARKET = "bro-local"
PLUGIN = "bro@bro-local"
HOME = Path.home().resolve()
SUPPORT = HOME / "Library/Application Support"
UPDATES = SUPPORT / "Bro/Updates"
PLUGINS = SUPPORT / "Bro/Plugins"


def require(condition):
    if not condition:
        raise ValueError("更新检查未通过")


def version(value):
    require(isinstance(value, str) and value != "0.0.0" and
            re.fullmatch(r"(?:0|[1-9][0-9]{0,5})(?:\.(?:0|[1-9][0-9]{0,5})){2}", value))
    return tuple(int(part) for part in value.split("."))


def owned(path):
    meta = path.lstat()
    require(path.resolve() == path and stat.S_ISDIR(meta.st_mode)
            and meta.st_uid == os.getuid() and not meta.st_mode & 0o022)
    return path


def private_directory(path):
    require(path.is_absolute() and HOME in path.parents)
    for component in [*reversed(path.relative_to(HOME).parents), path.relative_to(HOME)]:
        if component == Path("."):
            continue
        folder = HOME / component
        folder.mkdir(mode=0o700, exist_ok=True)
        owned(folder)
    return path


def run(args, timeout=25):
    result = subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, timeout=timeout, check=True, cwd=HOME)
    return result.stdout


def verify_app(app, expected):
    owned(app)
    plist = app / "Contents/Info.plist"
    binary = app / "Contents/MacOS/Bro"
    worker = app / "Contents/Resources/install-update.py"
    for file in (plist, binary, worker):
        require(file.is_file() and file.resolve() == file)
    metadata = plistlib.loads(plist.read_bytes())
    require(metadata["CFBundleIdentifier"] == ID and metadata["CFBundleExecutable"] == "Bro"
            and metadata["CFBundleShortVersionString"] == expected and os.access(binary, os.X_OK))
    run(["/usr/bin/codesign", "--verify", "--strict", "--deep", app])


def verify_plugin(source, expected):
    require(source.resolve() == source and source.is_dir())
    market_file = source / ".agents/plugins/marketplace.json"
    plugin_file = source / "plugins/bro/plugin.json"
    require(all(path.is_file() and path.resolve() == path for path in (market_file, plugin_file)))
    marketplace = json.loads(market_file.read_bytes())
    entries = marketplace["plugins"]
    require(marketplace["name"] == MARKET and len(entries) == 1 and entries[0]["name"] == "bro"
            and entries[0]["source"] == {"source": "local", "path": "./plugins/bro"})
    manifest = json.loads(plugin_file.read_bytes())
    require(manifest["name"] == "bro" and manifest["version"] == expected
            and manifest["author"]["name"] == "布洛"
            and manifest["extensions"]["com.openai"]["interface"]["displayName"] == "布洛")


def unpack(archive, output, expected):
    """校验解包后的所有路径、文件种类、展开总量，忽略归档中的特殊权限位。"""
    root = "布洛-" + expected + "-内测"
    with ZipFile(io.BytesIO(archive), "r") as bundle:
        items = bundle.infolist()
        require(0 < len(items) <= 10000 and sum(i.file_size for i in items) <= (512 << 20))
        names = set()
        for entry in items:
            name = entry.filename
            parts = name.rstrip("/").split("/")
            normalized = unicodedata.normalize("NFC", name.rstrip("/")).casefold()
            require(parts[0] == root and name == entry.orig_filename and len(name) <= 1024
                    and "\\" not in name and "//" not in name and all(ord(c) >= 32 for c in name)
                    and all(piece not in ("", ".", "..") for piece in parts)
                    and normalized not in names and entry.compress_type in (ZIP_STORED, ZIP_DEFLATED)
                    and not entry.flag_bits & 1)
            names.add(normalized)
            target = output.joinpath(*parts)
            mode = entry.external_attr >> 16
            if entry.is_dir():
                require(stat.S_IFMT(mode) in (0, stat.S_IFDIR) and entry.file_size == 0)
                target.mkdir(mode=0o700, parents=True, exist_ok=True)
            else:
                require(stat.S_IFMT(mode) in (0, stat.S_IFREG))
                target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                with bundle.open(entry, "r") as src, target.open("xb") as dest:
                    shutil.copyfileobj(src, dest, 256 * 1024)
                require(target.stat().st_size == entry.file_size)
                target.chmod(0o700 if mode & 0o111 else 0o600)
    package = output / root
    verify_app(package / CLIENT, expected)
    verify_plugin(package / "Codex", expected)
    return package


class Codex:
    """只更新已经启用的本机布洛。仅通过 Codex 命令行操作这个市场。"""
    def __init__(self, binary):
        self.binary = binary

    def call(self, *command):
        return json.loads(run([self.binary, "plugin", *command, "--json"]))

    def source(self):
        rows = self.call("marketplace", "list")["marketplaces"]
        values = [row["marketplaceSource"] for row in rows if row["name"] == MARKET]
        require(len(values) < 2)
        if not values:
            return None
        require(values[0]["sourceType"] == "local")
        return Path(values[0]["source"])

    def installed(self):
        rows = self.call("list", "--marketplace", MARKET)["installed"]
        here = [r for r in rows if r.get("marketplaceName") == MARKET or r["pluginId"].endswith("@" + MARKET)]
        # 即使市场清单已被替换，若宿主还登记着同市场的其他插件，也不应移除此市场。
        require(not here or (len(here) == 1 and here[0]["pluginId"] == PLUGIN))
        return here[0] if here else None

    @classmethod
    def locate(cls):
        for binary in (Path("/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"),
                       HOME / ".local/bin/codex", Path("/opt/homebrew/bin/codex"), Path("/usr/local/bin/codex")):
            if binary.is_file() and os.access(binary, os.X_OK):
                manager = cls(binary)
                source = manager.source()
                if not source:
                    return None
                entry = manager.installed()
                if not entry or not entry.get("enabled"):
                    return None
                require(source.is_absolute() and source.resolve() == source)
                verify_plugin(source, entry["version"])
                manager.previous = source
                manager.prior_version = entry["version"]
                return manager
        codex_home = Path(os.environ.get("CODEX_HOME", HOME / ".codex"))
        require(not (codex_home / "plugins/cache/bro-local/bro").exists())
        return None

    def stage(self, package, target_version):
        require(version(self.prior_version) < version(target_version))
        private_directory(PLUGINS)
        base = PLUGINS / target_version
        try:
            base.mkdir(mode=0o700)
        except FileExistsError:
            base = Path(tempfile.mkdtemp(prefix=target_version + ".", dir=PLUGINS))
        self.next = base / "Codex"
        self.next_version = target_version
        for folder in ("Codex", "Claude", "Antigravity"):
            shutil.copytree(package / folder, base / folder)
        (base / "Scripts").mkdir()
        for file in ("codex-plugin.sh", "install-plugin.py"):
            shutil.copy2(package / "Scripts" / file, base / "Scripts" / file)
        verify_plugin(self.next, target_version)

    def select(self, source, expected):
        # 其他进程刚刚改变了这个市场时，宁可停止也不覆盖它。
        current = self.source()
        require(current in (None, self.previous, self.next))
        verify_plugin(source, expected)
        if current != source:
            if current:
                self.installed()
                verify_plugin(current, self.prior_version if current == self.previous else self.next_version)
                run([self.binary, "plugin", "marketplace", "remove", MARKET])
            self.call("marketplace", "add", source)
        if current != source or not self.installed():
            self.call("add", PLUGIN)
        row = self.installed()
        require(self.source() == source and row and row.get("enabled") and row.get("version") == expected)


def backup_databases(output):
    """关停后做 SQLite 在线备份，迁移失败时保留完整恢复点，不自动覆盖用户工作区。"""
    for product in ("TongZhuo", "Bro"):
        workspace = SUPPORT / product / "Workspace"
        if not workspace.exists():
            continue
        owned(workspace)
        for filename in ("Bro.sqlite3", "TongZhuo.sqlite3"):
            path = workspace / filename
            if not path.exists():
                continue
            require(path.is_file() and path.resolve() == path and path.stat().st_uid == os.getuid())
            origin = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)
            destination = sqlite3.connect(output / (product + "-" + filename))
            try:
                deadline = time.monotonic() + 25
                origin.backup(destination, pages=256, sleep=.1,
                              progress=lambda *_: require(time.monotonic() < deadline))
                require(destination.execute("PRAGMA quick_check").fetchall() == [("ok",)])
            finally:
                origin.close()
                destination.close()


def swap(current, candidate):
    """同卷原子交换。旧版仍位于暂存目录，验证启动完成后才归入恢复点。"""
    native = ctypes.CDLL(None, use_errno=True)
    if native.renamex_np(os.fsencode(current), os.fsencode(candidate), 0x00000002) != 0:
        raise OSError(ctypes.get_errno(), "交换应用失败")


def start_client(app, **options):
    return subprocess.Popen([app / "Contents/MacOS/Bro"], cwd=HOME, stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True, **options)


def launch(app):
    # 新版建库和插件桥接完成才算启动成功。只向本次创建的子进程传递一次性握手描述符。
    receive, reply = socket.socketpair()
    with receive, reply:
        receive.settimeout(45)
        environment = dict(os.environ, BRO_UPDATE_SOCKET=str(reply.fileno()), BRO_UPDATE_PARENT=str(os.getpid()))
        child = start_client(app, env=environment, pass_fds=(reply.fileno(),))
        reply.close()
        try:
            require(receive.recv(1) == b"+" and child.poll() is None)
            time.sleep(1)
            require(child.poll() is None)
        except Exception:
            if child.poll() is None:
                child.terminate()
                child.wait(timeout=10)
            raise


def write_record(file, value):
    with tempfile.NamedTemporaryFile(dir=file.parent, delete=False, mode="w") as output:
        json.dump(value, output)
        output.flush()
        os.fsync(output.fileno())
    os.replace(output.name, file)
    directory = os.open(file.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)


def report(state, target):
    write_record(UPDATES / "last.json", dict(state=state, version=target))


def stamp(app):
    meta = owned(app).stat()
    return meta.st_dev, meta.st_ino, hashlib.sha256((app / "Contents/MacOS/Bro").read_bytes()).digest()


def reopened(app):
    running = subprocess.run(["/usr/bin/pgrep", "-x", "-u", str(os.getuid()), "Bro"],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=8)
    require(running.returncode in (0, 1))
    return any(parent_is_app(int(pid), app) for pid in running.stdout.split())


def apply(app, package, codex, previous, target, baseline):
    candidate = package / CLIENT
    activated = False
    switched = False
    require(stamp(app) == baseline)
    if reopened(app):
        return False
    try:
        verify_app(app, previous)
        verify_app(candidate, target)
        backup = Path(tempfile.mkdtemp(prefix=previous + "-", dir=UPDATES))
        backup_databases(backup)
        # 先保存可独立校验的旧应用。即使切换市场或启动时突然断电，也无需依赖临时目录。
        fallback = backup / "布洛.previous"
        shutil.copytree(app, fallback, symlinks=True)
        verify_app(fallback, previous)
        restore = dict(previous=previous, target=target)
        changing_plugin = codex is not None and codex.prior_version != target
        if changing_plugin:
            prior = codex.installed()
            require(codex.source() == codex.previous and prior["version"] == codex.prior_version and prior["enabled"])
            codex.stage(package, target)
            restore.update(previousSource=str(codex.previous), nextSource=str(codex.next))
        # 仅作本机人工恢复记录。绝不将这里的路径当作下一次运行的命令或安装源。
        write_record(backup / "recovery.json", restore)
        report("applying", target)
        if changing_plugin:
            switched = True
            codex.select(codex.next, target)
        require(stamp(app) == baseline and not reopened(app))
        swap(app, candidate)
        activated = True
        launch(app)
    except Exception:
        if activated and stamp(candidate) == baseline:
            swap(app, candidate)
        restored = True
        if switched:
            try:
                codex.select(codex.previous, codex.prior_version)
                if codex.next.parent.parent == PLUGINS and codex.next.parent.name.startswith(target):
                    shutil.rmtree(codex.next.parent)
            except Exception:
                restored = False
        try:
            report("reverted" if restored else "plugin", target)
        finally:
            if stamp(app) == baseline and not reopened(app):
                verify_app(app, previous)
                start_client(app)
        return False
    try:
        report("installed", target)
    except OSError:
        # 更新已经完成，不能为了整理恢复点而切换正在运行的客户端。
        pass
    return True


def parent_is_app(pid, app):
    path = ctypes.create_string_buffer(4096)
    count = ctypes.CDLL("/usr/lib/libproc.dylib").proc_pidpath(pid, path, len(path))
    return count > 0 and Path(os.fsdecode(path.value)).resolve() == (app / "Contents/MacOS/Bro").resolve()


def prepare(app, header, archive, output):
    previous, target = header["from"], header["to"]
    require(version(previous) < version(target))
    require(hashlib.sha256(archive).hexdigest() == header["sha256"])
    verify_app(app, previous)
    return unpack(archive, output, target)


def main():
    os.umask(0o077)
    helper = Path(__file__).absolute()
    if helper.parts[:2] == ("/", "tmp"):
        helper = Path("/private") / helper.relative_to("/")
    app = helper.parents[2]
    parent = os.getppid()
    require(helper.resolve() == helper and helper == app / "Contents/Resources/install-update.py")
    require(app.name == CLIENT and (app.parent == HOME / "Applications" or app.parent.name == "Build"))
    owned(app.parent)
    require(parent > 1 and parent_is_app(parent, app))
    private_directory(UPDATES)
    descriptor = os.open(UPDATES / "install.lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(descriptor, "r+b") as lock:
        require(stat.S_ISREG(os.fstat(descriptor).st_mode))
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        header = json.loads(sys.stdin.buffer.readline(1024))
        require(header["parent"] == parent and 0 < header["size"] <= LIMIT)
        archive = sys.stdin.buffer.read(header["size"])
        require(len(archive) == header["size"])
        temporary = Path(tempfile.mkdtemp(prefix=".bro.update.", dir=app.parent))
        package = None
        completed = False
        try:
            package = prepare(app, header, archive, temporary)
            baseline = stamp(app)
            del archive
            try:
                manager = Codex.locate()
                if manager:
                    require(version(manager.prior_version) <= version(header["to"]))
            except Exception:
                sys.stdout.buffer.write(b"p")
                sys.stdout.flush()
                return 1
            sys.stdout.buffer.write(b"+")
            sys.stdout.flush()
            if not select.select([sys.stdin], [], [], 45)[0]:
                return 1
            order = sys.stdin.buffer.read(1)
            if order not in (b"+", b"b"):
                return 1
            if order == b"b":
                os.environ["BRO_RESTART_BACKGROUND"] = "1"
            for _ in range(200):
                if os.getppid() != parent:
                    break
                time.sleep(.1)
            else:
                return 1
            completed = apply(app, package, manager, header["from"], header["to"], baseline)
            return 0 if completed else 1
        finally:
            # 回退失败时多保留一份交换前的原件。
            info = package / CLIENT / "Contents/Info.plist" if package else None
            if completed or not info or not info.is_file() or plistlib.loads(info.read_bytes()).get("CFBundleShortVersionString") == header["to"]:
                shutil.rmtree(temporary)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        sys.exit(1)
