"""Проверка нового облака Tapo (IOT): видит ли оно лампочку в сети.

Запуск на Pi из папки power-bot:
  set -a; . ./.env; set +a; .venv/bin/python tapo-iot-probe.py

Если аккаунт попросит код подтверждения, он придёт на почту — введи его.
После входа сессия сохранится в tapo-session.json (права 600), чтобы
боту не приходилось каждый раз входить заново.
"""
import asyncio
import json
import os

from ontapo import OnTapo

HOSTS = [
    "euw1-app-server.iot.i.tplinkcloud.com",
    "aps1-app-server.iot.i.tplinkcloud.com",
]
SESSION_FILE = "tapo-session.json"
DEVICE_ID = os.environ.get("DEVICE_ID", "")


async def main() -> None:
    s = await OnTapo.login(
        os.environ["TPLINK_EMAIL"],
        os.environ["TPLINK_PASSWORD"],
        mfa=lambda: input("Код из письма: ").strip(),
    )
    async with s:
        print(f"Вход выполнен. Сервер аккаунта: {s.account_base}")
        for host in HOSTS:
            print(f"\n===== {host}")
            r = await s._client.get(f"https://{host}/v2/things", headers=s._cloud_headers())
            print("HTTP", r.status_code)
            if r.status_code != 200:
                print(r.text[:300])
                continue
            for d in r.json().get("data") or []:
                if DEVICE_ID and d.get("thingName") != DEVICE_ID:
                    continue
                safe = {k: v for k, v in d.items() if "mac" not in k.lower()}
                print(json.dumps(safe, ensure_ascii=False, indent=1))
                s.app_server = host

            if DEVICE_ID:
                try:
                    resp = await s.multi_request(DEVICE_ID, [{"method": "get_device_info", "params": {}}])
                    print("запрос к лампочке:", json.dumps(resp, ensure_ascii=False)[:400])
                except Exception as e:  # noqa: BLE001
                    print("запрос к лампочке: ошибка", type(e).__name__, str(e)[:300])

        with open(SESSION_FILE, "w") as f:
            json.dump(s.to_dict(), f)
        os.chmod(SESSION_FILE, 0o600)
        print(f"\nСессия сохранена в {SESSION_FILE}")


asyncio.run(main())
