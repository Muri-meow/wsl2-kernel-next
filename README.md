# wsl2-kernel-next

Forward-port Microsoft's WSL2 kernel patches onto upstream Linux stable.

This repo carries the **patch set**, **kernel config**, and **build scripts** needed to run a
current upstream Linux stable kernel as your WSL2 kernel — instead of the 6.18 LTS kernel
Microsoft ships.

Not affiliated with Microsoft. Unofficial community port.

---

## Current status

| Item | Value |
|------|-------|
| Kernel version | `7.3.6-microsoft-standard-WSL2` |
| Upstream base | linux-7.3.6 (stable, 2026-11-23) |
| Microsoft patch source | `WSL2-Linux-Kernel` branch `linux-msft-wsl-6.18.y` (6.18.64.1) |
| Patch files | 43 |
| Build | clean, 16 MB bzImage + 751 modules |
| Boot | verified on WSL 3.0.5.0 / Windows 11 26100 |
| Patch replay | applies to pristine linux-7.3.6 with 0 rejects |

Verified working in the guest: HV/VMBus, `hv_netvsc` networking, 9p `/mnt` mounts,
systemd, Windows interop, and `dxgkrnl` GPU passthrough (`nvidia-smi` sees the GPU).

> The `configs/config-wsl-7.3.6` here is the exact config used for that verified build.
> Set `CONFIG_LOCALVERSION` to whatever suffix you like — just keep `microsoft` lowercase
> (see [Gotchas](#gotchas)).

---

## Why the prefix says WSL2

There is **no such thing as a WSL3 kernel**. WSL 3.0.x still ships a kernel branded
`6.18.58.1-microsoft-standard-WSL2`:

```
C:\Program Files\WSL\tools\kernel  →  6.18.58.1-microsoft-standard-WSL2
```

WSL3 is the *application* version, not a kernel generation. The `standard-WSL2` suffix has been
in the kernel string since 2021 and Microsoft never changed it. Any custom kernel keeps it.

---

## Quick start (prebuilt)

Grab `bzImage` and `modules.vhdx` from [Releases](../../releases), then in `%USERPROFILE%\.wslconfig`:

```ini
[wsl2]
kernel=C:\\path\\to\\bzImage
kernelModules=C:\\path\\to\\modules.vhdx
```

Then:

```powershell
wsl --shutdown
```

To roll back, delete or rename `.wslconfig` and run `wsl --shutdown` again.

---

## Build from source

```bash
# 1. Fetch upstream stable
wget https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-7.3.6.tar.xz
tar -xf linux-7.3.6.tar.xz && cd linux-7.3.6

# 2. Apply the port
patch -p1 < /path/to/patches/wsl2-port-7.3.6.patch

# 3. Configure and build
cp Microsoft/config-wsl .config
make olddefconfig
make -j$(nproc) bzImage modules
make INSTALL_MOD_PATH="$PWD/modules" modules_install
```

Dependencies (Debian/Ubuntu):

```bash
sudo apt install build-essential flex bison dwarves libssl-dev libelf-dev \
                 cpio qemu-utils rsync bc
```

### Packing modules.vhdx

WSL expects modules laid out under `<kernelrelease>/modules`:

```bash
release=$(make -s kernelrelease)
mkdir -p staging/$release
cp -r modules/lib/modules/$release staging/$release/modules
rm -f staging/$release/modules/build staging/$release/modules/source

size=$(du -bs staging | awk '{print $1}')
size=$((size + 256*1024*1024))
files=$(find staging | wc -l)

mke2fs -q -L '' -d staging -N $((files+4096)) -b 1024 -t ext4 modules.img $((size/1024))
qemu-img convert -O vhdx modules.img modules.vhdx
```

---

## Gotchas

### 1. `microsoft` in the version string must be lowercase

If you rename the kernel and write `Microsoft` with a capital M, WSL refuses to boot:

```
灾难性故障
错误代码: Wsl/Service/CreateInstance/E_UNEXPECTED
```

The `bzImage` itself is fine — `file` reports a valid boot image, boot protocol 2.15, correct
setup header. The failure is purely WSL's version-string matching: **it requires the lowercase
substring `microsoft`**. Bisected over seven name variants to confirm.

So this works:

```
7.3.6-microsoft-standard-WSL2-yourname
```

and this does not:

```
7.3.6-Microsoft-standard-WSL2-yourname
```

### 2. Renaming the kernel requires rebuilding modules.vhdx

Modules live in `/lib/modules/<release>/`. Changing the version string without regenerating
the module image leaves them unloadable. Always update bzImage and modules.vhdx together.

### 3. Don't set `EXTRAVERSION`

`Microsoft/config-wsl` already carries `CONFIG_LOCALVERSION`. Setting `EXTRAVERSION` in the
Makefile too gives you a doubled suffix like
`7.3.6-microsoft-standard-WSL2-microsoft-standard-WSL2`.

After changing `CONFIG_LOCALVERSION`, force a regeneration or the old value sticks:

```bash
make syncconfig
rm -f include/config/kernel.release include/generated/utsrelease.h
make -s kernelrelease   # now shows the new name
```

---

## What's in the patch

Microsoft's delta against upstream is much smaller than you'd expect — **24 modified files plus
a few new ones**. Notably `net/9p`, `fs/9p` and `net/vmw_vsock` are **identical to upstream**;
those were absorbed long ago. What remains:

| Area | Files |
|------|-------|
| Hyper-V core | `drivers/hv/{channel,channel_mgmt,connection,vmbus_drv}.c`, `drivers/hv/{Kconfig,Makefile}`, `include/linux/hyperv.h` |
| DXG paravirtual GPU | `drivers/hv/dxgkrnl/` (15 files), `include/uapi/misc/d3dkmthk.h` |
| Hyper-V networking | `drivers/net/hyperv/{netvsc,netvsc_drv,rndis_filter}.c`, `hyperv_net.h` |
| PCI / DMA | `drivers/pci/controller/pci-hyperv.c`, `kernel/dma/swiotlb.c`, `include/linux/swiotlb.h` |
| Clocksource / arm64 | `drivers/clocksource/hyperv_timer.c`, `arch/arm64/hyperv/*`, `arch/arm64/kernel/setup.c` |
| FUSE | `fs/fuse/{file,virtio_fs}.c` |
| Config | `arch/{x86,arm64}/configs/config-wsl*`, `Microsoft/` |

### How the port was done

A plain `patch` across two major versions would conflict everywhere, so the merge was done
three-way per file with `git merge-file`:

```
base   = 6.18.64  (upstream baseline)
ours   = 7.3.6    (upstream, evolved)
theirs = Microsoft
```

Result: 20 files merged cleanly, 3 conflicts.

The conflicts:

- `drivers/hv/Kconfig` — Microsoft adds a `source` for dxgkrnl, upstream adds an `MSHV_VTL`
  entry in the same spot. Kept both.
- `drivers/hv/Makefile` — same situation, one obj line each. Kept both.
- `drivers/net/hyperv/netvsc.c` — Microsoft adds `netvsc_wait_for_nvsp_response()`, a helper
  that replaces a bare `wait_for_completion()` with a 1-second timeout plus channel-rescind
  detection. Upstream has no equivalent. Kept Microsoft's version — it matters for network
  stability.

### Known harmless log noise

On boot you'll see repeated lines like:

```
misc dxg: dxgk: dxgkio_query_adapter_info: Ioctl failed: -22
```

That's dxgkrnl enumerating adapter indices during init. Harmless — `/dev/dxg` opens fine and
`nvidia-smi` reports the GPU normally.

---

## Repo layout

```
patches/wsl2-port-7.3.6.patch   Microsoft delta, ported onto linux-7.3.6
configs/config-wsl-7.3.6        kernel config used for the verified build
scripts/build.sh                end-to-end build helper
```

Binary artifacts (`bzImage`, `modules.vhdx`) live in Releases, not in git — the module image is
~1.3 GB and would bloat history permanently.

---

## License

GPL-2.0-only, same as the Linux kernel. See [`LICENSE`](LICENSE).

The patch preserves all original copyright headers, including
`Copyright (c) 2019, Microsoft Corporation` on the dxgkrnl sources.

Note that GitHub reports `NOASSERTION` for the upstream kernel repos too — the kernel's
`COPYING` isn't the stock GPL template, so GitHub's detector can't parse it. That's expected.
