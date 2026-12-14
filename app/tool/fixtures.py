"""Generate synthetic samples outside Git with Pillow, ReportLab and ffmpeg."""
import hashlib
import json
from io import BytesIO
from pathlib import Path
import random
import subprocess
import sys
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile

from PIL import Image, ImageDraw
from reportlab.lib.utils import ImageReader
from reportlab.pdfgen import canvas

out = Path(sys.argv[1]).resolve()
if out.is_relative_to(Path(__file__).resolve().parents[2]):
    sys.exit("Choose a private directory outside the repository")
out.mkdir(parents=True, exist_ok=True)


def seascape(seed, size):
    """A distinct full-resolution illustration per page, with textured water."""
    rng = random.Random(seed)
    w, h = size
    image = Image.new("RGB", size, "#ffe4af")
    draw = ImageDraw.Draw(image)
    x = rng.randrange(w // 4, 3 * w // 4)
    r = w // 10
    y = h // 3
    draw.ellipse((x-r, y-r, x+r, y+r), fill="#ed774d")
    draw.rectangle((0, h // 2, w, h), fill="#126770")
    for _ in range(w * 12):
        x, y = rng.randrange(w), rng.randrange(h // 2, h)
        draw.line((x, y, x + rng.randrange(4, w // 16), y),
                  fill=rng.choice(["#9acdc2", "#0d4659", "#2c8887"]), width=2)
    x, y = rng.randrange(w // 4, 3 * w // 4), h * 2 // 3
    draw.polygon([(x, y), (x, y-2*r), (x+r, y)], fill="#fffdf1")
    draw.polygon([(x-r, y+8), (x+r, y+8), (x+r//2, y+r//3), (x-r//2, y+r//3)], fill="#182f40")
    data = BytesIO()
    image.save(data, format="JPEG", quality=87)
    return data.getvalue()


def epub(name, title, volumes):
    nested = volumes > 1
    items, spine, toc = [], [], []
    with ZipFile(out / name, "w", compression=ZIP_DEFLATED) as book:
        book.writestr("mimetype", "application/epub+zip", compress_type=ZIP_STORED)
        book.writestr("META-INF/container.xml", """<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>""")
        for volume in range(1, volumes + 1):
            chapters = []
            for chapter in range(1, 21 if nested else 4):
                key = f"b{volume}c{chapter}"
                heading = (f"Boek {volume} · Hoofstuk {chapter}" if nested else
                           ["Die hawe", "Die gety", "Die vuurtoring"][chapter-1])
                items.append(f'<item id="{key}" href="{key}.xhtml" media-type="application/xhtml+xml"/>')
                spine.append(f'<itemref idref="{key}"/>')
                verses = ""
                if nested and volume <= 2 and chapter <= 3:
                    links = "".join(f'<li><a href="{key}.xhtml#v{n}">Vers {n}</a></li>'
                                    for n in range(1, 31))
                    verses = f"<ol>{links}</ol>"
                chapters.append(f'<li><a href="{key}.xhtml">{heading}</a>{verses}</li>')
                illustration = ""
                if not nested:
                    book.writestr(f"{key}.jpg", seascape(chapter, (960, 480)))
                    items.append(f'<item id="img{key}" href="{key}.jpg" media-type="image/jpeg"/>')
                    illustration = f'<img src="{key}.jpg" alt="Seilboot teen sononder" style="width:100%"/>'
                text = "".join(
                    f'<p id="v{n}">{chapter}:{n} Op die kaai tel Lea die bote. Die wind trek wit strepe oor die see en die meeue draai laag oor die water.</p>'
                    for n in range(1, 31))
                book.writestr(f"{key}.xhtml", f'<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="af"><head><title>{heading}</title></head><body><h1>{heading}</h1>{illustration}{text}</body></html>')
            entries = "".join(chapters)
            toc.append(f'<li><a href="b{volume}c1.xhtml">Boek {volume}</a><ol>{entries}</ol></li>' if nested else entries)
        book.writestr("nav.xhtml", f'<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Inhoud</title></head><body><nav epub:type="toc"><ol>{"".join(toc)}</ol></nav></body></html>')
        book.writestr("book.opf", f"""<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">kura-{name}</dc:identifier>
<dc:title>{title}</dc:title><dc:language>af</dc:language><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata>
<manifest><item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>{"".join(items)}</manifest><spine>{"".join(spine)}</spine></package>""")


epub("boek.epub", "Langs die see", 1)
epub("bundel.epub", "Boeke en verse", 66)
pdf = canvas.Canvas(str(out / "gids.pdf"), invariant=1)
for page in range(1, 121):
    if page in (1, 11, 21):
        pdf.bookmarkPage(str(page))
        pdf.addOutlineEntry(f"Getykaart {page}", str(page))
    pdf.setFillColorRGB(.03, .25, .24)
    pdf.setFont("Times-Bold", 34)
    pdf.drawString(55, 740, f"Getykaart {page}")
    pdf.setFont("Helvetica", 14)
    pdf.drawString(55, 700, "Kura   /   Veldgids vir die kus")
    for i in range(25):
        pdf.drawString(55, 635 - i*23, f"{i:02}:00")
        pdf.rect(120, 635 - i*23, 30 + (page*31 + i*17) % 370, 9, fill=1)
    pdf.showPage()
pdf.save()

album = canvas.Canvas(str(out / "album.pdf"), pagesize=(600, 800), invariant=1)
for page in range(1, 49):
    album.drawImage(ImageReader(BytesIO(seascape(page, (1500, 2000)))), 0, 0, 600, 800)
    album.setFont("Times-Bold", 36)
    album.drawString(35, 730, f"Kusalbum   /   {page}")
    album.showPage()
album.save()

for filename, seconds in [("kort.mp3", 45), ("klank.mp3", 3600)]:
    subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-f", "lavfi", "-i",
                    f"sine=frequency=440:sample_rate=44100:duration={seconds}",
                    "-af", "volume=0.15,volume=0:enable='gt(mod(t,5),0.3)'",
                    "-b:a", "96k", str(out / filename)], check=True)

for name in ("boek.epub", "bundel.epub", "gids.pdf", "album.pdf", "kort.mp3", "klank.mp3"):
    with (out / name).open("rb") as file:
        (out / (name + ".sha256")).write_text(hashlib.file_digest(file, "sha256").hexdigest())
    print(name, (out / name).stat().st_size)

# A partial reference index over actual fragment links in the synthetic TOC.
references = {
    f"Boek {b}": {
        f"Hoofstuk {c}": {f"Vers {v}": f"b{b}c{c}.xhtml#v{v}" for v in range(1, 31)}
        for c in range(1, 4)
    } for b in range(1, 3)
}
for name, index in [("bundel.epub", {"references": references}),
                    ("kort.mp3", {"chapters": {"Eerste sein": 0, "Tweede sein": 20000}})]:
    digest = (out / (name + ".sha256")).read_text()
    (out / (name + ".json")).write_text(json.dumps(
        {"file_id": name, "version": 1, "sha256": digest, **index}))
