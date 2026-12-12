#!/bin/bash
# =====================================================================
# itshniki-survey.sh — опрос АТС для расчёта нагрузки и стоимости работ.
# Один самодостаточный файл: его можно отдать клиенту (ссылкой или вручную).
# Только ЧИТАЕТ: ничего не меняет, не ставит, не перезапускает, не делает бэкап.
# Секреты, телефонные номера, IP-адреса, имена хостов и пользователей в отчёт не попадают.
#
# Запуск от root:   bash itshniki-survey.sh ["Название клиента"]
# Результат (два файла в /root):
#   itshniki-survey-<дата>.txt   — для чтения
#   itshniki-survey-<дата>.json  — для расчёта КП
# Клиент присылает оба файла. Скрипт можно удалить сразу после запуска.
# Срок анализа CDR (дней): SURVEY_DAYS=30 bash itshniki-survey.sh
# =====================================================================
SURVEY_VERSION="0.7.3"
DAYS=${SURVEY_DAYS:-30}
CLIENT="${1:-}"

[ "$(id -u)" -eq 0 ] || { echo "Запускать от root" >&2; exit 2; }

STAMP=$(date +%F_%H%M)
TXT=/root/itshniki-survey-$STAMP.txt
JSON=/root/itshniki-survey-$STAMP.json
JTMP=$(mktemp); trap 'rm -f "$JTMP" "$JTMP.ev"' EXIT
: > "$TXT"

# ---------- вывод ----------
say() { echo "$*" | tee -a "$TXT"; }
hdr() { say ""; say "== $* =="; }

# kv <ключ> <значение> — строка в отчёт и в JSON. Числа — числами, пустое — null.
kv() {
  local k="$1" v="$2" jv
  printf '  %-34s %s\n' "$k" "${v:--}" | tee -a "$TXT"
  if [ -z "$v" ]; then jv=null
  elif [[ "$v" =~ ^-?[0-9]+(\.[0-9]+)?$ ]]; then jv=$v
  else jv="\"$(printf '%s' "$v" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\000-\037')\""; fi
  printf '"%s":%s\n' "$k" "$jv" >> "$JTMP"
}

# ---------- доступ к MariaDB: сокет root, иначе учётка FreePBX (пароль только для подключения) ----------
DBMODE=""
if mysql -N -e "SELECT 1" >/dev/null 2>&1; then DBMODE=sock
else
  for f in /etc/freepbx.conf /etc/amportal.conf; do
    [ -r "$f" ] || continue
    U=$(grep -E "AMPDBUSER" "$f" | head -1 | sed -E "s/.*[=,] *['\"]?([^'\";)]+)['\"]?.*/\1/")
    P=$(grep -E "AMPDBPASS" "$f" | head -1 | sed -E "s/.*[=,] *['\"]?([^'\";)]*)['\"]?.*/\1/")
    H=$(grep -E "AMPDBHOST" "$f" | head -1 | sed -E "s/.*[=,] *['\"]?([^'\";)]+)['\"]?.*/\1/")
    [ -n "$U" ] || continue
    export MYSQL_PWD="$P"; DBU="$U"; DBH="${H:-localhost}"
    if mysql -N -u "$DBU" -h "$DBH" -e "SELECT 1" >/dev/null 2>&1; then DBMODE=cred; break; fi
  done
fi
dbq() { # dbq <база> <запрос>
  case "$DBMODE" in
    sock) mysql -N -B "$1" -e "$2" 2>/dev/null ;;
    cred) mysql -N -B -u "$DBU" -h "$DBH" "$1" -e "$2" 2>/dev/null ;;
    *) return 1 ;;
  esac
}
cnt() { # cnt <база> <таблица> [условие] — число строк или пусто, если таблицы нет
  local r; r=$(dbq "$1" "SELECT COUNT(*) FROM \`$2\` ${3:+WHERE $3}") || return 0
  [[ "$r" =~ ^[0-9]+$ ]] && echo "$r"
}
cnt0() { # как cnt, но если база доступна, а таблицы нет (модуль не установлен) — 0
  local r; r=$(cnt "$@"); [ -z "$r" ] && [ -n "$DBMODE" ] && r=0; echo "$r"
}
ast() { asterisk -rx "$1" 2>/dev/null; }

