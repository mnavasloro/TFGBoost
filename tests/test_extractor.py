import pymupdf

from app.checklist import get_checklist
from app.services.extractor import clean_pages, extract_document
from app.services.rules import run_rules
from app.services.sections import find_sections

BODY = "El sistema propuesto procesa borradores académicos y genera comentarios formativos para el estudiante."


def _pdf() -> bytes:
    """PDF de 4 páginas con cabecera repetida, números de página y una pregunta partida entre páginas."""
    doc = pymupdf.open()
    pages = [
        ["2. Estado del arte", BODY, BODY, "La pregunta que guía el capítulo es ¿qué ocurre cuando el agente"],
        ["recibe instrucciones ocultas en un documento?", BODY, BODY],
        [BODY, BODY, "Otra frase completa del capítulo."],
        [BODY, BODY, "Fin del capítulo."],
    ]
    for number, lines in enumerate(pages, start=1):
        page = doc.new_page()
        page.insert_text((72, 40), "2. Estado del arte", fontsize=9)  # cabecera (coincide con el capítulo)
        y = 90
        for line in lines:
            page.insert_text((72, y), line, fontsize=11)
            y += 20
        page.insert_text((300, 800), f"-{number}-" if number == 3 else str(number), fontsize=9)  # pie con número
    doc.set_toc([[1, "2. Estado del arte", 1]])
    return doc.tobytes()


def test_page_numbers_and_running_headers_are_removed():
    text = extract_document("tfg.pdf", _pdf()).text
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    assert not any(line in {"1", "2", "3", "4", "-3-"} for line in lines)
    assert lines.count("2. Estado del arte") == 1  # cabeceras fuera, título real conservado
    # La pregunta que cruza de página queda seguida, sin número en medio.
    question = text[text.index("¿qué ocurre"):text.index("documento?")]
    assert not any(char.isdigit() for char in question)


def test_question_split_across_pages_is_not_flagged_without_opening_mark():
    document = extract_document("tfg.pdf", _pdf())
    checklist = get_checklist()
    results, _ = run_rules(document.text, find_sections(document.text, checklist.required_sections, document.headings), checklist)
    assert "preguntas sin «¿»: 0" in results["L3"].evidence


def test_content_lines_that_look_like_numbers_inside_the_page_are_kept():
    # Un número en mitad de la página (p. ej. una celda de tabla) no es un número de página.
    pages = ["Texto inicial del capítulo.\nOtra línea.\nTercera línea.\n42\nCuarta línea.\nQuinta.\nSexta.\nSéptima.", "Más texto.\nLínea dos.\nLínea tres."]
    assert "42" in clean_pages(pages).splitlines()
