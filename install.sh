#!/bin/sh
# sitecrm — установка на свой сервер одной командой:
#
#   curl -fsSL https://raw.githubusercontent.com/sitecrm/release/main/install.sh | sudo sh
#
# Ставит один файл, заводит пользователя и службу systemd. Больше в систему
# ничего не приезжает: ни базы данных, ни nginx, ни Node.js — всё это уже
# внутри бинарника или не нужно вовсе.
#
# Тот же скрипт обновляет уже поставленный кабинет: качает последний релиз и
# перезапускает службу. Обычно это делается кнопкой в «Настройках»; скрипт
# нужен, когда до кабинета не достучаться.
#
# Два вопроса — адрес и демо-данные — задаются в терминал, даже когда скрипт
# пришёл по трубе: он читает ответы из /dev/tty. Чтобы не спрашивал (ansible,
# повторная установка), задайте SITECRM_HOST и SITECRM_DEMO заранее.
set -eu

repo=sitecrm/release
user=sitecrm
dir=/opt/sitecrm
unit=/etc/systemd/system/sitecrm.service

addr="${SITECRM_ADDR:-:80}"
tls_addr="${SITECRM_TLS_ADDR-:443}"

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
die() {
	printf '\033[31mОшибка:\033[0m %s\n' "$1" >&2
	exit 1
}

[ "$(id -u)" = 0 ] || die "нужны права root — запустите через sudo"
command -v curl >/dev/null || die "нужен curl"
command -v sha256sum >/dev/null || die "нужен sha256sum"
command -v systemctl >/dev/null || die "нужен systemd: без него кабинет некому поднять после обновления"

case "$(uname -m)" in
x86_64 | amd64) arch=amd64 ;;
aarch64 | arm64) arch=arm64 ;;
*) die "архитектура $(uname -m) не поддерживается — сборки есть под amd64 и arm64" ;;
esac
asset="sitecrm-linux-$arch"

# --- как спрашивать -----------------------------------------------------
# Скрипт запускают через «curl | sh», поэтому его собственный stdin — это его
# же текст. Вопросы идут в /dev/tty; нет терминала (ansible, cron) — берутся
# умолчания, и установка проходит молча.
tty_ok=false
[ -e /dev/tty ] && [ -r /dev/tty ] && tty_ok=true

ask() { # ask «вопрос» «умолчание»
	if [ "$tty_ok" != true ]; then
		printf '%s' "$2"
		return
	fi
	printf '\n%s [%s]: ' "$1" "$2" >/dev/tty
	read -r reply </dev/tty || reply=""
	printf '%s' "${reply:-$2}"
}

ask_yes_no() { # ask_yes_no «вопрос» «y|n»
	answer=$(ask "$1 (y/n)" "$2")
	case "$answer" in
	[yYдД]*) printf 'y' ;;
	*) printf 'n' ;;
	esac
}

# --- адрес кабинета -----------------------------------------------------
# hostname -I на VPS за NAT показывает адрес вроде 10.0.0.5, по которому
# снаружи не зайти. Публичный спрашиваем снаружи; не ответили — берём то, что
# знает сама машина, и в любом случае даём поправить руками.
guess_host() {
	ip=$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)
	[ -n "$ip" ] || ip=$(hostname -I 2>/dev/null | awk '{print $1}')
	printf '%s' "${ip:-адрес-сервера}"
}

if [ -n "${SITECRM_HOST:-}" ]; then
	host="$SITECRM_HOST"
else
	say "Определяю адрес сервера"
	host=$(ask "Домен или публичный IP кабинета" "$(guess_host)")
fi

# --- демо-данные --------------------------------------------------------
if [ -n "${SITECRM_DEMO:-}" ]; then
	demo="$SITECRM_DEMO"
elif [ "$(ask_yes_no 'Заполнить кабинет демо-данными для знакомства?' n)" = y ]; then
	demo=1
else
	demo=0
fi

# --- закачка ------------------------------------------------------------
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# «latest/download» всегда ведёт на последний релиз — разбирать JSON, чтобы
# узнать номер версии, не приходится.
base="https://github.com/$repo/releases/latest/download"

echo
say "Скачиваю $asset"
# --progress-bar вместо тишины: файл весит десяток мегабайт, и на медленном
# канале молчащий скрипт неотличим от зависшего.
curl -fL --progress-bar -o "$tmp/$asset" "$base/$asset" || die "не скачать бинарник"
curl -fsSL -o "$tmp/checksums.txt" "$base/checksums.txt" || die "не скачать checksums.txt"