say "itshniki-survey $SURVEY_VERSION — $(date '+%F %T')"
[ -n "$CLIENT" ] && say "Клиент: $CLIENT"
[ -z "$DBMODE" ] && say "ВНИМАНИЕ: к базе данных подключиться не удалось — раздел «Телефония» и CDR будут пустыми."

printf '"survey_version":"%s"\n"created":"%s"\n' "$SURVEY_VERSION" "$(date '+%F %T')" >> "$JTMP"
[ -n "$CLIENT" ] && printf '"client":"%s"\n' "$(printf '%s' "$CLIENT" | sed 's/\\/\\\\/g; s/"/\\"/g')" >> "$JTMP"

# ---------- 1. Система ----------
hdr "1. Система"
OSN=$(. /etc/os-release 2>/dev/null; echo "$PRETTY_NAME")
kv os "$OSN"
kv kernel "$(uname -r)"
kv uptime_days "$(awk '{printf "%d", $1/86400}' /proc/uptime)"
kv cpu_cores "$(nproc 2>/dev/null)"
kv cpu_model "$(awk -F: '/model name/{gsub(/^ +/,"",$2); print $2; exit}' /proc/cpuinfo)"
kv ram_mb "$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)"
kv ram_available_mb "$(awk '/MemAvailable/{printf "%d", $2/1024}' /proc/meminfo)"
kv swap_mb "$(awk '/SwapTotal/{printf "%d", $2/1024}' /proc/meminfo)"
kv virtualization "$(systemd-detect-virt 2>/dev/null || echo unknown)"
kv disk_root_total_gb "$(df -BG --output=size / 2>/dev/null | tail -1 | tr -dc 0-9)"
kv disk_root_free_gb "$(df -BG --output=avail / 2>/dev/null | tail -1 | tr -dc 0-9)"
kv php_version "$(php -r 'echo PHP_VERSION;' 2>/dev/null)"
kv mariadb_version "$(mysql -V 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
kv asterisk_version "$(ast 'core show version' | awk '/^Asterisk/{print $2; exit}')"
FV=$(fwconsole -V 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9.]+' | head -1)
[ -z "$FV" ] && FV=$(dbq asterisk "SELECT version FROM modules WHERE modulename='framework'" | head -1)
kv freepbx_version "$FV"
# timedatectl show есть не везде (CentOS 7 / systemd 219) — запасные способы
TZV=$(timedatectl show -p Timezone --value 2>/dev/null)
[ -z "$TZV" ] && TZV=$(timedatectl 2>/dev/null | awk -F': *' '/Time zone|Timezone/{split($2,a," "); print a[1]; exit}')
[ -z "$TZV" ] && TZV=$(readlink /etc/localtime 2>/dev/null | sed 's|.*/zoneinfo/||')
kv timezone "$TZV"
NTPV=$(timedatectl show -p NTPSynchronized --value 2>/dev/null)
[ -z "$NTPV" ] && NTPV=$(timedatectl 2>/dev/null | awk -F': *' '/NTP synchronized|System clock synchronized/{print $2; exit}')
[ -z "$NTPV" ] && command -v chronyc >/dev/null 2>&1 && chronyc tracking 2>/dev/null | grep -q 'Leap status *: Normal' && NTPV=yes
kv ntp_synchronized "$NTPV"

