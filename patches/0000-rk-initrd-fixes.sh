#!/bin/sh
set -eu

_exit()
{
	printf '[rk3399-initrd] error: %s\n' "$*" >&2
	exit 1
}

log()
{
	printf '[rk3399-initrd] %s\n' "$*"
}

need_file()
{
	[ -r "$1" ] || _exit "$1 is missing"
}

install_rk_runtime_overlay()
{
	root="$1"
	overlay="$(dirname "$0")/overlay"

	[ -d "$overlay" ] || return 0

	if [ -f "$overlay/usr/lib/udev/rules.d/61-rk-mpp-hwcodec.rules" ]; then
		mkdir -p "$root/usr/lib/udev/rules.d"
		cp -f "$overlay/usr/lib/udev/rules.d/61-rk-mpp-hwcodec.rules" \
			"$root/usr/lib/udev/rules.d/61-rk-mpp-hwcodec.rules"
		chmod 0644 "$root/usr/lib/udev/rules.d/61-rk-mpp-hwcodec.rules"
	fi

	if [ -f "$overlay/usr/local/libexec/rk-npu-motion-ctl" ]; then
		mkdir -p "$root/usr/local/libexec"
		cp -f "$overlay/usr/local/libexec/rk-npu-motion-ctl" \
			"$root/usr/local/libexec/rk-npu-motion-ctl"
		chmod 0755 "$root/usr/local/libexec/rk-npu-motion-ctl"
	fi

	if [ -f "$overlay/etc/sudoers.d/rk-npu-motion" ]; then
		mkdir -p "$root/etc/sudoers.d"
		cp -f "$overlay/etc/sudoers.d/rk-npu-motion" \
			"$root/etc/sudoers.d/rk-npu-motion"
		chmod 0440 "$root/etc/sudoers.d/rk-npu-motion"
	fi

	if [ -f "$overlay/etc/udev/rules.d/50-mmc.rules" ]; then
		mkdir -p "$root/etc/udev/rules.d"
		cp -f "$overlay/etc/udev/rules.d/50-mmc.rules" \
			"$root/etc/udev/rules.d/50-mmc.rules"
		chmod 0644 "$root/etc/udev/rules.d/50-mmc.rules"
	fi

	if [ -f "$overlay/usr/local/bin/xz-mt" ]; then
		mkdir -p "$root/usr/local/bin"
		cp -f "$overlay/usr/local/bin/xz-mt" \
			"$root/usr/local/bin/xz-mt"
		chmod 0755 "$root/usr/local/bin/xz-mt"
	fi

	if [ -f "$overlay/usr/local/libexec/xz-mt-wrapper" ]; then
		mkdir -p "$root/usr/local/libexec"
		cp -f "$overlay/usr/local/libexec/xz-mt-wrapper" \
			"$root/usr/local/libexec/xz-mt-wrapper"
		chmod 0755 "$root/usr/local/libexec/xz-mt-wrapper"
	fi

	if [ -f "$overlay/usr/local/etc/rc.d/98-syno-perf.sh" ]; then
		mkdir -p "$root/usr/local/etc/rc.d"
		cp -f "$overlay/usr/local/etc/rc.d/98-syno-perf.sh" \
			"$root/usr/local/etc/rc.d/98-syno-perf.sh"
		chmod 0755 "$root/usr/local/etc/rc.d/98-syno-perf.sh"
	fi

	if [ -f "$overlay/etc/sysctl.d/99-syno-perf.conf" ]; then
		mkdir -p "$root/etc/sysctl.d"
		cp -f "$overlay/etc/sysctl.d/99-syno-perf.conf" \
			"$root/etc/sysctl.d/99-syno-perf.conf"
		chmod 0644 "$root/etc/sysctl.d/99-syno-perf.conf"
	fi
}

