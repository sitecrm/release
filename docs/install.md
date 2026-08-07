# Установка

```sh
curl -fsSL https://raw.githubusercontent.com/sitecrm/release/main/install.sh | sudo sh
```

Скрипт спрашивает две вещи:

- **Домен или публичный IP.** Подставляется определённый снаружи адрес — его
  же кабинет впишет в свой сертификат. `hostname` на VPS за NAT показывает
  что-нибудь вроде `10.0.0.5`, по которому снаружи не зайти, поэтому адрес
  спрашивается, а не угадывается молча.
- **Нужны ли демо-данные.** По умолчанию нет: кабинет начинается пустым.
  Ответите «да» — внутри будут выдуманные клиенты, задачи и счета, чтобы
  посмотреть, как всё выглядит. Решение принимается один раз, при первом
  старте.

Дальше скрипт скачивает последнюю сборку под архитектуру сервера, сверяет
контрольную сумму из `checksums.txt`, пробует запустить скачанный файл и
только потом ставит его на место. Заводит пользователя `sitecrm`, кладёт
кабинет в `/opt/sitecrm` и прописывает службу systemd.

В конце печатает адрес, логин и пароль владельца. **Пароль показывается один
раз** — при самом первом старте.

Вход в новый кабинет — логин `admin`. Не адрес почты: в первый день у кабинета
нет ни домена, ни ящика, а придуманный адрес пришлось бы менять. Свою почту
владелец вписывает потом, в «Профиле».

Ничего не спрашивать (ansible, повторная установка):

```sh
curl -fsSL .../install.sh | sudo SITECRM_HOST=crm.example.ru SITECRM_DEMO=0 sh
```

## Что оказалось на сервере

| Где | Что |
|---|---|
| `/opt/sitecrm/web` | сам кабинет, один файл |
| `/opt/sitecrm/data.db` | база: задачи, клиенты, счета, команда, настройки |
| `/opt/sitecrm/files/` | вложения к записям |
| `/opt/sitecrm/cert.pem`, `key.pem` | сертификат кабинета |
| `/etc/systemd/system/sitecrm.service` | служба |

Вся папка принадлежит пользователю `sitecrm`. Это не косметика: рядом с
бинарником лежит база, и туда же кабинет кладёт новый файл, когда обновляет
сам себя. Папка от root — обновление из кабинета не сработает.

Порты 80 и 443 младше 1024, и обычному пользователю их не занять. Юнит выдаёт
службе ровно это право строкой `AmbientCapabilities=CAP_NET_BIND_SERVICE` —
работать от root ради двух портов не нужно.

## Сертификат

Сразу после установки кабинет отвечает по https своим самоподписанным
сертификатом. Браузер про такой ругается: он подтверждает, что канал
зашифрован, но не подтверждает, что на том конце именно ваш сервер. Пароль при
этом уже не ходит открытым текстом — это разница между «плохо» и «никак».

**Настоящий сертификат** кабинет берёт сам, если положить его рядом:

```sh
sudo -u sitecrm cp fullchain.pem /opt/sitecrm/cert.pem
sudo -u sitecrm cp privkey.pem   /opt/sitecrm/key.pem
sudo systemctl restart sitecrm
```

Свой сертификат кабинет не трогает и не перевыпускает: файлы на месте —
берутся они. Пути задаются переменными `SITECRM_TLS_CERT` и `SITECRM_TLS_KEY`,
так что certbot может обновлять сертификат прямо в `/etc/letsencrypt`.
Перечитывать его на лету кабинет пока не умеет — после обновления нужен
`systemctl restart sitecrm`.

## За nginx

Если перед кабинетом уже стоит nginx, свой TLS ему не нужен: выключите его
пустой переменной и отдайте кабинет на локальный адрес.

```sh
sudo systemctl edit --full sitecrm
```

```ini
Environment=SITECRM_ADDR=127.0.0.1:5051
Environment=SITECRM_TLS_ADDR=
Environment=SITECRM_SECURE=1
```

```nginx
server {
    server_name crm.example.ru;
    client_max_body_size 30m;   # чтобы проходили вложения до 25 МБ
    location / {
        proxy_pass http://127.0.0.1:5051;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }
}
```

Сертификат — `certbot --nginx -d crm.example.ru`.

Строка `X-Forwarded-For` тоже нужна: без неё кабинет видит всех приходящими с
одного адреса и считает попытки входа общими. `SITECRM_SECURE=1` говорит, что
https теперь снаружи, и кука сессии по-прежнему не уходит по открытому каналу.

## Переменные окружения

Задаются строками `Environment=` в юните.

| Переменная | По умолчанию | Что делает |
|---|---|---|
| `SITECRM_ADDR` | `:80` | открытый порт; при включённом TLS на нём только редирект |
| `SITECRM_TLS_ADDR` | `:443` | порт https; **пустая** переменная выключает TLS |
| `SITECRM_TLS_CERT` | `./cert.pem` | файл сертификата |
| `SITECRM_TLS_KEY` | `./key.pem` | файл ключа |
| `SITECRM_HOST` | — | домен или адрес: попадает в сертификат |
| `SITECRM_DSN` | `./data.db` | файл базы |
| `SITECRM_FILES` | `./files` | папка вложений |
| `SITECRM_DEMO` | — | `1` — оставить демо-данные при первом старте |
| `SITECRM_SECURE` | — | `1` — кука сессии только по https (с TLS включается сама) |
| `SITECRM_ADMIN_PASSWORD` | — | задаёт пароль владельца при старте |

`SITECRM_ADMIN_PASSWORD` срабатывает при каждом запуске, поэтому её убирают из
юнита сразу после того, как она пригодилась.

## Забыли пароль владельца

```sh
sudo systemctl edit --full sitecrm     # добавить Environment=SITECRM_ADMIN_PASSWORD=новый
sudo systemctl restart sitecrm
# войти, сменить пароль в профиле, убрать переменную обратно
sudo systemctl edit --full sitecrm
sudo systemctl restart sitecrm
```

## Как посмотреть, что происходит

```sh
systemctl status sitecrm
journalctl -u sitecrm -f
```

## Снести

```sh
sudo systemctl disable --now sitecrm
sudo rm /etc/systemd/system/sitecrm.service
sudo systemctl daemon-reload
sudo rm -rf /opt/sitecrm          # вместе с базой и вложениями
sudo userdel sitecrm
```

Перед последними двумя строками имеет смысл забрать архив кабинета —
[как](backup.md).
