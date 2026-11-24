#!/usr/bin/env python3
"""
М4 · PDF із QR-кодами для салонів автобусів (п. 9 плану М4).

QR веде на https://t.me/<бот пасажирів>?start=bus_<борт> — бот одразу знає автобус.
Потрібно: pip install reportlab

  python3 scripts/m4_qr_pdf.py                       # усі автобуси, 6 наліпок на аркуш A4 → qr_codes.pdf
  python3 scripts/m4_qr_pdf.py --single 204          # один великий QR (для слайда/демо) → qr_204.pdf
  python3 scripts/m4_qr_pdf.py --boards 204 117      # лише вказані борти

Username бота — з .env (TG_PASSENGER_BOT_USERNAME) або --bot.
Список бортів — з бази (через docker compose) або з db/seed.sql.
"""
import argparse, os, pathlib, re, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

try:
    from reportlab.graphics import renderPDF
    from reportlab.graphics.barcode.qr import QrCodeWidget
    from reportlab.graphics.shapes import Drawing
    from reportlab.lib.pagesizes import A4
    from reportlab.lib.units import mm
    from reportlab.pdfbase import pdfmetrics
    from reportlab.pdfbase.ttfonts import TTFont
    from reportlab.pdfgen import canvas
except ImportError:
    sys.exit('Потрібна бібліотека reportlab:  pip install reportlab')

FONTS = ['/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf', '/usr/share/fonts/TTF/DejaVuSans.ttf',
         '/Library/Fonts/Arial Unicode.ttf', '/System/Library/Fonts/Supplemental/Arial.ttf',
         'C:/Windows/Fonts/arial.ttf', '/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf']
FONTS_BOLD = ['/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf', '/usr/share/fonts/TTF/DejaVuSans-Bold.ttf',
              '/System/Library/Fonts/Supplemental/Arial Bold.ttf', 'C:/Windows/Fonts/arialbd.ttf',
              '/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf']


def env(k):
    if k in os.environ:
        return os.environ[k]
    f = ROOT / '.env'
    if f.exists():
        m = re.search(rf'^{k}=([^\s#]*)', f.read_text(encoding='utf8'), re.M)
        return m.group(1).strip('\'"') if m else ''
    return ''


def register_fonts(path):
    reg = next((p for p in ([path] if path else FONTS) if p and os.path.exists(p)), None)
    if not reg:
        sys.exit('Не знайдено шрифт із кирилицею. Вкажіть --font шлях/до/шрифту.ttf')
    pdfmetrics.registerFont(TTFont('UA', reg))
    bold = next((p for p in FONTS_BOLD if os.path.exists(p)), reg)
    pdfmetrics.registerFont(TTFont('UA-Bold', bold))


def boards_from_db():
    try:
        out = subprocess.run(['docker', 'compose', 'exec', '-T', 'postgres', 'psql', '-U', env('POSTGRES_USER') or 'atp',
                              '-d', env('POSTGRES_DB') or 'atp', '-At', '-c',
                              'SELECT board_no FROM vehicles ORDER BY board_no'],
                             cwd=ROOT, capture_output=True, text=True, timeout=20)
        b = [x for x in out.stdout.split() if x]
        if b:
            return b
    except Exception:
        pass
    sql = (ROOT / 'db' / 'seed.sql').read_text(encoding='utf8')
    block = sql[sql.index('INSERT INTO vehicles'):]
    block = block[:block.index(';')]
    return re.findall(r"\(\s*'(\w+)',", block)


def qr(c, data, x, y, size):
    w = QrCodeWidget(data, barLevel='M')
    x0, y0, x1, y1 = w.getBounds()
    d = Drawing(size, size, transform=[size / (x1 - x0), 0, 0, size / (y1 - y0), 0, 0])
    d.add(w)
    renderPDF.draw(d, c, x, y)


def card(c, x, y, w, h, board, url, big=False):
    c.setStrokeColorRGB(0.75, 0.75, 0.75); c.setDash(3, 3)
    c.rect(x, y, w, h)                                    # лінія відрізу
    c.setDash()
    k = 2.2 if big else 1
    c.setFillColorRGB(0.06, 0.32, 0.62)
    c.rect(x, y + h - 16 * mm * k, w, 16 * mm * k, stroke=0, fill=1)
    c.setFillColorRGB(1, 1, 1)
    c.setFont('UA-Bold', 15 * k)
    c.drawCentredString(x + w / 2, y + h - 10.5 * mm * k, f'Автобус №{board}')
    c.setFillColorRGB(0, 0, 0)
    qs = min(w - 16 * mm, h - 46 * mm * k)
    qr(c, url, x + (w - qs) / 2, y + 22 * mm * k, qs)
    c.setFont('UA-Bold', 10.5 * k)
    c.drawCentredString(x + w / 2, y + 16 * mm * k, 'Щось не так у салоні? Забули річ?')
    c.setFont('UA', 8.5 * k)
    c.drawCentredString(x + w / 2, y + 11.5 * mm * k, 'Скануйте камерою — відкриється Telegram-бот.')
    c.drawCentredString(x + w / 2, y + 7.5 * mm * k, 'Без реєстрації: номер автобуса ми вже знаємо.')
    c.setFillColorRGB(0.45, 0.45, 0.45); c.setFont('UA', 6.5 * k)
    c.drawCentredString(x + w / 2, y + 3 * mm * k, 'ЛК «АТП №1», м. Львів')
    c.setFillColorRGB(0, 0, 0)


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--bot', default=env('TG_PASSENGER_BOT_USERNAME'))
    p.add_argument('--boards', nargs='*')
    p.add_argument('--single')
    p.add_argument('--font')
    p.add_argument('--out')
    a = p.parse_args()
    bot = (a.bot or '').lstrip('@')
    if not bot:
        sys.exit('Вкажіть username бота пасажирів: TG_PASSENGER_BOT_USERNAME у .env або --bot')
    register_fonts(a.font)
    W, H = A4
    if a.single:
        out = a.out or f'qr_{a.single}.pdf'
        c = canvas.Canvas(out, pagesize=A4)
        card(c, 15 * mm, 25 * mm, W - 30 * mm, H - 50 * mm, a.single, f'https://t.me/{bot}?start=bus_{a.single}', big=True)
        c.save(); print(f'Готово: {out}'); return
    boards = a.boards or boards_from_db()
    out = a.out or 'qr_codes.pdf'
    c = canvas.Canvas(out, pagesize=A4)
    c.setTitle('QR-коди для салонів автобусів')
    cols, rows, m = 2, 3, 10 * mm
    cw, ch = (W - 2 * m) / cols, (H - 2 * m) / rows
    for i, b in enumerate(boards):
        if i and i % (cols * rows) == 0:
            c.showPage()
        k = i % (cols * rows)
        card(c, m + (k % cols) * cw + 2 * mm, H - m - (k // cols + 1) * ch + 2 * mm, cw - 4 * mm, ch - 4 * mm,
             b, f'https://t.me/{bot}?start=bus_{b}')
    c.save()
    print(f'Готово: {out} — {len(boards)} автобусів, {-(-len(boards) // (cols * rows))} арк. A4')


if __name__ == '__main__':
    main()
