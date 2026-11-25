#!/usr/bin/env python3
"""
М2 · Симулятор руху для демо (п. 12 плану М2). Лише стандартна бібліотека Python.

Що робить: «програє» трек автобуса — надсилає позиції кожні N секунд у вебхук
n8n /webhook/m2/sim-position. Далі все як із реальною трансляцією Telegram:
позиція → positions → статус НА_ЛІНІЇ → зарахування рейсів на кінцевих → карта Grafana.

Приклади:
  # №204 їде маршрутом А-1 від кінцевої до кінцевої (трек по вулицях через ORS, якщо є ключ)
  python3 scripts/simulate.py --board 204 --route Т1

  # швидше для демо: позиція щосекунди, крок 150 м
  python3 scripts/simulate.py --board 204 --route Т1 --interval 1 --step 150

  # зупинити №204 біля Головного вокзалу (точка «поломки»), щоб далі подати сигнал ремзони
  python3 scripts/simulate.py --board 204 --route Т1 --stop-at "Зупинка 3"

  # оживити карту: усі інші автобуси, що зараз на лінії, їздять своїми маршрутами
  python3 scripts/simulate.py --fleet --interval 5

  # записати трек у файл / програти записаний трек
  python3 scripts/simulate.py --route Т1 --save-track scripts/tracks/T1.json --dry-run
  python3 scripts/simulate.py --board 204 --track scripts/tracks/T1.json

Маршрути й зупинки беруться з бази через вебхук М2 (n8n має бути запущений).
Змінні з .env (необов'язково): N8N_LOCAL_URL (за замовч. http://localhost:5678), ORS_API_KEY — трек по вулицях.
"""
import argparse, json, math, os, pathlib, random, re, sys, threading, time, urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent


def load_dotenv():
    f = ROOT / '.env'
    if not f.exists():
        return
    for line in f.read_text(encoding='utf8').splitlines():
        m = re.match(r'^\s*([A-Z0-9_]+)\s*=\s*(.*?)\s*(#.*)?$', line)
        if m and m.group(1) not in os.environ:
            os.environ[m.group(1)] = m.group(2).strip('\'"')


def load_fleet(n8n):
    """Маршрути із зупинками і автобуси на лінії — з бази через вебхук М2 (GET /webhook/m2/sim-fleet)."""
    data = get_json(n8n.rstrip('/') + '/webhook/m2/sim-fleet')
    return data.get('routes') or {}, data.get('fleet') or []


def hav(a, b):
    R = 6371000
    la1, lo1, la2, lo2 = map(math.radians, (a[0], a[1], b[0], b[1]))
    h = math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin((lo2 - lo1) / 2) ** 2
    return 2 * R * math.asin(math.sqrt(h))


def densify(points, step_m):
    """Рівномірні точки кожні step_m метрів уздовж ламаної [(lat, lon), ...]."""
    out = [points[0]]
    carry = 0.0
    for a, b in zip(points, points[1:]):
        d = hav(a, b)
        pos = step_m - carry
        while pos < d:
            t = pos / d
            out.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
            pos += step_m
        carry = d - (pos - step_m)
    if out[-1] != points[-1]:
        out.append(points[-1])
    return out