# ---------- 2. Телефония ----------
hdr "2. Телефония (по настройкам FreePBX)"
kv extensions "$(cnt asterisk users)"
kv extensions_pjsip "$(cnt asterisk devices "tech='pjsip'")"
kv extensions_chan_sip "$(cnt asterisk devices "tech='sip'")"
kv extensions_iax "$(cnt asterisk devices "tech='iax2'")"
kv trunks "$(cnt asterisk trunks "disabled<>'on'")"
kv trunks_pjsip "$(cnt asterisk trunks "tech='pjsip' AND disabled<>'on'")"
kv trunks_sip "$(cnt asterisk trunks "tech='sip' AND disabled<>'on'")"
kv trunks_iax "$(cnt asterisk trunks "tech='iax2' AND disabled<>'on'")"
kv trunks_custom_dahdi "$(cnt asterisk trunks "tech IN ('custom','dahdi') AND disabled<>'on'")"
kv trunks_disabled "$(cnt0 asterisk trunks "disabled='on'")"
kv trunks_balance_module "$(cnt0 asterisk trunks "tech='custom' AND name LIKE 'BAL%' AND disabled<>'on'")"   # служебные транки модуля Trunk Balance, входят в trunks_custom_dahdi
kv inbound_routes "$(cnt asterisk incoming)"
kv outbound_routes "$(cnt asterisk outbound_routes)"
kv queues "$(dbq asterisk "SELECT COUNT(DISTINCT extension) FROM queues_config" | head -1)"
kv queue_members_max "$(dbq asterisk "SELECT COALESCE(MAX(c),0) FROM (SELECT COUNT(*) c FROM queues_details WHERE keyword='member' GROUP BY id) t" | head -1)"
kv ring_groups "$(cnt0 asterisk ringgroups)"
kv ivr "$(cnt asterisk ivr_details)"
kv time_conditions "$(cnt asterisk timeconditions)"
kv announcements "$(cnt asterisk announcement)"
kv conferences "$(cnt0 asterisk meetme)"
kv follow_me "$(cnt0 asterisk findmefollow)"
kv ami_users "$(cat /etc/asterisk/manager*.conf 2>/dev/null | grep -E '^\[' | grep -vc '^\[general\]')"
kv ami_connected_now "$(ast 'manager show connected' | grep -vE 'Username|^[0-9]+ (users|manager)|^$|No such' | wc -l)"
kv channels_now "$(ast 'core show channels count' | awk '/active channel/{print $1; exit}')"

