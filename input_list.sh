#!/usr/bin/env bash
# input_list.sh — снимок /proc/bus/input + таблица устройств (через циклы)
# + (2.3) лог только НОВЫХ устройств с отметкой времени
#
# Создаёт:
#   input_snapshot_YYYYMMDD_HHMMSS.log    — общий снимок (2.1 + 2.2)
#   input_new_YYYYMMDD_HHMMSS.log         — только новые устройства (2.3)
#   input_prev_devices.list               — база «что было в прошлый раз»

set -euo pipefail

LOG="input_snapshot_$(date +%Y%m%d_%H%M%S).log"
NEW_LOG="input_new_$(date +%Y%m%d_%H%M%S).log"
PREV_FILE="input_prev_devices.list"     # база для сравнения (хранит «подписи» устройств)

# --- функция печати строки таблицы, вызывается при завершении блока устройства ---
print_row() {
  # Если EVENT пуст, достанем из HANDLERS
  if [[ -z "${EVENT:-}" && "${HANDLERS:-}" =~ (event[0-9]+) ]]; then
    EVENT="${BASH_REMATCH[1]}"
  fi
  printf "%s\t%s\t%s\t%s\t%s\t%s\n" \
    "${EVENT:-"-"}" "${NAME:-"-"}" "${HANDLERS:-"-"}" "${BUS:-"-"}" "${VENDOR:-"-"}" "${PRODUCT:-"-"}"
}

# --- соберём текущие устройства в табличном виде и одновременно подписи для сравнения ---
# подпись = "BUS|VENDOR|PRODUCT|NAME|HANDLERS" (стабильнее, чем один только eventX)
collect_devices() {
  local out_table="$1" out_signatures="$2"
  : > "$out_table"
  : > "$out_signatures"

  EVENT=""; NAME=""; HANDLERS=""; BUS=""; VENDOR=""; PRODUCT=""
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ -z "$line" ]]; then
      # печатаем строку таблицы
      row=$(print_row)
      # но print_row печатает в stdout; возьмём то же самое через повтор:
      if [[ -z "$EVENT" && "$HANDLERS" =~ (event[0-9]+) ]]; then EVENT="${BASH_REMATCH[1]}"; fi
      printf "%s\t%s\t%s\t%s\t%s\t%s\n" \
        "${EVENT:-"-"}" "${NAME:-"-"}" "${HANDLERS:-"-"}" "${BUS:-"-"}" "${VENDOR:-"-"}" "${PRODUCT:-"-"}" >> "$out_table"

      # подпись
      printf '%s|%s|%s|%s|%s\n' "${BUS:--}" "${VENDOR:--}" "${PRODUCT:--}" "${NAME:--}" "${HANDLERS:--}" >> "$out_signatures"

      # сброс
      EVENT=""; NAME=""; HANDLERS=""; BUS=""; VENDOR=""; PRODUCT=""
      continue
    fi
    case "$line" in
      N:\ Name=* )
        NAME="${line#N: Name=}"
        NAME="${NAME%\"}"; NAME="${NAME#\"}"
        ;;
      H:\ Handlers=* )
        HANDLERS="${line#H: Handlers=}"
        [[ "$HANDLERS" =~ (event[0-9]+) ]] && EVENT="${BASH_REMATCH[1]}"
        ;;
      I:\ Bus=* )
        for tok in $line; do
          case "$tok" in
            Bus=*)     BUS="${tok#Bus=}" ;;
            Vendor=*)  VENDOR="${tok#Vendor=}" ;;
            Product=*) PRODUCT="${tok#Product=}" ;;
          esac
        done
        ;;
      * ) : ;;
    esac
  done < /proc/bus/input/devices

  # если файл не оканчивается пустой строкой — добавим последний блок
  if [[ -n "${NAME}${HANDLERS}${BUS}${VENDOR}${PRODUCT}${EVENT}" ]]; then
    printf "%s\t%s\t%s\t%s\t%s\t%s\n" \
      "${EVENT:-"-"}" "${NAME:-"-"}" "${HANDLERS:-"-"}" "${BUS:-"-"}" "${VENDOR:-"-"}" "${PRODUCT:-"-"}" >> "$out_table"
    printf '%s|%s|%s|%s|%s\n' "${BUS:--}" "${VENDOR:--}" "${PRODUCT:--}" "${NAME:--}" "${HANDLERS:--}" >> "$out_signatures"
  fi
}