def ors_track(stops, key):
    """Трек по вулицях через OpenRouteService Directions. None, якщо не вдалося."""
    body = json.dumps({'coordinates': [[s['lon'], s['lat']] for s in stops]}).encode()
    base = os.environ.get('ORS_BASE_URL', 'https://api.openrouteservice.org')
    req = urllib.request.Request(base + '/v2/directions/driving-car/geojson', data=body,
                                 headers={'Authorization': key, 'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            coords = json.load(r)['features'][0]['geometry']['coordinates']
        return [(c[1], c[0]) for c in coords]
    except Exception as e:
        print(f'  ORS недоступний ({e}) — їдемо прямими між зупинками', file=sys.stderr)
        return None


def build_track(stops, step_m, use_ors=True):
    key = os.environ.get('ORS_API_KEY')
    raw = ors_track(stops, key) if (use_ors and key) else None
    raw = raw or [(s['lat'], s['lon']) for s in stops]
    return densify(raw, step_m)


def post(url, payload):
    req = urllib.request.Request(url, data=json.dumps(payload).encode(),
                                 headers={'Content-Type': 'application/json'})
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.read().decode()


def get_json(url):
    with urllib.request.urlopen(url, timeout=15) as r:
        return json.load(r)


def nearest_idx(track, stop):
    return min(range(len(track)), key=lambda i: hav(track[i], (stop['lat'], stop['lon'])))


def run_bus(board, track, args, loop, start_idx=0, label=''):
    url = args.n8n.rstrip('/') + '/webhook/m2/sim-position'
    i, direction = start_idx, 1
    stop_idx = None
    if args.stop_at:
        stops = ROUTES[args.route]
        st = next((s for s in stops if args.stop_at.lower() in s['name'].lower()), None)
        if not st:
            sys.exit(f'Зупинку «{args.stop_at}» не знайдено на маршруті {args.route}')
        stop_idx = nearest_idx(track, st)
    try:
        print(f'▶ №{board}{label}: {len(track)} точок, крок {args.step} м, інтервал {args.interval} с')
    except BrokenPipeError:
        pass
    while not STOP.is_set():
        lat, lon = track[i]
        jitter = (random.uniform(-4, 4) / 111000, random.uniform(-4, 4) / 72000)   # «шум» GPS ±4 м
        try:
            post(url, {'board_no': board, 'lat': round(lat + jitter[0], 6), 'lon': round(lon + jitter[1], 6)})
        except Exception as e:
            print(f'  №{board}: помилка надсилання: {e}', file=sys.stderr)
        if stop_idx is not None and i == stop_idx:
            print(f'■ №{board} зупинився біля «{args.stop_at}». Далі: сигнал ремзони (scripts/m3_signal.py pull --board {board}).')
            return
        i += direction
        if i >= len(track) or i < 0:
            if not loop:
                print(f'■ №{board}: трек завершено')
                return
            direction *= -1                     # розворот на кінцевій
            i += 2 * direction
            if args.dwell:
                STOP.wait(args.dwell)           # стоянка на кінцевій
        STOP.wait(args.interval)


def main():
    global ROUTES, STOP
    load_dotenv()
    STOP = threading.Event()
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('--board', help='бортовий номер, напр. 204')
    p.add_argument('--route', help='номер маршруту, напр. Т1 або А-1 (кирилиця; латиниця теж розпізнається)')
    p.add_argument('--fleet', action='store_true', help='рухати всі автобуси, що зараз НА_ЛІНІЇ (крім --board)')
    p.add_argument('--track', help='програти трек із JSON-файлу [[lat, lon], ...]')
    p.add_argument('--save-track', help='зберегти побудований трек у файл')
    p.add_argument('--dry-run', action='store_true', help='лише побудувати трек, нічого не надсилати')
    p.add_argument('--stop-at', help='зупинитися біля зупинки з такою назвою (частина назви)')
    p.add_argument('--loop', action='store_true', help='їздити туди-назад без кінця (для --board)')
    p.add_argument('--interval', type=float, default=float(os.environ.get('M2_SIMULATOR_INTERVAL_SEC', 10)),
                   help='секунд між позиціями (за замовч. 10)')
    p.add_argument('--step', type=float, default=80, help='метрів між позиціями (за замовч. 80 ≈ 29 км/год при 10 с)')
    p.add_argument('--dwell', type=float, default=0, help='секунд стоянки на кінцевій')
    p.add_argument('--no-ors', action='store_true', help='не звертатися до ORS (прямі між зупинками)')
    p.add_argument('--n8n', default=os.environ.get('N8N_LOCAL_URL', 'http://localhost:5678'))
    args = p.parse_args()
    ROUTES, FLEET = load_fleet(args.n8n)

    if args.route and args.route not in ROUTES:                       # латинські A/T → кириличні А/Т
        alt = args.route.upper().replace('A', 'А').replace('T', 'Т')
        args.route = alt if alt in ROUTES else args.route
    if args.route and args.route not in ROUTES:
        sys.exit(f'Маршрут {args.route} не знайдено. Є: {", ".join(ROUTES)}')

    threads = []
    if args.board:
        if args.track:
            track = [tuple(x) for x in json.loads(pathlib.Path(args.track).read_text())]
        elif args.route:
            track = build_track(ROUTES[args.route], args.step, not args.no_ors)
        else:
            sys.exit('Вкажіть --route або --track')
        if args.save_track:
            pathlib.Path(args.save_track).parent.mkdir(parents=True, exist_ok=True)
            pathlib.Path(args.save_track).write_text(json.dumps(track))
            print(f'Трек збережено: {args.save_track} ({len(track)} точок)')
        if not args.dry_run:
            threads.append(threading.Thread(target=run_bus, args=(args.board, track, args, args.loop), daemon=True))
    elif args.route and args.save_track:
        track = build_track(ROUTES[args.route], args.step, not args.no_ors)
        pathlib.Path(args.save_track).parent.mkdir(parents=True, exist_ok=True)
        pathlib.Path(args.save_track).write_text(json.dumps(track))
        print(f'Трек збережено: {args.save_track} ({len(track)} точок)')

    if args.fleet and not args.dry_run:
        tracks = {}
        for b in FLEET:
            if b['board_no'] == args.board or b['status'] != 'НА_ЛІНІЇ' or b['route_number'] not in ROUTES:
                continue
            if b['route_number'] not in tracks:
                tracks[b['route_number']] = build_track(ROUTES[b['route_number']], args.step, not args.no_ors)
            tr = tracks[b['route_number']]
            # стартуємо не на кінцевих, щоб фонові автобуси не «накручували» рейси
            start = random.randint(len(tr) // 5, len(tr) * 4 // 5)
            a2 = argparse.Namespace(**{**vars(args), 'stop_at': None})
            threads.append(threading.Thread(target=run_bus, args=(b['board_no'], tr, a2, True, start, f' ({b["route_number"]})'), daemon=True))

    if not threads:
        if not args.dry_run:
            p.print_help()
        return
    for t in threads:
        t.start()
    try:
        while any(t.is_alive() for t in threads):
            time.sleep(0.5)
    except KeyboardInterrupt:
        STOP.set()
        print('\nЗупинено.')


if __name__ == '__main__':
    main()
