# Changelog

## 1.2.1 - 2026-12-24

- The 5 encoder LED's now accurately reflect the current setting when in Flux and Pulse mode.

## 1.2.0 - 2026-12-23

- **New mod, `stability`:** prevents 3 serious UI lockups/crashes detected in vanilla ROM code:
  - **Panel freeze:** a race condition could cause a full lockup of the buttons, keys, knobs and lights, while the
    sequencer played on. It happened when panel input came in just as a light or display update went out.
  - **Control mode crash:** an out-of-bounds memory write could cause a full lockup of the unit. It happened when
    you pressed a step in Step Edit, or switched Step Edit off, in Control mode while notes were still sounding.
  - **SysEx crash:** a buffer overflow could cause a full lockup of the unit. It happened after a malformed Arturia
    SysEx message with more than 100 bytes of data.

## 1.1.3 - 2026-11-17

- **Generative, Flux:** turning Density keeps your loop. Steps drop out as you turn it down and the same steps come
  back as you turn it up; it no longer rolls new rests. ([#3](https://github.com/yonie/keystep-mods/issues/3))
- **Generative, Flux:** turning Range keeps the melody. The notes spread wider or closer around middle C in the same
  order, and turning back gives the same notes again.

## 1.1.2 - 2026-11-08

- **`track-cc`:** each pattern remembers where you left the knobs in Control mode. When the pattern's sound is loaded
  again (a pattern switch or a Program Change) your knob values are sent right after it, so the synth keeps your
  tweaks. Save Project stores them with the project.
- **`filter-midicc`:** Play no longer resends a sound the synth already has. After Stop and Play your knob tweaks on
  the synth stay; the sound is still sent on the first Play or key after power-on.

## 1.1.1 - 2026-11-03

- **Generative:** hits and notes on swung steps play again. With swing on, every second step was silent: Pulse lost
  some of its hits (with 3 pulses over 16 steps, the third), Flux every second note.
  ([#1](https://github.com/yonie/keystep-mods/issues/1))

## 1.1 - 2026-11-01

- **New mod, `track-cc`:** Control mode follows selected track. In Control mode, knobs on the Global channel send
  their CCs on the MIDI channel of the track you entered Control mode from.
- **`filter-midicc`:** each track's pattern Program Change now also goes out when you press Play, and on the first
  key after power-on or Stop, so a synth switched off and on gets its sound back.

## 1.0 - 2026-10-27

- First release: `generative` (Flux and Pulse) and `filter-midicc` (clean pattern switches) for firmware 2.5.20, on
  the KeyStep Pro and the KeyStep Pro Chroma, and the patcher page.
