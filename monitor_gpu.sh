#!/system/bin/sh
# wait up to ~120s for a GPU fault / hang marker, then report
i=0
while [ $i -lt 24 ]; do
  n=$(dmesg | grep -aciE 'gpu page fault|hang detected')
  if [ "$n" -gt 0 ] || [ -e /data/local/tmp/darwin/arcturus-hangs ]; then
    echo "EVENT at iter $i"
    break
  fi
  sleep 5
  i=$((i+1))
done
echo "ITER=$i"
echo ===DMESG
dmesg | grep -aiE 'kgsl|gpu page fault|gpu hang|hang detected|iommu|fault' | grep -av 'type=1400' | tail -40
echo ===DROPS
grep -acE 'dropped, the frame|the context is gone|Resource deadlock|not entered' /data/local/tmp/darwin/console.log
grep -aE 'dropped, the frame|the context is gone|Resource deadlock|not entered|hang' /data/local/tmp/darwin/console.log | tail -20
echo ===SUBS
grep -ac 'DarwinGPU: submission' /data/local/tmp/darwin/console.log
echo ===MARK
ls -la /data/local/tmp/darwin/arcturus-* 2>/dev/null
echo ===TAIL
tail -5 /data/local/tmp/darwin/console.log
echo ===PROC
ps -A -o PID,STAT,NAME | grep -E 'darwin-(launcher|gpud|camerad)'
