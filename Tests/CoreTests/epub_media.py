"""Static reading fallback for enhanced EPUBs. Fixtures contain no executable media."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from zipfile import ZipFile

from djvu_smoke import pixels
from format_smoke import epub, png


def test(cove, root):
    book, out = root / "enhanced.epub", root / "page.png"

    def make(body, attrs="", items="", first="a", protected=None):
        epub(book, body, None)
        with ZipFile(book) as src:
            files = {name: src.read(name) for name in src.namelist()}
        opf = files["book.opf"].decode().replace('id="a"', f'id="a" {attrs}')
        opf = opf.replace("</manifest>", items + "</manifest>")
        files["book.opf"] = opf.replace('idref="a"', f'idref="{first}"')
        files["panel 1.png"] = png(200)
        if 'media-overlay="sync"' in attrs:
            files["voice.smil"] = """<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0">
             <body><seq><par><text src="a.xhtml#speech"/>
             <audio src="voice.mp3" clipBegin="0s" clipEnd="2s"/></par></seq></body></smil>"""
        if protected:
            # A declaration alone exercises the archive's existing exclusion path.
            files["META-INF/encryption.xml"] = f"""<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
              xmlns:e="http://www.w3.org/2001/04/xmlenc#"><e:EncryptedData><e:CipherData>
              <e:CipherReference URI="{protected}"/></e:CipherData></e:EncryptedData></encryption>"""
        with ZipFile(book, "w") as dst:
            for name, data in files.items():
                dst.writestr(name, data)

    def run(flag, *args, success=True):
        proc = subprocess.run([cove, "--core-" + flag, book, *args], capture_output=True,
                              text=True, timeout=15)
        assert proc.returncode == (0 if success else 1), (proc.stdout, proc.stderr)
        return proc.stdout if success else proc.stderr

    def found(text):
        assert "found 1 match(es)" in run("search-test", text), text

    def absent(text):
        assert "no matches" in run("search-test", text, success=False), text

    make('''<video poster="panel%201.png" controls="controls"><source src="clip.mp4"/>
          <p id="speech">PosterTranscript</p></video><audio id="recording"><source src="voice.mp3"/><track src="labels.vtt"/></audio>
          <script style="display:block">LeakedScript</script><noscript>StaticOnly <a href="#recording">Recording</a></noscript>''',
         'properties="scripted" media-overlay="sync"',
         '''<item id="sync" href="voice.smil" media-type="application/smil+xml"/>
            <item id="voice" href="voice.mp3" media-type="audio/mpeg"/>
            <item id="clip" href="clip.mp4" media-type="video/mp4"/>''')
    notice = run("smoke-test")
    for part in ("Static EPUB", "playback", "narration", "Scripts"):
        assert part in notice, notice
    run("render-test", out)
    # Count the poster fill only. Blue hyperlink glyphs must not affect its height.
    spans = [row.count(b"\xff\x80\x40") for row in pixels(out)]
    width, height = max(spans), sum(n > 0 for n in spans)
    assert width >= 140 and abs(width - 2 * height) < 4
    for text in ("PosterTranscript", "Audio unavailable", "StaticOnly", "海湾终章"):
        found(text)
    absent("LeakedScript")
    absent("clipBegin")
    links = json.loads(run("links-json"))
    assert len(links) == 1 and links[0]["positioned"] and links[0]["page"] == 0, links
    run("selection-test", "PosterTranscript")

    make('''<audio controls="controls"><p>AuthorTranscript</p></audio>
            <video poster="missing.png" aria-label="Interview"/>
            <audio style="display:none" title="HiddenMedia"/>''')
    for text in ("AuthorTranscript", "Interview", "Video unavailable"):
        found(text)
    absent("HiddenMedia")
    absent("Audio unavailable")

    make('<div id="app"/><script src="chapter.js"/>', 'properties="scripted"')
    found("no static content")
    found("海湾终章")

    for target in ("a", "movie", "missing"):
        make("<p>StaticChapter</p>", first="movie", items=f'''
             <item id="movie" href="movie.mp4" media-type="video/mp4" fallback="sound"/>
             <item id="sound" href="sound.mp3" media-type="audio/mpeg" fallback="{target}"/>''')
        assert "2 page(s)" in run("smoke-test")
        found("StaticChapter" if target == "a" else "no supported static alternative")
        found("海湾终章")

    make("<p>OriginalChapter</p>", protected="a.xhtml")
    assert "protected" in run("smoke-test")
    found("protected chapter")
    absent("OriginalChapter")
    found("海湾终章")
    make("<p>OriginalChapter</p>", protected="fonts/unused.otf")
    assert "Static EPUB" not in run("smoke-test")
    found("OriginalChapter")
    make("<p>OriginalChapter</p>", protected="book.opf")
    assert "protected EPUB package" in run("smoke-test", success=False)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        test(sys.argv[1], Path(tmp))
    print("EPUB static media, narration, script and protected chapter checks passed")
