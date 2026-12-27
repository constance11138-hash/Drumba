# Drumba — Project Context & Engineering Rules

## Overview
Drumba is a low-overhead iOS/iPadOS drum sampler (AUv3-ready) built with a real-time C DSP kernel wired to a SwiftUI frontend. Built via Codemagic on GitHub and sideloaded onto iPad via Sideloadly.

## Core File Map
- `App/DSP/DrumbaDSP.h` & `App/DSP/DrumbaDSP.c`: Lock-free real-time C DSP kernel (SPSC command ring, 16 channels, 4 audition slots MAIN/A/B/C, 4 layers/slot, 2 voices/layer, continuous soft-clipper at +/-0.95, Global Master L/R stereo metering). Zero heap allocations or locks on the audio thread.
- `App/Models/DrumbaModels.swift`: Data models, `MeterStore`, `DrumbaMath`, and backward-compatible Codable save schema (v6 — any new fields must decode with safe defaults for older kits).
- `App/AudioEngine.swift`: Swift audio bridge, 60 FPS `CADisplayLink` metering/FFT polling isolated inside `MeterStore` to prevent full-screen SwiftUI redraws.
- `App/UI/DrumbaMetersAndControls.swift`: Centralized `DrumbaThemePalette`, `WireframeGlobeIcon`, UIKit `MultiTouchHoldView`, `HoldModifierButton`, `ScopeBadgePill`, `BipolarPanSlider`, `DrumbaAccentSlider`, `GlobalStereoMeterRail`, `AllEnvelopeGraphView`.
- `App/UI/PreEQDisplayView.swift`: 3-band Pre-FX EQ view (matches RBJ biquad math in `DrumbaDSP.c` 1:1) with isolated FFT spectrum overlay and last-touched Q strip.
- `App/UI/InstrumentView.swift`: Main Edit workspace.
- `App/UI/WaveformDisplayView.swift`, `AuditionManagerOverlay.swift`, `UIComponents.swift`: Waveform/2x2 grid, Audition Manager, shared sheets.

## Locked Signal Flow (Per Channel)
1. Per-Layer (`L1–L4`): Native Sample -> Trim / Reverse / Loop -> Varispeed Pitch -> Unipolar Offset (0–500 ms) -> Layer AHD Envelope -> Layer Gain & Layer Pan -> Layer 3-Band Pre-EQ (Amber).
2. Summed Channel (`ALL`): Sum of active layers -> ALL AHD Envelope (non-destructive gate, auto-scaled span up to 30s) -> ALL Gain (Pre-FX trim) & ALL Pan -> ALL 3-Band Pre-EQ (Cyan, 5th EQ per channel).
3. Output: Channel Mixer Fader / Mute / Solo -> Master Soft-Clipper -> Global L/R Stereo Meter.

## UI & Workflow Conventions
- **Scope Color Coding:** Amber = individual layers (`[L1]`–`[L4]` hard-edged brackets); Cyan + spinning wireframe globe = summed `ALL` bus. All colors live in `DrumbaThemePalette`.
- **Pre-EQ Rules:** Low/High Shelf Q range `0.35–2.0` (`0.71` flat Butterworth default); Peak Q `0.3–4.0` (`1.2` default); Hard Cuts locked to fixed `0.7071` Butterworth 12 dB/oct with Q slider grayed out. Last-touched band drives the Q strip.
- **Multi-Touch Hold Modifiers:** Channel `SOLO`/`MUTE` (works across Bank 1 & 2 without switching selected channel) and Layer `M`/`S` beside `ALL / 1–4`.
- **Edit Page Layout:** No redundant `ON/OFF` button, no `VARISPEED` label, no right-hand vertical fader (replaced by centered `GLOBAL` stereo VU meter under `ENGINE / SAMPLER`).

## Active Roadmap — Page 1 Finishing Pass
1. **Smooth `FULL` -> Timed Decay:** Extend the top decay slider range past the sample/span length so the decay curve lowers gradually instead of snapping when leaving `FULL`.
2. **One-Shot / Gate Toggle:** 2-state `One-Shot` / `Gate` toggle with a small secondary-mode indicator. On pad release (or MIDI Note-Off) in `Gate` mode, apply a ~3 ms linear anti-click release fade in `DrumbaDSP.c`.
3. **Gated Loop (`Loop` + `Gate` Coupling):**
   - Turning `Loop` ON saves the current trigger mode (`One-Shot` or `Gate`), automatically engages `Gate` mode, and reveals draggable `LOOP IN` / `LOOP OUT` markers on the waveform.
   - Playback starts at `START`, enters the `LOOP IN`–`LOOP OUT` region, and wraps cleanly at `LOOP OUT` back to `LOOP IN` while held (handles reverse playback cleanly too). Pad lift or MIDI Note-Off cuts playback via the ~3 ms anti-click release fade.
   - Markers are strictly clamped: `START <= LOOP IN < LOOP OUT <= END`, with a minimum loop window guard (at least 64 samples in DSP) so dragging `START`/`END` inward pushes `LOOP IN`/`LOOP OUT` without inverting or creating a zero-length loop.
   - Turning `Loop` OFF hides the loop markers and restores the previously saved trigger mode (`One-Shot` or `Gate`).
   - Switching `Gate` back to `One-Shot` while `Loop` is ON automatically turns `Loop` OFF and hides the loop markers.
4. **Larger Touch Targets (Smaller iPads):** Layer `M`/`S` same width as `ALL / 1–4`; taller `ACTIVE`/`FLAT` pills in Pre-EQ header; remove tiny `CUT` chips from `LOW`/`HIGH` and place one full-size `LOW CUT`/`HIGH CUT` button between band chips and right-aligned thicker/longer `Q` slider.
5. **Reliable Double-Tap Reset:** Double-tap resets every slider and individual EQ node/band to default without custom drag gestures swallowing the double-tap.
6. **Next Milestones:** 3 Audition page workflow tweaks -> `TRACK FX` -> `Mixer` -> Wrench menu live-preview button-height resizer.