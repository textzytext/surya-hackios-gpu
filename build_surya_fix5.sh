#!/usr/bin/env bash
set -euo pipefail
KIT="/mnt/c/Users/2012h/.gemini/antigravity/scratch/surya-fix5-kit"
ORIG="$HOME/hackios-inspect.img"
OUT="$HOME/hackios-surya-fix5.img"
OUTGZ_LOCAL="$HOME/hackios-surya-fix5.img.gz"
OUTGZ="$KIT/hackios-surya-fix5.img.gz"
VENDOR_FSTAB="$KIT/vendor_fstab.default"
AVB="python3 $HOME/tools/avbtool.py"
WORK="$HOME/gsi_surya_fix5"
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

# Fix 1: Neutralize memory_recursiveprot
python3 - "$WORK/libprocessgroup_setup.so" <<'PY'
import sys
p = sys.argv[1]
b = bytearray(open(p, 'rb').read())
target = b'memory_recursiveprot\x00'
off = b.find(target)
assert off == 0x1d4e and b.count(b'memory_recursiveprot') == 1, f"unexpected off={hex(off)}"
b[off] = 0x00
open(p, 'wb').write(b)
print("Fix 1 OK: libprocessgroup_setup.so")
PY

# Fix 2: Build /system/etc/fstab.surya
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
        assert 'wrappedkey_v0' in line and 'metadata_encryption=' in line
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
assert replaced == 1
open(dst, 'w', newline='\n').write(''.join(out))
print("Fix 2 OK: fstab.surya")
PY

# Fix 3a: Patch init.rc
python3 - "$WORK/init.rc" <<'PY'
import sys
p = sys.argv[1]
txt = open(p).read()
old_kmsg = "    start darwin-kmsg\n    exec_start apexd-bootstrap"
new_kmsg = "    mkdir /metadata/darwin 0755 root root\n    start darwin-kmsg\n    exec_start apexd-bootstrap"
assert old_kmsg in txt
txt = txt.replace(old_kmsg, new_kmsg, 1)

old_efs = "on early-fs\n    # Once metadata has been mounted, we'll need vold to deal with userdata checkpointing\n    start vold"
new_efs = (
    "on early-fs\n"
    "    # surya fix3: override /vendor/etc/fstab.default in RAM for DSU userdata_gsi\n"
    "    mount none /system/etc/fstab.surya /vendor/etc/fstab.default bind\n"
    "    # Once metadata has been mounted, we'll need vold to deal with userdata checkpointing\n"
    "    start vold"
)
assert old_efs in txt
txt = txt.replace(old_efs, new_efs, 1)
open(p, 'w').write(txt)
print("Fix 3a OK: init.rc")
PY

# Fix 3b: Patch darwin.rc (NO -s DRM panel grab!)
python3 - "$WORK/darwin.rc" <<'PY'
import sys
p = sys.argv[1]
txt = open(p).read()
old = "service darwin-kmsg /system/bin/darwin-klog -f /metadata/darwin/boot.log"
new = "service darwin-kmsg /system/bin/darwin-klog -p -m /data/local/tmp/darwin/boot.log -f /metadata/darwin/boot.log"
assert old in txt
open(p, 'w').write(txt.replace(old, new, 1))
print("Fix 3b OK: darwin.rc")
PY

# Fix 4: /dev/ion context
if ! grep -q '^/dev/ion[[:space:]]' "$WORK/plat_file_contexts"; then
    printf '\n/dev/ion\t\tu:object_r:ion_device:s0\n' >> "$WORK/plat_file_contexts"
    echo "Fix 4 OK: plat_file_contexts"
fi

# Fix 5a: SELinux policy rules (fix4 + fix5_extra.cil)
cat >> "$WORK/plat_sepolicy.cil" <<'CIL'
; surya fix: darwin-klog and darwin-standin are labeled u:object_r:system_file:s0
(roletype r darwin)
(allow init system_file (file (read getattr map execute open)))
; surya fix: legacy /dev/ion HAL access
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
cat "$KIT/fix5_extra.cil" | tr -d '\r' >> "$WORK/plat_sepolicy.cil"
echo "" >> "$WORK/plat_sepolicy.cil"

# Validate plat_sepolicy.cil if host secilc is available (fix5_extra.cil already validated on-device with secilc -N RC=0)
if command -v secilc >/dev/null 2>&1; then
    secilc -N -M true -G -c 30 -o "$WORK/test_sepolicy" \
        "$WORK/plat_sepolicy.cil" ~/gsi_inspect/202604.cil ~/gsi_inspect/genfs_202604.cil \
        ~/gsi_inspect/sys_ext.cil ~/gsi_inspect/sys_ext_202604.cil \
        ~/gsi_inspect/prod.cil ~/gsi_inspect/prod_202604.cil >/dev/null
    echo "Fix 5a OK: plat_sepolicy.cil validated with host secilc -N"
else
    echo "Fix 5a OK: appended fix5_extra.cil (verified secilc -N RC=0 on device)"
fi

# Fix 5b: Prepare start.sh (Vulkan Metal ON by default unless novulkan, 800 MHz GPU clock)
python3 - "$KIT/start.gsi.sh" "$WORK/start.sh" <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
txt = open(src, 'r', newline='').read().replace('\r\n', '\n')

