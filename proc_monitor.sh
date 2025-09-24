#!/usr/bin/env bash
# proc_monitor.sh — мониторинг /proc:
# - PID list
# - SYSTEM SNAPSHOT
# - PROCESS SNAPSHOT (расширенная таблица)
# - PROCESS DETAILS (по выбранным параметрам)
# - SUMMARY TABLE для 1.4: PID, Name + выбранные параметры (короткие значения)
#
# Как выбрать параметры (минимум 4 для 1.4):
#   PARAMS="cmdline,limits,status,mounts" ./proc_monitor.sh
# Допустимо больше 4 — будут добавлены лишние колонки.

set -euo pipefail

LOG="proc_monitor_$(date +%Y%m%d_%H%M%S).log"
PARAMS_CSV="${PARAMS:-cmdline,limits,status,mounts}"   # по умолчанию 4 параметра

# --- подготовка списка параметров ---
IFS=',' read -r -a WANT <<<"$PARAMS_CSV"
have_param() { local n="$1"; for p in "${WANT[@]}"; do [[ "$p" == "$n" ]] && return 0; done; return 1; }

# ===== Заголовок и системные сведения =====
{
  echo "# ===== PROC MONITOR SNAPSHOT ====="
  echo "timestamp: $(date)"
  echo "hostname: $(hostname)"
  echo "selected_params: ${PARAMS_CSV}"
  echo

  # ----- PID list -----
  echo "# ----- PID list from /proc -----"
  PIDS=$(for d in /proc/[0-9]*; do [ -d "$d" ] && basename "$d"; done | sort -n)
  echo "$PIDS"
  echo "total_pids: $(echo "$PIDS" | wc -l | tr -d ' ')"
  echo

  # ----- SYSTEM SNAPSHOT -----
  echo "# ----- SYSTEM SNAPSHOT -----"
  [ -r /proc/uptime ]  && awk '{printf "uptime_seconds: %s\nidle_seconds: %s\n",$1,$2}' /proc/uptime
  if [ -r /proc/loadavg ]; then read l1 l5 l15 running lastpid < /proc/loadavg
    echo "loadavg_1m: $l1"; echo "loadavg_5m: $l5"; echo "loadavg_15m: $l15"
    echo "tasks_running_field: $running"; echo "last_pid_seen: $lastpid"; fi
  [ -r /proc/meminfo ] && awk 'BEGIN{want["MemTotal:"];want["MemAvailable:"];want["MemFree:"];want["Buffers:"];want["Cached:"];}
     ($1 in want){gsub(":","",$1); printf "%s_kB: %s\n", tolower($1), $2}' /proc/meminfo
  [ -r /proc/cpuinfo ] && awk -F': ' '/^model name/{print "cpu_model: " $2; exit}' /proc/cpuinfo

  echo
  echo "# ----- PROCESS SNAPSHOT (tab-separated) -----"
  echo -e "pid\tppid\tuser\tstate\tthreads\trss_kB\tname\texe_name\tcmdline"
} > "$LOG"

# ===== БАЗОВАЯ ТАБЛИЦА ПРОЦЕССОВ =====
for d in /proc/[0-9]*; do
  [ -d "$d" ] || continue
  status="$d/status"; cmdline="$d/cmdline"; exe_link="$d/exe"
  pid=$(basename "$d")
  ppid=$(awk '/^PPid:/ {print $2}' "$status" 2>/dev/null || echo "")
  uid=$(awk '/^Uid:/  {print $2}' "$status" 2>/dev/null || echo "")
  user=$(getent passwd "${uid:-}" | cut -d: -f1 2>/dev/null || echo "uid${uid:-}")
  state=$(awk '/^State:/ {print $2}' "$status" 2>/dev/null || echo "")
  threads=$(awk '/^Threads:/ {print $2}' "$status" 2>/dev/null || echo "")
  rss_kB=$(awk '/^VmRSS:/   {print $2}' "$status" 2>/dev/null || echo "0")
  name=$(awk '/^Name:/      {print $2}' "$status" 2>/dev/null || echo "")
  exe_path="$(readlink -f "$exe_link" 2>/dev/null || true)"
  exe_name="[no exe or access]"; [[ -n "$exe_path" ]] && exe_name="$(basename -- "$exe_path")"
  if [ -r "$cmdline" ]; then cl=$(tr '\0' ' ' < "$cmdline"); [ -z "$cl" ] && cl="[empty cmdline]"; else cl="[no access]"; fi

  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$pid" "$ppid" "$user" "$state" "$threads" "$rss_kB" "$name" "$exe_name" "$cl" >> "$LOG" 2>/dev/null || true