install_overlay()
{
	root="$1"
	overlay="$(dirname "$0")/overlay"

	if [ ! -d "$overlay" ]; then
		log "overlay not found, skipping"
		return 0
	fi

	log "installing overlay files"
	cp -a "$overlay"/. "$root"/
	chmod 0755 "$root/usr/syno/bin/rk_bootanim" 2>/dev/null || true
	chmod 0755 "$root/usr/syno/sbin/rk3399_bootanim.sh" 2>/dev/null || true
	chmod 0755 "$root/usr/local/libexec/rk-npu-motion-ctl" 2>/dev/null || true
	chmod 0755 "$root/usr/local/bin/xz-mt" 2>/dev/null || true
	chmod 0755 "$root/usr/local/libexec/xz-mt-wrapper" 2>/dev/null || true
	chmod 0755 "$root/usr/local/etc/rc.d/98-syno-perf.sh" 2>/dev/null || true
	chmod 0644 "$root/etc/sysctl.d/99-syno-perf.conf" 2>/dev/null || true
	chmod 0440 "$root/etc/sudoers.d/rk-npu-motion" 2>/dev/null || true
}

install_bootanim_hook()
{
	root="$1"
	linuxrc="$root/linuxrc.syno"
	impl="$root/linuxrc.syno.impl"
	hook='/bin/sh /usr/syno/sbin/rk3399_bootanim.sh'

	need_file "$linuxrc"
	[ -x "$root/usr/syno/sbin/rk3399_bootanim.sh" ] || return 0

	if [ -f "$impl" ] && grep -Fq "$hook" "$impl"; then
		grep -Fvx "$hook" "$impl" >"$impl.rk3399" || true
		mv -f "$impl.rk3399" "$impl"
		chmod 0755 "$impl"
	fi

	if grep -Fq "$hook" "$linuxrc"; then
		log "boot animation hook already installed"
		return 0
	fi

	log "installing boot animation hook"
	awk -v hook="$hook" '
		!started && $0 == "\tif RunWithLog /var/log/linuxrc.syno.log /linuxrc.syno.impl; then" {
			print "\t" hook
			print
			started = 1
			next
		}
		{ print }
		END {
			if (!started)
				exit 1
		}
	' "$linuxrc" >"$linuxrc.rk3399"
	mv -f "$linuxrc.rk3399" "$linuxrc"
	chmod 0755 "$linuxrc"
}

