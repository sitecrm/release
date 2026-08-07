#!/bin/sh
# sitecrm — снести кабинет с сервера начисто:
#
#   curl -fsSL https://raw.githubusercontent.com/sitecrm/release/main/uninstall.sh | sudo sh
#
# Убирает службу, папку кабинета и пользователя. Вместе с папкой уходят база,
# вложения и сертификат — вернуть их потом неоткуда, поэтому скрипт сначала
# спрашивает. Архив забирается кнопкой: Настройки → Выгрузка кабинета.
#
# Вопрос идёт в /dev/tty, даже когда скрипт пришёл по трубе. Чтобы не
# спрашивал (ansible) — SITECRM_YES=1.
set -eu

user=sitecrm
unit=/etc/systemd/system/sitecrm.service

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
die() {
	printf '\033[31mОшибка:\033[0m %s\n' "$1" >&2
	exit 1
}

[ "$(id -u)" = 0 ] || die "нужны права root — запустите через sudo"

# Папку берём из юнита, а не из /opt/sitecrm: кабинет могли перенести руками
# через «systemctl edit --full».
dir=$(sed -n 's/^WorkingDirectory=//p' "$unit" 2>/dev/null || true)
[ -n "$dir" ] || dir=/opt/sitecrm

echo
say "Будет удалено безвозвратно:"
echo "    $dir — база, вложения, сертификат"
echo "    $unit"
echo "    пользователь $user"

if [ "${SITECRM_YES:-}" != 1 ]; then
	[ -e /dev/tty ] && [ -r /dev/tty ] || die "некому ответить на вопрос — задайте SITECRM_YES=1"
	printf '\nСносим? (y/n) [n]: ' >/dev/tty
	read -r reply </dev/tty || reply=""
	case "$reply" in
	[yYдД]*) ;;
	*) die "отменено — ничего не тронуто" ;;
	esac
fi

if command -v systemctl >/dev/null; then
	say "Останавливаю службу"
	systemctl disable --now sitecrm 2>/dev/null || true
	rm -f "$unit"
	systemctl daemon-reload || true
	# После disable упавшая служба остаётся в списке как failed — убираем.
	systemctl reset-failed sitecrm 2>/dev/null || true
else
	rm -f "$unit"
fi

say "Удаляю $dir"
rm -rf "$dir"

if id "$user" >/dev/null 2>&1; then
	say "Удаляю пользователя $user"
	# Без --remove: домашняя папка — это и есть $dir, её уже нет.
	userdel "$user" || true
fi

echo
say "Готово. Кабинета на сервере не осталось."
echo
echo "  Чего скрипт не трогает: свои cert.pem/key.pem вне папки кабинета,"
echo "  конфиг nginx, правила фаервола и копии из cron — если они были,"
echo "  уберите их руками."