done

# ===== PROCESS DETAILS (как в 1.3) =====
{
  echo; echo "# ----- PROCESS DETAILS (selected params) -----"
} >> "$LOG"

print_param_block() {
  local pid="$1" base="/proc/$1" head_lines=20 list_limit=10
  echo "## PID: $pid"
  have_param cmdline && { echo "### cmdline:"; [ -r "$base/cmdline" ] && tr '\0' ' ' < "$base/cmdline" | sed 's/ $//' | sed 's/^$/[empty cmdline]/' || echo "[no access]"; }
  have_param environ && { echo "### environ (first ${head_lines} lines):"; [ -r "$base/environ" ] && tr '\0' '\n' < "$base/environ" | head -n "$head_lines" || echo "[no access]"; }
  have_param limits  && { echo "### limits (first ${head_lines} lines):";  [ -r "$base/limits" ] && head -n "$head_lines" "$base/limits" || echo "[no access]"; }
  have_param mounts  && { echo "### mounts (first ${head_lines} lines):";  [ -r "$base/mounts" ] && head -n "$head_lines" "$base/mounts" || echo "[no access]"; }
  have_param status  && { echo "### status (key fields):"; [ -r "$base/status" ] && awk '/^(Name|State|Tgid|Pid|PPid|Uid|Gid|Threads|VmRSS|VmSize):/{print}' "$base/status" || echo "[no access]"; }
  have_param cwd     && { echo "### cwd:";  readlink -f "$base/cwd" 2>/dev/null || echo "[no access]"; }
  have_param root    && { echo "### root:"; readlink -f "$base/root" 2>/dev/null || echo "[no access]"; }
  if have_param fd; then
    echo "### fd (count + first 10):"
    if [ -d "$base/fd" ]; then
      count=$(ls -1 "$base/fd" 2>/dev/null | wc -l | tr -d ' '); echo "open_fds: $count"
      for f in $(ls -1 "$base/fd" 2>/dev/null | head -n 10); do
        echo "fd[$f] -> $(readlink -f "$base/fd/$f" 2>/dev/null || echo "[no access]")"
      done
    else echo "[no access]"; fi
  fi
  if have_param fdinfo; then
    echo "### fdinfo (first 10):"
    if [ -d "$base/fdinfo" ]; then
      for f in $(ls -1 "$base/fdinfo" 2>/dev/null | head -n 10); do
        echo "--- fdinfo/$f ---"; head -n 20 "$base/fdinfo/$f" 2>/dev/null || echo "[no access]"
      done
    else echo "[no access]"; fi
  fi
  echo
}

for pid in $PIDS; do print_param_block "$pid" >> "$LOG" 2>/dev/null || true; done

