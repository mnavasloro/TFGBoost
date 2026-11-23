from __future__ import annotations

import re

from dataclasses import dataclass, field
from io import BytesIO
from pathlib import Path


class UnsupportedDocument(ValueError):
    pass


class TextExtractionError(ValueError):
    """The file was accepted but readable text could not be obtained."""
    pass


@dataclass
class ExtractedDocument:
    text: str
    # Encabezados conocidos por el estilo del documento (DOCX). Vacío si no se sabe.
    headings: list[str] = field(default_factory=list)


def _docx(content: bytes) -> ExtractedDocument:
    try:
        from docx import Document
        from docx.table import Table
        from docx.text.paragraph import Paragraph
    except ImportError as error:
        raise TextExtractionError("Falta el lector de DOCX. Instala las dependencias del proyecto con «pip install -r requirements.txt».") from error
    try:
        document = Document(BytesIO(content))
        lines, headings = [], []
        # Párrafos y tablas en orden de aparición (las tablas incluyen glosarios y resultados).
        for element in document.element.body.iterchildren():
            tag = element.tag.rsplit("}", 1)[-1]
            if tag == "p":
                paragraph = Paragraph(element, document)
                text = paragraph.text.strip()
                style = (paragraph.style.name if paragraph.style is not None else "") or ""
                if text and (style.startswith(("Heading", "Título", "Titulo")) or style == "Title"):
                    headings.append(text)
                lines.append(paragraph.text)
            elif tag == "tbl":
                for row in Table(element, document).rows:
                    cells = []
                    for cell in row.cells:
                        value = " ".join(cell.text.split())
                        if value and (not cells or cells[-1] != value):  # celdas combinadas se repiten
                            cells.append(value)
                    if cells:
                        lines.append(" | ".join(cells))
                lines.append("")
        return ExtractedDocument("\n".join(lines), headings)
    except Exception as error:
        raise TextExtractionError("No se ha podido abrir este DOCX. Comprueba que el archivo no esté dañado.") from error


EDGE_LINES = 3  # líneas al principio y al final de cada página donde buscar cabeceras y pies
# Números romanos bien formados (i, iv, xii…): no confunde palabras como «mil» o «civil».
_ROMAN = r"(?=[mdclxvi])m{0,3}(?:cm|cd|d?c{0,3})(?:xc|xl|l?x{0,3})(?:ix|iv|v?i{0,3})"
_PAGE_NUMBER = re.compile(rf"^\s*(?:(?:p[aá]g(?:ina)?|page)\.?\s*)?(?:\d{{1,4}}|{_ROMAN})(?:\s*(?:/|de|of)\s*\d{{1,4}})?\s*$", re.IGNORECASE)
_DASHED_NUMBER = re.compile(r"^\s*[-–—]\s*\d{1,4}\s*[-–—]\s*$")


def _edge_key(line: str) -> str:
    """Clave para comparar cabeceras/pies entre páginas: sin números ni mayúsculas."""
    return re.sub(r"\d+", "#", " ".join(line.lower().split()))


def clean_pages(pages: list[str], headings: list[str] | None = None) -> str:
    """Une las páginas de un PDF quitando números de página, cabeceras y pies.

    Sin esto, el número de página («8», «iv», «Página 8 de 91») o la cabecera
    repetida quedan en medio de las frases que cruzan de una página a otra y
    provocan falsos avisos (p. ej. una pregunta partida parece no tener «¿»).
    """
    page_lines = [page.splitlines() for page in pages]

    def edge_indexes(lines: list[str]) -> list[int]:
        filled = [i for i, line in enumerate(lines) if line.strip()]
        return filled[:EDGE_LINES] + [i for i in filled[-EDGE_LINES:] if i not in filled[:EDGE_LINES]]

    # Líneas de borde que se repiten en varias páginas: cabeceras o pies de página.
    counts: dict[str, int] = {}
    for lines in page_lines:
        for key in {_edge_key(lines[i]) for i in edge_indexes(lines) if not _PAGE_NUMBER.match(lines[i])}:
            counts[key] = counts.get(key, 0) + 1
    min_repeats = max(3, len(pages) // 5)
    repeated = {key for key, count in counts.items() if count >= min_repeats and len(key) > 2}
    heading_keys = {_edge_key(h) for h in headings or []}
    kept_first: set[str] = set()

    cleaned = []
    for lines in page_lines:
        drop = set()
        for i in edge_indexes(lines):
            line, key = lines[i], _edge_key(lines[i])
            if _PAGE_NUMBER.match(line) or _DASHED_NUMBER.match(line):
                drop.add(i)
            elif key in repeated:
                # El título real del capítulo coincide a veces con la cabecera: se conserva
                # su primera aparición si es un encabezado declarado por el documento.
                if key in heading_keys and key not in kept_first:
                    kept_first.add(key)
                else:
                    drop.add(i)
        cleaned.append("\n".join(line for i, line in enumerate(lines) if i not in drop))
    return "\n".join(cleaned)


def _pdf(content: bytes) -> ExtractedDocument:
    # PyMuPDF es más rápido y tolerante; pypdf queda como alternativa ligera.
    try:
        import fitz
    except ImportError:
        try:
            from pypdf import PdfReader
        except ImportError as error:
            raise TextExtractionError("Falta un lector de PDF. Instala las dependencias del proyecto con «pip install -r requirements.txt».") from error
        try:
            reader = PdfReader(BytesIO(content))
            return ExtractedDocument(clean_pages([page.extract_text() or "" for page in reader.pages]))
        except Exception as error:
            raise TextExtractionError("No se ha podido abrir este PDF. Comprueba que no esté dañado, cifrado o protegido.") from error
    try:
        with fitz.open(stream=content, filetype="pdf") as document:
            headings = [entry[1].strip() for entry in document.get_toc(simple=True) if entry[1].strip()]
            return ExtractedDocument(clean_pages([page.get_text("text") for page in document], headings), headings)
    except Exception as error:
        raise TextExtractionError("No se ha podido abrir este PDF. Comprueba que no esté dañado, cifrado o protegido.") from error


def extract_document(filename: str, content: bytes) -> ExtractedDocument:
    extension = Path(filename).suffix.lower()
    if extension == ".pdf":
        return _pdf(content)
    if extension == ".docx":
        return _docx(content)
    raise UnsupportedDocument("Solo se admiten documentos PDF y DOCX.")


def extract_text(filename: str, content: bytes) -> str:
    return extract_document(filename, content).text
