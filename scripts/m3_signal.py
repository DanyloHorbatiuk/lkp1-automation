#!/usr/bin/env python3
"""
Тестові сигнали «від ремзони» (М3 → М2), поки М3 не підключено.

  python3 scripts/m3_signal.py pull  --board 204 [--lat 49.8394 --lon 23.9948]
      заглушка М3 створює критичну заявку, ставить ЗНЯТО_З_ЛІНІЇ і викликає /webhook/m2/vehicle-pulled
  python3 scripts/m3_signal.py ready --board 204
      заглушка М3 закриває заявку і викликає /webhook/m2/vehicle-ready
  python3 scripts/m3_signal.py raw-pull --vehicle-id 1 [--ticket 12]
      надіслати JSON прямо у /webhook/m2/vehicle-pulled за контрактом {vehicle_id, ticket_id, lat, lon}
      (без заглушки; статус ЗНЯТО_З_ЛІНІЇ має поставити М3)

Без координат М2 бере останню позицію автобуса з positions.
"""
import argparse, json, os, re, time, urllib.request, pathlib

p = argparse.ArgumentParser()
p.add_argument('action', choices=['pull', 'ready', 'raw-pull', 'raw-ready'])
p.add_argument('--board')
p.add_argument('--vehicle-id', type=int)
p.add_argument('--lat', type=float)
p.add_argument('--lon', type=float)
p.add_argument('--ticket', type=int)
p.add_argument('--n8n', default=os.environ.get('N8N_LOCAL_URL', 'http://localhost:5678'))
a = p.parse_args()

path = {'pull': 'm2-dev/m3-pull', 'ready': 'm2-dev/m3-ready',
        'raw-pull': 'm2/vehicle-pulled', 'raw-ready': 'm2/vehicle-ready'}[a.action]
body = {'board_no': a.board} if a.board else {}
if a.vehicle_id: body['vehicle_id'] = a.vehicle_id
if a.lat is not None: body.update(lat=a.lat, lon=a.lon)
if a.ticket: body['ticket_id'] = a.ticket
t0 = time.time()
req = urllib.request.Request(a.n8n.rstrip('/') + '/webhook/' + path, data=json.dumps(body).encode(),
                             headers={'Content-Type': 'application/json'})
with urllib.request.urlopen(req, timeout=60) as r:
    print(json.dumps(json.load(r), ensure_ascii=False, indent=2))
print(f'⏱ {time.time() - t0:.2f} с від сигналу до відповіді М2')
