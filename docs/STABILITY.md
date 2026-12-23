# The `stability` mod: a panel link that recovers, a bounded SysEx parser and Control-track guards

What the user sees is in the README. This is the map for whoever changes the patch. Firmware 2.5.20, both models;
the addresses below are the standard build's, `patches/stability/patch.json` has the Chroma's. Source:
`patches/stability/stability.s` (Thumb-2 assembly), 602 bytes of flash and no RAM of its own.

## Bug 1: the panel link stops for good

The panel MCU sends its keys, knobs and buttons to the main MCU over USART6, 9 bytes at a time:

1. the panel raises PB5 (EXTI line 5) to ask;
2. `exti_line_service_handler` (`0x08010478`) calls `hal_uart_receive_dma` (`0x08043BD8`), which arms a 9-byte DMA
   (DMA2 stream 1), and only if that returned 0 raises PG10 (go ahead);
3. the panel lowers PB5, sends 9 bytes and waits for PG10 low;
4. the DMA's completion marks the receiver free and feeds the bytes to the frame parser (`0x08010330`), which lowers PG10.

Neither side has a timeout. A step that goes missing once is never repeated, and no key, knob or button arrives until
power-off. Playback runs from timer interrupts and goes on. The main MCU's own frames to the panel (lights, display)
only start while the receiver is free (`link_frame_enqueue` `0x0804A158`, `link_frame_drain` `0x08049988`), so when it is
the receiver that hangs, the lights and the display freeze as well.

### What can go missing

- **A lost interrupt enable.** `hal_uart_transmit_dma` (`0x08043B50`) ends with CR3.DMAT set by a load, an OR and a
  store, with interrupts on. A panel request between the load and the store sets CR3.DMAR and CR3.EIE; the store puts the
  old value back and both are gone. The 9 bytes reach no DMA. If they arrive after the running transmission, nothing
  happens at all: receiver busy for good. If they arrive before its end, the USART6 interrupt repeats without end and
  playback stops too.
- **The same the other way round.** `hal_uart_receive_dma` sets CR1.PEIE, CR3.EIE and CR3.DMAR in the same way from
  EXTI line 5. The USART6 and DMA2 interrupts have a higher priority, and they start the next transmission. One that starts
  between a load and its store loses CR3.DMAT: the DMA waits for a request that never comes, and lights and display freeze
  while the buttons still work.
- **A receive error** (framing, noise, overrun, parity). The error branch of `usart_irq_handler` (`0x08049DC4`) calls
  `uart_rx_error_abort` (`0x0804985C`), which stops the DMA but leaves `RxState` (`handle+0x3C`) at 0x22 (busy) and the
  DMA handle in its abort state. `hal_uart_receive_dma` refuses from then on.
- **A byte that never arrives**, or anything else that leaves a request, a reception or a transmission unfinished.

### The fix

- **One store per bit** (`uart_tx_dma_on`, `uart_rx_dma_on`). The enable bits are set through the bit-band alias
  (`0x42000000 + (USART << 5) + offset * 32 + bit * 4`). There is no load to go stale. Hooks: `0x08043BB8` and
  `0x08043C4A`. Both functions serve every UART, so the handle's instance is used.
- **Receive error** (`uart_error_usart6`, hook `0x08049E76`): `link_rx_reset` clears the receive enables, stops the
  DMA stream with its interrupts off, clears the stream's flags (stopping a stream raises transfer complete, which would
  deliver the previous frame again), and marks the DMA handle and the receiver free. A resend of the lights
  is asked for, because frames that waited for the receiver are not started by themselves. Stock then lowers PG10.