# ---------- 3. Нагрузка по CDR ----------
hdr "3. Нагрузка по CDR (последние $DAYS дн.)"
CW="calldate >= DATE_SUB(NOW(), INTERVAL $DAYS DAY)"
kv cdr_rows_total "$(cnt asteriskcdrdb cdr)"
kv cdr_oldest "$(dbq asteriskcdrdb "SELECT DATE(MIN(calldate)) FROM cdr" | head -1)"
kv cdr_size_mb "$(dbq information_schema "SELECT ROUND((data_length+index_length)/1048576) FROM tables WHERE table_schema='asteriskcdrdb' AND table_name='cdr'" | head -1)"
# уникальные звонки (по linkedid): начало, конец, отвечен, входящий по DID, разговор, день, час
dbq asteriskcdrdb "SELECT UNIX_TIMESTAMP(MIN(calldate)), UNIX_TIMESTAMP(MIN(calldate))+MAX(duration), MAX(disposition='ANSWERED'), MAX(did<>''), MAX(billsec), DATE(MIN(calldate)), HOUR(MIN(calldate)) FROM cdr WHERE $CW GROUP BY linkedid" > "$JTMP.ev"
if [ -s "$JTMP.ev" ]; then
  R=$(awk -F'\t' -v evf="$JTMP.ev2" '
    {n++; ans+=$3; inb+=$4; if($3==1){bs+=$5; nb++}
     day[$6]++; hr[$6" "$7]++; hh[$7]++;
     print $1, 1 > evf; print $2, -1 > evf}
    END{md=0; nd=0; for(k in day){nd++; if(day[k]>md) md=day[k]}
        mh=0; for(k in hr) if(hr[k]>mh) mh=hr[k];
        ph=-1; pv=0; for(k in hh) if(hh[k]>pv){pv=hh[k]; ph=k}
        printf "%d %d %d %d %d %d %d %d\n", n, ans, inb, nd, md, mh, ph, (nb?bs/nb:0)}' "$JTMP.ev")
  read -r N ANS INB ND MD MH PH AVG <<< "$R"
  # пик одновременных звонков: события +1/-1 по времени (на равных концы раньше начал)
  CONC=$(sort -k1,1n -k2,2n "$JTMP.ev2" 2>/dev/null | awk '{c+=$2; if(c>m)m=c} END{print m+0}')
  rm -f "$JTMP.ev2"
  kv calls_total "$N"
  kv calls_answered "$ANS"
  kv calls_inbound_by_did "$INB"
  kv days_with_calls "$ND"
  kv calls_per_day_avg "$(awk -v n="$N" -v d="$ND" 'BEGIN{printf "%.1f", (d?n/d:0)}')"
  kv calls_per_day_max "$MD"
  kv calls_per_hour_max "$MH"
  kv busiest_hour_of_day "$PH"
  kv talk_seconds_avg_answered "$AVG"
  kv peak_concurrent_calls_cdr "$CONC"
elif [ -n "$DBMODE" ]; then
  # за период звонков нет — это 0, а не пропуск
  for k in calls_total calls_answered calls_inbound_by_did days_with_calls calls_per_day_max calls_per_hour_max talk_seconds_avg_answered peak_concurrent_calls_cdr; do kv $k 0; done
  kv calls_per_day_avg 0.0
  kv busiest_hour_of_day ""
else
  kv calls_total ""
fi
kv recordings_calls_in_cdr "$(dbq asteriskcdrdb "SELECT COUNT(DISTINCT linkedid) FROM cdr WHERE $CW AND recordingfile<>''" | head -1)"

# ---------- 4. Записи разговоров ----------
hdr "4. Записи разговоров"
REC=/var/spool/asterisk/monitor
[ -d "$REC" ] || REC=$(dbq asterisk "SELECT value FROM freepbx_settings WHERE keyword='ASTSPOOLDIR'" | head -1)/monitor
if [ -d "$REC" ]; then
  kv recordings_dir_size_mb "$(timeout 120 du -sm "$REC" 2>/dev/null | cut -f1)"
  kv recordings_files "$(timeout 120 find "$REC" -type f 2>/dev/null | wc -l)"
  kv recordings_free_gb "$(df -BG --output=avail "$REC" 2>/dev/null | tail -1 | tr -dc 0-9)"
  kv recordings_on_network_fs "$(findmnt -rn -T "$REC" -o FSTYPE 2>/dev/null | grep -qE '^(nfs|nfs4|cifs)' && echo yes || echo no)"
  kv recordings_formats "$(timeout 60 find "$REC" -type f 2>/dev/null | sed -E 's/.*\.//' | sort | uniq -c | sort -rn | head -4 | awk '{printf "%s%s:%s", (NR>1?" ":""), $2, $1}')"
else
  kv recordings_dir_size_mb ""
fi
kv lame_installed "$(command -v lame >/dev/null && echo yes || echo no)"

# ---------- 5. Что влияет на интеграцию ----------
hdr "5. Совместимость и соседние решения"
kv web_server "$({ systemctl is-active --quiet apache2 && echo apache2; systemctl is-active --quiet httpd && echo httpd; } 2>/dev/null | head -1)"
kv https_443_listening "$(ss -ltn 2>/dev/null | grep -q ':443 ' && echo yes || echo no)"
kv old_b24_tables "$(dbq information_schema "SELECT COUNT(*) FROM tables WHERE table_name LIKE 'b24\\_%'" | head -1)"
kv old_b24_dir "$([ -d /var/www/html/b24 ] && echo yes || echo no)"
kv fop2 "$({ [ -d /usr/local/fop2 ] || systemctl is-active fop2 >/dev/null 2>&1; } && echo yes || echo no)"
kv freepbx_modules_enabled "$(dbq asterisk "SELECT COUNT(*) FROM modules WHERE enabled=1" | head -1)"
kv freepbx_modules_list "$(dbq asterisk "SELECT GROUP_CONCAT(modulename ORDER BY modulename SEPARATOR ',') FROM modules WHERE enabled=1" | head -1 | cut -c1-1500)"
kv firewall_freepbx_active "$(iptables -S 2>/dev/null | grep -q fpbxfirewall && echo yes || echo no)"
kv direct_media_yes "$(dbq asterisk "SELECT COUNT(*) FROM pjsip WHERE keyword='direct_media' AND data='yes'" | head -1)"
kv chan_sip_in_use "$(ast 'sip show peers' | grep -qE '^[0-9]+ sip peers' && echo yes || echo no)"
kv pjsip_endpoints "$(ast 'pjsip show endpoints' | grep -c '^ *Endpoint: ')"

# ---------- Итог ----------
{ echo "{"; paste -sd, "$JTMP" | sed 's/,"/,\n"/g'; echo "}"; } > "$JSON" 2>/dev/null
chmod 600 "$TXT" "$JSON"
# проверка JSON, если есть python3 или jq
if command -v python3 >/dev/null; then python3 -I -c "import json,sys; json.load(open(sys.argv[1]))" "$JSON" 2>/dev/null || say "ВНИМАНИЕ: JSON собран с ошибкой, пришлите оба файла как есть."
fi
echo
echo "Готово. Пришлите два файла:"
echo "  $TXT"
echo "  $JSON"
echo "В них нет паролей, номеров телефонов, IP-адресов и имён хостов. Скрипт можно удалить."
