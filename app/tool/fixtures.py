"""Create original offline fixtures outside the repository. Requires ffmpeg and reportlab."""
import hashlib
from pathlib import Path
import subprocess
import sys
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile

from reportlab.pdfgen import canvas

out = Path(sys.argv[1]).resolve()
if out.is_relative_to(Path(__file__).resolve().parents[2]):
    sys.exit("Choose a private directory outside the repository")
out.mkdir(parents=True, exist_ok=True)
chapters = ["Die hawe", "Die gety", "Die vuurtoring"]
with ZipFile(out / "boek.epub", "w", compression=ZIP_DEFLATED) as book:
    book.writestr("mimetype", "application/epub+zip", compress_type=ZIP_STORED)
    book.writestr("META-INF/container.xml", """<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>""")
    items, spine, toc = "", "", ""
    for i, title in enumerate(chapters, 1):
        items += f'<item id="c{i}" href="c{i}.xhtml" media-type="application/xhtml+xml"/>'
        spine += f'<itemref idref="c{i}"/>'
        toc += f'<li><a href="c{i}.xhtml">{title}</a></li>'
        text = "".join(f'<p id="v{n}">{n}. Op die kaai tel Lea die bote. Die wind trek wit strepe oor die see en die meeue draai laag oor die water.</p>' for n in range(1, 45))
        book.writestr(f"c{i}.xhtml", f'<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="af"><head><title>{title}</title></head><body><h1>{title}</h1>{text}</body></html>')
    book.writestr("nav.xhtml", f'<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Inhoud</title></head><body><nav epub:type="toc"><ol>{toc}</ol></nav></body></html>')
    book.writestr("book.opf", f"""<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">kura-lab-1</dc:identifier>
<dc:title>Langs die see</dc:title><dc:language>af</dc:language><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata>
<manifest><item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>{items}</manifest><spine>{spine}</spine></package>""")

pdf = canvas.Canvas(str(out / "gids.pdf"), invariant=1)
for page in range(1, 121):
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
subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-f", "lavfi", "-i",
                "sine=frequency=440:sample_rate=22050:duration=3600",
                "-af", "volume=0.15,volume=0:enable='gt(mod(t,5),0.3)'",
                "-b:a", "32k", str(out / "klank.mp3")], check=True)
for name in ("boek.epub", "gids.pdf", "klank.mp3"):
    with (out / name).open("rb") as file:
        (out / (name + ".sha256")).write_text(hashlib.file_digest(file, "sha256").hexdigest())
    print(name, (out / name).stat().st_size)
