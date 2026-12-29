All sound files were downloaded from https://freesound.org, except `menu_music.mp3` and `ingame_music.mp3` (generated, see below).

## Licenses

| Asset | Original | License | Attribution |
|---|---|---|---|
| car_engine.mp3 | https://freesound.org/s/512558/ | CC0 1.0 | modman34 |
| dirt_driving.ogg | https://freesound.org/s/268175/ | CC0 1.0 | gis_sweden |
| tire_screech.wav | https://freesound.org/s/71737/ | CC0 1.0 | audible-edge |
| impact.wav | https://freesound.org/s/682371/ | CC BY-NC 4.0 | PNMCarrieRailfan (edited) |
| menu_music.mp3, ingame_music.mp3 | generated | CC BY-NC 4.0 (YuE2 weights are CC BY-NC 4.0) | Christoph Brill |

`raw_sources/492940__timbre__short-scrape-like-car-body-or-window-scratch.flac`
(currently unused, not tracked in git) is CC BY-NC 4.0 by Timbre; credit them if it is ever used.

## Game assets (in this folder)

| Asset | Source file | Processing |
|---|---|---|
| car_engine.mp3 | 512558__modman34__car-engine.mp3 | None — byte-for-byte copy of the original (20.09s, 44.1 kHz stereo, 128 kbps MP3), just renamed. Looped and pitch-shifted by RPM as the single-gear engine sample via `engine_sound.gd`. |
| dirt_driving.ogg | 268175__gis_sweden__gravel1_kilanasan_sweden.wav | Transcoded whole (no trim; 2.56s, 44.1 kHz stereo) from the source WAV (1411 kbps PCM) to Vorbis OGG (~355 kbps, 452 KB → 114 KB). Looped while any wheel is on grass, with speed-driven volume/pitch, via `car_controller.gd`. |
| tire_screech.wav | 71737__audible-edge__chrysler-lhs-tire-squeal-02-04-25-2009.wav | Cut the first real tyre squeal (4.05–4.78s — a clear ~1 kHz tonal squeal), mono 44.1 kHz, +6 dB gain (~-16 dB mean / -2.6 dB peak), 10 ms edge fades for a click-free loop. Played as the looping tyre-screech via `car_controller.gd`. |
| impact.wav | 682371__pnmcarrierailfan__car-crash-elements-sideswipe-01.mp3 | Trimmed to the impact body (0–0.78s, the tail was silent), mono 44.1 kHz, loudness-normalised down from the original 0 dB clipping to a game-safe level (peak ~-4 dB). Played as the crash one-shot via `car_controller.gd`. |

`menu_music.mp3` is **AI-generated, not from freesound.org**: an instrumental synthwave track made with the YuE2 3B (bf16) model in ComfyUI (workflow: `tools/comfy/yue2_menu_music.json`, seed 20261216). Prompt: "Instrumental, no vocals, no singing. Laid-back driving synthwave for a racing game main menu, 100 BPM, …" (full text in the workflow). The prompt alone does not keep the model from singing, so the planned score was checked and has no notes on the vocal voice (an earlier take that did have them was discarded). The model ended the song itself at 227 s, under the workflow's 240 s cap (an earlier 150 s cap cut it off mid-song). Post-processed with ffmpeg: trailing silence trimmed, loudness-normalised to about -17 LUFS (peak -2.5 dBFS), 0.3 s fade-in / 2 s fade-out, 44.1 kHz stereo MP3 (~168 kbps, 226 s), all metadata stripped. Looped by the title screen's `Music` player (`scenes/title_screen.tscn`).

`ingame_music.mp3` is **AI-generated too**, made the same way (YuE2 3B bf16 in ComfyUI, workflow: `tools/comfy/yue2_ingame_music.json`, seed 20261217): an instrumental, high-energy driving electronic-rock track, 140 BPM, with the full intro/verse/chorus/verse/chorus/bridge/chorus/outro structure (section tags only, no lyrics). The model ended the song itself at 141.8 s, under the workflow's 180 s cap. Post-processed like the menu track: trailing silence trimmed, loudness-normalised to about -16.5 LUFS (peak -1.7 dBFS), 0.3 s fade-in, 2 s fade-out, 44.1 kHz stereo MP3 (141 s), metadata stripped. Looped by the `Music` player in `scenes/main.tscn`, started from `main.gd` once the world is ready.

`tire_screech.wav` is looped at runtime (`AudioStreamWAV.LOOP_FORWARD`); `impact.wav`
is a one-shot. Both are WAV rather than OGG because this ffmpeg build lacks a
working Vorbis encoder, and Godot imports WAV losslessly and natively.

**Runtime looping gotcha:** when enabling a loop on an `AudioStreamWAV` in code,
`loop_end` must be set to the real last sample frame (data bytes / bytes-per-frame),
NOT `-1`. The `-1` "end of sample" sentinel is only valid in the import settings;
at runtime it creates an empty `[0, -1]` loop and the stream plays completely
silent while still reporting `playing = true`. `car_controller.gd` computes the
frame count via `_wav_frame_count()` for exactly this reason.

## Raw sources

The unedited originals are kept in the top-level `raw_sources/` directory (with a
`.gdignore` so Godot skips them and an `exclude_filter` so they never ship in an
export). Keep them there for re-cutting other segments later. Notably:

- `492940__timbre__short-scrape-like-car-body-or-window-scratch.flac` — four
  metallic "clear-coat scratch" scrapes (~5.2 kHz, brighter/harsher than a tyre
  squeal). Currently UNUSED; a good candidate for a future body/building-scrape
  or sideswipe-grind sound rather than tyre slip.
- `71737__audible-edge__chrysler-lhs-tire-squeal-02-04-25-2009.wav` — three real
  rubber tyre squeals with a strong ~1 kHz tonal component: one quieter at
  4.02–4.81s, a louder one at 5.85–6.28s, and a decaying tail after ~6.6s. The
  first squeal (4.05–4.78s) became `tire_screech.wav`. (Note: the region after
  ~7.9s is just a quiet decaying tail, NOT a squeal — don't use it.)
- `682371__pnmcarrierailfan__car-crash-elements-sideswipe-01.mp3` — one sideswipe
  crash impact. Became `impact.wav`.
