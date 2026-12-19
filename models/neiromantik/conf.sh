#!/bin/sh
# conf.sh — минимальный парсер конфига запуска (source из auto_train.sh/pipeline.sh).
#
# Формат файла: строки KEY=VALUE, комментарии с '#'; значения без кавычек
# (пробелы по краям обрезаются). Ключи (регистр важен):
#   DATA, OUT, CHUNK, CHUNKS, D, DFF, T, WD, SNAP, KEEP, NCPU,
#   CLEAN, INGEST, FORCE, PLAN
# Неизвестный ключ — ошибка (чтобы опечатка не игнорировалась молча).
# Приоритет: аргументы командной строки > конфиг > переменные окружения >
# значения по умолчанию. Реализовано в вызывающих скриптах.
#
# conf_load FILE заполняет переменные CONF_*.

conf_load() {
  _conf_file="$1"
  [ -f "$_conf_file" ] || { echo "conf: нет файла $_conf_file" >&2; exit 1; }
  while IFS= read -r _conf_line || [ -n "$_conf_line" ]; do
    _conf_line=$(printf '%s' "$_conf_line" | tr -d '\r')
    case "$_conf_line" in
      ''|'#'*) continue ;;
    esac
    case "$_conf_line" in
      *=*) ;;
      *) echo "conf: ожидается KEY=VALUE: $_conf_line" >&2; exit 1 ;;
    esac
    _conf_key=${_conf_line%%=*}
    _conf_val=${_conf_line#*=}
    _conf_key=$(printf '%s' "$_conf_key" | tr -d ' \t')
    _conf_val=$(printf '%s' "$_conf_val" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    case "$_conf_key" in
      DATA) CONF_DATA="$_conf_val" ;;
      OUT) CONF_OUT="$_conf_val" ;;
      CHUNK) CONF_CHUNK="$_conf_val" ;;
      CHUNKS) CONF_CHUNKS="$_conf_val" ;;
      D) CONF_D="$_conf_val" ;;
      DFF) CONF_DFF="$_conf_val" ;;
      T) CONF_T="$_conf_val" ;;
      WD) CONF_WD="$_conf_val" ;;
      SNAP) CONF_SNAP="$_conf_val" ;;
      KEEP) CONF_KEEP="$_conf_val" ;;
      NCPU) CONF_NCPU="$_conf_val" ;;
      CLEAN) CONF_CLEAN="$_conf_val" ;;
      INGEST) CONF_INGEST="$_conf_val" ;;
      FORCE) CONF_FORCE="$_conf_val" ;;
      PLAN) CONF_PLAN="$_conf_val" ;;
      *) echo "conf: неизвестный ключ '$_conf_key' (допустимы DATA,OUT,CHUNK,CHUNKS,D,DFF,T,WD,SNAP,KEEP,NCPU,CLEAN,INGEST,FORCE,PLAN)" >&2; exit 1 ;;
    esac
  done < "$_conf_file"
}
