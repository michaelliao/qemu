# AGENTS.md

Guidance for working in this QEMU checkout. The branch is `stable-11.0`. The
focus of this working copy is a custom **VGA text-mode device** for the RISC-V
`virt` machine.

## Scope of the custom work

We add a simple MMIO character-display device (`VGA-Text`, 80x25) to the RISC-V
`virt` board. It reads its text frame buffer from guest main memory (UMA) and
renders it to a character backend (a terminal, e.g. the one reached over SSH)
using ANSI escape sequences. Only the RISC-V
softmmu targets are built — no x86/ARM, no graphics (SDL/GTK disabled).

Files that make up the feature:

| File | Role |
| --- | --- |
| `hw/display/vga_text.c` | The device implementation (QOM type `vga-text`). |
| `hw/display/meson.build` | Adds `vga_text.c` to `system_ss`. |
| `include/hw/riscv/virt.h` | Declares the `VIRT_VGA_TEXT` memmap slot. |
| `hw/riscv/virt.c` | Reserves the memmap entry and instantiates the device. |

**When changing this feature, only touch the four files above.** Do not modify
other QEMU source files.

## Build

Only build the RISC-V softmmu targets. Graphics UIs are disabled so the device
uses a plain character backend.

```sh
mkdir build && cd build
../configure --target-list=riscv64-softmmu,riscv32-softmmu \
             --enable-curses \
             --enable-debug \
             --disable-sdl \
             --disable-gtk \
             --disable-werror
ninja qemu-system-riscv64 qemu-system-riscv32
```

Notes:
- This tree relocated several device headers under `hw/core/` (e.g.
  `hw/core/sysbus.h`, `hw/core/boards.h`, `hw/core/qdev-properties.h`) instead
  of the upstream `hw/*` paths. Match the includes already used by neighbouring
  files.
- Property arrays use the QEMU 11.0 convention: a fixed `const Property[]` with
  **no** `DEFINE_PROP_END_OF_LIST()` terminator; `device_class_set_props()`
  derives the count via `ARRAY_SIZE`.
- QOM `class_init` signature in this tree is
  `static void x_class_init(ObjectClass *klass, const void *data)`.

## Running

The device is auto-created by the `virt` machine and mapped at `0x10010000`.
For its output backend it looks, in order, for:

1. a chardev explicitly named **`vgaterm`** (`-chardev ...,id=vgaterm`);
2. otherwise the **second** serial line (`serial_hd(1)`).

Using a dedicated `vgaterm` chardev keeps the ANSI output independent of the
serial lines (UART0 console + any `-serial`). If neither backend is found the
device still maps but produces no output and prints a warning at startup.

Example (UART0 console on stdio, VGA-Text output to its own `vgaterm` pty that
you open in another SSH session):

```sh
./qemu-system-riscv32 -machine virt -m 128M -nographic \
    -serial mon:stdio \
    -chardev pty,id=vgaterm \
    -global virtio-mmio.force-legacy=false \
    -drive file=$DISK,if=none,format=raw,id=x0 \
    -device virtio-blk-device,drive=x0,bus=virtio-mmio-bus.0
```

Alternatively, drop the `vgaterm` chardev and supply a second `-serial`
backend (e.g. `-serial pty`); the device then falls back to `serial_hd(1)`.

The device can also be instantiated manually with an explicit base address and
backend, e.g. `-chardev vc,id=c0 -device vga-text,chardev=c0,base_addr=0x10010000`.

## Device programming model (`vga-text`)

MMIO window: `0x100` bytes at base `0x10010000` (control registers only).

Registers (32-bit, native endian; narrower accesses are zero-extended to 32
bits):

| Offset | Name | Access | Meaning |
| --- | --- | --- | --- |
| `0x000` | `CURSOR_POS` | R/W | Cursor position: bits 15..0 = X (0..79), bits 31..16 = Y (0..24) |
| `0x004` | `CURSOR_STATUS` | R/W | Cursor status (reserved for future use) |
| `0x008` | `COLOR` | R/W | Default color attribute (used for blank fill) |
| `0x00C` | `STATUS` | RO | Bit0 READY, Bit1 UPDATED (cleared on read) |
| `0x010` | `RESET` | WO | Reset cursor + `START_LINE`, full redraw on next tick (FB untouched) |
| `0x014` | `START_LINE` | R/W | Top visible buffer row (0..24); hardware scroll |
| `0x018` | `FB_ADDR_LO` | R/W | Frame buffer address bits 31..0 |
| `0x01C` | `FB_ADDR_HI` | R/W | Frame buffer address bits 63..32 (always 0 on rv32) |

### Frame buffer (UMA)

The device has no text buffer of its own. The guest kernel allocates the frame
buffer (FB) in main memory and writes its address to `FB_ADDR_LO/HI`. The FB
size is fixed: `80 * 25` cells, 2 bytes each = 4000 bytes (fits in one 4 KiB
page if the kernel page-aligns it). Byte 0 = ASCII character, byte 1 = VGA
attribute (low nibble = foreground, high nibble = background, with the usual
intensity bit).

- A 30 Hz timer (`QEMU_CLOCK_VIRTUAL`, so it pauses with the VM) copies the FB
  into the device's shadow `buffer` and redraws incrementally: only cells that
  differ from `old_buffer` are re-emitted (cursor-positioned + colored).
- While `FB_ADDR` is 0 (before the kernel programs it, and after a system
  reset), the screen shows blank cells in the default color.
- `FB_ADDR` may be a physical address (MMU off) or a virtual address (MMU on).
  The device remembers the CPU that wrote `FB_ADDR` and reads the FB with
  `cpu_memory_rw_debug()` on that CPU, which walks its **current** page tables
  on every tick. The FB must therefore be mapped in the address space that is
  active on that CPU (e.g. the kernel half shared by all processes). If the
  translation fails, the previous frame is kept and a `LOG_GUEST_ERROR` is
  logged. A physical `FB_ADDR` avoids translation issues entirely (e.g. reads
  while the hart is briefly in M-mode inside OpenSBI).
- On rv32 the high word is forced to 0 (`target_long_bits() == 32`), so the
  file stays target-independent in `system_ss`.

### Scrolling

`START_LINE` implements hardware-style scrolling: the FB is treated as a ring
of 25 rows and physical screen row `r` displays buffer row
`(start_line + r) % 25`. Scrolling therefore only updates this register — no
FB data is moved. Changing it maps every cell to a new screen position, so it
forces a full redraw on the next tick; the cursor row (bits 31..16 of
`CURSOR_POS`) is a logical buffer row and is mapped through the same offset.

## Gotchas discovered

- Keep `VGA_TEXT_MMIO_SIZE` in `hw/display/vga_text.c` and the
  `VIRT_VGA_TEXT` memmap size in `hw/riscv/virt.c` equal (`0x100`). Row count
  comes only from `VGA_ROWS`; update the comments/`dc->desc` that mention the
  geometry when changing it.
- Registers are implemented with 4-byte access (`impl.min_access_size = 4`).
  With 1-byte impl, a guest `sw` to a 32-bit register is split into four byte
  writes and only the low byte lands.
- `device_class_set_props()` requires the referenced `Property` array to exist
  and be non-terminated; a missing/undeclared array is a build break.
