#!/usr/bin/env bash
set -euo pipefail
ORIG="$HOME/hackios-inspect.img"
OUT="$HOME/hackios-surya-fix4.img"
OUTGZ_LOCAL="$HOME/hackios-surya-fix4.img.gz"
OUTGZ="/mnt/c/Users/2012h/.gemini/antigravity/scratch/surya-android-kernel-research/hackios-surya-fix4.img.gz"
OLDGZ="/mnt/c/Users/2012h/.gemini/antigravity/scratch/surya-android-kernel-research/hackios-surya-fix3.img.gz"
VENDOR_FSTAB="/mnt/c/Users/2012h/.gemini/antigravity/scratch/surya-android-kernel-research/vendor_fstab.default"
AVB="python3 $HOME/tools/avbtool.py"
WORK="$HOME/gsi_surya_fix4"
rm -rf "$WORK" "$OUT" "$OUTGZ_LOCAL"
mkdir -p "$WORK"

echo "=== 1. Check original image AVB info ==="
$AVB info_image --image "$ORIG" > "$WORK/avbinfo.txt"
mapfile -t PROPS < <(sed -n "s/^ *Prop: \(com\.android\.build\.system\.[a-z_]*\) -> '\(.*\)'$/--prop\n\1:\2/p" "$WORK/avbinfo.txt")

echo "=== 2. Copy original untouched HackiOS GSI and strip AVB footer ==="
cp --reflink=auto "$ORIG" "$OUT"
$AVB erase_footer --image "$OUT"

echo "=== 3. Extract files to patch ==="
debugfs -R "dump /system/lib64/libprocessgroup_setup.so $WORK/libprocessgroup_setup.so" "$OUT" >/dev/null 2>&1
debugfs -R "cat /system/etc/init/hw/init.rc" "$OUT" > "$WORK/init.rc" 2>/dev/null
debugfs -R "cat /system/etc/init/darwin.rc" "$OUT" > "$WORK/darwin.rc" 2>/dev/null
debugfs -R "cat /system/etc/selinux/plat_sepolicy.cil" "$OUT" > "$WORK/plat_sepolicy.cil" 2>/dev/null
debugfs -R "cat /system/etc/selinux/plat_file_contexts" "$OUT" > "$WORK/plat_file_contexts" 2>/dev/null

# Fix 1: Neutralize memory_recursiveprot (Linux 5.7+ option rejected with EINVAL on Linux 4.14)
python3 - "$WORK/libprocessgroup_setup.so" <<'PY'
import sys
p = sys.argv[1]
b = bytearray(open(p, 'rb').read())
target = b'memory_recursiveprot\x00'
off = b.find(target)
assert off == 0x1d4e and b.count(b'memory_recursiveprot') == 1, f"unexpected off={hex(off)}"
b[off] = 0x00
open(p, 'wb').write(b)
print("Fix 1 OK: libprocessgroup_setup.so memory_recursiveprot -> empty string")
PY

# Fix 2: Build /system/etc/fstab.surya (plain unencrypted f2fs for DSU userdata_gsi; PixelOS partitions untouched)
python3 - "$VENDOR_FSTAB" "$WORK/fstab.surya" <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
lines = open(src, 'r', newline='').read().replace('\r\n', '\n').splitlines(True)
out = []
replaced = 0
for line in lines:
    if '\t/data' in line or ' /data ' in line:
        if line.lstrip().startswith('#'):
            out.append(line)
            continue
        assert 'wrappedkey_v0' in line and 'metadata_encryption=' in line, f"unexpected /data line: {line!r}"
        new_line = (
            "/dev/block/bootdevice/by-name/userdata                  "
            "/data                     f2fs    "
            "noatime,nosuid,nodev,discard,reserve_root=32768,resgid=1065,fsync_mode=nobarrier    "
            "latemount,wait,check,formattable,quota,reservedsize=128M\n"
        )
        out.append(new_line)
        replaced += 1
    else:
        out.append(line)
assert replaced == 1, f"expected 1 /data line replaced, got {replaced}"
open(dst, 'w', newline='\n').write(''.join(out))
print("Fix 2 OK: generated fstab.surya (replaced 1 /data line)")
PY

# Fix 3: Patch init.rc:
#   - bind-mount /system/etc/fstab.surya over /vendor/etc/fstab.default in on early-fs before start vold
#   - mkdir /metadata/darwin 0755 root root before start darwin-kmsg
python3 - "$WORK/init.rc" <<'PY'
import sys
p = sys.argv[1]
txt = open(p).read()
old_kmsg = "    start darwin-kmsg\n    exec_start apexd-bootstrap"
new_kmsg = "    mkdir /metadata/darwin 0755 root root\n    start darwin-kmsg\n    exec_start apexd-bootstrap"
assert old_kmsg in txt, "darwin-kmsg block not found"
txt = txt.replace(old_kmsg, new_kmsg, 1)

