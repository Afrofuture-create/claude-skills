#!/usr/bin/env python3
"""Turn a large file into small pieces Claude can read.

Usage: python3 -I prepare.py <file> [out-dir] [--dpi-width 1400] [--pages 1-20]

Writes <out-dir>/<name>/ with:
  INDEX.md          what was made, page count, where to look
  text/page-NNN.txt text of each page (PDF and office files)
  pages/page-NNN.png each page as an image, scaled to --dpi-width pixels wide
  sheets/sheet-NN.png contact sheets of 12 pages, for a quick skim
  colors.md         main colors per page or image, as hex
  chunks/part-NN.txt text files split into ~1500-line parts
"""
import argparse, os, re, shutil, subprocess, sys
from pathlib import Path

try:
    from PIL import Image
except ImportError:
    Image = None

OFFICE = {".docx", ".doc", ".pptx", ".ppt", ".xlsx", ".xls", ".odt", ".odp", ".ods", ".key", ".pages", ".rtf"}
IMAGES = {".png", ".jpg", ".jpeg", ".webp", ".tif", ".tiff", ".bmp", ".gif", ".heic"}
VIDEO = {".mp4", ".mov", ".m4v", ".webm", ".mkv", ".avi"}
TEXT = {".txt", ".md", ".csv", ".tsv", ".json", ".xml", ".html", ".log", ".srt", ".vtt"}


def run(cmd):
    return subprocess.run(cmd, check=True, capture_output=True, text=True).stdout


def page_range(spec, total):
    if not spec:
        return 1, total
    a, _, b = spec.partition("-")
    return max(1, int(a)), min(total, int(b or a))


def palette(path, n=6):
    if Image is None:
        return []
    im = Image.open(path).convert("RGB")
    im.thumbnail((200, 200))
    q = im.quantize(colors=n, method=Image.Quantize.MEDIANCUT)
    pal = q.getpalette()[: n * 3]
    counts = sorted(q.getcolors(), reverse=True)
    total = sum(c for c, _ in counts)
    kept = []  # [count, (r, g, b)], merging shades within ~24 of each other
    for c, idx in counts:
        rgb = tuple(pal[idx * 3: idx * 3 + 3])
        for k in kept:
            if sum((x - y) ** 2 for x, y in zip(rgb, k[1])) < 24 ** 2:
                k[0] += c
                break
        else:
            kept.append([c, rgb])
    return [f"#{r:02X}{g:02X}{b:02X} ({100 * c / total:.0f}%)"
            for c, (r, g, b) in sorted(kept, reverse=True) if 100 * c / total >= 2]


