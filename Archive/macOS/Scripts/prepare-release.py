#!/usr/bin/python3
"""在本机构建产物与客户端的验签规则完全一致后，签发公开安装说明。"""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import runpy
import subprocess
import sys
import tempfile
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
os.chdir(ROOT)
BUILD = Path(os.environ.get("BRO_BUILD_DIR", "Build")).resolve()
DOC = ROOT / "install.md"
WORKER = runpy.run_path("Scripts/install-update.py")
VERSION = plistlib.loads(Path("Resources/Info.plist").read_bytes())["CFBundleShortVersionString"]
WORKER["version"](VERSION)
ZIP = BUILD / f"Bro-{VERSION}-macOS-arm64.zip"
NAME = f"布洛-{VERSION}-内测"
SOURCE = BUILD / "布洛-源码.zip"
PUBLIC_SOURCE = BUILD / f"Bro-{VERSION}-source.zip"
ASSETS = [ZIP, BUILD / (NAME + ".zip"), BUILD / "布洛-macOS-arm64.zip", SOURCE, BUILD / "布洛-Codex插件.zip"]
EXPECTED = r'^expected = "[a-f0-9]{64}"$'
MARKER = "<!-- bro-update-"


def ensure(ok, message):
    if not ok:
        raise SystemExit(message)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def files(root):
    result = {}
    for item in root.rglob("*"):
        ensure(not item.is_symlink(), "分发目录里有符号链接。")
        if item.is_file() and item.name != ".DS_Store" and item.suffix != ".pyc":
            result[item.relative_to(root)] = item
    return result


def verify_package(work):
    for asset in ASSETS:
        ensure(not asset.is_symlink() and asset.is_file() and 0 < asset.stat().st_size <= WORKER["LIMIT"],
               f"请先检查 {asset.name} 的类型和大小。")
    ensure(sha(ZIP) == sha(ASSETS[1]), "中英文名的内测包不一致。")
    # 使用已纳入代码审查的本地助手。绝不执行压缩包中的程序或脚本。
    package = WORKER["unpack"](ZIP.read_bytes(), work / "解包", VERSION)
    app = BUILD / "布洛.app"
    WORKER["verify_app"](app, VERSION)
    key = re.search(r'static let publicKey = "([a-zA-Z0-9+/]{43}=)"',
                    Path("Sources/Bro/Updates/Publisher.swift").read_text(encoding="utf-8"))
    ensure(key and key[1].encode() in (app / "Contents/MacOS/Bro").read_bytes(),
           "已构建的应用中找不到当前发布者公钥，请重新构建。")
    ensure((app / "Contents/Resources/install-update.py").read_bytes() == Path("Scripts/install-update.py").read_bytes(),
           "应用内的安装助手已过期。")
    expected = {}
    for directory, path in [("布洛.app", app), ("Codex", ROOT / "Codex")]:
        expected.update({Path(directory) / rel: item for rel, item in files(path).items()})
    extra = work / "生成插件"
    subprocess.run(["/usr/bin/python3", "-I", "-B", "Scripts/prepare-plugins.py", extra], check=True)
    expected.update(files(extra))
    for name in ("install-adapters.sh", "install-plugin.py", "codex-plugin.sh"):
        path = Path("Scripts") / name
        expected[path] = path
    for path in Path("Adapters").glob("package*.json"):
        expected[path] = path
    expected.update({Path("安装布洛.command"): Path("Scripts/安装布洛.command"),
                     Path("先读我.txt"): Path("Docs/两台Mac快速上手.md"),
                     Path("模型连接说明.txt"): Path("Docs/ACP.md")})
    actual = files(package)
    ensure(actual.keys() == expected.keys(), "安装包的文件清单有变化，请重新构建或检查打包脚本。")
    for rel, item in expected.items():
        ensure(item.read_bytes() == actual[rel].read_bytes(), f"安装包里的 {rel} 和构建来源不同。")
    for path in ("Codex/plugins/bro/plugin.json", "Claude/plugins/bro/.claude-plugin/plugin.json",
                 "Antigravity/bro/plugin.json"):
        data = json.loads((package / path).read_bytes())
        ensure(data["name"] == "bro" and data["version"] == VERSION, "插件版本与客户端不一致。")