old_efs = "on early-fs\n    # Once metadata has been mounted, we'll need vold to deal with userdata checkpointing\n    start vold"
new_efs = (
    "on early-fs\n"
    "    # surya fix3: override /vendor/etc/fstab.default in RAM for DSU userdata_gsi (avoid wrappedkey_v0 exportKey -17)\n"
    "    mount none /system/etc/fstab.surya /vendor/etc/fstab.default bind\n"
    "    # Once metadata has been mounted, we'll need vold to deal with userdata checkpointing\n"
    "    start vold"
)
assert old_efs in txt, "early-fs block not found"
txt = txt.replace(old_efs, new_efs, 1)
open(p, 'w').write(txt)
print("Fix 3a OK: init.rc mkdir /metadata/darwin + bind fstab.surya in on early-fs")
PY

# Fix 3b (surya fix4): DO NOT pass -s to darwin-klog!
# On surya's NT36672C TDDI panel, darwin-klog taking & releasing /dev/dri/card0 resets DSI_0
# after nvt_update_firmware ran at 5.6s, wiping touch SRAM and leaving nvt_ts stuck at buf[1]=0x00 / IRQ 0.
python3 - "$WORK/darwin.rc" <<'PY'
import sys
p = sys.argv[1]
txt = open(p).read()
old = "service darwin-kmsg /system/bin/darwin-klog -f /metadata/darwin/boot.log"
new = "service darwin-kmsg /system/bin/darwin-klog -p -m /data/local/tmp/darwin/boot.log -f /metadata/darwin/boot.log"
assert old in txt
open(p, 'w').write(txt.replace(old, new, 1))
print("Fix 3b OK: darwin.rc darwin-klog -p -m ... -f ... (NO -s DRM panel grab!)")
PY

# Fix 4: Add /dev/ion -> u:object_r:ion_device:s0 to plat_file_contexts
if ! grep -q '^/dev/ion[[:space:]]' "$WORK/plat_file_contexts"; then
    printf '\n/dev/ion\t\tu:object_r:ion_device:s0\n' >> "$WORK/plat_file_contexts"
    echo "Fix 4 OK: added /dev/ion u:object_r:ion_device:s0 to plat_file_contexts"
fi