# ===== 1.4 SUMMARY TABLE: PID, Name и 4+ выбранных параметра =====
# Для каждого выбранного параметра вычисляем КОРОТКОЕ значение (1 поле).
short_value() {
  # $1=pid  $2=param
  local pid="$1" p="$2" base="/proc/$pid"
  case "$p" in
    cmdline)
      [ -r "$base/cmdline" ] && { v=$(tr '\0' ' ' < "$base/cmdline"); v=${v:-[empty cmdline]}; echo "${v:0:60}"; } || echo "[no access]"
      ;;
    environ)
      [ -r "$base/environ" ] && tr '\0' '\n' < "$base/environ" | wc -l | tr -d ' ' || echo "0"
      ;;
    limits)
      [ -r "$base/limits" ] && awk '/^Max open files/ {print $4; exit}' "$base/limits" || echo "n/a"
      ;;
    mounts)
      [ -r "$base/mounts" ] && wc -l < "$base/mounts" || echo "0"
      ;;
    status)
      [ -r "$base/status" ] && awk '/^VmRSS:/ {print $2 "kB"; exit}' "$base/status" || echo "n/a"
      ;;
    cwd)
      readlink -f "$base/cwd" 2>/dev/null | sed 's#^\(.\\{60\\}\).*#\1…#' || echo "[no access]"
      ;;
    root)
      readlink -f "$base/root" 2>/dev/null | sed 's#^\(.\\{60\\}\).*#\1…#' || echo "[no access]"
      ;;
    fd)
      [ -d "$base/fd" ] && ls -1 "$base/fd" 2>/dev/null | wc -l | tr -d ' ' || echo "0"
      ;;
    fdinfo)
      [ -d "$base/fdinfo" ] && ls -1 "$base/fdinfo" 2>/dev/null | wc -l | tr -d ' ' || echo "0"
      ;;
    *)
      echo "n/a"
      ;;
  esac
}

{
  echo "# ----- SUMMARY TABLE (PID, Name + selected params) -----"
  # Заголовок
  printf 'PID\tName'
  for p in "${WANT[@]}"; do printf '\t%s' "$p"; done
  printf '\n'
  # Строки
  for pid in $PIDS; do
    name=$(awk '/^Name:/ {print $2}' "/proc/$pid/status" 2>/dev/null || echo "")
    printf '%s\t%s' "$pid" "$name"
    for p in "${WANT[@]}"; do
      printf '\t%s' "$(short_value "$pid" "$p")"
    done
    printf '\n'
  done
} >> "$LOG"

# Показать кусок лога для скрина
{
  head -n 40 "$LOG"
  echo "..."
  echo "# Preview of SUMMARY TABLE:"
  awk 'f;/^# ----- SUMMARY TABLE/{f=1}' "$LOG" | head -n 30
  echo "..."
  echo "(full log saved to $LOG)"
} | tee /dev/stderr
# ===== 1.5 LOG ONLY NEW PROCESSES =====
NEW_LOG="proc_new_$(date +%Y%m%d_%H%M%S).log"
PREV_FILE="proc_monitor_prev_pids.list"

# собрать текущий список PID
echo "$PIDS" > current_pids.list

# если есть старый список, найти новые процессы
if [ -f "$PREV_FILE" ]; then
  NEW_PIDS=$(comm -13 <(sort "$PREV_FILE") <(sort current_pids.list))
else
  NEW_PIDS="$PIDS"
fi

{
  echo "# ===== NEW PROCESSES LOG ====="
  echo "timestamp: $(date)"
  echo "hostname: $(hostname)"
  echo

  if [ -z "$NEW_PIDS" ]; then
    echo "No new processes since last run."
  else
    printf 'PID\tName\tCmdline\n'
    for pid in $NEW_PIDS; do
      name=$(awk '/^Name:/ {print $2}' "/proc/$pid/status" 2>/dev/null || echo "")
      if [ -r "/proc/$pid/cmdline" ]; then
        cl=$(tr '\0' ' ' < "/proc/$pid/cmdline")
        [ -z "$cl" ] && cl="[empty cmdline]"
      else
        cl="[no access]"
      fi
      printf '%s\t%s\t%s\n' "$pid" "$name" "$cl"
    done
  fi
} | tee "$NEW_LOG"

# сохранить текущий список для следующего запуска
mv current_pids.list "$PREV_FILE"
