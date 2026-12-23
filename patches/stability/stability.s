@ stability - keep the panel link running, bound the Arturia SysEx parser, and stop Control-track out-of-range writes.
@
@ KeyStep Pro main firmware 2.5.20 (standard and Chroma). Thumb-2. Assembled by patches/make_patch.py, which fills
@ in the {NAMES} below from patch.json. How it hooks the firmware: docs/STABILITY.md.
@
@ No RAM of its own: the panel link watchdog counts in a stock byte that nothing reads.

@ ---- Panel link: atomic interrupt enables ---------------------------------------------------
@ Stock sets the UART's DMA and interrupt enable bits with a load, an OR and a store. An interrupt between the load and
@ the store that changes the same register is undone by the store. Through the bit-band alias one store sets one bit,
@ and nothing can come in between. Alias of a USART register bit = 0x42000000 + (USART << 5) + offset * 32 + bit * 4.

@ hal_uart_transmit_dma, CR3.DMAT (standard 0x08043BB8). r4 = UART handle, any UART; r2 and r3 are free.
uart_tx_dma_on:
    ldr     r3, [r4]
    lsls    r3, r3, #5
    add.w   r3, r3, #0x42000000
    movs    r2, #1
    str.w   r2, [r3, #0x29c]        @ CR3.DMAT
    b.w     {TX_DMA_RESUME}

@ hal_uart_receive_dma, CR1.PEIE, CR3.EIE, CR3.DMAR (standard 0x08043C4A). r3 = UART instance; r2 is free.
uart_rx_dma_on:
    lsls    r3, r3, #5
    add.w   r3, r3, #0x42000000
    movs    r2, #1
    str.w   r2, [r3, #0x1a0]        @ CR1.PEIE
    str.w   r2, [r3, #0x280]        @ CR3.EIE
    str.w   r2, [r3, #0x298]        @ CR3.DMAR
    b.w     {RX_DMA_RESUME}

@ ---- Panel link: put one direction back to idle ---------------------------------------------
@ r1 = DMA handle. Stop the stream with its interrupts off, clear its flags (stopping a stream raises the transfer
@ complete flag) and mark the handle free. Changes r2, r3, r12.
link_dma_reset:
    ldr     r3, [r1]                @ the stream
    ldr     r2, [r3]
    bic     r2, r2, #0x1f           @ EN and the interrupt enables
    str     r2, [r3]
    mov.w   r12, #200
link_dma_wait:
    ldr     r2, [r3]
    lsls    r2, r2, #31
    beq     link_dma_off
    subs.w  r12, r12, #1
    bne     link_dma_wait
link_dma_off:
    ldr     r2, [r1, #0x5c]         @ the stream's place in the flag registers
    movs    r3, #0x3f
    lsl.w   r3, r3, r2
    ldr     r2, [r1, #0x58]
    str     r3, [r2, #8]
    movs    r2, #0
    str     r2, [r1, #0x54]         @ ErrorCode
    strb.w  r2, [r1, #0x34]         @ Lock
    movs    r2, #1
    strb.w  r2, [r1, #0x35]         @ State = READY
    bx      lr

@ r0 = the USART6 handle. Changes r1, r2, r3, r12.
link_rx_reset:
    push    {r0, lr}
    movw    r1, #0x8000
    movt    r1, #0x4222             @ bit-band alias of USART6
    movs    r2, #0
    str.w   r2, [r1, #0x298]        @ CR3.DMAR
    str.w   r2, [r1, #0x280]        @ CR3.EIE
    str.w   r2, [r1, #0x1a0]        @ CR1.PEIE
    ldr     r1, [r0, #0x34]         @ the receive DMA handle
    bl      link_dma_reset
    pop.w   {r0, lr}
    ldr     r1, [r0]
    ldr     r2, [r1]                @ SR then DR: clears the error flags
    ldr     r2, [r1, #4]
    movs    r2, #0
    str     r2, [r0, #0x40]         @ ErrorCode
    strb.w  r2, [r0, #0x3a]         @ receive lock
    movs    r2, #0x20
    strb.w  r2, [r0, #0x3c]         @ RxState = READY
    bx      lr

@ ---- USART6 receive error -------------------------------------------------------------------
@ Hooked at the USART6 branch of usart_irq_handler (standard 0x08049E76), after uart_rx_error_abort. r4 = UART handle.
@ Stock leaves the receiver marked busy for good. Then the replaced instructions (r2 = 1, r3 = the USART6 error flag)
@ and on to stock, which drives PG10 and PG6 low.
uart_error_usart6:
    mov     r0, r4
    bl      link_rx_reset
    movs    r2, #1
    movw    r3, #{LED_RESYNC_LO}
    movt    r3, #{LED_RESYNC_HI}
    strb    r2, [r3]                @ send the lights that waited for the receiver
    movw    r3, #{LINK_STATE_LO}
    movt    r3, #{LINK_STATE_HI}
    b.w     {USART6_ERROR_CONT}

@ ---- Panel link watchdog --------------------------------------------------------------------
@ LINK_STATE is the USART6 error flag: stock only ever writes 1 to it and never reads it. Bits 0-3 count the watchdog's
@ passes since the panel's request was not finished, bits 4-7 those since a transmission was not finished.

@ exti_line_service_handler's call of hal_uart_receive_dma (standard 0x0801048A): a new reception starts the count again.
link_rx_arm:
    ldrb.w  r3, [r0, #0x3c]
    cmp     r3, #0x20
    bne     link_rx_arm_go
    movw    r3, #{LINK_STATE_LO}
    movt    r3, #{LINK_STATE_HI}
    ldrb.w  r12, [r3]
    bic     r12, r12, #0x0f
    strb.w  r12, [r3]
link_rx_arm_go:
    b.w     {UART_RECEIVE_DMA}

@ Replaces link_watchdog (standard 0x0804A20C), called every 50 ms from SysTick, which nothing can interrupt.
link_watch:
    push.w  {r4, r5, r6, lr}
    movw    r4, #{LINK_UART_LO}
    movt    r4, #{LINK_UART_HI}
    movw    r5, #{LINK_STATE_LO}
    movt    r5, #{LINK_STATE_HI}
    ldrb    r6, [r5]
@ transmit: late when nothing was started for 50 ms and the UART or its DMA stream still is not free
    movw    r3, #{TX_AGE_LO}
    movt    r3, #{TX_AGE_HI}
    ldrb    r3, [r3]
    cmp     r3, #0
    bne     link_tx_fine
    ldrb.w  r3, [r4, #0x3b]
    cmp     r3, #0x21
    beq     link_tx_late
    ldr     r1, [r4, #0x30]
    ldrb.w  r3, [r1, #0x35]
    cmp     r3, #1
    bne     link_tx_late
link_tx_fine:
    and     r6, r6, #0x0f
    b       link_rx_check
link_tx_late:
    movw    r1, #0x8000
    movt    r1, #0x4222
    movs    r2, #1
    str.w   r2, [r1, #0x198]        @ CR1.TCIE, as stock
    movw    r3, #{LED_RESYNC_LO}
    movt    r3, #{LED_RESYNC_HI}
    strb    r2, [r3]
    adds    r6, #0x10
    cmp     r6, #0x20
    blo     link_rx_check
@ stock's way did not help in 50 ms: the transfer never ran
    movs    r2, #0
    str.w   r2, [r1, #0x198]        @ CR1.TCIE
    str.w   r2, [r1, #0x29c]        @ CR3.DMAT
    strb.w  r2, [r4, #0x39]         @ transmit lock
    ldr     r1, [r4, #0x30]
    bl      link_dma_reset
    movs    r2, #0x20
    strb.w  r2, [r4, #0x3b]         @ TxState = READY
    and     r6, r6, #0x0f
@ receive: idle is receiver free, no request from the panel (PB5 low) and no go-ahead to it (PG10 low)
link_rx_check:
    ldrb.w  r3, [r4, #0x3c]
    cmp     r3, #0x20
    bne     link_rx_waits
    movw    r1, #0x0410
    movt    r1, #0x4002             @ GPIOB IDR
    ldr     r3, [r1]
    lsls    r3, r3, #26
    bmi     link_rx_waits
    movw    r1, #0x1814
    movt    r1, #0x4002             @ GPIOG ODR
    ldr     r3, [r1]
    lsls    r3, r3, #21
    bmi     link_rx_waits
    and     r6, r6, #0xf0
    b       link_watch_store
link_rx_waits:
    adds    r6, #1
    and     r3, r6, #0x0f
    cmp     r3, #4
    blo     link_watch_store
@ the same request for 150 ms or more (a frame takes 0.3 ms): start over
    and     r6, r6, #0xf0
    strb    r6, [r5]
    mov     r0, r4
    bl      link_rx_reset
    movw    r1, #0x1818
    movt    r1, #0x4002             @ GPIOG BSRR
    mov.w   r2, #0x04400000
    str     r2, [r1]                @ PG10 and PG6 low
    movw    r3, #{PANEL_LINK_LO}
    movt    r3, #{PANEL_LINK_HI}
    ldr     r3, [r3]
    movs    r2, #0
    strb.w  r2, [r3, #0xbf4]        @ the frame parser waits for a first byte
    strb.w  r2, [r3, #0xb15]
    movw    r3, #{LED_RESYNC_LO}
    movt    r3, #{LED_RESYNC_HI}
    movs    r2, #1
    strb    r2, [r3]
    movw    r1, #0x0410
    movt    r1, #0x4002
    ldr     r3, [r1]
    lsls    r3, r3, #26
    bpl     link_watch_done
    movs    r0, #0x20               @ the panel still asks: answer it now, its edge has passed
    bl      {EXTI_LINE_SERVICE}
    b       link_watch_done
link_watch_store:
    strb    r6, [r5]
link_watch_done:
    pop.w   {r4, r5, r6, pc}

@ ---- Arturia SysEx parser bounds guard -------------------------------------------------------
@ Hooked at the four payload append sites (standard addresses in comments), r4 = parser,
@ r5 = byte. The payload buffer at parser+0x34 holds 100 bytes. A malformed message that exceeds
@ it is dropped: parser state goes to 0x26 (idle) until the next SysEx start resets it. Valid
@ class-04 and length-counted messages up to 100 payload bytes behave as stock.

@ state 0x1d, class 04, first non-zero payload byte (replaces 0x0803D888)
sysex_append_1d:
    ldrb.w  r3, [r4, #0x25]
    cmp     r3, #100
    bhs     sysex_drop
    adds    r2, r3, #1
    strb.w  r2, [r4, #0x25]
    add     r3, r4
    strb.w  r5, [r3, #0x34]
    movs    r3, #0x1e
    strb.w  r3, [r4, #0x20]
    b.w     {SYSEX_EPILOGUE}

@ state 0x1e, class 04, non-zero byte (replaces 0x0803D8EC and 0x0803D91E)
sysex_append_1e:
    ldrb.w  r3, [r4, #0x25]
    cmp     r3, #100
    bhs     sysex_drop
    adds    r2, r3, #1
    strb.w  r2, [r4, #0x25]
    add     r3, r4
    strb.w  r5, [r3, #0x34]
    b.w     {SYSEX_EPILOGUE}

@ state 0x1e, non-class-04 length-counted payload (replaces 0x0803D938)
sysex_append_other:
    ldrb.w  r2, [r4, #0x25]
    cmp     r2, #100
    bhs     sysex_drop
    adds    r3, r2, #1
    strb.w  r3, [r4, #0x25]
    add     r2, r4
    strb.w  r5, [r2, #0x34]
    ldrb.w  r2, [r4, #0x2d]
    cmp     r3, r2
    bne     sysex_other_done
    mov     r0, r4
    bl      {SYSEX_EMIT}
sysex_other_done:
    b.w     {SYSEX_EPILOGUE}

sysex_drop:
    movs    r3, #0x26
    strb.w  r3, [r4, #0x20]
    b.w     {SYSEX_EPILOGUE}

@ ---- Control track (track 4) per-track index guards ------------------------------------------
@ track_release_notes_with_leds and seq_clear_control_event_queue only have arrays for tracks 0..3.
@ In Control mode g_current_track is 4; button_press_handler and seq_set_hold can pass it through,
@ walking past the last queue into PanelTimerState and PanelContext (and the note queue for track 0).
@ Both functions are void and take the track in r1. Return early for track >= 4. The prologues are
@ replaced by the hooks and reproduced here for the in-range path.

track_release_notes_guard:
    cmp     r1, #4
    bhs     track_release_notes_ret
    push.w  {r4-r11, lr}
    b.w     {TRNL_RESUME}
track_release_notes_ret:
    bx      lr

seq_clear_control_queue_guard:
    cmp     r1, #4
    bhs     seq_clear_control_queue_ret
    push    {r4-r7}
    movs    r5, #0
    b.w     {SCEQ_RESUME}
seq_clear_control_queue_ret:
    bx      lr