# Fix 5: SELinux policy rules (proven fix2/fix3 rules; secilc.aosp -N rc=0)
cat >> "$WORK/plat_sepolicy.cil" <<'CIL'
; surya fix: darwin-klog and darwin-standin are labeled u:object_r:system_file:s0
(roletype r darwin)
(allow init system_file (file (read getattr map execute open)))
; surya fix: legacy /dev/ion HAL access (PixelOS keeps these in system_ext_sepolicy.cil)
(allow hal_keymaster ion_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
(allow hal_gatekeeper ion_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
(allow gatekeeperd ion_device (chr_file (ioctl read getattr lock map open watch watch_reads)))
(allow hal_audio ion_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
(allow hal_camera ion_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
(allow hal_graphics_allocator ion_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
(allow hal_graphics_composer ion_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
(allow hal_codec2_server ion_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
(allow hal_codec2_client ion_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
(allow hal_neuralnetworks_server ion_device (chr_file (ioctl read getattr lock map open watch watch_reads)))
(allow cameraserver ion_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
(allow adbd ion_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
(allow tee ion_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
; surya fix3: allow bind-mounting /system/etc/fstab.surya over /vendor/etc/fstab.default
(allow init vendor_configs_file (file (mounton)))
(allow vold system_file (file (read open)))
(allow ueventd system_file (file (read open getattr)))
(allow vendor_init system_file (file (read open getattr)))
(allow vold self (capability (setgid setuid)))
CIL
echo "Fix 5 OK: patched plat_sepolicy.cil"

printf 'u:object_r:system_lib_file:s0\0' > "$WORK/label.lib"
printf 'u:object_r:system_file:s0\0' > "$WORK/label.system"
printf 'u:object_r:sepolicy_file:s0\0' > "$WORK/label.sepolicy"
printf 'u:object_r:file_contexts_file:s0\0' > "$WORK/label.fc"

test "$(stat -c %s "$WORK/label.lib")" -eq 30
test "$(stat -c %s "$WORK/label.system")" -eq 26
test "$(stat -c %s "$WORK/label.sepolicy")" -eq 28
test "$(stat -c %s "$WORK/label.fc")" -eq 33

cat > "$WORK/cmds" <<EOF
rm /system/lib64/libprocessgroup_setup.so
write $WORK/libprocessgroup_setup.so /system/lib64/libprocessgroup_setup.so
sif /system/lib64/libprocessgroup_setup.so mode 0100644
sif /system/lib64/libprocessgroup_setup.so uid 0
sif /system/lib64/libprocessgroup_setup.so gid 0
ea_set -f $WORK/label.lib /system/lib64/libprocessgroup_setup.so security.selinux
rm /system/etc/fstab.surya
write $WORK/fstab.surya /system/etc/fstab.surya
sif /system/etc/fstab.surya mode 0100644
sif /system/etc/fstab.surya uid 0
sif /system/etc/fstab.surya gid 0
ea_set -f $WORK/label.system /system/etc/fstab.surya security.selinux
rm /system/etc/init/hw/init.rc
write $WORK/init.rc /system/etc/init/hw/init.rc
sif /system/etc/init/hw/init.rc mode 0100644
sif /system/etc/init/hw/init.rc uid 0
sif /system/etc/init/hw/init.rc gid 0
ea_set -f $WORK/label.system /system/etc/init/hw/init.rc security.selinux
rm /system/etc/init/darwin.rc
write $WORK/darwin.rc /system/etc/init/darwin.rc
sif /system/etc/init/darwin.rc mode 0100644
sif /system/etc/init/darwin.rc uid 0
sif /system/etc/init/darwin.rc gid 0
ea_set -f $WORK/label.system /system/etc/init/darwin.rc security.selinux
rm /system/etc/selinux/plat_sepolicy.cil
write $WORK/plat_sepolicy.cil /system/etc/selinux/plat_sepolicy.cil
sif /system/etc/selinux/plat_sepolicy.cil mode 0100644
sif /system/etc/selinux/plat_sepolicy.cil uid 0
sif /system/etc/selinux/plat_sepolicy.cil gid 0
ea_set -f $WORK/label.sepolicy /system/etc/selinux/plat_sepolicy.cil security.selinux
rm /system/etc/selinux/plat_file_contexts
write $WORK/plat_file_contexts /system/etc/selinux/plat_file_contexts
sif /system/etc/selinux/plat_file_contexts mode 0100644
sif /system/etc/selinux/plat_file_contexts uid 0
sif /system/etc/selinux/plat_file_contexts gid 0
ea_set -f $WORK/label.fc /system/etc/selinux/plat_file_contexts security.selinux
EOF

echo "=== 4. Write patched files with debugfs ==="
export E2FSPROGS_FAKE_TIME=1230768000 E2FSCK_TIME=1230768000
debugfs -w -f "$WORK/cmds" "$OUT" > "$WORK/debugfs.log" 2>&1
if grep -iE 'error|cannot|not found|no free' "$WORK/debugfs.log" | grep -v '^rm: File not found' | grep -q .; then
    cat "$WORK/debugfs.log"
    exit 1
fi

echo "=== 5. Verify readback and xattrs ==="
for f in /system/lib64/libprocessgroup_setup.so /system/etc/fstab.surya /system/etc/init/hw/init.rc /system/etc/init/darwin.rc /system/etc/selinux/plat_sepolicy.cil /system/etc/selinux/plat_file_contexts; do
    echo "--- $f ---"
    debugfs -R "ea_get $f security.selinux" "$OUT" 2>/dev/null | tr -d '\r'
done
debugfs -R "cat /system/etc/init/darwin.rc" "$OUT" 2>/dev/null | grep "darwin-klog"

echo "=== 6. e2fsck -fn ==="
e2fsck -fn "$OUT"

echo "=== 7. Sign AVB hashtree footer ==="
KEY="$WORK/avb.pem"
openssl genrsa -out "$KEY" 4096 2>/dev/null
SALT=$(openssl rsa -in "$KEY" -pubout 2>/dev/null | sha256sum | cut -d' ' -f1)
$AVB add_hashtree_footer --image "$OUT" --partition_name system --hash_algorithm sha256 \
    --algorithm SHA256_RSA4096 --key "$KEY" --salt "$SALT" --do_not_generate_fec "${PROPS[@]}"

SZ=$(stat -c %s "$OUT")
echo "EXACT_UNCOMPRESSED_SIZE=$SZ"
test "$SZ" -eq 2617786368

echo "=== 8. Compress with gzip -1 ==="
gzip -1 -c "$OUT" > "$OUTGZ_LOCAL"
cp "$OUTGZ_LOCAL" "$OUTGZ"
rm -f "$OUTGZ_LOCAL" "$OLDGZ" "$HOME/hackios-surya-fix3.img"
ls -lh "$OUTGZ"
echo "=== DONE ==="
