"""Isolated format checks. Exit 65 only for confirmed invalid content."""
import os
import posixpath
import resource
import signal
import stat
import subprocess
import sys
import zipfile
import zlib
from urllib.parse import unquote, urlsplit
from xml.etree import ElementTree as ET


def require(condition):
    if not condition:
        raise ValueError("invalid publication")


def within_budget(condition):
    if not condition:
        sys.exit(75)  # Incomplete verification, never a terminal content decision.


def safe_path(name):
    require(name and "\\" not in name and ":" not in name)
    require(all(part not in ("", ".", "..") for part in name.split("/")))
    return name


def xml(book, name):
    within_budget(book.getinfo(name).file_size <= 2**20)
    data = book.read(name).decode("utf-8-sig")
    require("<!DOCTYPE" not in data.replace("<!DOCTYPE html>", "") and "<!ENTITY" not in data)
    return ET.fromstring(data)


def epub(path):
    with zipfile.ZipFile(path) as book:
        entries = book.infolist()
        require(entries)
        within_budget(len(entries) <= 4096)
        require(entries[0].filename == "mimetype" and entries[0].header_offset == 0)
        require(entries[0].compress_type == zipfile.ZIP_STORED)
        names = set()
        total = 0
        for item in entries:
            name = safe_path(item.filename.removesuffix("/"))
            require(item.orig_filename == item.filename and name not in names)
            names.add(name)
            require(not stat.S_ISLNK(item.external_attr >> 16))
            require(item.compress_type in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED))
            require(not item.flag_bits & 1)
            total += item.file_size
            within_budget(total <= 256 * 2**20 and item.file_size <= 32 * 2**20)
            within_budget(item.file_size <= max(1, item.compress_size) * 200)
        require(book.testzip() is None)
        require(book.read("mimetype") == b"application/epub+zip")
        container = xml(book, "META-INF/container.xml")
        root = container.find("{*}rootfiles/{*}rootfile")
        require(container.tag == "{urn:oasis:names:tc:opendocument:xmlns:container}container")
        require(root is not None and root.get("media-type") == "application/oebps-package+xml")
        opf = safe_path(root.attrib["full-path"])
        package = xml(book, opf)
        require(package.tag == "{http://www.idpf.org/2007/opf}package")
        manifest = {}
        for item in package.findall("{*}manifest/{*}item"):
            key = item.attrib["id"]
            href = urlsplit(item.attrib["href"])
            require(key and key not in manifest and not href.scheme and not href.netloc)
            # Only references may contain dot segments. ZIP entry names stay strict.
            relative = unquote(href.path, errors="strict")
            require(relative and not relative.startswith("/") and "\\" not in relative)
            target = safe_path(posixpath.normpath(posixpath.join(posixpath.dirname(opf), relative)))
            require(not book.getinfo(target).is_dir())
            manifest[key] = (target, item.attrib["media-type"])
        spine = package.findall("{*}spine/{*}itemref")
        require(spine)
        for target, mime in {manifest[item.attrib["idref"]] for item in spine}:
            document = xml(book, target)
            if mime == "application/xhtml+xml":
                require(document.tag == "{http://www.w3.org/1999/xhtml}html")
                require(document.find("{http://www.w3.org/1999/xhtml}body") is not None)
            else:
                require(mime == "image/svg+xml" and document.tag == "{http://www.w3.org/2000/svg}svg")


def probe(command):
    result = subprocess.run(command, capture_output=True, timeout=10,
                            env={"PATH": os.defpath, "LC_ALL": "C"})
    # A failed process alone cannot distinguish damaged bytes from a tool outage.
    if result.returncode != 0:
        if (command[0] == "ffprobe" and result.returncode == 1 and
                result.stderr.rstrip().endswith(b": Invalid data found when processing input")):
            raise ValueError("invalid media")
        sys.exit(75)
    return result.stdout


def validate(kind, path):
    if kind == "epub":
        epub(path)
    elif kind == "pdf":
        with open(path, "rb") as content:
            require(content.read(5) == b"%PDF-")
        info = probe(["pdfinfo", path])
        pages = next((line.split()[-1] for line in info.splitlines() if line.startswith(b"Pages:")), b"")
        if not pages.isdigit():
            sys.exit(75)
        require(int(pages) > 0)
    elif kind == "mp3":
        info = probe(["ffprobe", "-v", "error", "-protocol_whitelist", "file",
                      "-f", "mp3", "-select_streams", "a:0", "-count_frames",
                      "-show_entries", "stream=codec_name,nb_read_frames",
                      "-of", "csv=p=0", path])
        codec, _, frames = info.strip().partition(b",")
        if not frames.isdigit():
            sys.exit(75)
        require(codec == b"mp3" and int(frames) > 0)
    else:
        raise ValueError("unsupported format")


if __name__ == "__main__":
    signal.alarm(20)
    resource.setrlimit(resource.RLIMIT_CPU, (15, 15))
    resource.setrlimit(resource.RLIMIT_AS, (1024**3, 1024**3))
    try:
        validate(*sys.argv[1:])
    except (ValueError, KeyError, ET.ParseError, zipfile.BadZipFile, EOFError, zlib.error):
        sys.exit(65)