# Raise KGSL GPU clock to 800 MHz (pwrlevel 0) at boot
clk_hook = 'echo "start.sh: vm.max_map_count $(cat /proc/sys/vm/max_map_count)" >> $LOG/start.log\n'
clk_add = (
    clk_hook +
    'echo 0 > /sys/class/kgsl/kgsl-3d0/min_pwrlevel 2> /dev/null\n'
    'echo 0 > /sys/class/kgsl/kgsl-3d0/default_pwrlevel 2> /dev/null\n'
)
assert clk_hook in txt, "clk_hook not found"
txt = txt.replace(clk_hook, clk_add, 1)

# Default to Vulkan Metal on surya unless $LOG/novulkan exists
old_vk = (
    "\t\tvulkan=\n"
    "\t\tif [ -e $LOG/vulkan ] && ! grep -q '^vulkan' $H/arcturus; then\n"
    "\t\t\techo \"start.sh: $LOG/vulkan: this image's engine was built without Vulkan (RUST=1)\" >> $LOG/start.log\n"
    "\t\telif [ -e $LOG/vulkan ]; then\n"
    "\t\t\tvulkan=1\n"
    "\t\t\texport DARWIN_GPU=vulkan DARWIN_VULKAN_PIPELINES=$LOG/vulkan-pipelines DARWIN_VULKAN_REGION_MB=512\n"
    "\t\t\tunset DARWIN_ARCTURUS_MARK\n"
    "\t\tfi"
)
new_vk = (
    "\t\tvulkan=\n"
    "\t\tif [ ! -e $LOG/novulkan ] && grep -q '^vulkan' $H/arcturus; then\n"
    "\t\t\tvulkan=1\n"
    "\t\t\texport DARWIN_GPU=vulkan DARWIN_VULKAN_PIPELINES=$LOG/vulkan-pipelines DARWIN_VULKAN_REGION_MB=512\n"
    "\t\t\tunset DARWIN_ARCTURUS_MARK\n"
    "\t\tfi"
)
assert old_vk in txt, "old_vk block not found"
txt = txt.replace(old_vk, new_vk, 1)

open(dst, 'w', newline='\n').write(txt)
print("Fix 5b OK: start.sh (Vulkan Metal default ON + 800 MHz GPU)")
PY

cp "$KIT/gpud.fix10" "$WORK/darwin-gpud"
cp "$KIT/cameraserver.patched2" "$WORK/cameraserver"

printf 'u:object_r:system_lib_file:s0\0' > "$WORK/label.lib"
printf 'u:object_r:system_file:s0\0' > "$WORK/label.system"
printf 'u:object_r:sepolicy_file:s0\0' > "$WORK/label.sepolicy"
printf 'u:object_r:file_contexts_file:s0\0' > "$WORK/label.fc"
printf 'u:object_r:cameraserver_exec:s0\0' > "$WORK/label.cam"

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
rm /system/bin/darwin-gpud
write $WORK/darwin-gpud /system/bin/darwin-gpud
sif /system/bin/darwin-gpud mode 0100755
sif /system/bin/darwin-gpud uid 0
sif /system/bin/darwin-gpud gid 2000
ea_set -f $WORK/label.system /system/bin/darwin-gpud security.selinux
rm /system/darwin/start.sh
write $WORK/start.sh /system/darwin/start.sh
sif /system/darwin/start.sh mode 0100755
sif /system/darwin/start.sh uid 0
sif /system/darwin/start.sh gid 2000
ea_set -f $WORK/label.system /system/darwin/start.sh security.selinux
rm /system/bin/cameraserver
write $WORK/cameraserver /system/bin/cameraserver
sif /system/bin/cameraserver mode 0100755
sif /system/bin/cameraserver uid 0
sif /system/bin/cameraserver gid 2000
ea_set -f $WORK/label.cam /system/bin/cameraserver security.selinux
EOF

echo "=== 4. Write patched files with debugfs ==="
export E2FSPROGS_FAKE_TIME=1230768000 E2FSCK_TIME=1230768000
debugfs -w -f "$WORK/cmds" "$OUT" > "$WORK/debugfs.log" 2>&1
if grep -iE 'error|cannot|not found|no free' "$WORK/debugfs.log" | grep -v '^rm: File not found' | grep -q .; then
    cat "$WORK/debugfs.log"
    exit 1
fi

echo "=== 5. e2fsck -fn ==="
e2fsck -fn "$OUT"

echo "=== 6. Sign AVB hashtree footer ==="
KEY="$WORK/avb.pem"
openssl genrsa -out "$KEY" 4096 2>/dev/null
SALT=$(openssl rsa -in "$KEY" -pubout 2>/dev/null | sha256sum | cut -d' ' -f1)
$AVB add_hashtree_footer --image "$OUT" --partition_name system --hash_algorithm sha256 \
    --algorithm SHA256_RSA4096 --key "$KEY" --salt "$SALT" --do_not_generate_fec "${PROPS[@]}"

SZ=$(stat -c %s "$OUT")
echo "EXACT_UNCOMPRESSED_SIZE=$SZ"
test "$SZ" -eq 2617786368

echo "=== 7. Compress with gzip -1 ==="
gzip -1 -c "$OUT" > "$OUTGZ_LOCAL"
cp "$OUTGZ_LOCAL" "$OUTGZ"
rm -f "$OUTGZ_LOCAL"
ls -lh "$OUTGZ"
echo "=== FIX5 DONE ==="