def document(check):
    ensure(DOC.is_file() and not DOC.is_symlink(), "请在仓库根目录保留 install.md。")
    content = DOC.read_text(encoding="utf-8")
    ensure(content.startswith(f"# 安装布洛 {VERSION}\n"), "请先更新安装说明的标题与下载链接。")
    url = f"https://github.com/lsm1103/Bro/releases/download/v{VERSION}/{ZIP.name}"
    ensure(content.count(f'url = "{url}"') == 1 and content.count(f'package = work / "{NAME}"') == 1
           and f"https://raw.githubusercontent.com/lsm1103/Bro/v{VERSION}/install.md" in content
           and len(re.findall(EXPECTED, content, flags=re.M)) == 1, "请核对安装说明中的下载地址、目录和摘要行。")
    digest = f'expected = "{sha(ZIP)}"'
    count = content.count(MARKER)
    ensure(count <= 1, "存在重复的更新声明。")
    if check:
        ensure(count == 1 and digest in content, "签名声明缺失或下载命令里的摘要已过期。")
    else:
        marker = subprocess.check_output(["/usr/bin/swift", "Scripts/sign-update.swift", "sign", VERSION, ZIP],
                                         text=True).strip()
        if count:
            content, replaced = re.subn(r"^<!-- bro-update-v1 [^\r\n]+ -->$", marker, content, flags=re.M)
            ensure(replaced == 1, "原声明格式异常，请人工检查。")
        else:
            content = content.replace("\n", "\n\n" + marker + "\n", 1)
        content = re.sub(EXPECTED, digest, content, flags=re.M)
    return content.encode("utf-8")


def verify_signed(work, content):
    verifier = work / "核对版本"
    sample = work / "install.md"
    sample.write_bytes(content)
    subprocess.run(["/usr/bin/swiftc", "-j", "2", "Sources/Bro/Updates/Publisher.swift",
                    "Sources/Bro/Updates/UpdateManifest.swift", "Tests/Updates/verify-public.swift",
                    "-o", verifier], check=True)
    subprocess.run([verifier, VERSION, sample, ZIP], check=True)


def replace(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as output:
        output.write(data)
    staged = Path(output.name)
    staged.chmod(0o644)
    staged.replace(path)


def synchronize(check, content):
    target = "布洛-源码/install.md"
    with tempfile.TemporaryDirectory(dir=BUILD) as temp:
        dest = Path(temp) / SOURCE.name
        with ZipFile(SOURCE) as old:
            ensure(old.namelist().count(target) == 1, "源码包里应有唯一的安装说明。")
            if old.read(target) != content:
                ensure(not check, "源码包内的安装说明尚未同步。")
                with ZipFile(dest, "x") as new:
                    for info in old.infolist():
                        new.writestr(info, content if info.filename == target else old.read(info))
        if dest.exists():
            with ZipFile(dest) as new:
                ensure(new.testzip() is None and new.read(target) == content, "源码包写入异常。")
            dest.replace(SOURCE)
    if not check and DOC.read_bytes() != content:
        replace(DOC, content)
    if check:
        ensure(not PUBLIC_SOURCE.is_symlink() and sha(SOURCE) == sha(PUBLIC_SOURCE), "发布源码副本不一致。")
    else:
        replace(PUBLIC_SOURCE, SOURCE.read_bytes())
    for name, assets in [("SHA256SUMS.txt", ASSETS), ("SHA256SUMS", [ZIP, PUBLIC_SOURCE])]:
        path = BUILD / name
        data = "".join(f"{sha(asset)}  {asset.name}\n" for asset in assets).encode("utf-8")
        if check:
            ensure(path.read_bytes() == data, f"{name} 校验清单已过期。")
        else:
            replace(path, data)


def main():
    ensure(sys.argv[1:] in ([], ["--check"]), "仅支持直接签发或 --check 只读核对。")
    check = len(sys.argv) == 2
    with tempfile.TemporaryDirectory(prefix="bro-release-") as directory:
        work = Path(directory).resolve()
        verify_package(work)
        content = document(check)
        verify_signed(work, content)
        synchronize(check, content)
    print(f"布洛 {VERSION} 的安装说明、版本声明、插件和校验清单已核对。")


if __name__ == "__main__":
    main()