- **Watchdog** (`link_watch`, replaces `link_watchdog` `0x0804A20C`). It runs every 50 ms from SysTick, which has the
  highest priority, so nothing interrupts it. Stock only looked at a transmission that did not end.
  - Receive: the link is idle when the receiver is free, PB5 is low and PG10 is low. Otherwise a count goes up;
    `link_rx_arm` (hook `0x0801048A`) clears it for every new reception, so it always measures one and the same request.
    At 4 (150 to 200 ms; a frame takes 0.3 ms) the receiver is reset, PG10 and PG6 go low, the frame parser goes back to
    its first byte, the lights are sent again, and a request that is still waiting is answered.
  - Transmit: stock's recovery first (CR1.TCIE and a full resend of the lights). If the transmission is still not over
    50 ms later, its DMA never ran: the stream and the transmitter are reset. A DMA handle that is not free while the
    transmitter is counts as late too.
  - The counts live in the USART6 error flag (`0x2000149E`): stock only writes 1 to it and never reads it.

A recovery costs the frame that was stuck: one button, key or knob event.

## Bug 2: Arturia SysEx parser payload overflow

The MIDI input SysEx handler (`0x0801a8a6`) feeds the body of an Arturia SysEx message to the parser object at
`0x2001f030` (a second instance is at `0x2001f0cc`). The parser function is `0x0803d586`.

| parser field | offset | notes |
|---|---|---|
| listener array / count / context | `+0x00`, `+0x08`, `+0x0c` | called with the message buffer |
| state | `+0x20` | `0x1d`/`0x1e` while a payload is collected; `0x26` idle |
| device id | `+0x21` | |
| payload index | `+0x25` | **signed byte**, no upper bound in the class-04 paths |
| message buffer | `+0x26` | header bytes, then payload at `+0x34` |
| payload buffer | `+0x34` | 100 bytes (`+0x34`..`+0x97`) |
| expected length | `+0x2d` | clamps to 100 in the length-counted path |
| double-zero flag | `+0x98` | used when message byte 1 is `0x60` |

When `msg[0] == 4` (`0x0800ed76` returns `msg[0] == 4`) the parser appends non-zero payload bytes with no bounds
check. The three class-04 append sites are:

* `0x0803d888` — state `0x1d`, first non-zero payload byte;
* `0x0803d8ec` — state `0x1e`, non-zero byte, message byte 1 != `0x60`;
* `0x0803d91e` — state `0x1e`, non-zero byte, message byte 1 == `0x60` (double-zero messages).

Each does `ldrsb r3,[r4,#0x25]; adds r2,r3,#1; strb r2,[r4,#0x25]; add r3,r4; strb r5,[r3,#0x34]`.
At index 100 the store lands on `parser+0x98`; from 101 it writes the padding and the next parser object at
`parser+0x9c`; at 128 the signed index wraps to `-128` and writes backwards from `parser+0x34` through the parser's
listener arrays at `parser+0x00`.

The length-counted path at `0x0803d938` (state `0x1e`, `msg[0] != 4`) appends at the index, increments it with
`sxtb`, and emits only when the index equals the expected length `+0x2d`. The state `0x1d` path clamps the length
byte to 100, but a length byte of 0 stores expected length 0; the comparison never matches until the index wraps
after 256 bytes, so this path also writes out of bounds.

A long class-04 message (around 220 non-zero payload bytes, with the byte that reaches `parser-0x04` leaving the MIDI
assembler state at `0x04` so SysEx bytes keep flowing) wraps the signed index and walks back through the parser object,
overwriting the listener pointers at `+0x00` and the listener count at `+0x08`. When the message ends, the finalize
path calls every listener through those pointers; a corrupted pointer faults inside the TIM7 USB-MIDI drain
interrupt. The hard-fault vectors at `0x0803d117`.. are `b .` infinite loops, so the main loop and all timing stop:
playback halts, the LEDs stay as last written, and the unit ignores every input until reset.

### The fix

Each of the four append sites becomes a 4-byte `b.w` to a shim that keeps the stock append logic and adds one
check: load `index` (`parser+0x25`, unsigned), compare with 100, and if it is already 100 or more, set
`state` (`parser+0x20`) to `0x26` (idle) and branch to the stock epilogue (`0x0803d636`) without writing. This
drops the malformed message safely; the next SysEx start byte calls the input handler's parser reset
(`0x0803d496`), so following messages parse normally.

