#!/bin/bash
fakeroot=${1-$HOME/fakeroot}
[ $fakeroot = $HOME ] && { echo "fakeroot can not be $HOME" && exit 1; }
[ ${fakeroot:0:1} = / ] || fakeroot=`pwd`/$fakeroot
[ -w `dirname $fakeroot` ] || { echo "$fakeroot not writable" && exit 1; }

mkdir -p $fakeroot 2> /dev/null
[ -d $fakeroot ] || { echo "can not mkdir $fakeroot" && exit 1; }
shift

unamer=`uname -r`

# TODO: x86_64 debian only, fix for other arch
mkdir -p $fakeroot/{bin,sbin,lib,lib64,usr/bin,usr/sbin,usr/lib,proc,sys,run,tmp}
cp /lib64/ld-linux-x86-64.so.2 $fakeroot/lib64

# kernel modules required for device drivers
mkdir -p $fakeroot/lib/modules
cp -av /lib/modules/$unamer $fakeroot/lib/modules
if [ "`find $fakeroot/lib/modules/$unamer -name '*.ko'`" ]; then
  find $fakeroot/lib/modules/$unamer -name "*.ko" -exec strip --strip-debug {} \;
  find $fakeroot/lib/modules/$unamer -name "*.ko" -exec xz -9 {} \;
fi
[ -d $fakeroot/lib/modules/$unamer ] && /sbin/depmod -a -b $fakeroot $unamer

# tools used inside initrd
cp /bin/busybox $fakeroot/bin
ln -s /bin/busybox $fakeroot/bin/sh
chmod 755 $fakeroot/bin/busybox

tools=${*:-`which kmod udevadm systemd-hwdb mount umount`}
for tool in $tools; do
  tooldir=`dirname $tool`
  mkdir -p $fakeroot/$tooldir
  cp -av $tool $fakeroot/$tooldir
done

for sofile in $(ldd /bin/busybox $tools | awk '{print $3}' | sort -u); do
  file=`echo $sofile | sed 's/\(.*.so\).*/\1/'`
  sofiledir=`dirname $sofile`
  mkdir -p $fakeroot/$sofiledir
  eval cp -av ${file}\* $fakeroot/$sofiledir
done

cp -av /lib/x86_64-linux-gnu/libkmod.so* $fakeroot/lib/x86_64-linux-gnu

[ "`echo $tools | grep kmod`" ] && (
  kmod=`which kmod`
    for file in lsmod modprobe insmod rmmod depmod modinfo; do
    ln -snvf $kmod $fakeroot/usr/sbin/$file
  done
)

[ "`echo $tools | grep udevadm`" ] && (
  udevadm=`which udevadm`
  ln -snvf $udevadm $fakeroot/usr/sbin/udevd
  cp -av /usr/lib/udev $fakeroot/usr/lib
  mkdir -p $fakeroot/etc/udev
  cp -av /etc/udev/udev.conf $fakeroot/etc/udev
)

# /init
cat -<<ENDOFINIT > $fakeroot/init
#!/bin/sh
PATH=/usr/sbin:/usr/bin:/usr/lib/klibc/bin:\$PATH
export PATH
/bin/busybox mkdir -p /etc /etc/init.d /root /sbin /usr/bin /usr/sbin /tmp /mnt
/bin/busybox mkdir -p /dev /proc /sys /run
/bin/busybox --install -s
[ -c /dev/console ] || busybox mknod /dev/console c 5 1

/usr/bin/mount -t devtmpfs dev /dev -o nosuid,mode=0755
/usr/bin/mount -t proc proc /proc -o nosuid,noexec,nodev
/usr/bin/mount -t sysfs sys /sys -o nosuid,noexec,nodev
/usr/bin/mount -t tmpfs tmpfs /run -o nosuid,nodev,mode=0755
mkdir -m755 /run/initramfs

echo "::sysinit:/etc/init.d/rcS" > /etc/inittab
echo "tty1::respawn:/sbin/getty 0 tty1" >> /etc/inittab
echo "tty2::respawn:/sbin/getty 0 tty2" >> /etc/inittab
echo "ttyS0::respawn:/sbin/getty -L ttyS0 9600 vt100" >> /etc/inittab
echo "login without root password" >> /etc/issue
echo "root::0:0:root:/root:/bin/sh" > /etc/passwd
echo "#!/bin/sh" > /etc/init.d/rcS
echo "echo 'Something wrong with squashfs root filesystem'" >> /etc/init.d/rcS
chmod 755 /etc/init.d/rcS

/usr/sbin/udevd --daemon
/usr/bin/udevadm trigger --action=add

hostname localhost
ip link set lo up
echo 5 > /proc/sys/kernel/printk

export PATH=/usr/sbin:/usr/bin:/sbin:/bin

iso_usb='/dev/sr0 /dev/sda1'
/usr/sbin/modprobe squashfs
/usr/sbin/modprobe iso9660
/usr/sbin/modprobe loop
/usr/sbin/modprobe overlay

for dir in lower upper work iso_usb new_root; do
    mkdir -p /mnt/\$dir
done

sleep 1

# usb iso hybrid live file
sqfs=live/filesystem.squashfs
for bdev in \$iso_usb; do
    /usr/bin/mount \$bdev /mnt/iso_usb
    if [ -f /mnt/iso_usb/\$sqfs ]; then
        /usr/bin/mount -t squashfs -o loop,ro /mnt/iso_usb/\$sqfs /mnt/lower
        /usr/bin/mount -t overlay -o lowerdir=/mnt/lower,upperdir=/mnt/upper,workdir=/mnt/work overlay /mnt/new_root
        break
    fi
done

if [ -d /mnt/new_root/lib/modules/$unamer ]; then
    exec /sbin/switch_root -c /mnt/new_root/dev/console /mnt/new_root /sbin/init
else
    echo "No new_boot lib/modules/$unamer"
    exec /linuxrc
fi
ENDOFINIT
chmod 755 $fakeroot/init

pushd .
cd $fakeroot && find . | sort | cpio -o -H newc -R 0:0 | gzip -9 > ../initrd-$unamer.cpio.gz
popd
