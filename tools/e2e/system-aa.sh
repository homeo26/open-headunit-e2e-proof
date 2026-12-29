#!/system/bin/sh
# Runs as root on the emulator. Puts the full Android Auto set in place of the image's stub, as a
# system app, on tmpfs mounted over the stub's folder, and allowlists its privileged permissions
# the same way. Nothing on the read-only partitions changes; a reboot undoes it.
STUB_DIR=$1
CTX=u:object_r:system_file:s0
PERM=/product/etc/permissions

body="
set -x
getenforce
# The emulator's policy refuses mounting over system folders; allow it for these two mounts only.
setenforce 0
mount -t tmpfs -o mode=0755,context=$CTX tmpfs $STUB_DIR || exit 1
cp /data/local/tmp/aa/*.apk $STUB_DIR/
chmod 0644 $STUB_DIR/*.apk
rm -rf /data/local/tmp/perm-copy
mkdir -p /data/local/tmp/perm-copy
cp -r $PERM/. /data/local/tmp/perm-copy/
mount -t tmpfs -o mode=0755,context=$CTX tmpfs $PERM || exit 1
cp -r /data/local/tmp/perm-copy/. $PERM/
cp /data/local/tmp/privapp-aa.xml $PERM/privapp-permissions-aa-e2e.xml
chmod 0644 $PERM/*.xml
setenforce 1
getenforce
ls -laZ $STUB_DIR
ls -laZ $PERM | head -40
grep -l projection.gearhead $PERM/*.xml
"

# Mount in init's namespace so the restarted framework sees it.
if nsenter -t 1 -m -- true 2>/dev/null; then
  echo "using init's mount namespace"
  nsenter -t 1 -m -- sh -c "$body"
else
  echo "nsenter unavailable; mounting in this namespace"
  sh -c "$body"
fi