def contact_sheets(pages, dest, per=12, cols=4, thumb=360):
    if Image is None or not pages:
        return []
    dest.mkdir(exist_ok=True)
    made = []
    for s in range(0, len(pages), per):
        group = pages[s: s + per]
        ims = [Image.open(p).convert("RGB") for p in group]
        for im in ims:
            im.thumbnail((thumb, thumb))
        rows = (len(ims) + cols - 1) // cols
        cell_h = max(im.height for im in ims) + 24
        sheet = Image.new("RGB", (cols * (thumb + 8), rows * cell_h), "white")
        from PIL import ImageDraw
        d = ImageDraw.Draw(sheet)
        for i, (im, p) in enumerate(zip(ims, group)):
            x, y = (i % cols) * (thumb + 8), (i // cols) * cell_h
            sheet.paste(im, (x, y + 20))
            d.text((x + 4, y + 4), p.stem, fill="black")
        out = dest / f"sheet-{s // per + 1:02d}.png"
        sheet.save(out)
        made.append(out)
    return made


def do_pdf(pdf, out, width, pages_spec):
    info = run(["pdfinfo", str(pdf)])
    total = int(re.search(r"Pages:\s+(\d+)", info).group(1))
    first, last = page_range(pages_spec, total)
    (out / "text").mkdir(exist_ok=True)
    (out / "pages").mkdir(exist_ok=True)
    for p in range(first, last + 1):
        run(["pdftotext", "-layout", "-f", str(p), "-l", str(p), str(pdf), str(out / "text" / f"page-{p:03d}.txt")])
    run(["pdftoppm", "-png", "-scale-to-x", str(width), "-scale-to-y", "-1",
         "-f", str(first), "-l", str(last), str(pdf), str(out / "pages" / "page")])
    # pdftoppm pads numbers to the page count's width; normalise to 3 digits.
    for f in (out / "pages").glob("page-*.png"):
        n = int(f.stem.split("-")[1])
        f.rename(out / "pages" / f"page-{n:03d}.png")
    pngs = sorted((out / "pages").glob("page-*.png"))
    sheets = contact_sheets(pngs, out / "sheets")
    colors = [f"- {p.stem}: " + ", ".join(palette(p)) for p in pngs]
    (out / "colors.md").write_text("# Main colors per page\n\n" + "\n".join(colors) + "\n")
    words = {p.stem: len((out / "text" / f"{p.stem}.txt").read_text(errors="ignore").split()) for p in pngs}
    lines = [f"PDF, {total} pages. Prepared pages {first}-{last}.", "",
             f"- Contact sheets (12 pages each, skim first): {len(sheets)} in sheets/",
             "- Full pages: pages/page-NNN.png", "- Text per page: text/page-NNN.txt",
             "- Colors: colors.md", "", "| page | words of text |", "|---|---|"]
    lines += [f"| {k} | {v} |" for k, v in words.items()]
    if total > last or first > 1:
        lines.append(f"\nMore pages exist: rerun with --pages {last + 1}-{min(total, last + 40)}")
    return lines


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("file")
    ap.add_argument("out", nargs="?", default="./large-files/prepared")
    ap.add_argument("--dpi-width", type=int, default=1400)
    ap.add_argument("--pages", default="", help="e.g. 1-40; default all, capped at 60")
    a = ap.parse_args()

    src = Path(a.file).resolve()
    ext = src.suffix.lower()
    out = Path(a.out).resolve() / re.sub(r"[^A-Za-z0-9._-]+", "_", src.stem)
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)

    pages_spec = a.pages
    if ext == ".pdf" or ext in OFFICE:
        pdf = src
        if ext in OFFICE:
            run(["soffice", "--headless", "--convert-to", "pdf", "--outdir", str(out), str(src)])
            pdf = out / (src.stem + ".pdf")
        if not pages_spec:
            total = int(re.search(r"Pages:\s+(\d+)", run(["pdfinfo", str(pdf)])).group(1))
            pages_spec = f"1-{min(total, 60)}"
        lines = do_pdf(pdf, out, a.dpi_width, pages_spec)
    elif ext in VIDEO:
        dur = float(run(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                         "-of", "default=nw=1:nk=1", str(src)]).strip() or 0)
        step = max(1.0, dur / 24)  # about 24 frames whatever the length
        (out / "frames").mkdir()
        run(["ffmpeg", "-v", "error", "-i", str(src), "-vf", f"fps=1/{step:.3f},scale={a.dpi_width}:-2",
             str(out / "frames" / "frame-%03d.png")])
        frames = sorted((out / "frames").glob("frame-*.png"))
        for i, f in enumerate(frames):  # name frames by their time in seconds
            f.rename(out / "frames" / f"t{i * step:06.1f}s.png")
        frames = sorted((out / "frames").glob("t*.png"))
        sheets = contact_sheets(frames, out / "sheets")
        cols = [f"- {f.stem}: " + ", ".join(palette(f)) for f in frames]
        (out / "colors.md").write_text("# Main colors per frame\n\n" + "\n".join(cols) + "\n")
        lines = [f"Video, {dur:.1f} s. {len(frames)} frames, one every {step:.1f} s, in frames/ (named by time).",
                 f"- Contact sheets: {len(sheets)} in sheets/", "- Colors per frame: colors.md",
                 "- Audio is not transcribed."]
    elif ext in IMAGES and Image is not None:
        im = Image.open(src)
        im.thumbnail((a.dpi_width, a.dpi_width * 2))
        dest = out / (src.stem + ".png")
        im.convert("RGB").save(dest)
        lines = [f"Image, original {Image.open(src).size}. Scaled copy: {dest.name}",
                 "Colors: " + ", ".join(palette(dest))]
    elif ext in TEXT:
        (out / "chunks").mkdir()
        rows = src.read_text(errors="ignore").splitlines()
        for i in range(0, len(rows), 1500):
            (out / "chunks" / f"part-{i // 1500 + 1:02d}.txt").write_text("\n".join(rows[i:i + 1500]))
        lines = [f"Text, {len(rows)} lines, split into chunks/part-NN.txt (1500 lines each)."]
    else:
        sys.exit(f"Unsupported type {ext}. Supported: pdf, office files, images, text.")

    (out / "INDEX.md").write_text(f"# {src.name}\n\n" + "\n".join(lines) + "\n")
    print(out / "INDEX.md")


if __name__ == "__main__":
    main()