install_model_sync_hook()
{
	root="$1"
	linuxrc="$root/linuxrc.syno.impl"
	script="$root/usr/syno/sbin/rk3399_sync_model_dtb.sh"
	hook='/bin/sh /usr/syno/sbin/rk3399_sync_model_dtb.sh "$Mnt"'

	need_file "$linuxrc"
	mkdir -p "$(dirname "$script")"
	cat >"$script" <<'EOF'
#!/bin/sh

RootMnt="$1"

[ -n "$RootMnt" ] || exit 0
[ -d "$RootMnt" ] || exit 0

set_synoinfo_kv()
{
	file="$1"
	key="$2"
	value="$3"
	tmp="${file}.rk3399.$$"

	[ -f "$file" ] || return 0

	/bin/grep -v "^${key}=" "$file" > "$tmp" 2>/dev/null || true
	echo "${key}=\"${value}\"" >> "$tmp"
	/bin/cat "$tmp" > "$file"
	/bin/rm -f "$tmp"
}

copy_model_dtb()
{
	dir="$1"

	[ -d "$RootMnt/$dir" ] || return 0
	[ -f "/$dir/model.dtb" ] || return 0

	/bin/cp -f "/$dir/model.dtb" "$RootMnt/$dir/model.dtb"
}

sync_synoinfo_disk_count()
{
	max_disks="$(/bin/get_key_value /etc.defaults/synoinfo.conf maxdisks 2>/dev/null)"
	[ -n "$max_disks" ] || max_disks=6

	for dir in etc.defaults etc; do
		[ -d "$RootMnt/$dir" ] || continue
		set_synoinfo_kv "$RootMnt/$dir/synoinfo.conf" maxdisks "$max_disks"
		if /bin/grep -q '^max_sys_raid_disks=' "$RootMnt/$dir/synoinfo.conf" 2>/dev/null || \
		   /bin/grep -q '^supportraid="yes"' "$RootMnt/$dir/synoinfo.conf" 2>/dev/null; then
			set_synoinfo_kv "$RootMnt/$dir/synoinfo.conf" max_sys_raid_disks "$max_disks"
		fi
		# Rockchip boards do not expose Synology's /dev/i2c-3 LED dimmer;
		# disabling brightness adjustment stops scemd's 6-second error spam.
		if /bin/grep -q '^support_led_brightness_adjustment="yes"' "$RootMnt/$dir/synoinfo.conf" 2>/dev/null; then
			set_synoinfo_kv "$RootMnt/$dir/synoinfo.conf" support_led_brightness_adjustment "no"
		fi
	done
}

sync_rk_runtime_files()
{
	if [ -f /usr/lib/udev/rules.d/61-rk-mpp-hwcodec.rules ] && [ -d "$RootMnt/usr/lib/udev/rules.d" ]; then
		/bin/cp -f /usr/lib/udev/rules.d/61-rk-mpp-hwcodec.rules \
			"$RootMnt/usr/lib/udev/rules.d/61-rk-mpp-hwcodec.rules"
		/bin/chmod 0644 "$RootMnt/usr/lib/udev/rules.d/61-rk-mpp-hwcodec.rules" 2>/dev/null || true
	fi

	if [ -f /usr/local/libexec/rk-npu-motion-ctl ]; then
		/bin/mkdir -p "$RootMnt/usr/local/libexec"
		/bin/cp -f /usr/local/libexec/rk-npu-motion-ctl \
			"$RootMnt/usr/local/libexec/rk-npu-motion-ctl"
		/bin/chown 0:0 "$RootMnt/usr/local/libexec/rk-npu-motion-ctl" 2>/dev/null || true
		/bin/chmod 0755 "$RootMnt/usr/local/libexec/rk-npu-motion-ctl" 2>/dev/null || true
	fi

	if [ -f /etc/sudoers.d/rk-npu-motion ]; then
		/bin/mkdir -p "$RootMnt/etc/sudoers.d"
		/bin/cp -f /etc/sudoers.d/rk-npu-motion \
			"$RootMnt/etc/sudoers.d/rk-npu-motion"
		/bin/chown 0:0 "$RootMnt/etc/sudoers.d/rk-npu-motion" 2>/dev/null || true
		/bin/chmod 0440 "$RootMnt/etc/sudoers.d/rk-npu-motion" 2>/dev/null || true
	fi

	if [ -f /etc/udev/rules.d/50-mmc.rules ]; then
		/bin/mkdir -p "$RootMnt/etc/udev/rules.d"
		/bin/cp -f /etc/udev/rules.d/50-mmc.rules \
			"$RootMnt/etc/udev/rules.d/50-mmc.rules"
		/bin/chown 0:0 "$RootMnt/etc/udev/rules.d/50-mmc.rules" 2>/dev/null || true
		/bin/chmod 0644 "$RootMnt/etc/udev/rules.d/50-mmc.rules" 2>/dev/null || true
	fi

	# Install multi-threaded XZ Utils (5.8.1) + decompression wrapper into DSM root
	# while preserving stock /usr/bin/xz as /usr/bin/xz.orig for rollback.
	if [ -f /usr/local/bin/xz-mt ] && [ -f /usr/local/libexec/xz-mt-wrapper ]; then
		/bin/mkdir -p "$RootMnt/usr/local/bin" "$RootMnt/usr/local/libexec"
		/bin/cp -f /usr/local/bin/xz-mt "$RootMnt/usr/local/bin/xz-mt"
		/bin/chown 0:0 "$RootMnt/usr/local/bin/xz-mt" 2>/dev/null || true
		/bin/chmod 0755 "$RootMnt/usr/local/bin/xz-mt" 2>/dev/null || true
		/bin/cp -f /usr/local/libexec/xz-mt-wrapper "$RootMnt/usr/local/libexec/xz-mt-wrapper"
		/bin/chown 0:0 "$RootMnt/usr/local/libexec/xz-mt-wrapper" 2>/dev/null || true
		/bin/chmod 0755 "$RootMnt/usr/local/libexec/xz-mt-wrapper" 2>/dev/null || true
		if [ -d "$RootMnt/usr/bin" ]; then
			if [ -f "$RootMnt/usr/bin/xz" ] && ! /bin/grep -Fq '/usr/local/bin/xz-mt' "$RootMnt/usr/bin/xz" 2>/dev/null; then
				/bin/cp -f "$RootMnt/usr/bin/xz" "$RootMnt/usr/bin/xz.orig"
				/bin/chown 0:0 "$RootMnt/usr/bin/xz.orig" 2>/dev/null || true
				/bin/chmod 0755 "$RootMnt/usr/bin/xz.orig" 2>/dev/null || true
			fi
			/bin/cp -f /usr/local/libexec/xz-mt-wrapper "$RootMnt/usr/bin/xz"
			/bin/chown 0:0 "$RootMnt/usr/bin/xz" 2>/dev/null || true
			/bin/chmod 0755 "$RootMnt/usr/bin/xz" 2>/dev/null || true
		fi
	fi
	if [ -f /usr/local/etc/rc.d/98-syno-perf.sh ]; then
		/bin/mkdir -p "$RootMnt/usr/local/etc/rc.d"
		/bin/cp -f /usr/local/etc/rc.d/98-syno-perf.sh \
			"$RootMnt/usr/local/etc/rc.d/98-syno-perf.sh"
		/bin/chown 0:0 "$RootMnt/usr/local/etc/rc.d/98-syno-perf.sh" 2>/dev/null || true
		/bin/chmod 0755 "$RootMnt/usr/local/etc/rc.d/98-syno-perf.sh" 2>/dev/null || true
	fi

	if [ -f /etc/sysctl.d/99-syno-perf.conf ]; then
		/bin/mkdir -p "$RootMnt/etc/sysctl.d"
		/bin/cp -f /etc/sysctl.d/99-syno-perf.conf \
			"$RootMnt/etc/sysctl.d/99-syno-perf.conf"
		/bin/chown 0:0 "$RootMnt/etc/sysctl.d/99-syno-perf.conf" 2>/dev/null || true
		/bin/chmod 0644 "$RootMnt/etc/sysctl.d/99-syno-perf.conf" 2>/dev/null || true
	fi

	# Sync optional Rockchip extra kernel modules (nftables/TPROXY/WireGuard)
	# and rebuild DSM kmod depmod indexes without overwriting stock .ko files.
	sync_rk_extra_modules
}

sync_rk_extra_modules()
{
	src_dir="/usr/lib/rk-extra-modules"
	dst_dir="$RootMnt/usr/lib/modules"
	stamp_src="$src_dir/stamp"
	stamp_dst="$dst_dir/.rk-extra-modules.stamp"
	list_dst="$dst_dir/.rk-extra-modules.list"

	[ -d "$src_dir" ] || return 0
	[ -d "$dst_dir" ] || return 0

	want_stamp=""
	cur_stamp=""
	[ -f "$stamp_src" ] && want_stamp="$(/bin/cat "$stamp_src" 2>/dev/null)"
	[ -f "$stamp_dst" ] && cur_stamp="$(/bin/cat "$stamp_dst" 2>/dev/null)"

	if [ -n "$want_stamp" ] && [ "$want_stamp" = "$cur_stamp" ] && \
	   [ -s "$dst_dir/modules.dep.bin" ] && [ -s "$dst_dir/modules.builtin.bin" ] && \
	   { [ ! -f "$src_dir/modules.tar.gz" ] || [ -f "$dst_dir/nf_tables.ko" ]; }; then
		return 0
	fi

	if [ -f "$src_dir/modules.tar.gz" ]; then
		stage="/tmp/rk_ext_mods.$$"
		/bin/rm -rf "$stage"
		/bin/mkdir -p "$stage"
		/bin/gunzip -c "$src_dir/modules.tar.gz" | /bin/tar -xf - -C "$stage" 2>/dev/null || true

		new_list="$dst_dir/.rk-extra-modules.list.new"
		: > "$new_list"
		for f in "$stage"/*.ko; do
			[ -f "$f" ] || continue
			name="${f##*/}"
			if [ ! -f "$dst_dir/$name" ] || \
			   { [ -f "$list_dst" ] && /bin/grep -Fqx "$name" "$list_dst" 2>/dev/null; }; then
				/bin/cp -f "$f" "$dst_dir/$name" 2>/dev/null || true
				/bin/chown 0:0 "$dst_dir/$name" 2>/dev/null || true
				/bin/chmod 0644 "$dst_dir/$name" 2>/dev/null || true
				echo "$name" >> "$new_list"
			fi
		done
		/bin/mv -f "$new_list" "$list_dst" 2>/dev/null || true
		/bin/rm -rf "$stage"
	fi

	if [ -f "$src_dir/modules.builtin" ]; then
		/bin/cp -f "$src_dir/modules.builtin" "$dst_dir/modules.builtin" 2>/dev/null || true
		/bin/chown 0:0 "$dst_dir/modules.builtin" 2>/dev/null || true
		/bin/chmod 0644 "$dst_dir/modules.builtin" 2>/dev/null || true
	fi

	if [ -x "$RootMnt/usr/bin/kmod" ] && [ -x /usr/sbin/chroot ]; then
		kver="$(/bin/uname -r 2>/dev/null)"
		[ -n "$kver" ] || kver="5.10.55+"
		/usr/sbin/chroot "$RootMnt" /bin/sh -c '
			kver="$1"
			work="/usr/lib/modules/.rk_depmod"
			mdir="$work/lib/modules/$kver"
			rm -rf "$work"
			mkdir -p "$mdir" || exit 1
			[ -f /usr/lib/modules/modules.builtin ] && cp -f /usr/lib/modules/modules.builtin "$mdir/modules.builtin"
			for f in /usr/lib/modules/*.ko; do
				[ -f "$f" ] && printf "%s\n" "${f##*/}"
			done | awk -v bi="$mdir/modules.builtin" "
				BEGIN {
					while ((getline line < bi) > 0) {
						n = split(line, a, \"/\");
						name = a[n];
						gsub(/-/, \"_\", name);
						skip[name] = 1;
					}
					close(bi);
				}
				{
					key = \$0;
					gsub(/-/, \"_\", key);
					if (!(key in skip)) print \$0;
				}
			" | while IFS= read -r ko; do
				ln -sf "/usr/lib/modules/$ko" "$mdir/$ko"
			done
			ln -sf /usr/bin/kmod "$work/depmod"
			"$work/depmod" -b "$work" "$kver" >/dev/null 2>&1 || true
			if [ -s "$mdir/modules.dep.bin" ] && [ -s "$mdir/modules.builtin.bin" ]; then
				cp -f "$mdir"/modules.* /usr/lib/modules/ 2>/dev/null || true
			fi
			rm -rf "$work"
		' -- "$kver" 2>/dev/null || true
	fi

	if [ -n "$want_stamp" ] && [ -s "$dst_dir/modules.dep.bin" ] && [ -s "$dst_dir/modules.builtin.bin" ]; then
		printf '%s\n' "$want_stamp" > "$stamp_dst" 2>/dev/null || true
	fi
}

copy_model_dtb etc.defaults
copy_model_dtb etc
sync_synoinfo_disk_count
sync_rk_runtime_files
EOF
	chmod 0755 "$script"

	if grep -Fq "$hook" "$linuxrc"; then
		log "model.dtb root sync hook already installed"
		return 0
	fi

	log "installing model.dtb root sync hook"
	awk -v hook="$hook" '
		!done && $0 == "if [ -f ${Mnt}/.noroot ]; then" {
			print hook
			print ""
			done = 1
		}
		{ print }
		END {
			if (!done)
				exit 1
		}
	' "$linuxrc" >"$linuxrc.rk3399"
	mv -f "$linuxrc.rk3399" "$linuxrc"
	chmod 0755 "$linuxrc"
}

fix_webman_reboot()
{
	root="$1"
	reboot_cgi="$root/usr/syno/web/webman/reboot.cgi"

	if [ ! -f "$reboot_cgi" ]; then
		log "webman reboot.cgi not found, skipping"
		return 0
	fi
	if grep -Fq '/sbin/reboot -f' "$reboot_cgi"; then
		log "webman reboot already uses forced reboot"
		return 0
	fi

	log "patching webman reboot to use /sbin/reboot -f"
	sed -i 's|^\([[:space:]]*\)reboot[[:space:]]*$|\1/sbin/reboot -f|' "$reboot_cgi"
	grep -Fq '/sbin/reboot -f' "$reboot_cgi" || \
		_exit "failed to patch $reboot_cgi"
}

main()
{
	root="${1:-.}"
	soc="${SOC:-rk3399}"
	enable_bootanim="${ENABLE_BOOTANIM:-}"

	[ -d "$root" ] || _exit "$root is not a directory"

	if [ -z "$enable_bootanim" ]; then
		case "$soc" in
			rk3399) enable_bootanim=1 ;;
			*)      enable_bootanim=0 ;;
		esac
	fi

	if [ "$enable_bootanim" = "1" ]; then
		install_overlay "$root"
		install_bootanim_hook "$root"
	else
		log "installing Rockchip runtime udev/SPK privilege overlay for $soc"
		install_rk_runtime_overlay "$root"
	fi
	install_model_sync_hook "$root"
	fix_webman_reboot "$root"
}

main "$@"
