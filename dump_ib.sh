#!/system/bin/sh
# Capture faulting IB bytes via /proc/<pid>/map_files (works where /proc/pid/mem fails).
LOG=/data/local/tmp/darwin
PID=$(pidof darwin-gpud)
TMP=$LOG/.ibtmp
echo "pid=$PID"
rm -f "$LOG"/ib_*.bin "$LOG"/ib_capture.txt "$TMP"
dmesg | grep -a "gpu fault ctx" | tail -3 > "$LOG/fault_ctx_lines.txt"
cat "$LOG/fault_ctx_lines.txt"
n=0
while IFS= read -r line; do
  ibhex=$(echo "$line" | sed -nE 's/.*ib1 0*([0-9A-Fa-f]+)\/([0-9A-Fa-f]+).*/\1/p')
  lenhex=$(echo "$line" | sed -nE 's/.*ib1 0*([0-9A-Fa-f]+)\/([0-9A-Fa-f]+).*/\2/p')
  [ -z "$ibhex" ] && continue
  IB=$((0x$ibhex)); LEN=$((0x$lenhex)); END=$((IB + LEN * 4 + 16))
  out="$LOG/ib_${n}_${ibhex}.bin"
  : > "$out"
  echo "=== fault $n ib=0x$ibhex len=$LEN bytes=$((LEN * 4)) end=0x$(printf '%x' "$END")" >> "$LOG/ib_capture.txt"
  while read -r range perms off rest; do
    case "$range" in *-*) ;; *) continue ;; esac
    s=${range%-*}; e=${range#*-}
    s=$((0x$s)); e=$((0x$e))
    if [ $((e > IB && s < END)) -eq 1 ]; then
      a=$IB; [ $((s > a)) -eq 1 ] && a=$s
      b=$END; [ $((e < b)) -eq 1 ] && b=$e
      skip=$((0x$off + a - s)); cnt=$((b - a))
      sp=$((skip / 4096)); sr=$((skip % 4096)); pages=$(((sr + cnt + 4095) / 4096))
      path=$(readlink "/proc/$PID/map_files/$range" 2>/dev/null)
      if dd if="/proc/$PID/map_files/$range" bs=4096 skip=$sp count=$pages of="$TMP" 2>/dev/null && [ -s "$TMP" ]; then
        tail -c +$((sr + 1)) "$TMP" | head -c "$cnt" >> "$out"
        echo "  OK $range $perms off=$off read_from=0x$(printf '%x' "$a") bytes=$cnt path=$path" >> "$LOG/ib_capture.txt"
      else
        echo "  FAILED $range $perms off=$off read_from=0x$(printf '%x' "$a") bytes=$cnt path=$path" >> "$LOG/ib_capture.txt"
      fi
    fi
  done < /proc/$PID/maps
  echo "bytes=$(stat -c %s "$out" 2>/dev/null) expected=$((LEN * 4)) out=$out" >> "$LOG/ib_capture.txt"
  n=$((n + 1))
done < "$LOG/fault_ctx_lines.txt"
rm -f "$TMP"
cat "$LOG/ib_capture.txt"
ls -la "$LOG"/ib_*.bin 2>/dev/null