say "Проверяю контрольную сумму"
grep "  $asset\$" "$tmp/checksums.txt" >"$tmp/want.txt" || die "в checksums.txt нет строки про $asset"
(cd "$tmp" && sha256sum -c --status want.txt) || die "сумма не сошлась — файл приехал битым"

# Пробный запуск ловит то, чего сумма не поймает: не ту архитектуру и слишком
# старое ядро. Лучше узнать сейчас, чем на месте работающего кабинета.
chmod +x "$tmp/$asset"
version=$("$tmp/$asset" -version) || die "скачанный файл не запускается на этой машине"
say "Версия $version"

# --- установка ----------------------------------------------------------
if ! id "$user" >/dev/null 2>&1; then
	say "Завожу пользователя $user"
	useradd --system --home-dir "$dir" --create-home "$user" || die "не завести пользователя $user"
fi
mkdir -p "$dir"

if systemctl is-active --quiet sitecrm; then
	say "Останавливаю работающий кабинет"
	systemctl stop sitecrm
fi

say "Кладу кабинет в $dir"
install -m 0755 "$tmp/$asset" "$dir/web"

# Папка целиком принадлежит службе, а не root: рядом с бинарником лежат база,
# вложения и сертификат, и туда же кабинет кладёт новый файл, когда обновляет
# сам себя.
chown -R "$user:$user" "$dir"

say "Прописываю службу systemd"
cat >"$unit" <<EOF
[Unit]
Description=sitecrm
After=network.target

[Service]
User=$user
WorkingDirectory=$dir
ExecStart=$dir/web
Environment=SITECRM_ADDR=$addr
Environment=SITECRM_TLS_ADDR=$tls_addr
Environment=SITECRM_HOST=$host
Environment=SITECRM_DEMO=$demo

# Порты 80 и 443 младше 1024, и занять их обычному пользователю нельзя.
# Эта строка выдаёт право ровно на это — работать от root ради двух портов
# не нужно.
AmbientCapabilities=CAP_NET_BIND_SERVICE

# Кабинет умеет обновлять сам себя: подменив бинарник, он выходит, а поднять
# его обратно — забота systemd. Без Restart=always кнопка «Обновить» в
# настройках выключится: возвращаться кабинету будет некуда.
Restart=always
RestartSec=1

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --quiet --now sitecrm

say "Жду, пока кабинет поднимется"
i=0
while [ "$i" -lt 30 ]; do
	systemctl is-active --quiet sitecrm && break
	i=$((i + 1))
	sleep 1
done
if ! systemctl is-active --quiet sitecrm; then
	journalctl -u sitecrm -n 30 --no-pager || true
	die "кабинет не поднялся — что случилось, видно в логе выше"
fi

# Пароль владельца печатается в лог один раз, при самом первом старте.
# systemd считает службу активной сразу после запуска процесса, а тому ещё
# накатывать миграции — пауза, иначе читать в логе нечего.
sleep 2
log=$(journalctl -u sitecrm --no-pager -o cat 2>/dev/null || true)
login=$(printf '%s\n' "$log" | sed -n 's/.*выдан пароль владельца.*email=\([^ ]*\).*/\1/p' | tail -1)
pass=$(printf '%s\n' "$log" | sed -n 's/.*выдан пароль владельца.*password=\([^ ]*\).*/\1/p' | tail -1)

if [ -n "$tls_addr" ]; then
	scheme=https
	port=${tls_addr##*:}
	[ "$port" = 443 ] && port=""
else
	scheme=http
	port=${addr##*:}
	[ "$port" = 80 ] && port=""
fi
[ -z "$port" ] || port=":$port"

echo
say "Готово. Кабинет $version работает."
echo
echo "    Адрес:  $scheme://$host$port"
if [ -n "$pass" ]; then
	echo "    Логин:  $login"
	echo "    Пароль: $pass"
	echo
	echo "    Пароль показан один раз — смените его после входа."
else
	echo "    Вход прежний: пароль владельца выдавался при первой установке."
fi
echo
if [ -n "$tls_addr" ]; then
	echo "  Сертификат самоподписанный, поэтому браузер в первый раз ругнётся —"
	echo "  это ожидаемо. Пароль при этом уже не ходит открытым текстом."
	echo "  Настоящий сертификат: положите свои cert.pem и key.pem в $dir"
	echo "  либо поставьте кабинет за nginx — https://github.com/$repo/blob/main/docs/install.md"
fi
echo
echo "  Дальше обновляться можно кнопкой: Настройки → Обновления."