Within the bounds the shim performs the same store and continuation as stock:

* state `0x1d` append sets `state = 0x1e` and returns;
* class-04 state `0x1e` appends return to the epilogue;
* the length-counted path compares the new index with `+0x2d`, and on a match calls the final emit
  (`0x0803d520`) before returning.

Legitimate class-04 payloads up to 100 bytes, both zero-terminated variants (including message byte 1 `0x60`), and
length-counted messages with lengths 1..100 behave as stock. No RAM is used; the parser objects are not modified
except through their normal fields.

## Bug 3: Control track (track 4) passed to per-track queues

The per-track queues and helper routines cover tracks 0..3 only, but in Control mode `g_current_track` is 4. Two places
pass it on while the notes-sounding flag (`0x20004da5`) is set:

* `button_press_handler` (`0x080500d8`), when a step is pressed in Control mode with Step Edit on: it calls `seq_clear_control_event_queue(seq, 4)` and then
  `track_release_notes_with_leds(seq, 4, 0)`;
* `seq_set_hold(seq, 0)`, when Step Edit is switched off in Control mode, which calls
  `track_release_notes_with_leds(seq, 4, 0)`.

`seq_clear_control_event_queue` (`0x0802bfea`, Chroma `0x0802c68a`) computes `Seq + (0x2133 + 4*0x20)*8` and clears two
banks of 16 entries: `Seq+0x10d98..0x10e97`, the first 32 note-event slots of track 0.

`track_release_notes_with_leds` (`0x08034f28`, Chroma `0x08035568`) starts at
`Seq + (4*0x80 + 0x21b3)*8 = 0x2001e58c`, four bytes below `PanelTimerState` at `0x2001e590`. Its signed-byte checks
pass on the timer-state bytes, so each iteration writes `0xffffffff` at entry+0 and `0xff` at entry+4/+5. It walks
over `PanelTimerState` (`0x2001e590..0x2001e5a7`):

* `element_bus` (`+0x4`) becomes `0xffffffff`;
* `panel` (`+0x8`) becomes `0x2001ffff`;
* `flag_c`, `flag_d`, `echo_toggle`, `slow_enabled`, `medium_enabled`, `fast_enabled` (`+0xc..+0x11`) become `0xff`;
* the next entries overwrite `PanelContext` bytes `+0x00..+0x21` (including `aux_state[0]`/`aux_state[1]`), then stop
  at `PanelContext+0x28` because that byte is initialized `0xff`.

The panel LED timer state is global (`*0x2000148c`). The next TIM11/TIM13/TIM14 compare callback
(`panel_timer_callback`, `0x08057194`) sees the enabled flags set and calls `panel_led_refresh_slow` or
`panel_led_refresh_medium` with `timers->panel = 0x2001ffff`, which reads just past the 128 KB SRAM end at
`0x20020000` (PC `0x0804aea2`) and takes a bus fault into the `b .` hard-fault vector. All interrupts stop: playback
halts, the lights stay as last written and no input is processed.

The flag at `0x20004da5` means that notes started by the sequencer are still sounding: it is set as they start and
cleared when the last one ends. So the way in is Control mode with a step pressed in Step Edit, or Step Edit switched off again,
before the last notes have ended, for instance: pause, then Control, Step Edit, a step in quick succession. A step
without Step Edit does not get there. Long gates, swing and slow time divisions
keep the notes sounding longer and make it easier to hit.

### The fix

Both functions are hooked at their entry (`0x08034f28` / `0x08035568` and `0x0802bfea` / `0x0802c68a`) with a
`b.w` to `track_release_notes_guard` / `seq_clear_control_queue_guard`. Both take the track in `r1` and return
nothing. The guard compares `r1` unsigned with 4 and returns with `bx lr` for track 4 or above; for tracks 0..3 it
reproduces the replaced prologue (`push.w {r4-r11, lr}` for `track_release_notes_with_leds`, `push {r4-r7}` plus
`movs r5, #0` for `seq_clear_control_event_queue`) and branches back to the stock continuation. No RAM is used.