# ---------- 2.1: снимок каталога + 2.2: таблица ----------
{
  echo "# ===== INPUT SNAPSHOT ====="
  echo "timestamp: $(date)"
  echo "hostname: $(hostname)"
  echo

  echo "# ----- ls -l /proc/bus/input -----"
  if [ -d /proc/bus/input ]; then
    ls -l /proc/bus/input
  else
    echo "[/proc/bus/input not found]"
  fi
  echo

  echo "# ----- devices summary (event, name, handlers) -----"
  if [ -r /proc/bus/input/devices ]; then
    awk '
      BEGIN{RS=""; FS="\n"}
      {
        name=""; handlers=""; event="-";
        for(i=1;i<=NF;i++){
          if($i ~ /^N:/){ sub(/^N:\s*Name=/,"",$i); gsub(/"/,"",$i); name=$i }
          if($i ~ /^H:/){ sub(/^H:\s*Handlers=/,"",$i); handlers=$i }
        }
        if(handlers ~ /event[0-9]+/){
          match(handlers,/(event[0-9]+)/,m); event=m[1]
        }
        printf "%s\t%s\t%s\n", event, (name==""?"-":name), (handlers==""?"-":handlers)
      }
    ' /proc/bus/input/devices | sort -V
  else
    echo "[/proc/bus/input/devices not readable]"
  fi

  echo
  echo "# ----- INPUT DEVICES TABLE (EVENT, NAME, HANDLERS, BUS, VENDOR, PRODUCT) -----"
  printf "EVENT\tNAME\tHANDLERS\tBUS\tVENDOR\tPRODUCT\n"

  if [ -r /proc/bus/input/devices ]; then
    TMP_TABLE="$(mktemp)"
    TMP_SIGS="$(mktemp)"
    collect_devices "$TMP_TABLE" "$TMP_SIGS"
    cat "$TMP_TABLE"
  else
    echo "-\t-\t-\t-\t-\t-"
  fi
} | tee "$LOG"

# ---------- 2.3: лог только НОВЫХ устройств ----------
if [ -r /proc/bus/input/devices ]; then
  # если не собрали выше (в аварийном сценарии) — соберём сейчас
  if [ -z "${TMP_SIGS:-}" ] || [ ! -s "$TMP_SIGS" ]; then
    TMP_TABLE="$(mktemp)"
    TMP_SIGS="$(mktemp)"
    collect_devices "$TMP_TABLE" "$TMP_SIGS"
  fi

  # предыдущая база может отсутствовать (первый запуск)
  touch "$PREV_FILE"

  # найдём новые подписи (тех, которых раньше не было)
  # используем grep -vxF -f (работает и без сортировки), затем восстановим строки из таблицы по совпадению
  NEW_SIGS=$(grep -vxF -f "$PREV_FILE" "$TMP_SIGS" || true)

  {
    echo "# ===== NEW INPUT DEVICES LOG ====="
    echo "timestamp: $(date)"
    echo "hostname: $(hostname)"
    echo

    if [[ -z "$NEW_SIGS" ]]; then
      echo "No new input devices since last run."
    else
      printf "EVENT\tNAME\tHANDLERS\tBUS\tVENDOR\tPRODUCT\n"
      # распечатаем строки таблицы, соответствующие новым подписям
      while IFS= read -r sig; do
        # sig = BUS|VENDOR|PRODUCT|NAME|HANDLERS  → найдём строку в таблице
        IFS='|' read -r b v p n h <<<"$sig"
        # фильтр по всем полям, чтобы выбрать строчку
        grep -F -e "$b" "$TMP_TABLE" | grep -F -e "$v" | grep -F -e "$p" | grep -F -e "$n" | grep -F -e "$h" | head -n 1 || true
      done <<< "$NEW_SIGS"
    fi
  } | tee "$NEW_LOG"

  # обновим базу на будущее
  cp "$TMP_SIGS" "$PREV_FILE"

  # cleanup tmp
  rm -f "${TMP_TABLE:-}" "${TMP_SIGS:-}"
fi
